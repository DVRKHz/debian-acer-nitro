#!/usr/bin/env bash
set -Eeuo pipefail

# Evitar bloqueos por diálogos interactivos de debconf (ej. nvidia/plymouth)
export DEBIAN_FRONTEND=noninteractive

# Valores por defecto configurables por flags
ACPI_BACKLIGHT_MODE="auto" # auto | on | off
GRUB_TIMEOUT_VAL="0"
ENABLE_EARLY_KMS=true
PERSIST_GRUB_PATCH=true
LOG_FILE=""
LATEST_KVER=""
NVIDIA_BUILD_OK=true

trap 'echo "" >&2; echo "ERROR en línea ${LINENO}: fallo al ejecutar -> ${BASH_COMMAND}" >&2; echo "Registro disponible en: ${LOG_FILE:-no creado aún}" >&2' ERR

usage() {
    cat << 'EOF'
Uso: sudo bash postinstall-debian13.sh [opciones]

Opciones:
  --acpi-backlight       Fuerza añadir acpi_backlight=native al kernel.
  --no-acpi-backlight    Omite acpi_backlight=native incluso en portátiles híbridos.
  --grub-timeout=N       Segundos de espera del menú GRUB (por defecto: 0).
                         Recomendado: --grub-timeout=2 en el primer arranque con kernel nuevo.
  --no-early-kms         No añade módulos i915/nvidia a /etc/initramfs-tools/modules.
  --no-persist-grub      No instala el hook de APT que re-silencia /etc/grub.d/10_linux.
  -h, --help             Muestra esta ayuda y sale.
EOF
}

# Parsear argumentos antes de exigir root para permitir --help sin sudo
while [[ $# -gt 0 ]]; do
    case "$1" in
        --acpi-backlight)
            ACPI_BACKLIGHT_MODE="on"
            ;;
        --no-acpi-backlight)
            ACPI_BACKLIGHT_MODE="off"
            ;;
        --grub-timeout)
            shift
            if [[ $# -eq 0 ]]; then
                echo "Error: --grub-timeout requiere un número entero mayor o igual a 0." >&2
                exit 1
            fi
            GRUB_TIMEOUT_VAL="$1"
            ;;
        --grub-timeout=*)
            GRUB_TIMEOUT_VAL="${1#*=}"
            ;;
        --no-early-kms)
            ENABLE_EARLY_KMS=false
            ;;
        --no-persist-grub)
            PERSIST_GRUB_PATCH=false
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: Opción desconocida: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
    shift
done

if ! [[ "${GRUB_TIMEOUT_VAL}" =~ ^[0-9]+$ ]]; then
    echo "Error: --grub-timeout debe ser un entero no negativo (recibido: '${GRUB_TIMEOUT_VAL}')." >&2
    exit 1
fi

# Verificar ejecución como root o mediante sudo
if [[ "${EUID}" -ne 0 ]]; then
    echo "Error: Ejecuta este script con sudo (sudo bash $0)" >&2
    exit 1
fi

# Validar que el sistema sea Debian 13 (trixie) en arquitectura amd64
if [[ ! -r /etc/os-release ]]; then
    echo "Error: No se pudo leer /etc/os-release para verificar la versión del sistema." >&2
    exit 1
fi
# shellcheck source=/dev/null
. /etc/os-release
if [[ "${ID:-}" != "debian" || "${VERSION_CODENAME:-}" != "trixie" ]]; then
    echo "Error: Este script está diseñado únicamente para Debian 13 (trixie)." >&2
    echo "       Detectado: ID=${ID:-desconocido}, VERSION_CODENAME=${VERSION_CODENAME:-desconocido}" >&2
    exit 1
fi

ARCH="$(dpkg --print-architecture)"
if [[ "${ARCH}" != "amd64" ]]; then
    echo "Error: Arquitectura '${ARCH}' no soportada (se requiere amd64 para linux-image-amd64)." >&2
    exit 1
fi

