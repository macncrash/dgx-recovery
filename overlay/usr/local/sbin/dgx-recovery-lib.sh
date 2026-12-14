#!/bin/sh
# ==============================================================================
# dgx-recovery-lib.sh - Shared POSIX sh library for DGX Spark Alpine Recovery
# ==============================================================================

TARGET_MNT="/mnt/target"
PROBE_MNT="/mnt/probe"
USB_MNT=""
USB_DEV=""
LOG_LOCAL="/var/log/dgx-recovery.log"
STATE_DIR="/run/dgx-recovery"
TARGET_DEV_FILE="$STATE_DIR/target_dev"
TARGET_FSTYPE_FILE="$STATE_DIR/target_fstype"
TARGET_SUBVOL_FILE="$STATE_DIR/target_subvol"

mkdir -p "$STATE_DIR" "$TARGET_MNT" "$PROBE_MNT" "$(dirname "$LOG_LOCAL")"

log_msg() {
    _ts="$(date -u '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || echo 'no-clock')"
    printf '[%s] %s\n' "$_ts" "$*" | tee -a "$LOG_LOCAL" >&2
}

log_quiet() {
    _ts="$(date -u '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || echo 'no-clock')"
    printf '[%s] %s\n' "$_ts" "$*" >> "$LOG_LOCAL"
}

load_storage_modules() {
    for _mod in nvme_core nvme ext4 btrfs xfs vfat dm_mod ahci sd_mod usb_storage; do
        modprobe "$_mod" 2>/dev/null || true
    done
    # Brief settle for NVMe devices
    _i=0
    while [ "$_i" -lt 5 ]; do
        if ls /dev/nvme*n*p* >/dev/null 2>&1; then
            break
        fi
        sleep 1
        _i=$((_i + 1))
    done
}

# Locate the ALPINE_REC USB partition and its mountpoint
find_usb_media() {
    USB_MNT=""
    USB_DEV=""

    # 1. Prefer already-mounted media containing dgx-recovery/recovery.conf or .alpine-release
    for _dir in /media/* /mnt/usb; do
        if [ -f "$_dir/dgx-recovery/recovery.conf" ] || [ -f "$_dir/.alpine-release" ]; then
            USB_MNT="$_dir"
            USB_DEV="$(awk -v m="$_dir" '$2 == m { print $1; exit }' /proc/mounts 2>/dev/null)"
            if [ -n "$USB_DEV" ]; then
                return 0
            fi
        fi
    done

    # 2. Search by label ALPINE_REC (BusyBox blkid compatible)
    USB_DEV="$(blkid 2>/dev/null | awk -F: '/LABEL="ALPINE_REC"/ {print $1; exit}' || findfs LABEL=ALPINE_REC 2>/dev/null || true)"
    if [ -n "$USB_DEV" ] && [ -b "$USB_DEV" ]; then
        USB_MNT="$(awk -v d="$USB_DEV" '$1 == d { print $2; exit }' /proc/mounts 2>/dev/null)"
        if [ -z "$USB_MNT" ]; then
            USB_MNT="/mnt/usb"
            mkdir -p "$USB_MNT"
            mount -t vfat -o ro "$USB_DEV" "$USB_MNT" 2>/dev/null || return 1
        fi
        return 0
    fi

    return 1
}

# Load /dgx-recovery/recovery.conf safely (handles Windows CRLF)
load_recovery_config() {
    # Defaults (safe: key-only live SSH, no unattended SSD mutations)
    LIVE_SSH_ENABLE=1
    LIVE_SSH_PASSWORD=""
    IMPORT_TARGET_NET=1
    FORCE_TARGET_STATIC_IP=0
    LIVE_STATIC_IP=""
    LIVE_STATIC_GW=""
    LIVE_STATIC_DNS=""
    AUTO_FIX_SSH_UFW=0
    AUTO_INSTALL_SSH_KEYS=0
    AUTO_RESET_PASSWORD=0
    TARGET_USER="user1"
    TARGET_NEW_PASSWORD=""
    AUTO_RESET_ROOT_PASSWORD=0
    ROOT_NEW_PASSWORD=""
    AUTO_ACTION_AFTER="none"

    if find_usb_media && [ -f "$USB_MNT/dgx-recovery/recovery.conf" ]; then
        _clean_conf="$STATE_DIR/recovery.conf"
        tr -d '\r' < "$USB_MNT/dgx-recovery/recovery.conf" > "$_clean_conf"
        # shellcheck disable=SC1090
        . "$_clean_conf"
        log_quiet "Loaded USB config from $USB_MNT/dgx-recovery/recovery.conf"
        return 0
    fi
    log_quiet "No USB recovery.conf found; using safe defaults"
    return 1
}

# Flush current log file to /dgx-recovery/logs/ on the USB FAT32 partition safely
save_log_to_usb() {
    _tag="${1:-session}"
    if ! find_usb_media; then
        return 1
    fi

    _was_ro=0
    if awk -v m="$USB_MNT" '$2 == m && $4 ~ /(^|,)ro(,|$)/ { found=1 } END { exit !found }' /proc/mounts 2>/dev/null; then
        _was_ro=1
        mount -o remount,rw "$USB_MNT" 2>/dev/null || return 1
    fi

    mkdir -p "$USB_MNT/dgx-recovery/logs" 2>/dev/null || true
    _stamp="$(date -u '+%Y%m%d-%H%M%S' 2>/dev/null || echo 'boot')"
    _dest="$USB_MNT/dgx-recovery/logs/${_tag}-${_stamp}.log"
    # Use dd with conv=fsync (avoids copy_file_range/sendfile quirks on vfat)
    dd if="$LOG_LOCAL" of="$_dest" bs=512 conv=fsync 2>/dev/null || cat "$LOG_LOCAL" > "$_dest" 2>/dev/null || true
    dd if="$LOG_LOCAL" of="$USB_MNT/dgx-recovery/logs/latest.log" bs=512 conv=fsync 2>/dev/null || cat "$LOG_LOCAL" > "$USB_MNT/dgx-recovery/logs/latest.log" 2>/dev/null || true
    sync
    sleep 1

    if [ "$_was_ro" = "1" ]; then
        mount -o remount,ro "$USB_MNT" 2>/dev/null || true
    fi
    return 0
}

# Determine parent disk of USB boot media so we never target the USB drive
get_usb_parent_disk() {
    find_usb_media >/dev/null 2>&1 || return 1
    _base="$(basename "$USB_DEV")"
    # Strip partition number: sda2 -> sda, nvme0n1p2 -> nvme0n1
    case "$_base" in
        nvme*p[0-9]*|mmcblk*p[0-9]*)
            printf '%s\n' "${_base%p*}"
            ;;
        *)
            printf '%s\n' "$_base" | sed 's/[0-9]*$//'
            ;;
    esac
}

# Return filesystem type for a block device (BusyBox blkid compatible)
get_fstype() {
    blkid "$1" 2>/dev/null | sed -n 's/.* TYPE="\([^"]*\)".*/\1/p' | head -n 1
}

