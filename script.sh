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

# Función para detectar el nivel de microarquitectura x86-64 soportado por la CPU
detect_xanmod_variant() {
    local flags
    flags="$(grep -m1 -oE '^flags\s*:\s*.*' /proc/cpuinfo || true)"

    if echo "${flags}" | grep -qw "avx512f" && echo "${flags}" | grep -qw "avx512bw" && echo "${flags}" | grep -qw "avx512dq" && echo "${flags}" | grep -qw "avx512vl"; then
        echo "linux-xanmod-x64v4"
    elif echo "${flags}" | grep -qw "avx2" && echo "${flags}" | grep -qw "fma" && echo "${flags}" | grep -qw "bmi2"; then
        echo "linux-xanmod-x64v3"
    elif echo "${flags}" | grep -qw "sse4_2" && echo "${flags}" | grep -qw "popcnt"; then
        echo "linux-xanmod-x64v2"
    else
        echo "linux-xanmod-x64v1"
    fi
}

DESKTOP_ENV="$(detect_desktop)"
XANMOD_PKG="$(detect_xanmod_variant)"

echo ">>> Entorno de escritorio detectado: ${DESKTOP_ENV^^}"
echo ">>> Variante XanMod recomendada para tu CPU: ${XANMOD_PKG}"
echo ""

# Menú interactivo para elegir el origen del driver de NVIDIA
echo "Selecciona el origen del driver de NVIDIA:"
echo "  1) nvidia-driver-620-open desde XanMod (recomendado con kernel XanMod)"
echo "  2) nvidia-open desde extrepo (nvidia-cuda)"
read -r -p "Elige una opción [1/2] (por defecto: 1): " NVIDIA_CHOICE
NVIDIA_CHOICE="${NVIDIA_CHOICE:-1}"
echo ""

echo "=== [1/6] Modernizando repositorios APT a formato DEB822 (.sources) ==="
if [[ -f /etc/apt/sources.list ]]; then
    sed -i -E 's/^(deb(-src)?\s+\S+\s+trixie(-updates|-security)?\s+main).*$/\1 contrib non-free non-free-firmware/' /etc/apt/sources.list
fi

apt update
apt modernize-sources -y || true

if [[ -f /etc/apt/sources.list.d/debian.sources ]]; then
    sed -i 's/^Components:.*/Components: main contrib non-free non-free-firmware/' /etc/apt/sources.list.d/debian.sources
fi

echo "=== [2/6] Añadiendo repositorio XanMod e instalando kernel (${XANMOD_PKG}) ==="
apt install -y wget gnupg ca-certificates lsb-release
install -d -m 0755 /etc/apt/keyrings
wget -qO - https://dl.xanmod.org/archive.key | gpg --dearmor -vo /etc/apt/keyrings/xanmod-archive-keyring.gpg --yes

# Eliminar backports o .list antiguo de XanMod si existían de una ejecución previa
rm -f /etc/apt/sources.list.d/debian-backports.sources
rm -f /etc/apt/sources.list.d/xanmod-release.list

DISTRO_CODENAME="$(lsb_release -sc)"
echo ">>> Codename detectado para el repositorio XanMod: ${DISTRO_CODENAME}"

cat << EOF > /etc/apt/sources.list.d/xanmod-release.sources
Types: deb
URIs: http://deb.xanmod.org
Suites: ${DISTRO_CODENAME}
Components: main non-free
Signed-By: /etc/apt/keyrings/xanmod-archive-keyring.gpg
EOF

apt update
apt install -y "${XANMOD_PKG}"
apt install -y --no-install-recommends dkms libelf-dev clang lld llvm

echo "=== [3/6] Instalando drivers de NVIDIA ==="
if [[ "${NVIDIA_CHOICE}" == "1" ]]; then
    echo ">>> Instalando nvidia-driver-620-open desde el repositorio de XanMod..."
    apt install -y nvidia-driver-620-open
    NVIDIA_LABEL="nvidia-driver-620-open (XanMod)"
else
    echo ">>> Configurando extrepo e instalando nvidia-open..."
    apt install -y extrepo curl
    extrepo enable nvidia-cuda
    apt update
    apt install -y nvidia-open
    NVIDIA_LABEL="nvidia-open (extrepo)"
fi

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
echo " ¡Configuración completada! Reinicia el equipo (sudo reboot) para cargar "
echo " el kernel ${XANMOD_PKG}, ${NVIDIA_LABEL}, Plymouth bgrt y Flathub."
echo " Entorno detectado: ${DESKTOP_ENV^^}"
echo "=========================================================================="