# Configurar archivo de log en /var/log manteniendo salida en pantalla
LOG_FILE="/var/log/debian-postinstall-$(date +%Y%m%d_%H%M%S).log"
exec > >(tee -a "${LOG_FILE}") 2>&1
echo ">>> Guardando registro completo en: ${LOG_FILE}"
echo ""

# Opciones estándar de apt-get para ejecución limpia y no interactiva
APT_GET=(apt-get -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold")

# Verificar conexión a internet antes de comenzar (si curl ya está disponible)
if command -v curl >/dev/null 2>&1; then
    if ! curl -fsSL --max-time 10 https://deb.debian.org >/dev/null 2>&1; then
        echo "Error: No hay conexión a internet o no se puede alcanzar deb.debian.org." >&2
        exit 1
    fi
else
    echo "Aviso: 'curl' aún no está instalado; la red se comprobará al ejecutar apt-get update."
fi

# Detectar GNOME y/o KDE Plasma priorizando paquetes instalados
# (evita perder el caso 'both' si se ejecuta el script con sudo -E)
detect_desktop() {
    local has_gnome=false
    local has_kde=false

    if command -v gnome-shell >/dev/null 2>&1 || dpkg-query -W -f='${Status}' gnome-software 2>/dev/null | grep -q "install ok installed"; then
        has_gnome=true
    fi
    if command -v plasmashell >/dev/null 2>&1 || dpkg-query -W -f='${Status}' plasma-discover 2>/dev/null | grep -q "install ok installed"; then
        has_kde=true
    fi

    if [[ "${has_gnome}" == true && "${has_kde}" == true ]]; then
        echo "both"
        return
    elif [[ "${has_gnome}" == true ]]; then
        echo "gnome"
        return
    elif [[ "${has_kde}" == true ]]; then
        echo "kde"
        return
    fi

    # Respaldo por variables de entorno (si se conservaron con sudo -E)
    local current_de="${XDG_CURRENT_DESKTOP:-${DESKTOP_SESSION:-}}"
    current_de="${current_de,,}"

    if [[ "${current_de}" == *"gnome"* ]]; then
        echo "gnome"
    elif [[ "${current_de}" == *"kde"* || "${current_de}" == *"plasma"* ]]; then
        echo "kde"
    else
        echo "unknown"
    fi
}

# Añadir una línea de módulo a /etc/initramfs-tools/modules de forma idempotente
add_initramfs_module() {
    local mod="$1"
    local mod_file="/etc/initramfs-tools/modules"
    touch "${mod_file}"
    if ! grep -qxF "${mod}" "${mod_file}"; then
        if [[ -s "${mod_file}" && -n "$(tail -c1 "${mod_file}")" ]]; then
            printf '\n' >> "${mod_file}"
        fi
        printf '%s\n' "${mod}" >> "${mod_file}"
    fi
}

DESKTOP_ENV="$(detect_desktop)"
echo ">>> Entorno de escritorio detectado: ${DESKTOP_ENV^^}"
echo ""

echo "=== [1/6] Modernizando repositorios APT (DEB822), actualizaciones base y firmware ==="
if [[ -f /etc/apt/sources.list ]]; then
    sed -i -E 's/^(deb(-src)?[[:space:]]+(\[[^]]*\][[:space:]]+)?[^[:space:]]+[[:space:]]+trixie(-updates|-security)?[[:space:]]+main)([[:space:]].*)?$/\1 contrib non-free non-free-firmware/' /etc/apt/sources.list
fi

"${APT_GET[@]}" update
apt modernize-sources -y || true

# Garantizar que debian.sources incluya contrib, non-free y non-free-firmware
if [[ -f /etc/apt/sources.list.d/debian.sources ]]; then
    sed -i -E 's/^Components:[[:space:]].*/Components: main contrib non-free non-free-firmware/' /etc/apt/sources.list.d/debian.sources
fi

"${APT_GET[@]}" update
"${APT_GET[@]}" upgrade -y

# Utilidades base (incluye pciutils para lspci y mokutil para comprobar Secure Boot)
BASE_PKGS=("curl" "gnupg" "ca-certificates" "pciutils" "mokutil" "firmware-linux")

if grep -q "GenuineIntel" /proc/cpuinfo; then
    echo ">>> CPU Intel detectada: se añadirá intel-microcode."
    BASE_PKGS+=("intel-microcode")
elif grep -q "AuthenticAMD" /proc/cpuinfo; then
    echo ">>> CPU AMD detectada: se añadirá amd64-microcode."
    BASE_PKGS+=("amd64-microcode")
fi

"${APT_GET[@]}" install -y "${BASE_PKGS[@]}"

# Detección de GPUs ahora que lspci está garantizado
HAS_NVIDIA_GPU=false
HAS_INTEL_GPU=false
if lspci | grep -qiE "vga.*nvidia|3d.*nvidia|display.*nvidia"; then
    HAS_NVIDIA_GPU=true
fi
if lspci | grep -qiE "vga.*intel|3d.*intel|display.*intel"; then
    HAS_INTEL_GPU=true
fi
echo ">>> GPUs detectadas -> Intel: ${HAS_INTEL_GPU} | NVIDIA: ${HAS_NVIDIA_GPU}"

# Decidir parámetro acpi_backlight=native según flag o detección de portátil híbrido
ADD_ACPI_BACKLIGHT=false
case "${ACPI_BACKLIGHT_MODE}" in
    on)
        ADD_ACPI_BACKLIGHT=true
        ;;
    off)
        ADD_ACPI_BACKLIGHT=false
        ;;
    auto)
        if [[ "${HAS_INTEL_GPU}" == true && "${HAS_NVIDIA_GPU}" == true ]] && compgen -G "/sys/class/backlight/*" >/dev/null; then
            ADD_ACPI_BACKLIGHT=true
        fi
        ;;
