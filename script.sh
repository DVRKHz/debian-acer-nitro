#!/usr/bin/env bash
set -euo pipefail

# Verificar ejecución como root o mediante sudo
if [[ "${EUID}" -ne 0 ]]; then
    echo "Error: Ejecuta este script con sudo (sudo bash $0)"
    exit 1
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
# Asegurar que los componentes non-free estén presentes antes o después de modernizar
if [[ -f /etc/apt/sources.list ]]; then
    sed -i -E 's/^(deb(-src)?\s+\S+\s+(trixie|forky)(-updates|-security)?\s+main).*$/\1 contrib non-free non-free-firmware/' /etc/apt/sources.list
fi

apt update
apt modernize-sources -y || true

# Garantizar que debian.sources incluya contrib, non-free y non-free-firmware
if [[ -f /etc/apt/sources.list.d/debian.sources ]]; then
    sed -i 's/^Components:.*/Components: main contrib non-free non-free-firmware/' /etc/apt/sources.list.d/debian.sources
fi

echo "=== [2/6] Añadiendo Debian 14 (forky-backports) e instalando kernel reciente ==="
cat << 'EOF' > /etc/apt/sources.list.d/debian-backports.sources
Types: deb deb-src
URIs: http://deb.debian.org/debian/
Suites: forky-backports
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF

apt update
# Nota: si forky-backports aún no tiene paquetes disponibles, instala el kernel estándar de forky
apt install -y -t forky-backports linux-image-amd64 linux-headers-amd64 || {
    echo "Aviso: No se pudo instalar desde forky-backports. Instalando kernel estándar de forky..."
    apt install -y linux-image-amd64 linux-headers-amd64
}

echo "=== [3/6] Configurando extrepo e instalando drivers nvidia-open ==="
apt install -y extrepo curl gnupg ca-certificates
extrepo enable nvidia-cuda
apt update
apt install -y nvidia-open

echo "=== [4/6] Instalando Plymouth (bgrt), FFmpeg y aceleración por hardware (Intel + NVIDIA) ==="
apt install -y \
    plymouth \
    plymouth-themes \
    ffmpeg \
    libavcodec-extra \
    gstreamer1.0-libav \
    gstreamer1.0-plugins-bad \
    gstreamer1.0-plugins-ugly \
    intel-media-va-driver-non-free \
    vainfo \
    libnvidia-encode1 \
    libnvcuvid1

plymouth-set-default-theme bgrt

echo "=== [5/6] Configurando Silent Boot en GRUB y systemd-fsck ==="
# Crear respaldo de /etc/default/grub antes de modificarlo
if [[ -f /etc/default/grub ]]; then
    BACKUP_GRUB="/etc/default/grub.bak.$(date +%Y%m%d_%H%M%S)"
    cp -a /etc/default/grub "${BACKUP_GRUB}"
    echo "Respaldo creado en: ${BACKUP_GRUB}"
fi

cat << 'EOF' > /etc/default/grub
GRUB_DEFAULT=0
GRUB_TIMEOUT_STYLE=hidden
GRUB_TIMEOUT=0
GRUB_RECORDFAIL_TIMEOUT=0
GRUB_DISTRIBUTOR=`lsb_release -i -s 2> /dev/null || echo Debian`
GRUB_CMDLINE_LINUX_DEFAULT="quiet splash acpi_backlight=native loglevel=3 systemd.show_status=auto rd.udev.log_level=3 vt.global_cursor_default=0"
GRUB_CMDLINE_LINUX=""
GRUB_TERMINAL=console
GRUB_BACKGROUND=""
EOF

# Silenciar mensajes "Loading Linux..." y "Loading initial ramdisk..."
sed -i 's/^\([[:space:]]*message="\$(gettext_printf "Loading \)/#\1/' /etc/grub.d/10_linux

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
echo "=========================================================================="
echo " ¡Configuración completada para Debian 14 (Forky)!"
echo " Entorno detectado: ${DESKTOP_ENV^^}"
echo " Reinicia el equipo (sudo reboot) para cargar el nuevo kernel,"
echo " nvidia-open, Plymouth bgrt y Flathub."
echo "=========================================================================="
