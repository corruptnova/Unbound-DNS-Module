#!/system/bin/sh
# Run by inotifyd as "notify.sh EVENTS DIR FILE" for each file created in the
# module folder, and as "notify.sh EVENTS FILE" when ip_forward or rt_tables
# was written (watch_start in daemon.sh). Wakes the supervisor at once when
# the manager disables or removes the module, when a hotspot starts or ends,
# and when a network comes up or goes, if a DNS server may be on it, or it may be
# one that is remembered (hidename.sh).
case "$2/${3:-}" in
    */ip_forward/|*/disable|*/remove)
        . "${0%/*}/common.sh"
        wake_daemon ;;
    */rt_tables/)
        . "${0%/*}/common.sh"
        [ -s "$RUN/localnet.servers" ] && true > "$RUN/localnet.look"
        [ -s "$DATA/hidename.known" ] && true > "$RUN/hidename.look"
        if [ -e "$RUN/localnet.look" ] || [ -e "$RUN/hidename.look" ]; then wake_daemon; fi ;;
esac
exit 0