# Check if a mounted directory looks like a Linux root filesystem
is_linux_root_dir() {
    _d="$1"
    [ -f "$_d/etc/passwd" ] || return 1
    if [ -f "$_d/etc/os-release" ] || [ -e "$_d/sbin/init" ] || [ -e "$_d/usr/lib/systemd/systemd" ] || [ -e "$_d/lib/systemd/systemd" ]; then
        return 0
    fi
    return 1
}

# Auto-detect the DGX Spark SSD root partition (NVMe prioritized)
detect_target_root() {
    load_storage_modules
    _usb_disk="$(get_usb_parent_disk 2>/dev/null || true)"
    _luks_found=""

    # Candidate partition list: NVMe first, then SATA/SCSI/MMC/virtio/DM
    _candidates=""
    for _glob in /dev/nvme*n*p* /dev/sd*[0-9] /dev/mmcblk*p* /dev/vd*[0-9] /dev/mapper/*; do
        for _dev in $_glob; do
            [ -b "$_dev" ] || continue
            [ "$_dev" = "/dev/mapper/control" ] && continue
            _bname="$(basename "$_dev")"
            if [ -n "$_usb_disk" ]; then
                case "$_bname" in
                    "$_usb_disk"*) continue ;;
                esac
            fi
            _candidates="$_candidates $_dev"
        done
    done

    for _dev in $_candidates; do
        _fstype="$(get_fstype "$_dev")"
        case "$_fstype" in
            crypto_LUKS)
                _luks_found="$_luks_found $_dev"
                log_msg "NOTE: Encrypted LUKS partition detected at $_dev (cannot auto-mount without passphrase)"
                continue
                ;;
            ext4|ext3|ext2|btrfs|xfs)
                ;;
            *)
                continue
                ;;
        esac

        umount "$PROBE_MNT" 2>/dev/null || true
        if mount -t "$_fstype" -o ro "$_dev" "$PROBE_MNT" 2>/dev/null; then
            _subvol=""
            _matched=0
            if is_linux_root_dir "$PROBE_MNT"; then
                _matched=1
            elif [ "$_fstype" = "btrfs" ] && is_linux_root_dir "$PROBE_MNT/@"; then
                _matched=1
                _subvol="@"
            fi
            umount "$PROBE_MNT" 2>/dev/null || true

            if [ "$_matched" = "1" ]; then
                printf '%s\n' "$_dev" > "$TARGET_DEV_FILE"
                printf '%s\n' "$_fstype" > "$TARGET_FSTYPE_FILE"
                printf '%s\n' "$_subvol" > "$TARGET_SUBVOL_FILE"
                log_msg "Detected target Linux root: $_dev (fs=$_fstype${_subvol:+, subvol=$_subvol})"
                return 0
            fi
        fi
    done

    if [ -n "$_luks_found" ]; then
        log_msg "No unencrypted Linux root found. LUKS partition(s) found:$_luks_found"
    else
        log_msg "No target Linux root partition detected."
    fi
    return 1
}

get_target_dev() {
    [ -f "$TARGET_DEV_FILE" ] && cat "$TARGET_DEV_FILE"
}

get_target_fstype() {
    [ -f "$TARGET_FSTYPE_FILE" ] && cat "$TARGET_FSTYPE_FILE"
}

get_target_subvol() {
    [ -f "$TARGET_SUBVOL_FILE" ] && cat "$TARGET_SUBVOL_FILE"
}

is_target_mounted() {
    awk -v m="$TARGET_MNT" '$2 == m { found=1 } END { exit !found }' /proc/mounts 2>/dev/null
}

is_target_mounted_rw() {
    awk -v m="$TARGET_MNT" '$2 == m && $4 ~ /(^|,)rw(,|$)/ { found=1 } END { exit !found }' /proc/mounts 2>/dev/null
}

mount_target() {
    _mode="${1:-rw}"
    _dev="$(get_target_dev)"
    _fstype="$(get_target_fstype)"
    _subvol="$(get_target_subvol)"

    if [ -z "$_dev" ] || [ ! -b "$_dev" ]; then
        detect_target_root || return 1
        _dev="$(get_target_dev)"
        _fstype="$(get_target_fstype)"
        _subvol="$(get_target_subvol)"
    fi

    if is_target_mounted; then
        if [ "$_mode" = "rw" ] && ! is_target_mounted_rw; then
            mount -o remount,rw "$TARGET_MNT" || return 1
            log_msg "Remounted $TARGET_MNT read-write ($_dev)"
        fi
        return 0
    fi

    _opts="$_mode"
    [ -n "$_subvol" ] && _opts="$_opts,subvol=$_subvol"

    mkdir -p "$TARGET_MNT"
    if mount -t "$_fstype" -o "$_opts" "$_dev" "$TARGET_MNT"; then
        log_msg "Mounted $_dev ($TARGET_MNT) mode=$_mode fs=$_fstype"
        return 0
    fi

    log_msg "ERROR: Failed to mount $_dev ($_fstype, $_opts)"
    return 1
}

unmount_target() {
    sync
    for _sub in dev/pts dev proc sys run; do
        umount "$TARGET_MNT/$_sub" 2>/dev/null || true
    done
    if is_target_mounted; then
        umount "$TARGET_MNT" 2>/dev/null || umount -l "$TARGET_MNT" 2>/dev/null || return 1
        log_msg "Unmounted $TARGET_MNT cleanly"
    fi
    sync
    return 0
}

# ==============================================================================
# Target SSD Network Config Inspector (Netplan + NetworkManager)
# Prefers configs that include a default gateway (LAN uplink) over gateway-less
# point-to-point peer links (e.g. ConnectX-7 direct cables).
# Sets: TARGET_NET_IFACE, TARGET_NET_CIDR, TARGET_NET_GW, TARGET_NET_DNS
# ==============================================================================
parse_target_network_from_root() {
    _root="$1"
    TARGET_NET_IFACE=""
    TARGET_NET_CIDR=""
    TARGET_NET_GW=""
    TARGET_NET_DNS=""

    _fb_iface=""
    _fb_cidr=""
    _fb_gw=""
    _fb_dns=""
    _fb_src=""

    # 1. Inspect Netplan YAML files (/etc/netplan/*.yaml, *.yml)
    for _f in "$_root"/etc/netplan/*.yaml "$_root"/etc/netplan/*.yml; do
        [ -f "$_f" ] || continue
        _parsed="$(awk '
            /^[[:space:]]*#/ { next }
            {
                line = $0
                sub(/#.*$/, "", line)
            }
            line ~ /addresses[[:space:]]*:[[:space:]]*\[/ {
                s = line
                while (match(s, /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+/)) {
                    ip = substr(s, RSTART, RLENGTH)
                    if (ip !~ /^127\./ && cidr == "") cidr = ip
                    s = substr(s, RSTART + RLENGTH)
                }
                next
            }
            line ~ /^[[:space:]]*nameservers[[:space:]]*:/ { in_ns = 1; in_addr = 0; next }
            line ~ /^[[:space:]]*addresses[[:space:]]*:[[:space:]]*$/ { in_addr = 1; next }
            line ~ /^[[:space:]]*routes[[:space:]]*:/ { in_ns = 0; in_addr = 0; next }
            line ~ /^[[:space:]]*gateway4[[:space:]]*:/ {
                if (match(line, /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/)) {
                    if (gw == "") gw = substr(line, RSTART, RLENGTH)
                }
                next
            }
            line ~ /^[[:space:]]*via[[:space:]]*:/ {
                if (match(line, /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/)) {
                    if (gw == "") gw = substr(line, RSTART, RLENGTH)
                }
                next
            }
            in_addr && line ~ /^[[:space:]]*-[[:space:]]*/ {
                if (in_ns) {
                    if (match(line, /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/)) {
                        if (dns == "") dns = substr(line, RSTART, RLENGTH)
                    }
                } else {
                    if (match(line, /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+/)) {
                        ip = substr(line, RSTART, RLENGTH)
                        if (ip !~ /^127\./ && cidr == "") cidr = ip
                    }
                }
                next
            }
            line ~ /^[[:space:]]*[a-zA-Z0-9_-]+[[:space:]]*:/ {
                in_addr = 0
                if (line !~ /^[[:space:]]*(addresses|search)[[:space:]]*:/) in_ns = 0
            }
            END {
                if (cidr != "") printf "CIDR=%s\nGW=%s\nDNS=%s\n", cidr, gw, dns
            }
        ' "$_f" 2>/dev/null)"
        if [ -n "$_parsed" ]; then
            _c="$(printf '%s\n' "$_parsed" | awk -F= '$1=="CIDR"{print $2}')"
            _g="$(printf '%s\n' "$_parsed" | awk -F= '$1=="GW"{print $2}')"
            _d="$(printf '%s\n' "$_parsed" | awk -F= '$1=="DNS"{print $2}')"
            if [ -n "$_g" ]; then
                TARGET_NET_IFACE=""
                TARGET_NET_CIDR="$_c"
                TARGET_NET_GW="$_g"
                TARGET_NET_DNS="$_d"
                log_msg "Found LAN Netplan config in $(basename "$_f"): IP=$TARGET_NET_CIDR GW=$TARGET_NET_GW DNS=${TARGET_NET_DNS:-none}"
                return 0
            elif [ -z "$_fb_cidr" ]; then
                _fb_cidr="$_c"; _fb_gw="$_g"; _fb_dns="$_d"; _fb_src="$(basename "$_f")"
            fi
        fi
    done

    # 2. Inspect NetworkManager system-connections
    for _f in "$_root"/etc/NetworkManager/system-connections/*; do
        [ -f "$_f" ] || continue
        _parsed="$(awk -F= '
            /^\[/ { sec = $0; next }
            sec == "[connection]" && $1 == "interface-name" { iface = $2 }
            sec == "[ipv4]" && $1 == "method" { method = $2 }
            sec == "[ipv4]" && $1 ~ /^address[0-9]+$/ {
                val = $2
                split(val, parts, ",")
                if (parts[1] ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+$/ && cidr == "") {
                    cidr = parts[1]
                    if (parts[2] ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && gw == "") gw = parts[2]
                }
            }
            sec == "[ipv4]" && $1 == "gateway" && gw == "" { gw = $2 }
            sec == "[ipv4]" && $1 == "dns" && dns == "" {
                split($2, d, ";")
                if (d[1] ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) dns = d[1]
            }
            END {
                if (cidr != "") printf "IFACE=%s\nCIDR=%s\nGW=%s\nDNS=%s\n", iface, cidr, gw, dns
            }
        ' "$_f" 2>/dev/null)"
        if [ -n "$_parsed" ]; then
            _i="$(printf '%s\n' "$_parsed" | awk -F= '$1=="IFACE"{print $2}')"
            _c="$(printf '%s\n' "$_parsed" | awk -F= '$1=="CIDR"{print $2}')"
            _g="$(printf '%s\n' "$_parsed" | awk -F= '$1=="GW"{print $2}')"
            _d="$(printf '%s\n' "$_parsed" | awk -F= '$1=="DNS"{print $2}')"
            if [ -n "$_g" ]; then
                TARGET_NET_IFACE="$_i"
                TARGET_NET_CIDR="$_c"
                TARGET_NET_GW="$_g"
                TARGET_NET_DNS="$_d"
                log_msg "Found LAN NetworkManager config in $(basename "$_f"): IFACE=${TARGET_NET_IFACE:-any} IP=$TARGET_NET_CIDR GW=$TARGET_NET_GW"
                return 0
            elif [ -z "$_fb_cidr" ]; then
                _fb_iface="$_i"; _fb_cidr="$_c"; _fb_gw="$_g"; _fb_dns="$_d"; _fb_src="$(basename "$_f")"
            fi
        fi
    done

    # Fall back to gateway-less static IP only if no routed LAN static config was found
    if [ -n "$_fb_cidr" ]; then
        TARGET_NET_IFACE="$_fb_iface"
        TARGET_NET_CIDR="$_fb_cidr"
        TARGET_NET_GW="$_fb_gw"
        TARGET_NET_DNS="$_fb_dns"
        log_msg "Found peer static config (no gateway) in $_fb_src: IP=$TARGET_NET_CIDR"
        return 0
    fi

    return 1
}

# List all non-loopback network interfaces (wired first, then others)
list_all_net_ifaces() {
    for _p in /sys/class/net/*; do
        [ -d "$_p" ] || continue
        _if="$(basename "$_p")"
        [ "$_if" = "lo" ] && continue
        case "$_if" in
            docker*|br-*|veth*|virbr*|tun*|tap*) continue ;;
        esac
        printf '%s\n' "$_if"
    done
}

# Print a compact numbered list of interfaces (fits <58 cols)
print_iface_table() {
    _idx=0
    for _if in $(list_all_net_ifaces); do
        _idx=$((_idx + 1))
        _oper="$(cat "/sys/class/net/$_if/operstate" 2>/dev/null || echo "?")"
        _car="$(cat "/sys/class/net/$_if/carrier" 2>/dev/null || echo "0")"
        [ "$_car" = "1" ] && _link="UP" || _link="DOWN"
        _mac="$(cat "/sys/class/net/$_if/address" 2>/dev/null || echo "?")"
        _ip="$(ip -4 addr show dev "$_if" 2>/dev/null | awk '/inet /{print $2; exit}')"
        [ -z "$_ip" ] && _ip="-"
        printf '  [%d] %-8s %-4s %-17s %s\n' "$_idx" "$_if" "$_link" "$_mac" "$_ip"
    done
    [ "$_idx" -eq 0 ] && echo "  (no network interfaces found)"
}

# Resolve user selection (index number or interface name) to interface name
resolve_iface_choice() {
    _sel="$1"
    [ -n "$_sel" ] || return 1
    if [ -d "/sys/class/net/$_sel" ]; then
        printf '%s\n' "$_sel"
        return 0
    fi
    case "$_sel" in
        *[!0-9]*) return 1 ;;
    esac
    _i=0
    for _if in $(list_all_net_ifaces); do
        _i=$((_i + 1))
        if [ "$_i" = "$_sel" ]; then
            printf '%s\n' "$_if"
            return 0
        fi
    done
    return 1
}

# Configure a specific interface with DHCP (interactive friendly)
configure_iface_dhcp() {
    _iface="$1"
    [ -n "$_iface" ] && [ -d "/sys/class/net/$_iface" ] || return 1

    log_msg "Running DHCP on $_iface..."
    ip link set "$_iface" up 2>/dev/null || true
    # Release any prior dhcpcd instance on this interface and flush stale IP
    dhcpcd -k "$_iface" >/dev/null 2>&1 || true
    ip -4 addr flush dev "$_iface" 2>/dev/null || true

    if command -v dhcpcd >/dev/null 2>&1; then
        dhcpcd -4 -t 15 --noarp "$_iface" 2>&1 | while IFS= read -r _line; do
            printf '  %s\n' "$_line"
        done
    else
        udhcpc -i "$_iface" -n -q 2>&1 || true
    fi

    _got="$(ip -4 addr show dev "$_iface" 2>/dev/null | awk '/inet /{print $2; exit}')"
    if [ -n "$_got" ]; then
        log_msg "DHCP configured $_iface -> $_got"
        return 0
    fi
    log_msg "WARNING: No DHCP lease received on $_iface"
    return 1
}

# Configure a specific interface with manual static IP/GW/DNS
configure_iface_static() {
    _iface="$1"
    _cidr="$2"
    _gw="$3"
    _dns="$4"

    [ -n "$_iface" ] && [ -d "/sys/class/net/$_iface" ] || return 1
    [ -n "$_cidr" ] || return 1
    # Auto-append /24 if user omitted prefix length
    case "$_cidr" in
        */*) ;;
        *) _cidr="${_cidr}/24" ;;
    esac

    dhcpcd -k "$_iface" >/dev/null 2>&1 || true
    ip link set "$_iface" up 2>/dev/null || true
    ip -4 addr flush dev "$_iface" 2>/dev/null || true
    ip addr add "$_cidr" dev "$_iface" || return 1
    if [ -n "$_gw" ]; then
        ip route replace default via "$_gw" dev "$_iface" 2>/dev/null || \
            ip route add default via "$_gw" dev "$_iface" 2>/dev/null || true
    fi
    if [ -n "$_dns" ]; then
        printf 'nameserver %s\n' "$_dns" > /etc/resolv.conf
    fi
    log_msg "Static config on $_iface: IP=$_cidr GW=${_gw:-none} DNS=${_dns:-none}"
    return 0
}