esac
echo ">>> acpi_backlight=native: ${ADD_ACPI_BACKLIGHT} (modo: ${ACPI_BACKLIGHT_MODE})"

echo "=== [2/6] Añadiendo Debian 13 (trixie-backports) e instalando kernel reciente ==="
cat << 'EOF' > /etc/apt/sources.list.d/debian-backports.sources
Types: deb deb-src
URIs: http://deb.debian.org/debian/
Suites: trixie-backports
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF

"${APT_GET[@]}" update
"${APT_GET[@]}" install -y -t trixie-backports linux-image-amd64 linux-headers-amd64

echo "=== [3/6] Configurando extrepo e instalando drivers nvidia-open ==="
if [[ "${HAS_NVIDIA_GPU}" == true ]]; then
    "${APT_GET[@]}" install -y extrepo
    extrepo enable nvidia-cuda
    "${APT_GET[@]}" update
    "${APT_GET[@]}" install -y nvidia-open

    # Habilitar servicios de suspensión/hibernación NVIDIA si existen
    for svc in nvidia-suspend.service nvidia-hibernate.service nvidia-resume.service; do
        if systemctl list-unit-files "${svc}" >/dev/null 2>&1; then
            systemctl enable "${svc}" >/dev/null 2>&1 || true
        fi
    done

    # Verificar que el módulo nvidia.ko haya compilado para el kernel más reciente
    LATEST_KVER="$(find /boot -maxdepth 1 -type f -name 'vmlinuz-*' -printf '%f\n' | sed 's/^vmlinuz-//' | sort -V | tail -n1 || true)"
    echo ">>> Verificando compilación de nvidia.ko para el kernel ${LATEST_KVER:-desconocido}..."
    if command -v dkms >/dev/null 2>&1; then
        dkms status || true
    fi

    if [[ -n "${LATEST_KVER}" ]] && find "/lib/modules/${LATEST_KVER}" -type f \( -name 'nvidia.ko' -o -name 'nvidia.ko.xz' -o -name 'nvidia.ko.zst' \) 2>/dev/null | grep -q .; then
        echo ">>> OK: módulo del kernel NVIDIA encontrado para ${LATEST_KVER}."
    else
        echo ">>> [ADVERTENCIA] No se encontró nvidia.ko para el kernel ${LATEST_KVER:-desconocido}."
        echo "    NO reinicies sin revisar '${LOG_FILE}' y la salida de 'dkms status'."
        NVIDIA_BUILD_OK=false
    fi
