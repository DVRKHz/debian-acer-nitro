#!/usr/bin/env bash
set -euo pipefail

# Evitar bloqueos por diálogos interactivos de debconf (ej. nvidia/plymouth)
export DEBIAN_FRONTEND=noninteractive

# Verificar ejecución como root o mediante sudo
if [[ "${EUID}" -ne 0 ]]; then
    echo "Error: Ejecuta este script con sudo (sudo bash $0)"
    exit 1
fi

# Configurar archivo de log en /var/log manteniendo salida en pantalla
LOG_FILE="/var/log/debian-postinstall-$(date +%Y%m%d_%H%M%S).log"
exec > >(tee -a "${LOG_FILE}") 2>&1
echo ">>> Guardando registro completo en: ${LOG_FILE}"
echo ""

# Verificar conexión a internet antes de comenzar (si curl ya está disponible)
if command -v curl >/dev/null 2>&1; then
    if ! curl -fsSL --max-time 10 https://deb.debian.org >/dev/null 2>&1; then
        echo "Error: No hay conexión a internet o no se puede alcanzar deb.debian.org."
        exit 1
    fi
else
    echo "Aviso: 'curl' aún no está instalado; se omitirá la comprobación previa de red."
fi

# Función para detectar si el sistema usa GNOME o KDE Plasma
detect_desktop() {
    local de=""

    # 1. Intentar por variable de entorno (si se conservó con sudo -E o similar)
    local current_de="${XDG_CURRENT_DESKTOP:-${DESKTOP_SESSION:-}}"
    current_de="${current_de,,}" # convertir a minúsculas

    if [[ "${current_de}" == *"gnome"* ]]; then
        de="gnome"
    elif [[ "${current_de}" == *"kde"* || "${current_de}" == *"plasma"* ]]; then
        de="kde"
    fi

    # 2. Respaldo fiable (funciona aunque sudo limpie las variables de entorno):
    #    Comprobar si los binarios/paquetes principales están instalados
    if [[ -z "${de}" ]]; then
        local has_gnome=false
        local has_kde=false

        if command -v gnome-shell >/dev/null 2>&1 || dpkg-query -W -f='${Status}' gnome-software 2>/dev/null | grep -q "install ok installed"; then
            has_gnome=true
        fi
        if command -v plasmashell >/dev/null 2>&1 || dpkg-query -W -f='${Status}' plasma-discover 2>/dev/null | grep -q "install ok installed"; then
            has_kde=true
        fi

        if [[ "${has_gnome}" == true && "${has_kde}" == true ]]; then
            de="both"
        elif [[ "${has_gnome}" == true ]]; then
            de="gnome"
        elif [[ "${has_kde}" == true ]]; then
            de="kde"
        else
            de="unknown"
        fi
    fi

    echo "${de}"
}

DESKTOP_ENV="$(detect_desktop)"
echo ">>> Entorno de escritorio detectado: ${DESKTOP_ENV^^}"
echo ""

echo "=== [1/6] Modernizando repositorios APT a formato DEB822 (.sources) ==="
if [[ -f /etc/apt/sources.list ]]; then
    sed -i -E 's/^(deb(-src)?\s+\S+\s+trixie(-updates|-security)?\s+main).*$/\1 contrib non-free non-free-firmware/' /etc/apt/sources.list
fi

apt update
apt modernize-sources -y || true

# Garantizar que debian.sources incluya contrib, non-free y non-free-firmware
if [[ -f /etc/apt/sources.list.d/debian.sources ]]; then
    sed -i 's/^Components:.*/Components: main contrib non-free non-free-firmware/' /etc/apt/sources.list.d/debian.sources
fi

echo "=== [2/6] Añadiendo Debian 13 (trixie-backports) e instalando kernel reciente ==="
cat << 'EOF' > /etc/apt/sources.list.d/debian-backports.sources
Types: deb deb-src
URIs: http://deb.debian.org/debian/
Suites: trixie-backports
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF

apt update
apt install -y -t trixie-backports linux-image-amd64 linux-headers-amd64

echo "=== [3/6] Configurando extrepo e instalando drivers nvidia-open ==="
# Se incluye pciutils (lspci) por si es una instalación mínima (netinst)
apt install -y extrepo curl gnupg ca-certificates pciutils
extrepo enable nvidia-cuda
apt update
apt install -y nvidia-open

echo "=== [4/6] Instalando Plymouth (bgrt), FFmpeg y aceleración por hardware ==="
MEDIA_PKGS=(
    "plymouth"
    "plymouth-themes"
    "ffmpeg"
    "libavcodec-extra"
    "gstreamer1.0-libav"
    "gstreamer1.0-plugins-bad"
    "gstreamer1.0-plugins-ugly"
    "libnvidia-encode1"
    "libnvcuvid1"
)