# List physical non-USB disks (for blank-disk Alpine install)
list_install_target_disks() {
    _usb_disk="$(get_usb_parent_disk 2>/dev/null || true)"
    for _p in /sys/block/*; do
        [ -d "$_p" ] || continue
        _d="$(basename "$_p")"
        case "$_d" in
            loop*|ram*|dm-*|sr*|fd*|zram*) continue ;;
        esac
        [ -n "$_usb_disk" ] && [ "$_d" = "$_usb_disk" ] && continue
        _sectors="$(cat "$_p/size" 2>/dev/null || echo 0)"
        [ "$_sectors" -gt 0 ] 2>/dev/null || continue
        _gb=$(( _sectors / 2097152 ))
        _model="$(cat "$_p/device/model" 2>/dev/null | tr -s ' ' | sed 's/^ //;s/ $//' || true)"
        printf '/dev/%s (%s GB%s)\n' "$_d" "$_gb" "${_model:+ - $_model}"
    done
}

# List wired Ethernet interfaces
list_wired_ifaces() {
    for _p in /sys/class/net/*; do
        [ -d "$_p" ] || continue
        _if="$(basename "$_p")"
        [ "$_if" = "lo" ] && continue
        [ -d "$_p/wireless" ] && continue
        case "$_if" in
            wl*|docker*|br-*|veth*|virbr*|tailscale*|wg*|tun*|tap*) continue ;;
        esac
        printf '%s\n' "$_if"
    done
}

# Pick best wired interface (matching preferred name, or link carrier=1, or first wired)
pick_wired_iface() {
    _pref="$1"
    if [ -n "$_pref" ] && [ -d "/sys/class/net/$_pref" ]; then
        printf '%s\n' "$_pref"
        return 0
    fi
    for _if in $(list_wired_ifaces); do
        if [ "$(cat "/sys/class/net/$_if/carrier" 2>/dev/null || echo 0)" = "1" ]; then
            printf '%s\n' "$_if"
            return 0
        fi
    done
    list_wired_ifaces | head -n 1
}

# BusyBox-compatible helper to list non-loopback IPv4 addresses (iface:cidr)
get_live_ipv4_summary() {
    ip -4 addr show 2>/dev/null | awk '
        /^[0-9]+:/ {
            iface = $2
            sub(/:$/, "", iface)
            sub(/@.*/, "", iface)
        }
        /^[[:space:]]*inet / {
            ip = $2
            if (iface != "lo" && ip !~ /^127\./) {
                printf "%s:%s ", iface, ip
            }
        }
    ' | sed 's/ $//'
}