else
    echo ">>> No se detectó GPU NVIDIA: se omite extrepo nvidia-cuda y nvidia-open."
fi

echo "=== [4/6] Instalando Plymouth (bgrt), FFmpeg y aceleración por hardware ==="
MEDIA_PKGS=(
    "plymouth"
    "plymouth-themes"
    "ffmpeg"
    "libavcodec-extra"
    "gstreamer1.0-libav"
    "gstreamer1.0-plugins-bad"
    "gstreamer1.0-plugins-ugly"
)

if [[ "${HAS_NVIDIA_GPU}" == true ]]; then
    echo ">>> GPU NVIDIA detectada: se añadirán libnvidia-encode1 y libnvcuvid1."
    MEDIA_PKGS+=("libnvidia-encode1" "libnvcuvid1")
fi

if [[ "${HAS_INTEL_GPU}" == true ]]; then
    echo ">>> GPU Intel detectada: se añadirán intel-media-va-driver-non-free y vainfo."
    MEDIA_PKGS+=("intel-media-va-driver-non-free" "vainfo")
else
    echo ">>> No se detectó GPU Intel: se omiten paquetes VA-API de Intel."
fi

"${APT_GET[@]}" install -y "${MEDIA_PKGS[@]}"

# Corrección para "Información del sistema" de KDE Plasma con driver propietario NVIDIA:
# sin libvulkan-dev falta el enlace simbólico libvulkan.so (solo existe libvulkan.so.1).
# Qt busca libvulkan.so, no logra cargar Vulkan dentro de kinfocenter y recurre a OpenGL
# con DRI_PRIME=1 (que no entiende el driver privativo de NVIDIA), mostrando "llvmpipe"
# en lugar de la GPU NVIDIA. GNOME no utiliza este mecanismo y no lo necesita.
if [[ "${HAS_NVIDIA_GPU}" == true ]]; then
    case "${DESKTOP_ENV}" in
        kde|both)
            echo ">>> Instalando libvulkan-dev para la detección correcta de GPU en Información del sistema de Plasma..."
            "${APT_GET[@]}" install -y libvulkan-dev
            ;;
        *)
            echo ">>> Entorno ${DESKTOP_ENV^^}: se omite libvulkan-dev (solo es necesario en KDE Plasma)."
            ;;
    esac
fi

if [[ -f /sys/firmware/acpi/bgrt/image ]]; then
    echo ">>> Logo BGRT de firmware detectado: se aplicará tema Plymouth 'bgrt'."
else
    echo ">>> Aviso: no se encontró /sys/firmware/acpi/bgrt/image; el tema 'bgrt' podría mostrarse sin logo OEM."
fi
plymouth-set-default-theme bgrt

echo "=== [5/6] Configurando Silent Boot en GRUB, systemd-fsck y Early KMS ==="
mkdir -p /etc/default/grub.d

GRUB_OPTS=(
    "quiet"
    "splash"
    "loglevel=3"
    "systemd.show_status=auto"
    "rd.udev.log_level=3"
    "vt.global_cursor_default=0"
)
if [[ "${ADD_ACPI_BACKLIGHT}" == true ]]; then
    GRUB_OPTS+=("acpi_backlight=native")
fi
if [[ "${HAS_NVIDIA_GPU}" == true ]]; then
    GRUB_OPTS+=("nvidia-drm.modeset=1" "nvidia-drm.fbdev=1")
fi
GRUB_OPTS_STR="${GRUB_OPTS[*]}"

# Drop-in que añade solo los parámetros faltantes sin sobrescribir opciones previas (ej. resume=UUID=...)
# Se omite GRUB_RECORDFAIL_TIMEOUT porque es un parche de Ubuntu ignorado por el GRUB estándar de Debian.
cat << EOF > /etc/default/grub.d/99-silent-boot.cfg
GRUB_TIMEOUT_STYLE=hidden
GRUB_TIMEOUT=${GRUB_TIMEOUT_VAL}
GRUB_TERMINAL=console
GRUB_BACKGROUND=""

