# Paths, logging, settings and validation shared by every module script.
# shellcheck shell=sh

MODDIR="${UNBOUND_MODDIR:-/data/adb/modules/unbound-dns}"
DATA="${UNBOUND_DATA:-/data/adb/unbound}"
APPDATA="${UNBOUND_APPDATA:-/data/data}"
USERDATA="${UNBOUND_USERDATA:-/data/user}"      # every user's apps: USERDATA/N/PKG
# Their device-encrypted folders, there before the first unlock (the names
# above are encrypted until then): USERDE/N/PKG.
USERDE="${UNBOUND_USERDE:-/data/user_de}"
BIN="$MODDIR/bin"
LIB_DIR="$MODDIR/lib"

VAR="$DATA/var"            # the only folder the Unbound user can write: root.key
RUN="$DATA/run"            # root-only runtime state: pids, locks, flags, control socket
LOGDIR="$DATA/log"         # root-only: module.log, unbound.log, blocked (names looked up)
LISTS="$DATA/lists"
CACHE="$LISTS/cache"
LOCAL_LISTS="$LISTS/local"
SOURCES="$LISTS/sources.list"
ALLOW="$LISTS/allow.list"
OWN_BLOCK="$LISTS/block.list"
APPS="$LISTS/apps.list"    # apps left out of the blocking, a package a line
SETTINGS="$DATA/settings.conf"
CONF="$DATA/unbound.conf"
TEST_CONF="$DATA/test.conf"
CTRL_CONF="$DATA/control.conf"
BLOCK_CONF="$DATA/blocklist.conf"
BLOCK_COUNT="$DATA/blocklist.count"
BLOCK_GOOD="$RUN/blocklist.good"   # the last blocklist Unbound loaded (lists.sh)
MODLOG="$LOGDIR/module.log"
UBLOG="$LOGDIR/unbound.log"

UB_UID=3003                # "inet": network access on paranoid-network kernels
DL_UID=9999                # "nobody": list downloads (curl) run as this user
UB_PORT=5335
HOT_PORT=5339              # Unbound's second port, for hotspot devices (hotspot.sh)
TEST_PORT=5336             # the test Unbound of the network DNS fallback (fallback.sh)
TAB="$(printf '\t')"
NL='
'

now() { date +%s; }

log() {
    [ -d "$LOGDIR" ] || return 0
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$MODLOG" 2>/dev/null
}

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# setting_var KEY [DEFAULT]: the value in $_sv (the last line for KEY wins;
# empty is DEFAULT). Starts no process (for the supervisor's quiet path).
setting_var() {
    _sv=""
    if [ -f "$SETTINGS" ]; then
        while IFS= read -r _sline || [ -n "$_sline" ]; do
            case "$_sline" in "$1="*) _sv="${_sline#*=}" ;; esac
        done < "$SETTINGS"
    fi
    [ -n "$_sv" ] || _sv="${2:-}"
}

# setting_get KEY [DEFAULT]: the same, printed.
setting_get() { setting_var "$@"; printf '%s' "$_sv"; }

# setting_set KEY VALUE   (empty VALUE removes the key). Under the settings
# lock, so two writers at once cannot lose one's change. After 10 s it writes
# anyway, as it did before the lock: the supervisor writes settings too, and
# must not stop over one. Nothing else takes this lock, so no lock order.
setting_set() {
    case "$1" in *[!A-Z0-9_]*|'') die "bad setting key" ;; esac
    case "$2" in *[!A-Za-z0-9._:/@,+-]*) die "bad setting value" ;; esac
    _ssl=0; lock_wait settings 10 && _ssl=1
    _tmp="$SETTINGS.tmp.$$"
    { [ -f "$SETTINGS" ] && grep -v "^$1=" "$SETTINGS"; [ -n "$2" ] && printf '%s=%s\n' "$1" "$2"; } > "$_tmp"
    mv -f "$_tmp" "$SETTINGS"
    [ "$_ssl" = 0 ] || unlock settings
    return 0
}

# --- validation (never trust what the WebUI sends) ---------------------------

