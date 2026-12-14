#!/usr/bin/env bash
# ==============================================================================
# install-esp-macos.sh
# Installs /EFI/BOOT/BOOTAA64.EFI, /EFI/BOOT/BOOTX64.EFI, and stub
# /boot/grub/grub.cfg onto the GPT EFI System Partition (diskXs1).
#
# macOS restricts mounting EFI System Partitions to root, so run with sudo:
#   sudo ./scripts/install-esp-macos.sh /dev/disk5
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DISK_DEV="${1:-}"

if [ -z "$DISK_DEV" ]; then
    echo "Usage: sudo $0 /dev/diskN" >&2
    exit 1
fi

case "$DISK_DEV" in
    /dev/disk[0-9]*) ;;
    disk[0-9]*) DISK_DEV="/dev/$DISK_DEV" ;;
    *) echo "ERROR: Invalid disk '$DISK_DEV'" >&2; exit 1 ;;
esac

if [ "$(id -u)" != "0" ]; then
    echo "ERROR: Please run with sudo: sudo $0 $DISK_DEV" >&2
    exit 1
fi

DISK_INFO="$(diskutil info "$DISK_DEV")"
if ! printf '%s\n' "$DISK_INFO" | grep -q "Device Location:.*External"; then
    echo "ERROR: Refusing to touch non-external disk $DISK_DEV" >&2
    exit 1
fi

ESP_DEV="${DISK_DEV}s1"
DATA_MNT="$(diskutil info "${DISK_DEV}s2" | awk -F: '/Mount Point:/ {print $2}' | xargs)"

diskutil mount "$ESP_DEV"
ESP_MNT="$(diskutil info "$ESP_DEV" | awk -F: '/Mount Point:/ {print $2}' | xargs)"
if [ -z "$ESP_MNT" ] || [ ! -d "$ESP_MNT" ]; then
    echo "ERROR: Failed to resolve mount point for $ESP_DEV" >&2
    exit 1
fi

mkdir -p "$ESP_MNT/EFI/BOOT" "$ESP_MNT/boot/grub"
export COPYFILE_DISABLE=1

for efi in BOOTAA64.EFI BOOTX64.EFI; do
    if [ -f "$REPO_ROOT/build/$efi" ]; then
        cp "$REPO_ROOT/build/$efi" "$ESP_MNT/EFI/BOOT/$efi"
    elif [ -n "$DATA_MNT" ] && [ -f "$DATA_MNT/EFI/BOOT/$efi" ]; then
        cp "$DATA_MNT/EFI/BOOT/$efi" "$ESP_MNT/EFI/BOOT/$efi"
    fi
done

cp "$REPO_ROOT/boot/esp-grub.cfg" "$ESP_MNT/boot/grub/grub.cfg"
rm -f "$ESP_MNT"/EFI/BOOT/._* "$ESP_MNT"/boot/grub/._* 2>/dev/null || true
sync

echo "Installed onto $ESP_DEV ($ESP_MNT):"
ls -la "$ESP_MNT/EFI/BOOT" "$ESP_MNT/boot/grub"
diskutil unmount "$ESP_DEV"
echo "Done! $ESP_DEV unmounted cleanly."
