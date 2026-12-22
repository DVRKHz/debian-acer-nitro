# Debian 13 (Trixie) Post-Install & Optimization Script

An automated Bash script to configure, modernize, and optimize a fresh **Debian 13 (Trixie) GNOME** installation for Acer Nitro laptop. It sets up modern APT repositories, installs a newer kernel from backports, configures open-source NVIDIA drivers, enables hardware video acceleration for Intel + NVIDIA setups, configures a silent boot experience, and integrates Flatpak/Flathub.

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
   - Updates `/etc/default/grub` to hide the menu (`GRUB_TIMEOUT=0`, `GRUB_TIMEOUT_STYLE=hidden`), disable console cursor blinking, and apply quiet kernel parameters (`quiet splash acpi_backlight=native loglevel=3 systemd.show_status=auto rd.udev.log_level=3 vt.global_cursor_default=0`).
   - Comments out `"Loading Linux..."` and `"Loading initial ramdisk..."` messages in `/etc/grub.d/10_linux`.
   - Creates a systemd drop-in override (`/etc/systemd/system/systemd-fsck@.service.d/quiet.conf`) to suppress standard `fsck` output during boot (errors are still logged to the journal and console).
   - Regenerates GRUB configuration (`update-grub`) and updates initramfs for all installed kernels (`update-initramfs -u -k all`).

6. **Flatpak & Flathub Integration**
   - Installs `flatpak` and `gnome-software-plugin-flatpak`.
   - Adds the official **Flathub** remote repository if it is not already configured.

---

## 📋 Prerequisites

- A fresh or existing installation of **Debian 13 (Trixie)** (`amd64`).
- An active internet connection.
- Root or `sudo` privileges.
- *(Recommended for Step 3 & 4)* A system with an **NVIDIA GPU** (compatible with `nvidia-open`, i.e., Turing/RTX 20-series or newer) and/or **Intel integrated graphics**.

---

## 🚀 Usage

1. Download or save the script to a file (e.g., `setup-debian13.sh`).
2. Make it executable:
   ```bash
   chmod +x setup-debian13.sh
   ```
3. Run the script with `sudo`:
   ```bash
   sudo bash setup-debian13.sh
   ```
4. Once completed, **reboot** your system to apply the new kernel, NVIDIA drivers, Plymouth theme, and silent boot settings:
   ```bash
   sudo reboot
   ```

---

## ⚠️ Important Notes

- **GRUB Configuration Overwrite:** Step 5 completely overwrites `/etc/default/grub`. If you have custom kernel parameters (such as dual-boot settings or custom resolutions), back up `/etc/default/grub` before running the script.
- **Hidden GRUB Menu:** Because `GRUB_TIMEOUT=0` is set, if you ever need to access the GRUB menu (e.g., for recovery mode or older kernels), hold down the **`Shift`** key (BIOS) or repeatedly press **`Esc`** (UEFI) right after powering on your machine.
- **Backlight Parameter:** `acpi_backlight=native` is included in the GRUB command line, which works well on most modern laptops. Remove it if you experience brightness control issues.
- **Driver Compatibility:** `nvidia-open` only supports Turing (GTX 16xx / RTX 20xx) and newer GPUs. For older GPUs (Pascal/Maxwell/Kepler), adjust Step 3 accordingly before running.

---

## 📄 License

This script is provided "as is" without warranty of any kind. You are free to modify and distribute it to fit your needs.