has_live_ipv4() {
    [ -n "$(get_live_ipv4_summary)" ]
}

apply_static_ip() {
    _iface="$1"
    _cidr="$2"
    _gw="$3"
    _dns="$4"

    [ -n "$_iface" ] && [ -n "$_cidr" ] || return 1
    ip link set "$_iface" up 2>/dev/null || true
    ip addr replace "$_cidr" dev "$_iface" 2>/dev/null || ip addr add "$_cidr" dev "$_iface" 2>/dev/null || return 1
    if [ -n "$_gw" ]; then
        ip route replace default via "$_gw" dev "$_iface" 2>/dev/null || true
    fi
    if [ -n "$_dns" ]; then
        printf 'nameserver %s\n' "$_dns" >> /etc/resolv.conf
    fi
    log_msg "Applied static IP $_cidr (gw=${_gw:-none}) on live interface $_iface"
    return 0
}

# Configure live Alpine networking:
# 1. Bring up all wired NICs
# 2. Apply manual override if set in recovery.conf
# 3. Try DHCP via dhcpcd
# 4. If DHCP fails (or FORCE_TARGET_STATIC_IP=1), peek RO at target SSD netplan/NM
setup_live_network() {
    ip link set lo up 2>/dev/null || true
    _ifaces="$(list_wired_ifaces)"
    if [ -z "$_ifaces" ]; then
        log_msg "WARNING: No wired Ethernet interfaces detected yet."
        return 1
    fi

    for _if in $_ifaces; do
        ip link set "$_if" up 2>/dev/null || true
    done
    sleep 2

    # Manual override from recovery.conf
    if [ -n "$LIVE_STATIC_IP" ]; then
        _best="$(pick_wired_iface "")"
        apply_static_ip "$_best" "$LIVE_STATIC_IP" "$LIVE_STATIC_GW" "$LIVE_STATIC_DNS"
        return 0
    fi

    # Start DHCP client in background across wired interfaces
    if command -v dhcpcd >/dev/null 2>&1; then
        dhcpcd -b -4 --noarp 2>/dev/null || true
        _w=0
        while [ "$_w" -lt 8 ]; do
            if has_live_ipv4; then
                log_msg "Acquired IPv4 via DHCP: $(get_live_ipv4_summary)"
                break
            fi
            sleep 1
            _w=$((_w + 1))
        done
    fi

    # Peek at target SSD network config (RO) if no DHCP or forced
    if [ "${IMPORT_TARGET_NET:-1}" = "1" ]; then
        if ! has_live_ipv4 || [ "${FORCE_TARGET_STATIC_IP:-0}" = "1" ]; then
            _was_mounted=0
            is_target_mounted && _was_mounted=1
            if [ "$_was_mounted" = "1" ] || mount_target ro; then
                if parse_target_network_from_root "$TARGET_MNT"; then
                    _best="$(pick_wired_iface "$TARGET_NET_IFACE")"
                    apply_static_ip "$_best" "$TARGET_NET_CIDR" "$TARGET_NET_GW" "$TARGET_NET_DNS" || true
                else
                    log_msg "No static IP found in target SSD Netplan/NetworkManager configs."
                fi
                if [ "$_was_mounted" = "0" ]; then
                    unmount_target
                fi
            fi
        fi
    fi

    if has_live_ipv4; then
        log_msg "Live IPv4 addresses: $(get_live_ipv4_summary)"
        return 0
    fi

    log_msg "WARNING: Live Alpine has no global IPv4 address (console menu still works locally)."
    return 1
}

