#!/system/bin/sh
# Run by the root manager when the module is removed (usually during boot).
MODDIR="${0%/*}"
DATA=/data/adb/unbound
UNBOUND_MODDIR="$MODDIR"; UNBOUND_DATA="$DATA"
. "$MODDIR/lib/common.sh"
. "$MODDIR/lib/login.sh"

sh "$MODDIR/ctl.sh" stop >/dev/null 2>&1

# Private DNS, and where sign-in pages open (login.sh), can only be restored
# once Android has started.
tab="$(sed -n 's/^LOGIN_TAB_OFF=//p' "$DATA/settings.conf" 2>/dev/null | tail -n 1)"
mode="$(sed -n 's/^PRIVATE_DNS_SAVED=//p' "$DATA/settings.conf" 2>/dev/null | tail -n 1)"
spec="$(sed -n 's/^PRIVATE_DNS_SAVED_SPEC=//p' "$DATA/settings.conf" 2>/dev/null | tail -n 1)"
# var/ belongs to Unbound's user, and run/anchor (if a trust anchor check
# left it) to the download user: they are emptied with those users' rights
# first, so root's rm -rf only walks folders nobody else can change. If one
# cannot be emptied, the data stays rather than risk it.
if remove_owned "$VAR" "$UB_UID" && remove_owned "$RUN/anchor" "$DL_UID"; then
    rm -rf "$DATA"
fi

if [ -n "$mode" ]; then
    (
        until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 5; done
        [ -n "$spec" ] && settings put global private_dns_specifier "$spec"
        if [ "$mode" = null ]; then
            settings delete global private_dns_mode
        else
            settings put global private_dns_mode "$mode"
        fi
    ) >/dev/null 2>&1 &
fi
if [ -n "$tab" ]; then
    (
        until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 5; done
        n=0
        until logintab_drop || [ "$n" -ge 12 ]; do sleep 5; n=$((n + 1)); done
    ) >/dev/null 2>&1 &
fi