for _opt in ${GRUB_OPTS_STR}; do
    case " \${GRUB_CMDLINE_LINUX_DEFAULT:-} " in
        *" \${_opt} "*) ;;
        *) GRUB_CMDLINE_LINUX_DEFAULT="\${GRUB_CMDLINE_LINUX_DEFAULT:+\${GRUB_CMDLINE_LINUX_DEFAULT} }\${_opt}" ;;
    esac
done
unset _opt
EOF

# Corregir posible respaldo ejecutable previo dentro de /etc/grub.d/ para evitar entradas duplicadas
mkdir -p /var/backups
if [[ -f /etc/grub.d/10_linux.orig ]]; then
    if [[ ! -f /var/backups/10_linux.orig ]]; then
        mv /etc/grub.d/10_linux.orig /var/backups/10_linux.orig
        chmod -x /var/backups/10_linux.orig
    else
        chmod -x /etc/grub.d/10_linux.orig
        echo ">>> Aviso: se quitó el permiso de ejecución a /etc/grub.d/10_linux.orig (ya existe /var/backups/10_linux.orig)."
    fi
fi

# Utilidad idempotente para silenciar "Loading Linux..." y "Loading initial ramdisk..."
cat << 'EOF' > /usr/local/sbin/silence-grub-10-linux
#!/usr/bin/env bash
set -euo pipefail

TARGET="/etc/grub.d/10_linux"
BACKUP="/var/backups/10_linux.orig"

[[ -f "${TARGET}" ]] || exit 0

if [[ ! -f "${BACKUP}" ]]; then
    mkdir -p /var/backups
    cp -a "${TARGET}" "${BACKUP}"
    chmod -x "${BACKUP}"
fi

if grep -qE '^[[:space:]]*message="\$\(gettext_printf "Loading ' "${TARGET}"; then
    sed -i 's/^\([[:space:]]*\)\(message="\$(gettext_printf "Loading \)/\1#\2/' "${TARGET}"
    if [[ "${1:-}" == "--update-if-changed" ]] && command -v update-grub >/dev/null 2>&1; then
        update-grub >/dev/null 2>&1 || true
    fi
fi
EOF
chmod 755 /usr/local/sbin/silence-grub-10-linux
/usr/local/sbin/silence-grub-10-linux

if [[ "${PERSIST_GRUB_PATCH}" == true ]]; then
    echo ">>> Instalando hook de APT para mantener silencioso /etc/grub.d/10_linux tras actualizaciones de grub2-common."
    cat << 'EOF' > /etc/apt/apt.conf.d/99-silence-grub-10-linux
DPkg::Post-Invoke { "if [ -x /usr/local/sbin/silence-grub-10-linux ]; then /usr/local/sbin/silence-grub-10-linux --update-if-changed; fi"; };
EOF
else
    rm -f /etc/apt/apt.conf.d/99-silence-grub-10-linux
fi

# Silenciar salida estándar de fsck tanto en particiones regulares como en la raíz
mkdir -p /etc/systemd/system/systemd-fsck@.service.d
cat << 'EOF' > /etc/systemd/system/systemd-fsck@.service.d/quiet.conf
[Service]
StandardOutput=null
StandardError=journal+console
EOF

mkdir -p /etc/systemd/system/systemd-fsck-root.service.d
cat << 'EOF' > /etc/systemd/system/systemd-fsck-root.service.d/quiet.conf
[Service]
StandardOutput=null
StandardError=journal+console
EOF

# Early KMS en initramfs para transición fluida entre GRUB y Plymouth
if [[ "${ENABLE_EARLY_KMS}" == true ]]; then
    echo ">>> Configurando Early KMS en /etc/initramfs-tools/modules..."
    if [[ "${HAS_INTEL_GPU}" == true ]]; then
        add_initramfs_module "i915"
    fi
    if [[ "${HAS_NVIDIA_GPU}" == true && "${NVIDIA_BUILD_OK}" == true ]]; then
        for mod in nvidia nvidia_modeset nvidia_uvm nvidia_drm; do
            add_initramfs_module "${mod}"
        done
    fi