no_newline() { case "$1" in *"$NL"*) return 1 ;; esac; return 0; }

valid_url() {
    no_newline "$1" || return 1
    [ "${#1}" -le 2048 ] || return 1
    printf '%s\n' "$1" | grep -Eq '^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~%/?=&+,@:-]*)?$'
}

valid_name() {
    no_newline "$1" || return 1
    printf '%s\n' "$1" | grep -Eq '^[A-Za-z0-9 ._()+-]{1,48}$'
}

# valid_package NAME: an Android package name (com.example.app): a letter
# first and a dot, so never a path. Builtins only.
valid_package() {
    case "$1" in
        ''|[!A-Za-z]*|*[!A-Za-z0-9._]*) return 1 ;;
        *.*) [ "${#1}" -le 255 ] ;;
        *) return 1 ;;
    esac
}

valid_id() { printf '%s\n' "$1" | grep -Eq '^[0-9a-f]{12}$' && no_newline "$1"; }

# normalise_domain IN -> prints the canonical lowercase name, or fails.
# Uses the blocklist parser so the WebUI and lists agree on what is valid.
normalise_domain() {
    no_newline "$1" || return 1
    # "*.example.com" means the same as "example.com" (subdomains are always
    # included); any other "*" is a pattern Unbound cannot match.
    _in="${1#\*.}"
    case "$_in" in *[!A-Za-z0-9._-]*) return 1 ;; esac
    _d="$(printf '%s\n' "$_in" | LC_ALL=C awk -v bom= -f "$LIB_DIR/blocklist.awk")"
    case "$_d" in "B "*) printf '%s' "${_d#B }" ;; *) return 1 ;; esac
}

json_esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\000-\037'; }

# json_lines FILE: the file's non-empty lines as a JSON array of strings.
json_lines() {
    printf '['
    _jf=1
    [ -f "$1" ] && while read -r _jl; do
        [ -n "$_jl" ] || continue
        [ $_jf = 1 ] || printf ','
        _jf=0
        printf '"%s"' "$(json_esc "$_jl")"
    done < "$1"
    printf ']'
}

json_bool() { if [ "$1" = 1 ] || [ "$1" = true ]; then printf true; else printf false; fi; }

# has_room DIR: there is still room for the small files a change writes, so
# what was written to DIR's storage just before is whole too.
has_room() {
    dd if=/dev/zero of="$1/room" bs=65536 count=1 2>/dev/null; _hr=$?
    rm -f "$1/room"
    return "$_hr"
}

# loopback6: the phone has ::1. Not with IPv6 switched off by sysctl, though
# the kernel has it.
loopback6() { grep -Eq '^0{31}1 .* lo$' "${UNBOUND_IF_INET6:-/proc/net/if_inet6}" 2>/dev/null; }

# line_edit FILE add|remove LINE: a sorted list with LINE, or without it. With
# the storage full it fails, and the list is as it was.
line_edit() {
    if [ "$2" = add ]; then { cat "$1" 2>/dev/null; printf '%s\n' "$3"; } | LC_ALL=C sort -u > "$1.tmp"
    else grep -vxF -- "$3" "$1" > "$1.tmp"; fi 2>/dev/null
    if has_room "${1%/*}" && mv -f "$1.tmp" "$1"; then return 0; fi
    rm -f "$1.tmp"
    return 1
}

# json_num VALUE: digits or 0; no leading zeros, which JSON does not have.
json_num() {
    case "$1" in
        ''|*[!0-9]*) printf 0 ;;
        0?*) _jn="${1#"${1%%[1-9]*}"}"; printf '%s' "${_jn:-0}" ;;
        *) printf '%s' "$1" ;;
    esac
}

# --- processes ---------------------------------------------------------------

# alive PID [NAME]: process exists, is not a zombie, and (optionally) its
# command line contains NAME.
alive() {
    [ -n "$1" ] && [ -d "/proc/$1" ] || return 1
    grep -q '^State:[[:space:]]*Z' "/proc/$1/status" 2>/dev/null && return 1
    [ -z "${2:-}" ] && return 0
    tr '\000' ' ' 2>/dev/null < "/proc/$1/cmdline" | grep -q -- "$2"
}