# Detección condicional de GPU Intel para VA-API
if lspci | grep -qiE "vga.*intel|3d.*intel|display.*intel"; then
    echo ">>> GPU Intel detectada: se añadirán intel-media-va-driver-non-free y vainfo."
    MEDIA_PKGS+=("intel-media-va-driver-non-free" "vainfo")
else
    echo ">>> No se detectó GPU Intel: se omiten paquetes VA-API de Intel."
fi

apt install -y "${MEDIA_PKGS[@]}"

# Corrección para "Información del sistema" de KDE Plasma con driver propietario NVIDIA:
# sin libvulkan-dev falta el enlace simbólico libvulkan.so (solo existe libvulkan.so.1).
# Qt busca libvulkan.so, no logra cargar Vulkan dentro de kinfocenter y recurre a OpenGL
# con DRI_PRIME=1 (que no entiende el driver privativo de NVIDIA), mostrando "llvmpipe"
# en lugar de la GPU NVIDIA. GNOME no utiliza este mecanismo y no lo necesita.
case "${DESKTOP_ENV}" in
    kde|both)
        echo ">>> Instalando libvulkan-dev para la detección correcta de GPU en Información del sistema de Plasma..."
        apt install -y libvulkan-dev
        ;;
    *)
        echo ">>> Entorno ${DESKTOP_ENV^^}: se omite libvulkan-dev (solo es necesario en KDE Plasma)."
        ;;
esac

plymouth-set-default-theme bgrt

echo "=== [5/6] Configurando Silent Boot en GRUB y systemd-fsck ==="
# Usar drop-in en /etc/default/grub.d/ para no sobrescribir parámetros base del sistema
mkdir -p /etc/default/grub.d
cat << 'EOF' > /etc/default/grub.d/99-silent-boot.cfg
GRUB_TIMEOUT_STYLE=hidden
GRUB_TIMEOUT=0
GRUB_RECORDFAIL_TIMEOUT=0
GRUB_CMDLINE_LINUX_DEFAULT="quiet splash acpi_backlight=native nvidia-drm.modeset=1 nvidia-drm.fbdev=1 loglevel=3 systemd.show_status=auto rd.udev.log_level=3 vt.global_cursor_default=0"
GRUB_TERMINAL=console
GRUB_BACKGROUND=""
EOF

# Respaldo único y silencio idempotente para "Loading Linux..." y "Loading initial ramdisk..."
if [[ -f /etc/grub.d/10_linux ]]; then
    if [[ ! -f /etc/grub.d/10_linux.orig ]]; then
        cp -a /etc/grub.d/10_linux /etc/grub.d/10_linux.orig
    fi
    sed -i 's/^\([[:space:]]*\)message="\$(gettext_printf "Loading /\1#message="\$(gettext_printf "Loading /' /etc/grub.d/10_linux
fi

# Silenciar salida estándar de fsck al inicio
mkdir -p /etc/systemd/system/systemd-fsck@.service.d
cat << 'EOF' > /etc/systemd/system/systemd-fsck@.service.d/quiet.conf
[Service]
StandardOutput=null
StandardError=journal+console
EOF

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

apt install -y "${FLATPAK_PKGS[@]}"
flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo

echo ""
echo ">>> Limpiando paquetes huérfanos y caché de APT..."
apt autoremove -y
apt clean

# Verificar si Secure Boot está activo para advertir sobre la llave MOK de DKMS
if command -v mokutil >/dev/null 2>&1 && mokutil --sb-state 2>/dev/null | grep -qi "SecureBoot enabled"; then
    echo ""
    echo ">>> [ATENCIÓN] Secure Boot está ACTIVADO en este equipo."
    if [[ -f /var/lib/dkms/mok.pub ]]; then
        echo "    Para que el módulo nvidia-open cargue tras reiniciar, registra la llave MOK:"
        echo "      sudo mokutil --import /var/lib/dkms/mok.pub"
        echo "    Luego reinicia y completa el registro en la pantalla azul de MOK Manager."
    fi
fi

echo ""
echo "=========================================================================="
echo " ¡Configuración completada!                                               "
echo " Entorno detectado: ${DESKTOP_ENV^^}"
echo " Registro guardado en: ${LOG_FILE}"
echo " Tras reiniciar, puedes verificar con: cat /proc/cmdline && nvidia-smi    "
echo "=========================================================================="

read -r -p "¿Deseas reiniciar el equipo ahora para aplicar todos los cambios? [s/N]: " REPLY
if [[ "${REPLY,,}" == "s" || "${REPLY,,}" == "si" || "${REPLY,,}" == "y" || "${REPLY,,}" == "yes" ]]; then
    echo "Reiniciando..."
    reboot
else
    echo "Reinicio pospuesto. Recuerda ejecutar 'sudo reboot' cuando estés listo."
fi
