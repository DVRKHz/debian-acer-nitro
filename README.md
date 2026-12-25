# Debian 13 (Trixie) Post-Install & Optimization Script

An automated Bash script to configure, modernize, and optimize a fresh **Debian 13 (Trixie)** installation (with automatic **GNOME** and **KDE Plasma** detection) for Acer Nitro laptop. It sets up modern APT repositories, installs a newer kernel from backports, configures open-source NVIDIA drivers, enables hardware video acceleration for Intel + NVIDIA setups, configures a silent boot experience, and integrates Flatpak/Flathub with the appropriate desktop software store.

---

## ✨ Features

The script executes the following 6 steps sequentially:

1. **Modernize APT Repositories (DEB822 Format)**
   - Adds `contrib`, `non-free`, and `non-free-firmware` components to existing sources.
   - Runs `apt modernize-sources` to convert legacy `.list` files into the modern `.sources` (DEB822) format.
   - Ensures `/etc/apt/sources.list.d/debian.sources` retains all required components.

2. **Enable `trixie-backports` & Upgrade Kernel**
   - Creates `/etc/apt/sources.list.d/debian-backports.sources`.
   - Installs the latest `linux-image-amd64` and `linux-headers-amd64` packages from `trixie-backports`.

3. **Install NVIDIA Open Drivers via `extrepo`**
   - Installs `extrepo` along with required certificates and tools (`curl`, `gnupg`, `ca-certificates`).
   - Enables the `nvidia-cuda` repository and installs the `nvidia-open` kernel module/driver package.

4. **Plymouth Boot Splash, FFmpeg & Hardware Acceleration**
   - Installs `plymouth` and `plymouth-themes`, setting the default theme to `bgrt` (displays the motherboard/OEM logo during boot).
   - Installs `ffmpeg`, `libavcodec-extra`, and GStreamer plugins (`libav`, `bad`, `ugly`).
   - Installs hardware-accelerated video decoding/encoding libraries for **Intel** (`intel-media-va-driver-non-free`, `vainfo`) and **NVIDIA** (`libnvidia-encode1`, `libnvcuvid1`).

5. **Configure Silent Boot (GRUB & `systemd-fsck`)**
   - Creates a timestamped backup of the existing `/etc/default/grub` (e.g., `/etc/default/grub.bak.YYYYMMDD_HHMMSS`) preserving original permissions (`cp -a`).
   - Updates `/etc/default/grub` to hide the menu (`GRUB_TIMEOUT=0`, `GRUB_TIMEOUT_STYLE=hidden`), disable console cursor blinking, and apply quiet kernel parameters (`quiet splash acpi_backlight=native loglevel=3 systemd.show_status=auto rd.udev.log_level=3 vt.global_cursor_default=0`).
   - Comments out `"Loading Linux..."` and `"Loading initial ramdisk..."` messages in `/etc/grub.d/10_linux`.
   - Creates a systemd drop-in override (`/etc/systemd/system/systemd-fsck@.service.d/quiet.conf`) to suppress standard `fsck` output during boot (errors are still logged to the journal and console).
   - Regenerates GRUB configuration (`update-grub`) and updates initramfs for all installed kernels (`update-initramfs -u -k all`).

6. **Flatpak & Flathub Integration (GNOME / KDE Plasma)**
   - Automatically detects the installed desktop environment via environment variables and installed binaries/packages.
   - Installs `flatpak` along with the matching software store plugin:
     - **GNOME:** `gnome-software-plugin-flatpak`
     - **KDE Plasma:** `plasma-discover-backend-flatpak`
     - **Both:** Installs both plugins.
     - **Other/Unknown:** Installs only the base `flatpak` package.
   - Adds the official **Flathub** remote repository if it is not already configured.

---

## 📋 Prerequisites

- A fresh or existing installation of **Debian 13 (Trixie)** (`amd64`).
- **GNOME** or **KDE Plasma** desktop environment *(optional; Flatpak falls back to base installation if neither is detected)*.
- An active internet connection.
- Root or `sudo` privileges.
- *(Recommended for Step 3 & 4)* A system with an **NVIDIA GPU** (compatible with `nvidia-open`, i.e., Turing/RTX 20-series or newer) and/or **Intel integrated graphics**.

---

## 🚀 Usage

1. Download or save the script to a file (e.g., `setup-debian13.sh`).
2. Make it executable:
   ```bash
   chmod +x setup-debian13.sh