else
    echo ">>> Early KMS omitido (--no-early-kms)."
fi

update-grub
update-initramfs -u -k all

echo "=== [6/6] Instalando soporte Flatpak, Flathub y plugin de tienda para ${DESKTOP_ENV^^} ==="
FLATPAK_PKGS=("flatpak")

case "${DESKTOP_ENV}" in
    gnome)
        FLATPAK_PKGS+=("gnome-software-plugin-flatpak")
        ;;
    kde)
        FLATPAK_PKGS+=("plasma-discover-backend-flatpak")
        ;;
    both)
        FLATPAK_PKGS+=("gnome-software-plugin-flatpak" "plasma-discover-backend-flatpak")
        ;;
    *)
        echo "Aviso: No se detectó GNOME ni KDE Plasma. Se instalará solo el paquete base 'flatpak'."
        ;;
esac

"${APT_GET[@]}" install -y "${FLATPAK_PKGS[@]}"
flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo

echo ""
echo ">>> Limpiando paquetes huérfanos y caché de APT..."
"${APT_GET[@]}" autoremove -y
"${APT_GET[@]}" clean

# Verificar si Secure Boot está activo para advertir sobre la llave MOK de DKMS
if command -v mokutil >/dev/null 2>&1 && mokutil --sb-state 2>/dev/null | grep -qi "SecureBoot enabled"; then
    echo ""
    echo ">>> [ATENCIÓN] Secure Boot está ACTIVADO en este equipo."
    if [[ "${HAS_NVIDIA_GPU}" == true && -f /var/lib/dkms/mok.pub ]]; then
        echo "    Para que el módulo nvidia-open cargue tras reiniciar, registra la llave MOK:"
        echo "      sudo mokutil --import /var/lib/dkms/mok.pub"
        echo "    Luego reinicia y completa el registro en la pantalla azul de MOK Manager."
    fi
fi

echo ""
echo "=========================================================================="
echo " ¡Configuración completada!                                               "
echo " Entorno detectado: ${DESKTOP_ENV^^}                                     "
echo " GPUs -> Intel: ${HAS_INTEL_GPU} | NVIDIA: ${HAS_NVIDIA_GPU}              "
echo " GRUB_TIMEOUT=${GRUB_TIMEOUT_VAL} | acpi_backlight=native: ${ADD_ACPI_BACKLIGHT}"
echo " Registro guardado en: ${LOG_FILE}                                        "
echo ""
echo " Tras reiniciar, verifica con:                                            "
echo "   cat /proc/cmdline                                                      "
if [[ "${HAS_NVIDIA_GPU}" == true ]]; then
    echo "   nvidia-smi                                                             "
    echo "   flatpak update   (para descargar org.freedesktop.Platform.GL.nvidia-*) "
fi
if [[ "${HAS_INTEL_GPU}" == true ]]; then
    echo "   vainfo           (VA-API en iGPU Intel para navegación y batería)      "
fi
echo "=========================================================================="

if [[ "${HAS_NVIDIA_GPU}" == true && "${NVIDIA_BUILD_OK}" == false ]]; then
    echo ""
    echo ">>> [IMPORTANTE] Falló la verificación de nvidia.ko. Revisa el log antes de reiniciar."
fi

if [[ -t 0 ]]; then
    if read -r -p "¿Deseas reiniciar el equipo ahora para aplicar todos los cambios? [s/N]: " REPLY; then
        if [[ "${REPLY,,}" == "s" || "${REPLY,,}" == "si" || "${REPLY,,}" == "y" || "${REPLY,,}" == "yes" ]]; then
            echo "Sincronizando discos y reiniciando..."
            sleep 0.5
            sync
            reboot
        else
            echo "Reinicio pospuesto. Recuerda ejecutar 'sudo reboot' cuando estés listo."
        fi
    else
        echo ""
        echo "Entrada cancelada. Reinicio pospuesto."
    fi
else
    echo "Sesión no interactiva: reinicio omitido. Ejecuta 'sudo reboot' cuando estés listo."
fi
