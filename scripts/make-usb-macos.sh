#!/usr/bin/env bash
# ==============================================================================
# make-usb-macos.sh
# Creates (or updates) a Dual-Architecture (ARM64 + x86_64) GPT/FAT32 UEFI
# bootable Alpine Linux Recovery & Installer USB on macOS.
#
# Supports:
#   - ARM64 (NVIDIA DGX Spark / aarch64) via /EFI/BOOT/BOOTAA64.EFI + /boot/aarch64/
#   - x86_64 (Intel / AMD PCs & servers) via /EFI/BOOT/BOOTX64.EFI + /boot/x86_64/
#   - Shared arch-independent overlay: /dgx-recovery.apkovl.tar.gz
#   - Shared editable config & logs: /dgx-recovery/
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

ARM64_ISO=""
X86_64_ISO=""
DISK_DEV=""
AUTO_YES=0
UPDATE_ONLY=0
VOL_LABEL="ALPINE_REC"

usage() {
    cat <<EOF
Usage: $0 --disk /dev/diskN [options]

Options:
  --disk /dev/diskN        Target external removable USB disk (REQUIRED)
  --arm64-iso PATH         Alpine aarch64 ISO (auto-detected if omitted)
  --x86_64-iso PATH        Alpine x86_64 ISO (auto-detected if omitted)
  --iso PATH               Alias for --arm64-iso (backward compatibility)
  --update-only            Update existing ALPINE_REC USB without erasing
  --yes                    Skip interactive confirmation prompt
  -h, --help               Show this help message
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --disk)        DISK_DEV="${2:-}"; shift 2 ;;
        --arm64-iso|--iso) ARM64_ISO="${2:-}"; shift 2 ;;
        --x86_64-iso|--amd64-iso) X86_64_ISO="${2:-}"; shift 2 ;;
        --update-only) UPDATE_ONLY=1; shift ;;
        --yes)         AUTO_YES=1; shift ;;
        -h|--help)     usage; exit 0 ;;
        *)
            echo "ERROR: Unknown argument: $1" >&2
            usage
            exit 1
            ;;
    esac
done

if [ "$(uname -s)" != "Darwin" ]; then
    echo "ERROR: This script is designed for macOS (uses diskutil)." >&2
    exit 1
fi

if [ -z "$DISK_DEV" ]; then
    echo "ERROR: --disk /dev/diskN is required." >&2
    diskutil list external
    exit 1
fi

case "$DISK_DEV" in
    /dev/disk[0-9]*) ;;
    disk[0-9]*) DISK_DEV="/dev/$DISK_DEV" ;;
    *) echo "ERROR: Invalid disk identifier '$DISK_DEV'." >&2; exit 1 ;;
esac

# Auto-detect ARM64 & x86_64 ISOs
if [ -z "$ARM64_ISO" ]; then
    for candidate in \
        "$REPO_ROOT"/iso/alpine-*-aarch64.iso \
        "$HOME"/Downloads/alpine-*-aarch64.iso; do
        [ -f "$candidate" ] && { ARM64_ISO="$candidate"; break; }
    done
fi

if [ -z "$X86_64_ISO" ]; then
    for candidate in \
        "$REPO_ROOT"/iso/alpine-*-x86_64.iso \
        "$HOME"/Downloads/alpine-*-x86_64.iso; do
        [ -f "$candidate" ] && { X86_64_ISO="$candidate"; break; }
    done
fi

if [ -z "$ARM64_ISO" ] && [ -z "$X86_64_ISO" ]; then
    echo "ERROR: No Alpine aarch64 or x86_64 ISO found in ./iso/ or ~/Downloads/." >&2
    exit 1
fi

# Safety checks on target disk
DISK_INFO="$(diskutil info "$DISK_DEV")"
if ! printf '%s\n' "$DISK_INFO" | grep -q "Whole:.*Yes"; then
    echo "ERROR: $DISK_DEV is not a whole disk device." >&2; exit 1
fi
if ! printf '%s\n' "$DISK_INFO" | grep -q "Device Location:.*External"; then
    echo "ERROR: Refusing to touch $DISK_DEV (NOT External)!" >&2; exit 1
fi
if ! printf '%s\n' "$DISK_INFO" | grep -qE "Protocol:.*USB|Removable Media:.*Removable"; then
    echo "ERROR: Refusing to touch $DISK_DEV (NOT USB/Removable)!" >&2; exit 1
fi