# Configure and start live Alpine SSH server
setup_live_sshd() {
    [ "${LIVE_SSH_ENABLE:-1}" = "1" ] || {
        log_msg "Live SSH disabled by recovery.conf (LIVE_SSH_ENABLE=0)"
        return 0
    }

    # Install authorized_keys from USB for live root
    if find_usb_media && [ -f "$USB_MNT/dgx-recovery/authorized_keys" ]; then
        _keys="$(tr -d '\r' < "$USB_MNT/dgx-recovery/authorized_keys" | grep -vE '^[[:space:]]*(#|$)' || true)"
        if [ -n "$_keys" ]; then
            mkdir -p /root/.ssh
            chmod 700 /root/.ssh
            printf '%s\n' "$_keys" > /root/.ssh/authorized_keys
            chmod 600 /root/.ssh/authorized_keys
            log_msg "Loaded SSH authorized_keys from USB for live root"
        fi
    fi

    # Set live root password (or lock password auth if blank)
    if [ -n "$LIVE_SSH_PASSWORD" ]; then
        printf 'root:%s\n' "$LIVE_SSH_PASSWORD" | chpasswd 2>/dev/null || true
    else
        _cfg="/etc/ssh/sshd_config.d/00-dgx-recovery.conf"
        if [ -f "$_cfg" ]; then
            sed -e 's/^PasswordAuthentication.*/PasswordAuthentication no/' \
                -e 's/^KbdInteractiveAuthentication.*/KbdInteractiveAuthentication no/' \
                "$_cfg" > "${_cfg}.new" && mv "${_cfg}.new" "$_cfg"
        fi
    fi

    ssh-keygen -A >/dev/null 2>&1 || true
    if command -v rc-service >/dev/null 2>&1; then
        rc-service sshd restart >/dev/null 2>&1 || rc-service sshd start >/dev/null 2>&1 || /usr/sbin/sshd
    else
        /usr/sbin/sshd
    fi
    log_msg "Live Alpine sshd started."
}

