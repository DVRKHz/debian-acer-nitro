# Debian 13 (Trixie) Post-Install & Optimization Script

An automated Bash script to configure, modernize, and optimize a fresh **Debian 13 (Trixie)** installation (with automatic **GNOME** and **KDE Plasma** detection) for Acer Nitro laptops. It sets up modern APT repositories, installs the **XanMod** kernel tailored to your CPU's `x86-64` level, lets you choose between XanMod's `nvidia-driver-620-open` or `extrepo`'s `nvidia-open` drivers, enables hardware video acceleration for Intel + NVIDIA setups, configures a silent boot experience, and integrates Flatpak/Flathub with the appropriate desktop software store.

---

## ✨ Features

Before starting the installation steps, the script automatically detects:
- The installed desktop environment (**GNOME**, **KDE Plasma**, both, or unknown).
- The highest supported `x86-64` psABI level (`v1`–`v4`) from `/proc/cpuinfo` to select the optimal **XanMod** kernel package.
- Your preferred NVIDIA driver source via an interactive prompt (`nvidia-driver-620-open` from XanMod by default, or `nvidia-open` from `extrepo`).

The script then executes the following 6 steps sequentially:

1. **Modernize APT Repositories (DEB822 Format)**
   - Adds `contrib`, `non-free`, and `non-free-firmware` components to existing sources.
   - Runs `apt modernize-sources` to convert legacy `.list` files into the modern `.sources` (DEB822) format.
   - Ensures `/etc/apt/sources.list.d/debian.sources` retains all required components.

2. **Add XanMod Repository & Install XanMod Kernel**
   - Installs `wget`, `gnupg`, `ca-certificates`, and `lsb-release`.
   - Registers the official XanMod PGP key in `/etc/apt/keyrings/xanmod-archive-keyring.gpg`.
   - Removes legacy `debian-backports.sources` or `xanmod-release.list` files if present from previous runs.
   - Creates `/etc/apt/sources.list.d/xanmod-release.sources` (DEB822 format) using the detected distribution codename (`lsb_release -sc`, e.g., `trixie`) with `main` and `non-free` components.
   - Installs the matching XanMod kernel (`linux-xanmod-x64v1`, `v2`, `v3`, or `v4`).
   - Installs minimal LLVM/DKMS dependencies (`dkms`, `libelf-dev`, `clang`, `lld`, `llvm`) for building external kernel modules.

3. **Install NVIDIA Open Drivers (Interactive Choice)**
   - **Option 1 (Default — Recommended with XanMod):** Installs `nvidia-driver-620-open` directly from the XanMod repository.
   - **Option 2:** Installs `extrepo` (and `curl`), enables the `nvidia-cuda` repository, and installs the `nvidia-open` kernel module/driver package.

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
   - Uses the detected desktop environment to install `flatpak` along with the matching software store plugin:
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
- *(Recommended for Step 3 & 4)* A system with an **NVIDIA GPU** (compatible with open kernel modules, i.e., Turing/RTX 20-series or newer) and/or **Intel integrated graphics**.

---

## 🚀 Usage

1. Download or save the script to a file (e.g., `setup-debian13.sh`).
2. Make it executable:
   ```bash
   chmod +x setup-debian13.sh