DISK_SIZE="$(printf '%s\n' "$DISK_INFO" | awk -F: '/Disk Size:/ {print $2}' | xargs)"
echo "========================================================================"
echo "  Dual-Arch Alpine Recovery & Installer USB Builder (macOS)"
echo "========================================================================"
echo "  ARM64 ISO  : ${ARM64_ISO:-(none)}"
echo "  x86_64 ISO : ${X86_64_ISO:-(none)}"
echo "  Target USB : $DISK_DEV ($DISK_SIZE)"
echo "  Mode       : $([ "$UPDATE_ONLY" = "1" ] && echo "IN-PLACE UPDATE" || echo "ERASE & FULL FLASH")"
echo "========================================================================"

if [ "$UPDATE_ONLY" != "1" ] && [ "$AUTO_YES" != "1" ]; then
    printf "WARNING: ALL DATA ON %s WILL BE ERASED. Type 'YES' to continue: " "$DISK_DEV"
    read -r confirm
    [ "$confirm" = "YES" ] || { echo "Aborted."; exit 1; }
fi

export COPYFILE_DISABLE=1

# Step 1: Build deterministic apkovl overlay
echo ""
echo "[1/6] Building Alpine recovery overlay (dgx-recovery.apkovl.tar.gz)..."
OVERLAY_PATH="$REPO_ROOT/build/dgx-recovery.apkovl.tar.gz"
python3 "$SCRIPT_DIR/build-overlay.py" --output "$OVERLAY_PATH"

ESP_DEV="${DISK_DEV}s1"
DATA_DEV="${DISK_DEV}s2"

# Step 2: Partition (unless --update-only)
if [ "$UPDATE_ONLY" != "1" ]; then
    echo ""
    echo "[2/6] Partitioning $DISK_DEV as GPT + FAT32 ($VOL_LABEL)..."
    diskutil unmountDisk "$DISK_DEV" >/dev/null 2>&1 || true
    diskutil eraseDisk FAT32 "$VOL_LABEL" GPT "$DISK_DEV"
else
    echo ""
    echo "[2/6] Skipping erase (--update-only)..."
fi

DATA_MNT="$(diskutil info "$DATA_DEV" | awk -F: '/Mount Point:/ {print $2}' | xargs)"
if [ -z "$DATA_MNT" ] || [ ! -d "$DATA_MNT" ]; then
    diskutil mount "$DATA_DEV"
    DATA_MNT="$(diskutil info "$DATA_DEV" | awk -F: '/Mount Point:/ {print $2}' | xargs)"
fi
echo "  Data partition : $DATA_DEV mounted at $DATA_MNT"

mkdir -p "$DATA_MNT/EFI/BOOT" "$DATA_MNT/boot/grub" "$DATA_MNT/apks" "$REPO_ROOT/build"

# Step 3: Populate ARM64 (aarch64) files
echo ""
echo "[3/6] Installing ARM64 (aarch64) boot tree & offline APKs..."
if [ -n "$ARM64_ISO" ] && [ -f "$ARM64_ISO" ]; then
    mkdir -p "$DATA_MNT/boot/aarch64"
    if [ "$UPDATE_ONLY" = "1" ] && [ -f "$DATA_MNT/boot/vmlinuz-lts" ] && [ ! -f "$DATA_MNT/boot/aarch64/vmlinuz-lts" ]; then
        echo "  Migrating existing ARM64 boot files into /boot/aarch64/..."
        for item in vmlinuz-lts initramfs-lts modloop-lts dtbs-lts config-* System.map-*; do
            [ -e "$DATA_MNT/boot/$item" ] && mv "$DATA_MNT/boot/$item" "$DATA_MNT/boot/aarch64/"
        done
    fi
    if [ ! -f "$DATA_MNT/boot/aarch64/vmlinuz-lts" ]; then
        echo "  Extracting ARM64 kernel/initramfs/modloop/dtbs..."
        tar -xf "$ARM64_ISO" --no-xattrs --no-mac-metadata -C "$DATA_MNT/boot/aarch64" --strip-components=1 \
            boot/vmlinuz-lts boot/initramfs-lts boot/modloop-lts boot/dtbs-lts
    fi
    if [ ! -d "$DATA_MNT/apks/aarch64" ]; then
        echo "  Extracting ARM64 offline APKs..."
        tar -xf "$ARM64_ISO" --no-xattrs --no-mac-metadata -C "$DATA_MNT" apks .alpine-release
    fi
    tar -xOf "$ARM64_ISO" efi/boot/bootaa64.efi > "$REPO_ROOT/build/BOOTAA64.EFI"
    cp "$REPO_ROOT/build/BOOTAA64.EFI" "$DATA_MNT/EFI/BOOT/BOOTAA64.EFI"
    touch "$DATA_MNT/apks/.boot_repository"
fi