pidfile_alive() { [ -f "$1" ] && alive "$(cat "$1" 2>/dev/null)" "${2:-}"; }

unbound_pid() { cat "$RUN/unbound.pid" 2>/dev/null; }
unbound_running() { pidfile_alive "$RUN/unbound.pid" unbound; }
daemon_running() { pidfile_alive "$RUN/daemon.pid" ctl.sh; }

# child_of PID PARENT: PID is a process whose parent is PARENT.
child_of() {
    [ -n "$1" ] && [ -n "$2" ] || return 1
    _co=""
    read -r _co 2>/dev/null < "/proc/$1/stat" || return 1
    _co="${_co##*) }"; _co="${_co#* }"         # after the name: state, then the parent
    [ "${_co%% *}" = "$2" ]
}

# wake_daemon: ask the supervisor to look at everything now. The "wake" file
# makes it start another pass, and its sleep, if it is in one, is cut short
# (SIGKILL: see nap in daemon.sh).
# No signal: see "supervisor" in daemon.sh. Returns 1 if none runs.
wake_daemon() {
    daemon_running || return 1
    true > "$RUN/wake"
    _wk="$(cat "$RUN/daemon.sleep" 2>/dev/null)"
    child_of "$_wk" "$(cat "$RUN/daemon.pid" 2>/dev/null)" && kill -9 "$_wk" 2>/dev/null
    return 0
}

# stopping: the supervisor has been asked to stop (ctl.sh stop_daemon). Only
# ever true in the supervisor: long looks there are cut short.
stopping() { [ "${_in_daemon:-0}" = 1 ] && [ -f "$RUN/stop" ]; }

ubctl() { "$BIN/unbound-control" -c "$CTRL_CONF" "$@"; }

# --- what is new in unbound.log --------------------------------------------------
# Two readers go through it, each with a file that says how far it has come:
# the blocked lookups (blocked.sh) and the search for Unbound's spoofing
# warning (cachesave.sh). A last line still being written waits for the next
# time.

# ublog_state POSFILE: the log's size in $_ubs, how far it has been read as
# POSFILE has it in $_ubr (0 when that is no number), and where to read from
# in $_ubp: a log smaller than that is a new one, read from its start.
ublog_state() {
    _ubs="$(wc -c 2>/dev/null < "$UBLOG")"; _ubs="$((${_ubs:-0} + 0))"
    ublog_pos "$1"
    _ubp="$_ubr"; [ "$_ubs" -ge "$_ubp" ] || _ubp=0
}
ublog_pos() {
    _ubr=""
    [ -f "$1" ] && read -r _ubr < "$1"
    case "$_ubr" in ''|*[!0-9]*) _ubr=0 ;; esac
}

# ublog_setpos POSFILE N: replaced in one step (a power cut leaves the old
# one or the new one, never an empty file).
ublog_setpos() { printf '%s\n' "$2" > "$1.tmp" && mv -f "$1.tmp" "$1"; }

# ublog_new FILE: the bytes from $_ubp to $_ubs, and none written since.
ublog_new() { tail -c +"$((_ubp + 1))" "$UBLOG" 2>/dev/null | head -c "$((_ubs - _ubp))" > "$1" 2>/dev/null; }

# whole_lines FILE: how many bytes its complete lines are, in $_ubw.
whole_lines() {
    _ubw="$(wc -c < "$1")"
    [ -z "$(tail -c 1 "$1")" ] || _ubw="$((_ubw - $(tail -n 1 "$1" | wc -c)))"
}

# ub_read NAME: print var/NAME with the Unbound user's rights. The Unbound
# user can replace anything in var/, so root never opens files there itself:
# links, folders, pipes, devices and files over 1 MB are refused.
ub_read() { "$BIN/dropexec" read "$UB_UID" "$UB_UID" "$VAR" "$1" 1048576; }

