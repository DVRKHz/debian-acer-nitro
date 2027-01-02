#!/usr/bin/env bash
set -Eeuo pipefail

# Evitar bloqueos por diálogos interactivos de debconf (ej. plymouth)
export DEBIAN_FRONTEND=noninteractive

# Valores por defecto configurables por flags
GRUB_TIMEOUT_VAL="0"
PLYMOUTH_DELAY="5"   # Segundos extra que Plymouth permanece antes de SDDM
KSPLASH_DELAY="4"    # Segundos extra de la pantalla de bienvenida de Plasma
ENABLE_EARLY_KMS=true
PERSIST_GRUB_PATCH=true
LOG_FILE=""

trap 'echo "" >&2; echo "ERROR en línea ${LINENO}: fallo al ejecutar -> ${BASH_COMMAND}" >&2; echo "Registro disponible en: ${LOG_FILE:-no creado aún}" >&2' ERR

usage() {
    cat << 'EOF'
Uso: sudo bash postinstall-debian13-amd.sh [opciones]

Opciones:
  --grub-timeout=N       Segundos de espera del menú GRUB (por defecto: 0).
                         Recomendado: --grub-timeout=2 en el primer arranque con kernel nuevo.
  --no-early-kms         No añade el módulo amdgpu a /etc/initramfs-tools/modules.
  --no-persist-grub      No instala el hook de APT que re-silencia /etc/grub.d/10_linux.
  -h, --help             Muestra esta ayuda y sale.
EOF
}