# Step 4: Populate x86_64 files
echo ""
echo "[4/6] Installing x86_64 (Intel/AMD) boot tree & offline APKs..."
if [ -n "$X86_64_ISO" ] && [ -f "$X86_64_ISO" ]; then
    mkdir -p "$DATA_MNT/boot/x86_64"
    echo "  Extracting x86_64 kernel, microcode, initramfs, modloop..."
    tar -xf "$X86_64_ISO" --no-xattrs --no-mac-metadata -C "$DATA_MNT/boot/x86_64" --strip-components=1 \
        boot/vmlinuz-lts boot/initramfs-lts boot/modloop-lts boot/intel-ucode.img boot/amd-ucode.img
    echo "  Extracting x86_64 offline APKs (alpine-extended, ~1.5 GB)..."
    tar -xf "$X86_64_ISO" --no-xattrs --no-mac-metadata -C "$DATA_MNT" apks/x86_64
    [ -f "$DATA_MNT/.alpine-release" ] || tar -xf "$X86_64_ISO" --no-xattrs --no-mac-metadata -C "$DATA_MNT" .alpine-release
    tar -xOf "$X86_64_ISO" efi/boot/bootx64.efi > "$REPO_ROOT/build/BOOTX64.EFI"
    cp "$REPO_ROOT/build/BOOTX64.EFI" "$DATA_MNT/EFI/BOOT/BOOTX64.EFI"
    touch "$DATA_MNT/apks/.boot_repository"
fi

# Step 5: Install unified GRUB config, overlay, and /dgx-recovery/ config
echo ""
echo "[5/6] Installing unified GRUB config, apkovl overlay, and /dgx-recovery/..."
cp "$REPO_ROOT/boot/usb-grub.cfg" "$DATA_MNT/boot/grub/grub.cfg"
cp "$OVERLAY_PATH" "$DATA_MNT/dgx-recovery.apkovl.tar.gz"

mkdir -p "$DATA_MNT/dgx-recovery/logs"
[ -f "$DATA_MNT/dgx-recovery/recovery.conf" ] || cp "$REPO_ROOT/usb-config/recovery.conf" "$DATA_MNT/dgx-recovery/recovery.conf"
[ -f "$DATA_MNT/dgx-recovery/authorized_keys" ] || cp "$REPO_ROOT/usb-config/authorized_keys" "$DATA_MNT/dgx-recovery/authorized_keys"

# Attempt ESP install if running with permission
if diskutil mount "$ESP_DEV" >/dev/null 2>&1; then
    ESP_MNT="$(diskutil info "$ESP_DEV" | awk -F: '/Mount Point:/ {print $2}' | xargs)"
    if [ -n "$ESP_MNT" ] && [ -d "$ESP_MNT" ]; then
        mkdir -p "$ESP_MNT/EFI/BOOT" "$ESP_MNT/boot/grub"
        [ -f "$REPO_ROOT/build/BOOTAA64.EFI" ] && cp "$REPO_ROOT/build/BOOTAA64.EFI" "$ESP_MNT/EFI/BOOT/BOOTAA64.EFI"
        [ -f "$REPO_ROOT/build/BOOTX64.EFI" ] && cp "$REPO_ROOT/build/BOOTX64.EFI" "$ESP_MNT/EFI/BOOT/BOOTX64.EFI"
        cp "$REPO_ROOT/boot/esp-grub.cfg" "$ESP_MNT/boot/grub/grub.cfg"
        sync
        diskutil unmount "$ESP_DEV" >/dev/null 2>&1 || true
        echo "  Populated $ESP_DEV with UEFI bootloader(s) + stub grub.cfg."
    fi
else
    echo "  NOTE: To also install BOOTAA64.EFI + BOOTX64.EFI onto Partition 1 ($ESP_DEV), run:"
    echo "    sudo $SCRIPT_DIR/install-esp-macos.sh $DISK_DEV"
fi

# Remove any macOS AppleDouble junk on FAT32 (ignore Spotlight protected dir)
rm -f "$DATA_MNT"/._* "$DATA_MNT"/dgx-recovery/._* "$DATA_MNT"/boot/grub/._* "$DATA_MNT"/EFI/BOOT/._* 2>/dev/null || true
sync

# Step 6: Verify everything
echo ""
echo "[6/6] Running verification checks..."
"$SCRIPT_DIR/verify-usb.sh" --disk "$DISK_DEV"

echo ""
echo "========================================================================"
echo "  DONE! Dual-Arch USB $DISK_DEV ($VOL_LABEL) is ready."
echo "  Before unplugging, run: diskutil eject $DISK_DEV"
echo "========================================================================"