# remove_owned PATH UID: remove PATH from a folder that UID can write (var/
# for the Unbound user, run/anchor for downloads), or such a folder itself,
# without root walking into it. rm -rf checks an entry and then opens it
# again by path, so a process of that user could swap a folder for a link in
# between and steer root's deletes anywhere. A file or link is unlinked
# (never followed); a folder is emptied with UID's rights through file
# descriptors (dropexec clear), then removed with rmdir, which no link can
# redirect. Fails if anything is left.
remove_owned() {
    rm -f "$1" 2>/dev/null
    [ -e "$1" ] || [ -L "$1" ] || return 0
    "$BIN/dropexec" clear "$2" "$2" "$1" >/dev/null 2>&1
    rmdir "$1" 2>/dev/null
}

# lock NAME / unlock NAME: a folder holding its holder's pid. Locks are held
# by ctl.sh processes; a holder that was killed leaves its lock, and its pid
# may be reused, so the holder must still be a ctl.sh. A lock is broken only
# when its holder is gone: its pid names no live ctl.sh, or it has had no pid
# for 10 s (killed between the mkdir and writing it; before that, it is still
# being taken). Breaking takes NAME.lock.break and looks again under it, so
# two waiters never both break it, and a lock that changed hands meanwhile
# stays. Whoever writes the pid file holds the lock, not whoever ran mkdir:
# some mkdirs (uutils before 0.11) say they made a folder that another made
# at the same moment, so the pid file and .break are made with noclobber.
lock() {
    _l="$RUN/$1.lock"
    mkdir "$_l" 2>/dev/null && _lock_new "$_l/pid" && return 0
    _lkp="$(cat "$_l/pid" 2>/dev/null)"
    _lock_gone "$_l" "$_lkp" || return 1
    if ! _lock_new "$_l.break"; then
        # Breaking takes a moment: a breaker there for 10 s was killed.
        _lock_old "$_l.break" && rm -rf "$_l.break"
        return 1
    fi
    [ "$(cat "$_l/pid" 2>/dev/null)" = "$_lkp" ] && _lock_gone "$_l" "$_lkp" && rm -rf "$_l"
    rm -f "$_l.break"
    mkdir "$_l" 2>/dev/null && _lock_new "$_l/pid"
}
# _lock_new FILE: make FILE holding our pid, only if no one has made it.
_lock_new() { ( set -C; echo $$ > "$1" ) 2>/dev/null; }
# _lock_gone DIR PID: the lock DIR, whose pid file holds PID, has no holder.
_lock_gone() {
    if [ -n "$2" ]; then ! alive "$2" ctl.sh; else _lock_old "$1"; fi
}
# _lock_old PATH: PATH is there and last changed 10 s or more ago.
_lock_old() {
    _lkm="$(stat -c %Y "$1" 2>/dev/null)" || return 1
    [ -n "$_lkm" ] && [ $(( $(now) - _lkm )) -ge 10 ]
}
unlock() { rm -rf "$RUN/$1.lock"; }
# lock_wait NAME SECS: lock, waiting up to SECS seconds for whoever has it.
lock_wait() {
    _lwt=0
    until lock "$1"; do
        [ "$_lwt" -ge "$2" ] && return 1
        sleep 1; _lwt=$((_lwt + 1))
    done
}
locked() { [ -d "$RUN/$1.lock" ] && alive "$(cat "$RUN/$1.lock/pid" 2>/dev/null)" ctl.sh; }

# leave_app_cgroups: a command started from the WebUI runs in the root
# manager app's cgroups, and Android freezes or kills everything in them
# when it stops the app. Work that must outlive the call (the supervisor,
# list updates) moves itself to the top of each hierarchy first, as the root
# managers do for module scripts.
leave_app_cgroups() {
    for _cg in ${UNBOUND_CGROUPS:-/acct /dev/cg2_bpf /sys/fs/cgroup /dev/memcg}; do
        [ -f "$_cg/cgroup.procs" ] && { echo "$$" >> "$_cg/cgroup.procs"; } 2>/dev/null
    done
    return 0
}
