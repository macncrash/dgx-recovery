# Auto-launch DGX Recovery Menu on interactive tty1 or SSH logins.
# Set DGX_NO_MENU=1 or switch to tty2 (Alt+F2) for a direct root shell.

case "$-" in
    *i*) ;;
    *) return 0 ;;
esac

[ "${DGX_NO_MENU:-0}" = "1" ] && return 0
[ "$(id -u 2>/dev/null)" = "0" ] || return 0
[ -x /usr/local/sbin/dgx-recovery-menu ] || return 0

_tty="$(tty 2>/dev/null || true)"
case "$_tty" in
    /dev/tty1|/dev/pts/*|/dev/ttyAMA*|/dev/ttyS*)
        # Avoid recursion if menu drops user to a subshell
        if [ "${DGX_IN_MENU_SHELL:-0}" != "1" ]; then
            /usr/local/sbin/dgx-recovery-menu
        fi
        ;;
esac
unset _tty
