#!/usr/bin/env bash
set -euo pipefail

# Verificar ejecución como root o mediante sudo
if [[ "${EUID}" -ne 0 ]]; then
    echo "Error: Ejecuta este script con sudo (sudo bash $0)"
    exit 1
fi

echo "=== [1/6] Modernizando repositorios APT a formato DEB822 (.sources) ==="
# Asegurar que los componentes non-free estén presentes antes o después de modernizar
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

echo "=== [6/6] Instalando soporte Flatpak, Flathub y plugin para GNOME Software ==="
apt install -y flatpak gnome-software-plugin-flatpak
flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo

echo ""
echo "=========================================================================="
echo " ¡Configuración completada! Reinicia el equipo (sudo reboot) para cargar "
echo " el kernel de trixie-backports, nvidia-open, Plymouth bgrt y Flathub.    "
echo "=========================================================================="
