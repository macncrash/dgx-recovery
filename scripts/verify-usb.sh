#!/usr/bin/env bash
# ==============================================================================
# verify-usb.sh - Audits the Dual-Arch Alpine Recovery & Installer USB
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DISK_DEV=""
PASS=0
FAIL=0

while [ $# -gt 0 ]; do
    case "$1" in
        --disk)
            DISK_DEV="${2:-}"
            shift 2
            ;;
        *)
            echo "Usage: $0 --disk /dev/diskN" >&2
            exit 1
            ;;
    esac
done

check() {
    local desc="$1"
    shift
    if "$@" >/dev/null 2>&1; then
        echo "  [OK]   $desc"
        PASS=$((PASS + 1))
    else
        echo "  [FAIL] $desc"
        FAIL=$((FAIL + 1))
    fi
}

echo "=== 1. Shell script POSIX syntax checks ==="
for s in \
    "$REPO_ROOT/overlay/etc/local.d/10-dgx-recovery.start" \
    "$REPO_ROOT/overlay/etc/profile.d/90-dgx-menu.sh" \
    "$REPO_ROOT/overlay/usr/local/sbin/dgx-console-login" \
    "$REPO_ROOT/overlay/usr/local/sbin/dgx-recovery-lib.sh" \
    "$REPO_ROOT/overlay/usr/local/sbin/dgx-recovery-menu" \
    "$REPO_ROOT/overlay/usr/local/sbin/dgx-headless-run"; do
    check "sh -n $(basename "$s")" sh -n "$s"
done

if [ -n "$DISK_DEV" ]; then
    case "$DISK_DEV" in
        /dev/disk[0-9]*) ;;
        disk[0-9]*) DISK_DEV="/dev/$DISK_DEV" ;;
    esac

    ESP_DEV="${DISK_DEV}s1"
    DATA_DEV="${DISK_DEV}s2"
    DATA_MNT="$(diskutil info "$DATA_DEV" | awk -F: '/Mount Point:/ {print $2}' | xargs)"

    echo ""
    echo "=== 2. Partition table ($DISK_DEV) ==="
    check "GPT partition scheme" bash -c "diskutil list '$DISK_DEV' | grep -q 'GUID_partition_scheme'"
    check "EFI System Partition ($ESP_DEV)" bash -c "diskutil list '$DISK_DEV' | grep -q 'EFI'"
    check "FAT32 data partition ALPINE_REC ($DATA_DEV)" bash -c "diskutil list '$DISK_DEV' | grep -q 'ALPINE_REC'"

    echo ""
    echo "=== 3. Shared boot, overlay & config ($DATA_MNT) ==="
    check "boot/grub/grub.cfg exists" test -f "$DATA_MNT/boot/grub/grub.cfg"
    check "grub.cfg handles dual-arch (\$grub_cpu)" grep -q 'grub_cpu' "$DATA_MNT/boot/grub/grub.cfg"
    check "apks/.boot_repository exists" test -f "$DATA_MNT/apks/.boot_repository"
    check ".alpine-release exists" test -f "$DATA_MNT/.alpine-release"
    check "dgx-recovery.apkovl.tar.gz exists" test -f "$DATA_MNT/dgx-recovery.apkovl.tar.gz"
    check "dgx-recovery/recovery.conf exists" test -f "$DATA_MNT/dgx-recovery/recovery.conf"
    check "dgx-recovery/authorized_keys exists" test -f "$DATA_MNT/dgx-recovery/authorized_keys"
    check "dgx-recovery/logs/ directory exists" test -d "$DATA_MNT/dgx-recovery/logs"

    if [ -d "$DATA_MNT/boot/aarch64" ] || [ -f "$DATA_MNT/EFI/BOOT/BOOTAA64.EFI" ]; then
        echo ""
        echo "=== 4. ARM64 (aarch64 / DGX Spark) ==="
        check "EFI/BOOT/BOOTAA64.EFI exists" test -f "$DATA_MNT/EFI/BOOT/BOOTAA64.EFI"
        check "boot/aarch64/vmlinuz-lts exists" test -f "$DATA_MNT/boot/aarch64/vmlinuz-lts"
        check "boot/aarch64/initramfs-lts exists" test -f "$DATA_MNT/boot/aarch64/initramfs-lts"
        check "boot/aarch64/modloop-lts exists" test -f "$DATA_MNT/boot/aarch64/modloop-lts"
        check "apks/aarch64/APKINDEX.tar.gz exists" test -f "$DATA_MNT/apks/aarch64/APKINDEX.tar.gz"
    fi

    if [ -d "$DATA_MNT/boot/x86_64" ] || [ -f "$DATA_MNT/EFI/BOOT/BOOTX64.EFI" ]; then
        echo ""
        echo "=== 5. x86_64 (Intel / AMD) ==="
        check "EFI/BOOT/BOOTX64.EFI exists" test -f "$DATA_MNT/EFI/BOOT/BOOTX64.EFI"
        check "boot/x86_64/vmlinuz-lts exists" test -f "$DATA_MNT/boot/x86_64/vmlinuz-lts"
        check "boot/x86_64/initramfs-lts exists" test -f "$DATA_MNT/boot/x86_64/initramfs-lts"
        check "boot/x86_64/modloop-lts exists" test -f "$DATA_MNT/boot/x86_64/modloop-lts"
        check "boot/x86_64/intel-ucode.img exists" test -f "$DATA_MNT/boot/x86_64/intel-ucode.img"
        check "boot/x86_64/amd-ucode.img exists" test -f "$DATA_MNT/boot/x86_64/amd-ucode.img"
        check "apks/x86_64/APKINDEX.tar.gz exists" test -f "$DATA_MNT/apks/x86_64/APKINDEX.tar.gz"
    fi

    echo ""
    echo "=== 6. apkovl archive integrity ($DATA_MNT/dgx-recovery.apkovl.tar.gz) ==="
    OVL="$DATA_MNT/dgx-recovery.apkovl.tar.gz"
    check "apkovl valid tar.gz" tar -tzf "$OVL"
    check "apkovl contains etc/.default_boot_services" bash -c "tar -tzf '$OVL' | grep -qx 'etc/.default_boot_services'"
    check "apkovl contains etc/modules (simpledrm)" bash -c "tar -tzf '$OVL' | grep -qx 'etc/modules'"
    check "apkovl contains etc/runlevels/default/local" bash -c "tar -tzf '$OVL' | grep -qx 'etc/runlevels/default/local'"
    check "apkovl contains etc/local.d/10-dgx-recovery.start" bash -c "tar -tzf '$OVL' | grep -qx 'etc/local.d/10-dgx-recovery.start'"
    check "apkovl contains usr/local/sbin/dgx-recovery-menu" bash -c "tar -tzf '$OVL' | grep -qx 'usr/local/sbin/dgx-recovery-menu'"
    check "apkovl has no macOS ._* junk" bash -c "! tar -tzf '$OVL' | grep -q '/\._'"
fi

echo ""
echo "Verification summary: $PASS passed, $FAIL failed."
[ "$FAIL" -eq 0 ]