# ==============================================================================
# Target SSD Operations (require mount_target rw)
# ==============================================================================

# Reset a target user's password in /mnt/target/etc/shadow using SHA-512 crypt
# Also clears account lock flags (!) and pam_faillock lockout counters.
reset_target_password() {
    _user="$1"
    _pass="$2"

    [ -n "$_user" ] && [ -n "$_pass" ] || {
        log_msg "ERROR: reset_target_password requires username and non-empty password"
        return 1
    }

    mount_target rw || return 1

    if ! grep -q "^${_user}:" "$TARGET_MNT/etc/passwd"; then
        log_msg "ERROR: User '$_user' does not exist in $TARGET_MNT/etc/passwd"
        return 1
    fi

    if [ ! -f "$TARGET_MNT/etc/shadow" ]; then
        log_msg "ERROR: $TARGET_MNT/etc/shadow not found"
        return 1
    fi

    _hash="$(printf '%s\n' "$_pass" | openssl passwd -6 -stdin 2>/dev/null)"
    if [ -z "$_hash" ]; then
        log_msg "ERROR: openssl failed to generate SHA-512 password hash"
        return 1
    fi

    _ts="$(date -u '+%Y%m%d-%H%M%S' 2>/dev/null || echo 'bak')"
    _days=$(( $(date +%s 2>/dev/null || echo 20800) / 86400 ))

    # Backup original shadow preserving ownership & mode
    cp -p "$TARGET_MNT/etc/shadow" "$TARGET_MNT/etc/shadow.bak.${_ts}" || return 1
    cp -p "$TARGET_MNT/etc/shadow" "$TARGET_MNT/etc/shadow.new" || return 1

    NEW_HASH="$_hash" awk -F: -v OFS=: -v u="$_user" -v d="$_days" '
        $1 == u {
            $2 = ENVIRON["NEW_HASH"]
            $3 = d
            found = 1
        }
        { print }
        END { if (!found) exit 2 }
    ' "$TARGET_MNT/etc/shadow" > "$TARGET_MNT/etc/shadow.new"
    _rc=$?

    if [ "$_rc" -ne 0 ]; then
        rm -f "$TARGET_MNT/etc/shadow.new"
        log_msg "ERROR: Failed to update shadow entry for '$_user' (rc=$_rc)"
        return 1
    fi

    mv "$TARGET_MNT/etc/shadow.new" "$TARGET_MNT/etc/shadow" || return 1

    # Clear any pam_faillock lockouts
    rm -f "$TARGET_MNT/var/run/faillock/$_user" "$TARGET_MNT/var/lib/faillock/$_user" 2>/dev/null || true
    sync

    log_msg "SUCCESS: Password reset & account unlocked for '$_user' (backup: /etc/shadow.bak.${_ts})"
    return 0
}