# Parsear argumentos antes de exigir root para permitir --help sin sudo
while [[ $# -gt 0 ]]; do
    case "$1" in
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
LOG_FILE="/var/log/debian-postinstall-amd-$(date +%Y%m%d_%H%M%S).log"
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

echo "=== [1/5] Modernizando repositorios APT (DEB822), microcódigo y firmware AMD ==="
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

# Utilidades base y firmware
BASE_PKGS=("curl" "gnupg" "ca-certificates" "pciutils" "firmware-linux")

if grep -q "AuthenticAMD" /proc/cpuinfo; then
    echo ">>> CPU AMD detectada: se añadirá amd64-microcode."
    BASE_PKGS+=("amd64-microcode")
else
    echo ">>> Aviso: no se detectó una CPU AMD; se omite amd64-microcode."
fi

"${APT_GET[@]}" install -y "${BASE_PKGS[@]}"

# Detección de GPUs AMD (iGPU y/o dGPU) ahora que lspci está garantizado
HAS_AMD_GPU=false
AMD_GPU_COUNT=0
AMD_GPUS="$(lspci | grep -iE '(vga|3d|display).*(amd|ati|advanced micro devices)' || true)"

if [[ -n "${AMD_GPUS}" ]]; then
    HAS_AMD_GPU=true
    AMD_GPU_COUNT="$(printf '%s\n' "${AMD_GPUS}" | wc -l)"
    echo ">>> GPUs AMD detectadas (${AMD_GPU_COUNT}):"
    printf '%s\n' "${AMD_GPUS}" | sed 's/^/    /'
    "${APT_GET[@]}" install -y firmware-amd-graphics
else
    echo ">>> Aviso: no se detectaron GPUs AMD vía lspci."
fi

echo "=== [2/5] Añadiendo Debian 13 (trixie-backports) e instalando kernel reciente ==="
cat << 'EOF' > /etc/apt/sources.list.d/debian-backports.sources
Types: deb deb-src
URIs: http://deb.debian.org/debian/
Suites: trixie-backports
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF

"${APT_GET[@]}" update
# No se instalan linux-headers-amd64 porque amdgpu viene integrado en el kernel (sin DKMS)
"${APT_GET[@]}" install -y -t trixie-backports linux-image-amd64

# Si existe firmware-amd-graphics en trixie-backports, instalarlo para acompañar al kernel reciente
if [[ "${HAS_AMD_GPU}" == true ]] && apt-cache madison firmware-amd-graphics 2>/dev/null | grep "trixie-backports" >/dev/null; then
    echo ">>> Instalando firmware-amd-graphics desde trixie-backports..."
    "${APT_GET[@]}" install -y -t trixie-backports firmware-amd-graphics
fi

echo "=== [3/5] Instalando Plymouth (bgrt), FFmpeg, Mesa/Vulkan y aceleración VA-API ==="
MEDIA_PKGS=(
    "plymouth"
    "plymouth-themes"
    "ffmpeg"
    "libavcodec-extra"
    "gstreamer1.0-libav"
    "gstreamer1.0-plugins-bad"
    "gstreamer1.0-plugins-ugly"
)

if [[ "${HAS_AMD_GPU}" == true ]]; then
    echo ">>> GPU AMD detectada: se añadirán mesa-vulkan-drivers (RADV), mesa-va-drivers, vainfo y vulkan-tools."
    MEDIA_PKGS+=("mesa-vulkan-drivers" "mesa-va-drivers" "vainfo" "vulkan-tools")
fi

"${APT_GET[@]}" install -y "${MEDIA_PKGS[@]}"

if [[ -f /sys/firmware/acpi/bgrt/image ]]; then
    echo ">>> Logo BGRT de firmware detectado: se aplicará tema Plymouth 'bgrt'."
else
    echo ">>> Aviso: no se encontró /sys/firmware/acpi/bgrt/image; el tema 'bgrt' podría mostrarse sin logo OEM."
fi
plymouth-set-default-theme bgrt

echo "=== [4/5] Configurando Silent Boot en GRUB, systemd-fsck y Early KMS (amdgpu) ==="
mkdir -p /etc/default/grub.d

GRUB_OPTS=(
    "quiet"
    "splash"
    "loglevel=3"
    "systemd.show_status=auto"
    "rd.udev.log_level=3"
    "vt.global_cursor_default=0"
)
GRUB_OPTS_STR="${GRUB_OPTS[*]}"

# Drop-in que añade solo los parámetros faltantes sin sobrescribir opciones previas (ej. resume=UUID=...)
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

# Early KMS en initramfs para transición fluida entre GRUB y Plymouth con amdgpu
if [[ "${ENABLE_EARLY_KMS}" == true ]]; then
    if [[ "${HAS_AMD_GPU}" == true ]]; then
        echo ">>> Configurando Early KMS (amdgpu) en /etc/initramfs-tools/modules..."
        add_initramfs_module "amdgpu"
    else
        echo ">>> No se detectó GPU AMD: se omite amdgpu en Early KMS."
    fi
else
    echo ">>> Early KMS omitido (--no-early-kms)."
fi

# Retrasar el cierre de Plymouth: amdgpu tarda en mostrar imagen y, sin esta
# pausa, la animación termina antes de que el monitor alcance a verse
if [[ "${DESKTOP_ENV}" == "kde" || "${DESKTOP_ENV}" == "both" ]]; then
    echo ">>> Manteniendo Plymouth ${PLYMOUTH_DELAY} s antes de iniciar SDDM..."
    mkdir -p /etc/systemd/system/plymouth-quit.service.d /etc/systemd/system/sddm.service.d
    cat << EOF > /etc/systemd/system/plymouth-quit.service.d/delay.conf
[Service]
ExecStartPre=/bin/sleep ${PLYMOUTH_DELAY}
EOF
    cat << 'EOF' > /etc/systemd/system/sddm.service.d/after-plymouth.conf
[Unit]
After=plymouth-quit.service
EOF

    # Lo mismo con la pantalla de bienvenida de Plasma (unidad de usuario,
    # en /etc/systemd/user para que aplique a todos los usuarios)
    mkdir -p /etc/systemd/user/plasma-ksplash-ready.service.d
    cat << EOF > /etc/systemd/user/plasma-ksplash-ready.service.d/delay.conf
[Service]
ExecStartPre=/bin/sleep ${KSPLASH_DELAY}
EOF
fi

update-grub
update-initramfs -u -k all

echo "=== [5/5] Instalando soporte Flatpak, Flathub y plugin de tienda para ${DESKTOP_ENV^^} ==="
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

echo ""
echo "=========================================================================="
echo " ¡Configuración completada!                                               "
echo " Entorno detectado: ${DESKTOP_ENV^^}                                     "
echo " GPUs AMD detectadas: ${AMD_GPU_COUNT}                                    "
echo " GRUB_TIMEOUT=${GRUB_TIMEOUT_VAL} | Early KMS (amdgpu): ${ENABLE_EARLY_KMS}"
echo " Registro guardado en: ${LOG_FILE}                                        "
echo ""
echo " Tras reiniciar, verifica con:                                            "
echo "   cat /proc/cmdline                                                      "
echo "   lspci -k | grep -A 3 -iE 'vga|3d|display'   (confirma driver: amdgpu)  "
if [[ "${HAS_AMD_GPU}" == true ]]; then
    echo "   vulkaninfo --summary                        (driver RADV / Vulkan)     "
    echo "   vainfo                                      (aceleración VA-API)       "
    if [[ "${AMD_GPU_COUNT}" -gt 1 ]]; then
        echo "   # Tienes iGPU + dGPU activas; para probar la segunda GPU en VA-API:    "
        echo "   vainfo --display drm --device /dev/dri/renderD129                      "
    fi
fi
echo "=========================================================================="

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
