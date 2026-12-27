#!/system/bin/sh
# procs.sh: the module's processes on the device, one a line:
#   PID STATE ppid=PPID cpu=TICKS wchan=WHERE ign=SIGIGN blk=SIGBLK cgt=SIGCGT | ARGS
# (cpu: user + system time in clock ticks). Pushed and run by smoke.sh.
signals() { sed -n "s/^$1:[[:space:]]*//p" "$process/status"; }
for process in /proc/[0-9]*; do
    args="$(tr '\0' ' ' < "$process/cmdline" 2>/dev/null)"
    case "$args" in *unbound-dns*|*"unbound -d"*) ;; *) continue ;; esac
    stat="$(cat "$process/stat" 2>/dev/null)" || continue
    # The fields after "(name) ": state, parent, ...; 12 and 13 are the times.
    # shellcheck disable=SC2086
    set -- ${stat##*) }
    printf '%s %s ppid=%s cpu=%s wchan=%s ign=%s blk=%s cgt=%s | %s\n' "${process#/proc/}" "$1" "$2" \
        "$(( ${12} + ${13} ))" "$(cat "$process/wchan" 2>/dev/null)" \
        "$(signals SigIgn)" "$(signals SigBlk)" "$(signals SigCgt)" "$args"
done