# Disable UFW and repair/enable OpenSSH on the target DGX OS SSD
fix_target_ssh_and_ufw() {
    mount_target rw || return 1
    _ts="$(date -u '+%Y%m%d-%H%M%S' 2>/dev/null || echo 'bak')"

    # 1. Disable UFW cleanly
    if [ -f "$TARGET_MNT/etc/ufw/ufw.conf" ]; then
        cp -p "$TARGET_MNT/etc/ufw/ufw.conf" "$TARGET_MNT/etc/ufw/ufw.conf.bak.${_ts}" 2>/dev/null || true
        if grep -q '^ENABLED=' "$TARGET_MNT/etc/ufw/ufw.conf"; then
            cp -p "$TARGET_MNT/etc/ufw/ufw.conf" "$TARGET_MNT/etc/ufw/ufw.conf.new"
            sed 's/^ENABLED=.*/ENABLED=no/' "$TARGET_MNT/etc/ufw/ufw.conf" > "$TARGET_MNT/etc/ufw/ufw.conf.new"
            mv "$TARGET_MNT/etc/ufw/ufw.conf.new" "$TARGET_MNT/etc/ufw/ufw.conf"
        else
            printf '\nENABLED=no\n' >> "$TARGET_MNT/etc/ufw/ufw.conf"
        fi
        log_msg "Target UFW disabled in /etc/ufw/ufw.conf (backup: ufw.conf.bak.${_ts})"
    else
        log_msg "Target /etc/ufw/ufw.conf not present (UFW may not be installed)"
    fi

    if [ -L "$TARGET_MNT/etc/systemd/system/multi-user.target.wants/ufw.service" ]; then
        rm -f "$TARGET_MNT/etc/systemd/system/multi-user.target.wants/ufw.service"
        log_msg "Removed systemd enable symlink for ufw.service"
    fi

    # 2. Unmask & enable ssh.service (and disable ssh.socket so sshd always listens on boot)
    for _mask in ssh.service sshd.service ssh.socket; do
        if [ -L "$TARGET_MNT/etc/systemd/system/$_mask" ]; then
            _dest="$(readlink "$TARGET_MNT/etc/systemd/system/$_mask" 2>/dev/null || true)"
            if [ "$_dest" = "/dev/null" ]; then
                rm -f "$TARGET_MNT/etc/systemd/system/$_mask"
                log_msg "Unmasked target $_mask"
            fi
        fi
    done

    _ssh_unit=""
    if [ -f "$TARGET_MNT/usr/lib/systemd/system/ssh.service" ]; then
        _ssh_unit="/usr/lib/systemd/system/ssh.service"
    elif [ -f "$TARGET_MNT/lib/systemd/system/ssh.service" ]; then
        _ssh_unit="/lib/systemd/system/ssh.service"
    elif [ -f "$TARGET_MNT/usr/lib/systemd/system/sshd.service" ]; then
        _ssh_unit="/usr/lib/systemd/system/sshd.service"
    fi

    if [ -n "$_ssh_unit" ]; then
        mkdir -p "$TARGET_MNT/etc/systemd/system/multi-user.target.wants"
        ln -sf "$_ssh_unit" "$TARGET_MNT/etc/systemd/system/multi-user.target.wants/ssh.service"
        ln -sf "$_ssh_unit" "$TARGET_MNT/etc/systemd/system/sshd.service"
        # Prevent Ubuntu 24.04 ssh.socket conflict with direct ssh.service activation
        rm -f "$TARGET_MNT/etc/systemd/system/sockets.target.wants/ssh.socket" 2>/dev/null || true
        log_msg "Enabled target ssh.service -> $_ssh_unit (disabled ssh.socket conflict)"
    else
        log_msg "WARNING: Target ssh.service unit file not found (is openssh-server installed on target?)"
    fi

    # 3. Drop in first-match-wins sshd_config.d override so password & pubkey auth work
    if [ -d "$TARGET_MNT/etc/ssh" ]; then
        mkdir -p "$TARGET_MNT/etc/ssh/sshd_config.d"
        cat <<'EOF' > "$TARGET_MNT/etc/ssh/sshd_config.d/00-dgx-recovery.conf"
# Added by DGX Spark Alpine Recovery USB
# 00- prefix ensures first-match-wins precedence over cloud-init/vendor defaults.
PubkeyAuthentication yes
PasswordAuthentication yes
KbdInteractiveAuthentication yes
EOF
        chmod 644 "$TARGET_MNT/etc/ssh/sshd_config.d/00-dgx-recovery.conf"
        log_msg "Wrote /etc/ssh/sshd_config.d/00-dgx-recovery.conf on target"

        # Ensure Include directive exists in main sshd_config
        if [ -f "$TARGET_MNT/etc/ssh/sshd_config" ] && ! grep -q 'sshd_config\.d' "$TARGET_MNT/etc/ssh/sshd_config"; then
            cp -p "$TARGET_MNT/etc/ssh/sshd_config" "$TARGET_MNT/etc/ssh/sshd_config.bak.${_ts}"
            _tmp="$TARGET_MNT/etc/ssh/sshd_config.new"
            {
                printf 'Include /etc/ssh/sshd_config.d/*.conf\n'
                cat "$TARGET_MNT/etc/ssh/sshd_config"
            } > "$_tmp"
            mv "$_tmp" "$TARGET_MNT/etc/ssh/sshd_config"
            log_msg "Prepended Include /etc/ssh/sshd_config.d/*.conf to target sshd_config"
        fi

        # Generate host keys if missing
        if ! ls "$TARGET_MNT"/etc/ssh/ssh_host_*_key >/dev/null 2>&1; then
            ssh-keygen -A -f "$TARGET_MNT" >/dev/null 2>&1 || true
            log_msg "Generated missing SSH host keys on target"
        fi
    fi

    sync
    log_msg "SUCCESS: Target SSH enabled & UFW disabled."
    return 0
}

