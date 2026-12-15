#!/system/bin/sh
# procs.sh: the module's processes on the device, one a line:
#   PID STATE ppid=PPID cpu=TICKS wchan=WHERE ign=SIGIGN blk=SIGBLK cgt=SIGCGT | ARGS
# (cpu: user + system time in clock ticks). Pushed and run by smoke.sh.
for p in /proc/[0-9]*; do
    c="$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null)"
    case "$c" in *unbound-dns*|*"unbound -d"*) ;; *) continue ;; esac
    s="$(cat "$p/stat" 2>/dev/null)" || continue
    s="${s##*) }"           # the fields after "(name) ": state, ppid, ...
    # shellcheck disable=SC2086
    set -- $s
    printf '%s %s ppid=%s cpu=%s wchan=%s ign=%s blk=%s cgt=%s | %s\n' "${p#/proc/}" "$1" "$2" "$(( ${12} + ${13} ))" \
        "$(cat "$p/wchan" 2>/dev/null)" "$(sed -n 's/^SigIgn:[[:space:]]*//p' "$p/status")" \
        "$(sed -n 's/^SigBlk:[[:space:]]*//p' "$p/status")" "$(sed -n 's/^SigCgt:[[:space:]]*//p' "$p/status")" "$c"
done
