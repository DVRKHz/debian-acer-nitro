# Debian 14 (Forky) Post-Install & Optimization Script

An automated Bash script to upgrade, configure, modernize, and optimize a **Debian 14 (Forky)** installation (with automatic **GNOME** and **KDE Plasma** detection) for Acer Nitro laptops. It handles safe distribution upgrades, sets up modern DEB822 APT repositories, installs a newer kernel from backports, configures open-source NVIDIA drivers, enables hardware video acceleration for Intel + NVIDIA setups, configures a silent boot experience, and integrates Flatpak/Flathub with the appropriate desktop software store.

---

## ✨ Highlights

- **Desktop Environment Detection:** Automatically detects **GNOME** or **KDE Plasma** (via environment variables and installed binaries/packages) to install the matching Flatpak store plugin (`gnome-software-plugin-flatpak` or `plasma-discover-backend-flatpak`).
- **Modern APT & Backports:** Converts legacy `.list` repositories to the modern `.sources` (DEB822) format, enables `contrib`, `non-free`, and `non-free-firmware`, and configures `forky-backports` with a fallback to the standard Forky kernel.
- **NVIDIA Open & Hardware Acceleration:** Installs `nvidia-open` via `extrepo`, along with FFmpeg, GStreamer plugins, and hardware video decoding/encoding libraries for **Intel** and **NVIDIA** GPUs.
- **Silent Boot Experience:** Configures Plymouth (`bgrt` theme), backs up `/etc/default/grub`, hides the GRUB menu, suppresses `"Loading Linux..."` / `"Loading initial ramdisk..."` messages, and silences standard `systemd-fsck` output.

---

## 📋 Prerequisites

- A fresh or existing installation of **Debian 14 (Forky)** (`amd64`).
- **GNOME** or **KDE Plasma** desktop environment.
- An active internet connection.
- Root or `sudo` privileges.
- *(Recommended)* A system with an **NVIDIA GPU** (compatible with `nvidia-open`, i.e., Turing/RTX 20-series or newer) and/or **Intel integrated graphics**.

---

## 🚀 Usage

1. Download or save the script to a file (e.g., `setup-debian14.sh`).
2. Make it executable:
   ```bash
   chmod +x setup-debian14.sh