# Install SSH public keys from USB /dgx-recovery/authorized_keys into a target user's ~/.ssh/authorized_keys
install_usb_ssh_keys_to_target() {
    _user="${1:-user1}"
    find_usb_media || {
        log_msg "ERROR: USB drive not found"
        return 1
    }

    _src="$USB_MNT/dgx-recovery/authorized_keys"
    if [ ! -f "$_src" ]; then
        log_msg "ERROR: $_src not found on USB"
        return 1
    fi

    _keys="$(tr -d '\r' < "$_src" | grep -vE '^[[:space:]]*(#|$)' || true)"
    if [ -z "$_keys" ]; then
        log_msg "WARNING: No SSH public keys found in $_src (only comments/blank lines)"
        return 1
    fi

    mount_target rw || return 1

    _pwline="$(grep "^${_user}:" "$TARGET_MNT/etc/passwd" | head -n 1)"
    if [ -z "$_pwline" ]; then
        log_msg "ERROR: User '$_user' not found in $TARGET_MNT/etc/passwd"
        return 1
    fi

    _uid="$(printf '%s\n' "$_pwline" | cut -d: -f3)"
    _gid="$(printf '%s\n' "$_pwline" | cut -d: -f4)"
    _home="$(printf '%s\n' "$_pwline" | cut -d: -f6)"

    _sshdir="$TARGET_MNT$_home/.ssh"
    _authfile="$_sshdir/authorized_keys"
    mkdir -p "$_sshdir"
    touch "$_authfile"

    _added=0
    printf '%s\n' "$_keys" | while IFS= read -r _k; do
        [ -n "$_k" ] || continue
        if ! grep -Fqx "$_k" "$_authfile" 2>/dev/null; then
            printf '%s\n' "$_k" >> "$_authfile"
        fi
    done

    chown -R "${_uid}:${_gid}" "$_sshdir"
    chmod 700 "$_sshdir"
    chmod 600 "$_authfile"
    sync

    log_msg "SUCCESS: Installed USB SSH public key(s) into target $_home/.ssh/authorized_keys (uid=$_uid gid=$_gid)"
    return 0
}

show_target_diagnostics() {
    echo "=== SYSTEM & ARCH ==="
    uname -srm
    echo "=== BLOCK DEVICES ==="
    blkid 2>/dev/null || true
    echo "=== NETWORK INTERFACES ==="
    print_iface_table
    echo "=== ROUTES ==="
    ip route show 2>/dev/null || true
    if is_target_mounted; then
        echo "=== TARGET OS ($TARGET_MNT) ==="
        if [ -f "$TARGET_MNT/etc/os-release" ]; then
            grep -E '^(PRETTY_NAME|VERSION)=' "$TARGET_MNT/etc/os-release" || true
        fi
        echo "--- Users ---"
        awk -F: '$1 == "root" || ($3 >= 1000 && $3 < 65000) { printf "  %-14s uid=%-5s %s\n", $1, $3, $6 }' "$TARGET_MNT/etc/passwd" 2>/dev/null || true
        echo "--- UFW ---"
        if [ -f "$TARGET_MNT/etc/ufw/ufw.conf" ]; then
            grep -E '^ENABLED=' "$TARGET_MNT/etc/ufw/ufw.conf" || true
        else
            echo "  (ufw.conf not found)"
        fi
        echo "--- Target Net Configs ---"
        ls -1 "$TARGET_MNT"/etc/netplan/* "$TARGET_MNT"/etc/NetworkManager/system-connections/* 2>/dev/null || echo "  (none)"
    else
        echo "Target SSD: not mounted (blank disk? See [8])"
    fi
}
