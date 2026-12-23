#!/system/bin/sh
# Run by inotifyd as "notify.sh EVENTS DIR FILE" for each file created in the
# module folder, and as "notify.sh EVENTS FILE" when ip_forward was written.
# Wakes the supervisor at once when the manager disables or removes the
# module, and when a hotspot starts or ends.
case "$2/${3:-}" in
    */ip_forward/|*/disable|*/remove)
        . "${0%/*}/common.sh"
        wake_daemon ;;
esac
exit 0
