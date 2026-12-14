<div align="center">

<img src="docs/assets/hero-banner.jpg" alt="DGX Recovery — Dual-Arch Alpine Linux Recovery & Installer USB" width="100%" />

# DGX Recovery

**Dual-Arch Alpine Linux Recovery & Bare-Metal Installer USB for NVIDIA DGX Spark (ARM64) & Intel/AMD (x86_64)**

[![Architecture](https://img.shields.io/badge/Arch-ARM64%20%2B%20x86__64-76b900?style=for-the-badge&logo=linux&logoColor=white)](#dual-arch-uefi-architecture)
[![Alpine Linux](https://img.shields.io/badge/Alpine%20Linux-3.25.0%20LTS-0D597F?style=for-the-badge&logo=alpinelinux&logoColor=white)](#quick-start-macos)
[![Boot](https://img.shields.io/badge/Boot-UEFI%20GPT%20%2F%20FAT32-38bdf8?style=for-the-badge)](#usb-partition-layout)
[![Hardware](https://img.shields.io/badge/Target-NVIDIA%20DGX%20Spark%20%2B%20PCs-76b900?style=for-the-badge&logo=nvidia&logoColor=white)](#dgx-spark-hardware--kernel-notes)
[![Offline](https://img.shields.io/badge/Mode-100%25%20Offline%20%2B%20Headless-f0883e?style=for-the-badge)](#headless-unattended-mode)

[Demo](#-live-walkthrough-demo) •
[Features](#-key-features) •
[Screenshots](#-console-screenshots) •
[Architecture](#-dual-arch-uefi-architecture) •
[Quick Start](#-quick-start-macos) •
[Headless Mode](#-headless-unattended-mode) •
[DGX Spark Notes](#-dgx-spark-hardware--kernel-notes) •
[Troubleshooting](#-troubleshooting)

</div>

---

## Why This Exists

Locked out of an **NVIDIA DGX Spark** (forgot password, UFW blocking SSH, or headless unit with no monitor)? NVIDIA's official factory recovery USB **wipes the internal NVMe SSD completely**.

**DGX Recovery** builds a single, non-destructive, writable **GPT/FAT32 UEFI bootable Alpine Linux USB** that:
- **Boots automatically on both ARM64 (DGX Spark / aarch64) and x86_64 (Intel / AMD)** from one USB drive — zero re-flashing or manual boot toggling.
- **Repairs SSH & disables UFW without resetting passwords** (or resets & unlocks any account with SHA-512 `/etc/shadow` hashes + automatic `.bak` backups).
- **Works locally on HDMI (`640×480` to `4K`) or completely headless** via live SSH (with automatic DHCP + target SSD Netplan/NetworkManager static IP import) and opt-in unattended `recovery.conf` automation.
- **Installs a minimal Alpine Linux base** onto blank or unpartitioned SSDs when no OS is present.

---

## 🎬 Live Walkthrough Demo

<div align="center">
  <img src="docs/assets/demo-walkthrough.svg" alt="DGX Recovery Live Walkthrough Demo" width="100%" />
  <br />
  <sub><em>Animated walkthrough: UEFI GRUB auto-detect (<code>$grub_cpu=arm64</code>) → <code>simpledrm</code> HDMI menu → mount NVMe RW → disable UFW &amp; enable <code>ssh.service</code> → clean reboot.</em></sub>
</div>

---

## ✨ Key Features

| Capability | Details |
| :--- | :--- |
| **Dual-Arch UEFI (1 Stick)** | Co-locates `BOOTAA64.EFI` (ARM64) and `BOOTX64.EFI` (x86_64) with unified `$grub_cpu`-aware `grub.cfg`, separate `/boot/{aarch64,x86_64}/` trees, and separate offline `/apks/{aarch64,x86_64}/` repos. |
| **Non-Destructive SSH & UFW Fix** | Sets `ENABLED=no` in `/etc/ufw/ufw.conf`, disables `ufw.service`, unmasks & enables `ssh.service`, resolves Ubuntu 24.04 `ssh.socket` conflicts, writes first-match-wins `/etc/ssh/sshd_config.d/00-dgx-recovery.conf`, and generates missing host keys — **keeping existing passwords intact**. |
| **Password Reset & Unlock** | Resets `TARGET_USER` (default `user1`), `root`, or any account via `openssl passwd -6` (SHA-512 `$6$`), preserves exact `/etc/shadow` permissions, saves a timestamped `.bak` copy, and clears `pam_faillock` lockouts. |
| **Interactive Network Setup** | Lists all NICs with link state (`UP`/`DOWN`), MAC, and IPv4; pick any interface to configure **DHCP**, **Static IP/GW/DNS**, **Import from Target SSD**, run ping/route tests, or restart `sshd`. |
| **Smart Headless Live Networking** | Runs DHCP on wired NICs and falls back to a **read-only peek** at target SSD `/etc/netplan/*.yaml` and `/etc/NetworkManager/system-connections/*`, prioritizing routed LAN configs (with a default gateway) over gateway-less ConnectX-7 peer links. |
| **Opt-In Unattended Mode** | Edit `/dgx-recovery/recovery.conf` directly from macOS/Windows/Linux to run headless UFW/SSH repair, SSH key injection, or password resets on boot, log results to `/dgx-recovery/logs/`, and auto-poweroff. |
| **Bare-Metal Blank-Disk Installer** | Built-in submenu (`[8]`) and clean GRUB entry to run `setup-alpine`, format a fresh GPT (`512 MB EFI` + `ext4 root`) disk, or enable Alpine `v3.25` online mirrors. |
| **Zero-Wrap Console UI** | Uses native `8×16` framebuffer font and a compact `≤ 58`-column menu so every screen fits cleanly from `640×480` VGA/HDMI up to `4K`. |

---

## 📸 Console Screenshots

<table>
  <tr>
    <td width="50%" align="center">
      <strong>Main Recovery &amp; Installer Menu</strong><br />
      <img src="docs/assets/screen-main-menu.svg" alt="Main Recovery Menu" />
    </td>
    <td width="50%" align="center">
      <strong>Interactive Network Setup (<code>[6]</code>)</strong><br />
      <img src="docs/assets/screen-network-setup.svg" alt="Network Setup Submenu" />
    </td>
  </tr>
  <tr>
    <td colspan="2" align="center">
      <strong>Bare-Metal Minimal Alpine Installer (<code>[8]</code>)</strong><br />
      <img src="docs/assets/screen-baremetal-install.svg" alt="Bare-Metal Alpine Installer Submenu" width="68%" />
    </td>
  </tr>
</table>

---

## 🏗 Dual-Arch UEFI Architecture

```mermaid
flowchart TD
    UEFI["UEFI Firmware Power-On"] --> ARCH{"CPU Architecture?"}
    ARCH -- "ARM64 (DGX Spark / aarch64)" --> AA64["/EFI/BOOT/BOOTAA64.EFI"]
    ARCH -- "x86_64 (Intel / AMD)" --> X64["/EFI/BOOT/BOOTX64.EFI"]
    AA64 --> GRUB["Unified /boot/grub/grub.cfg ($grub_cpu)"]
    X64 --> GRUB
    GRUB -- "arm64" --> KARM["/boot/aarch64/vmlinuz-lts + modloop + simpledrm"]
    GRUB -- "x86_64" --> KX64["/boot/x86_64/vmlinuz-lts + intel/amd-ucode + modloop"]
    KARM --> OVL["Shared POSIX Overlay: dgx-recovery.apkovl.tar.gz"]
    KX64 --> OVL
    OVL --> BOOT["OpenRC 10-dgx-recovery.start"]
    BOOT --> NET["Live Net (DHCP + Target LAN Netplan/NM Peek) + sshd"]
    BOOT --> AUTO{"recovery.conf AUTO_*=1?"}
    AUTO -- "Yes (Opt-In)" --> HEADLESS["dgx-headless-run → Log to USB → Optional Poweroff"]
    AUTO -- "No (Safe Default)" --> MENU["Auto-Login tty1 & SSH → dgx-recovery-menu"]
```

### USB Partition Layout

<div align="center">
  <img src="docs/assets/usb-partition-map.svg" alt="GPT FAT32 Dual-Arch USB Partition Layout" width="100%" />
</div>

---

## 🚀 Quick Start (macOS)

### Prerequisites
- A **32 GB+** USB flash drive (4 GB+ works for ARM64-only; 8 GB+ for ARM64 + x86_64 Extended).
- Downloaded Alpine Linux 3.25.0 ISOs in `~/Downloads/` (or `./iso/`):
  - **ARM64**: `alpine-standard-3.25.0-aarch64.iso`
  - **x86_64** *(optional, for dual-arch)*: `alpine-extended-3.25.0-x86_64.iso`

### 1. Identify Your External USB Disk
```bash
diskutil list external
```

### 2. Flash the Dual-Arch Recovery USB
```bash
git clone https://github.com/macncrash/dgx-recovery.git
cd dgx-recovery

./scripts/make-usb-macos.sh \
  --disk /dev/disk5 \
  --arm64-iso ~/Downloads/alpine-standard-3.25.0-aarch64.iso \
  --x86_64-iso ~/Downloads/alpine-extended-3.25.0-x86_64.iso
```
*(Safety guard: `make-usb-macos.sh` verifies that the target is a whole, external, removable USB disk before touching it.)*

### 3. Populate Partition 1 (`EFI` ESP) *(Recommended for Strict UEFI)*
macOS restricts mounting EFI System Partitions to `root`. Installing both `BOOTAA64.EFI` and `BOOTX64.EFI` onto Partition 1 guarantees compatibility with strict AMI/Intel/AMD UEFI implementations:
```bash
sudo ./scripts/install-esp-macos.sh /dev/disk5
```

### 4. Optional: Add SSH Keys or Configure Headless Mode & Eject
```bash
# Optional: authorize your SSH public key for live Alpine & target SSD recovery
cat ~/.ssh/id_ed25519.pub >> /Volumes/ALPINE_REC/dgx-recovery/authorized_keys

# Safely eject before unplugging
diskutil eject /dev/disk5
```

<details>
<summary><strong>Fast Iteration Commands (In-Place Update / Overlay-Only Update)</strong></summary>

```bash
# Update an existing ALPINE_REC USB without erasing it:
./scripts/make-usb-macos.sh --disk /dev/disk5 --update-only --yes

# Rebuild & update ONLY the recovery scripts overlay (~1 second):
python3 scripts/build-overlay.py
cp build/dgx-recovery.apkovl.tar.gz /Volumes/ALPINE_REC/dgx-recovery.apkovl.tar.gz
cp boot/usb-grub.cfg /Volumes/ALPINE_REC/boot/grub/grub.cfg
./scripts/verify-usb.sh --disk /dev/disk5
diskutil eject /dev/disk5
```

</details>

---

## 🤖 Headless Unattended Mode

By default, every SSD-modifying option in `/Volumes/ALPINE_REC/dgx-recovery/recovery.conf` is **`0` (OFF / Safe)** so booting the USB never silently alters a disk.

To recover a completely headless unit (no monitor, no keyboard):

<details>
<summary><strong>Workflow A: Headless UFW Disable + SSH Repair (Keeps Existing Passwords)</strong></summary>

1. Edit `/Volumes/ALPINE_REC/dgx-recovery/recovery.conf`:
   ```ini
   AUTO_FIX_SSH_UFW=1
   AUTO_INSTALL_SSH_KEYS=1      # optional: installs keys from /dgx-recovery/authorized_keys
   AUTO_ACTION_AFTER="poweroff"
   ```
2. Eject the USB, plug into the target unit, and boot from USB.
3. Wait ~30–45 seconds until the unit powers off automatically.
4. Remove the USB and power back on — UFW is disabled and `ssh.service` is active.
5. Plug the USB back into your workstation and check `/Volumes/ALPINE_REC/dgx-recovery/logs/latest.log`.

</details>

<details>
<summary><strong>Workflow B: Headless Account Password Reset</strong></summary>

1. Edit `/Volumes/ALPINE_REC/dgx-recovery/recovery.conf`:
   ```ini
   AUTO_FIX_SSH_UFW=1
   AUTO_RESET_PASSWORD=1
   TARGET_USER="user1"
   TARGET_NEW_PASSWORD="ReplaceWithStrongTemporaryPassword"
   AUTO_ACTION_AFTER="poweroff"
   ```
2. Boot from USB, wait for automatic poweroff, remove USB, and boot normally.
3. **Important:** Clear `TARGET_NEW_PASSWORD=""` and reset `AUTO_*=0` on the USB stick afterward.

</details>

<details>
<summary><strong>Workflow C: Live Recovery SSH (Remote Interactive Menu)</strong></summary>

1. Add your SSH public key to `/Volumes/ALPINE_REC/dgx-recovery/authorized_keys` (live SSH defaults to **key-only** with `LIVE_SSH_PASSWORD=""`; set a temporary password in `recovery.conf` only if you need password login).
2. Boot the target machine from USB. Live Alpine acquires a DHCP lease or automatically imports the target SSD's routed LAN static IP from Netplan/NetworkManager.
3. Connect with `ssh root@<target-ip>` — the interactive `dgx-recovery-menu` opens immediately.

</details>

---

## ⚡ DGX Spark Hardware & Kernel Notes

> [!IMPORTANT]
> **UEFI Secure Boot must be disabled** in the DGX Spark AMI UEFI Setup (`Del` or `Esc` at power-on → **Security → Secure Boot → Disabled**) because Alpine Linux's standard ARM64 GRUB/kernel binaries are unsigned.

Real-world Grace Blackwell GB10 quirks solved in this repository:
- **HDMI Console (`simpledrm` + `earlycon=efifb`)**: Alpine 3.25's `aarch64` `7.3.7-1-lts` kernel sets `CONFIG_SYSFB_SIMPLEFB=y` and builds `CONFIG_DRM_SIMPLEDRM=m` as a module inside `modloop-lts`. Without autoloading `simpledrm`, `tty0` stays stuck on the invisible `dummy` console after `0.018s`. Our overlay includes `/etc/modules` (`simpledrm`) + `earlycon=efifb fbcon=nodefer` + `blacklist nouveau`/`tegra` so HDMI works reliably.
- **PCIe BAR Stability**: ARM64 GRUB entries include `pci=realloc=off` (matching NVIDIA DGX OS's kernel command line).
- **ConnectX-7 Dual-Port Cluster Links vs LAN**: On DGX Spark systems with direct ConnectX-7 peer YAML configs (no gateway/DNS), the network importer scans all `/etc/netplan/*.yaml` and `/etc/NetworkManager/system-connections/*` files and prioritizes configs that define a default gateway.
- **FAT32 Log Flush Reliability**: USB session logs are flushed using `dd bs=512 conv=fsync` + `sync` and remounted read-only afterward to avoid BusyBox `cp` / `vfat` write-back quirks.

---

## 🛠 Troubleshooting

| Symptom | Cause | Fix |
| :--- | :--- | :--- |
| USB doesn't appear or says *Access Denied* in BIOS | UEFI Secure Boot is enabled or Partition 1 ESP is empty | Disable **Secure Boot** in UEFI BIOS and run `sudo ./scripts/install-esp-macos.sh /dev/disk5`. |
| Screen stops at `legacy bootconsole [efifb0] disabled` | `simpledrm` module not loaded yet | Wait ~10–15s for `modloop-lts` + `simpledrm` to bind HDMI; or pick GRUB Entry 2 (**Full Debug - Keep Earlycon**). |
| No live network in recovery shell | Switch STP delay, no DHCP, or multiple NICs (ConnectX-7 vs LAN) | Open **`[6] Network Setup`** in the menu, pick your active `UP` LAN interface (e.g. `eth0`), and run DHCP or set a Static IP/GW/DNS. |
| `Target SSD: NONE` on a fresh machine | Blank / unpartitioned SSD (or LUKS-encrypted root) | Use **`[7] Diagnostics`** to inspect `blkid`, or **`[8] Install Minimal Alpine Base`** for a blank disk. |

---

## 📁 Project Structure

```text
dgx-recovery/
├── README.md
├── docs/assets/                         # Hero banner, animated demo & console SVGs
├── boot/
│   ├── esp-grub.cfg                     # Stub GRUB config for Partition 1 (EFI ESP)
│   └── usb-grub.cfg                     # Unified dual-arch GRUB config ($grub_cpu)
├── usb-config/
│   ├── recovery.conf                    # User-editable USB config (safe defaults)
│   └── authorized_keys                  # Drop SSH public keys here
├── overlay/                             # Arch-independent POSIX overlay source
│   ├── etc/
│   │   ├── .default_boot_services       # Triggers Alpine default OpenRC boot services
│   │   ├── hostname                     # dgx-recovery
│   │   ├── inittab                      # Auto-login tty1 (menu) + tty2 (direct root shell)
│   │   ├── modules                      # Autoloads simpledrm, nvme, ext4, btrfs, xfs, vfat
│   │   ├── motd
│   │   ├── apk/world                    # Offline packages present on ARM64 & x86_64 ISOs
│   │   ├── local.d/10-dgx-recovery.start
│   │   ├── modprobe.d/blacklist-gpu.conf
│   │   ├── profile.d/90-dgx-menu.sh
│   │   └── ssh/sshd_config.d/00-dgx-recovery.conf
│   └── usr/local/sbin/
│       ├── dgx-console-login
│       ├── dgx-recovery-lib.sh
│       ├── dgx-recovery-menu
│       └── dgx-headless-run
└── scripts/
    ├── build-overlay.py                 # Deterministically builds build/dgx-recovery.apkovl.tar.gz
    ├── make-usb-macos.sh                # Full flash or --update-only dual-arch builder (macOS)
    ├── install-esp-macos.sh             # Installs BOOTAA64.EFI + BOOTX64.EFI + stub grub.cfg to ESP
    └── verify-usb.sh                    # 36-point auditor for scripts, partitions, ARM64/x86_64 & apkovl
```

---

## 🗺 Roadmap

- [ ] Linux (`make-usb-linux.sh`) host flasher alongside the macOS builder
- [ ] Optional LUKS passphrase unlock prompt inside `[1] Mount Target SSD`
- [ ] Optional Wi-Fi (`wpa_supplicant`) setup inside `[6] Network Setup`
- [ ] Target SSD snapshot / config backup tarball export to USB
