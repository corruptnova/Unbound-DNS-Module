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
MIRRORS="$LISTS/mirrors.list"           # ID<TAB>ADDRESS: where else a list can be had
MIRRORS_MAX=5                           # of the user's own, for one list
BLOCK_MADE="$DATA/blocklist.made"       # what blocklist.conf was made from (blocklist_current)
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

# glob_off, glob_back: between the two, "for WORD in $list" only splits the list:
# a word like "*" is text there, not file names.
glob_off() { case "$-" in *f*) glob_was_off=1 ;; *) glob_was_off=0; set -f ;; esac; }
glob_back() { [ "$glob_was_off" = 1 ] || set +f; }

# setting_var KEY [DEFAULT]: the value in $setting_value (the last line for KEY
# wins; empty is DEFAULT). Starts no process (for the supervisor's quiet path).
setting_var() {
    local line
    setting_value=""
    if [ -f "$SETTINGS" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            case "$line" in "$1="*) setting_value="${line#*=}" ;; esac
        done < "$SETTINGS"
    fi
    [ -n "$setting_value" ] || setting_value="${2:-}"
}

# setting_get KEY [DEFAULT]: the same, printed.
setting_get() { setting_var "$@"; printf '%s' "$setting_value"; }

# setting_set KEY VALUE   (empty VALUE removes the key). Under the settings
# lock, so two writers at once cannot lose one's change. After 10 s it writes
# anyway, as it did before the lock: the supervisor writes settings too, and
# must not stop over one. Nothing else takes this lock, so no lock order.
setting_set() {
    local have_lock new_file
    case "$1" in *[!A-Z0-9_]*|'') die "bad setting key" ;; esac
    case "$2" in *[!A-Za-z0-9._:/@,+-]*) die "bad setting value" ;; esac
    have_lock=0; lock_wait settings 10 && have_lock=1
    new_file="$SETTINGS.tmp.$$"
    { [ -f "$SETTINGS" ] && grep -v "^$1=" "$SETTINGS"; [ -n "$2" ] && printf '%s=%s\n' "$1" "$2"; } > "$new_file"
    mv -f "$new_file" "$SETTINGS"
    [ "$have_lock" = 0 ] || unlock settings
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
    local name parsed
    no_newline "$1" || return 1
    # "*.example.com" means the same as "example.com" (subdomains are always
    # included); any other "*" is a pattern Unbound cannot match.
    name="${1#\*.}"
    case "$name" in *[!A-Za-z0-9._-]*) return 1 ;; esac
    parsed="$(printf '%s\n' "$name" | LC_ALL=C awk -v bom= -f "$LIB_DIR/blocklist.awk")"
    case "$parsed" in "B "*) printf '%s' "${parsed#B }" ;; *) return 1 ;; esac
}

json_esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\000-\037'; }

# json_items: the non-empty lines of what is piped in, as a JSON array of
# strings. json_lines FILE: a file's.
json_items() {
    local first line
    printf '['
    first=1
    while read -r line; do
        [ -n "$line" ] || continue
        [ $first = 1 ] || printf ','
        first=0
        printf '"%s"' "$(json_esc "$line")"
    done
    printf ']'
}
json_lines() { if [ -f "$1" ]; then json_items < "$1"; else printf '[]'; fi; }

json_bool() { if [ "$1" = 1 ] || [ "$1" = true ]; then printf true; else printf false; fi; }

# has_room DIR: there is still room for the small files a change writes, so
# what was written to DIR's storage just before is whole too.
has_room() {
    local status
    dd if=/dev/zero of="$1/room" bs=65536 count=1 2>/dev/null; status=$?
    rm -f "$1/room"
    return "$status"
}

# loopback6: the phone has ::1. Not with IPv6 switched off by sysctl, though
# the kernel has it.
loopback6() { grep -Eq '^0{31}1 .* lo$' "${UNBOUND_IF_INET6:-/proc/net/if_inet6}" 2>/dev/null; }

# put_file FILE: FILE.tmp takes FILE's place, if it could be written whole. With the
# storage full it fails, and FILE is as it was; storage_full says so.
put_file() {
    if has_room "${1%/*}" && mv -f "$1.tmp" "$1"; then return 0; fi
    rm -f "$1.tmp"
    return 1
}
storage_full() { echo "error: the phone's storage is full; nothing has changed" >&2; }

# line_edit FILE add|remove LINE: a sorted list with LINE, or without it (put_file).
line_edit() {
    if [ "$2" = add ]; then { cat "$1" 2>/dev/null; printf '%s\n' "$3"; } | LC_ALL=C sort -u > "$1.tmp"
    else grep -vxF -- "$3" "$1" > "$1.tmp"; fi 2>/dev/null
    put_file "$1"
}

# json_num VALUE: digits or 0; no leading zeros, which JSON does not have.
json_num() {
    local digits
    case "$1" in
        ''|*[!0-9]*) printf 0 ;;
        0?*) digits="${1#"${1%%[1-9]*}"}"; printf '%s' "${digits:-0}" ;;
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
    local stat_line
    [ -n "$1" ] && [ -n "$2" ] || return 1
    stat_line=""
    read -r stat_line 2>/dev/null < "/proc/$1/stat" || return 1
    stat_line="${stat_line##*) }"; stat_line="${stat_line#* }"         # after the name: state, then the parent
    [ "${stat_line%% *}" = "$2" ]
}

# wake_daemon: ask the supervisor to look at everything now. The "wake" file
# makes it start another pass, and its sleep, if it is in one, is cut short
# (SIGKILL: see nap in daemon.sh).
# No signal: see "supervisor" in daemon.sh. Returns 1 if none runs.
wake_daemon() {
    local sleep_pid
    daemon_running || return 1
    true > "$RUN/wake"
    sleep_pid="$(cat "$RUN/daemon.sleep" 2>/dev/null)"
    child_of "$sleep_pid" "$(cat "$RUN/daemon.pid" 2>/dev/null)" && kill -9 "$sleep_pid" 2>/dev/null
    return 0
}

# stopping: the supervisor has been asked to stop (ctl.sh stop_daemon). Only
# ever true in the supervisor: long looks there are cut short.
stopping() { [ "${is_supervisor:-0}" = 1 ] && [ -f "$RUN/stop" ]; }

ubctl() { "$BIN/unbound-control" -c "$CTRL_CONF" "$@"; }

# --- what is new in unbound.log --------------------------------------------------
# Two readers go through it, each with a file that says how far it has come:
# the blocked lookups (blocked.sh) and the search for Unbound's spoofing
# warning (cachesave.sh). A last line still being written waits for the next
# time.

# ublog_state POSFILE: the log's size in $log_size, how far it has been read as
# POSFILE has it in $log_read_to (0 when that is no number), and where to read
# from in $log_from: a log smaller than that is a new one, read from its start.
ublog_state() {
    log_size="$(wc -c 2>/dev/null < "$UBLOG")"; log_size="$((${log_size:-0} + 0))"
    ublog_pos "$1"
    log_from="$log_read_to"; [ "$log_size" -ge "$log_from" ] || log_from=0
}
ublog_pos() {
    log_read_to=""
    [ -f "$1" ] && read -r log_read_to < "$1"
    case "$log_read_to" in ''|*[!0-9]*) log_read_to=0 ;; esac
}

# ublog_setpos POSFILE N: replaced in one step (a power cut leaves the old
# one or the new one, never an empty file).
ublog_setpos() { printf '%s\n' "$2" > "$1.tmp" && mv -f "$1.tmp" "$1"; }

# ublog_new FILE: the bytes from $log_from to $log_size, and none written since.
ublog_new() { tail -c +"$((log_from + 1))" "$UBLOG" 2>/dev/null | head -c "$((log_size - log_from))" > "$1" 2>/dev/null; }

# whole_lines FILE: how many bytes its complete lines are, in $whole_bytes.
whole_lines() {
    whole_bytes="$(wc -c < "$1")"
    [ -z "$(tail -c 1 "$1")" ] || whole_bytes="$((whole_bytes - $(tail -n 1 "$1" | wc -c)))"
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
    local lock_dir holder
    lock_dir="$RUN/$1.lock"
    mkdir "$lock_dir" 2>/dev/null && _lock_new "$lock_dir/pid" && return 0
    holder="$(cat "$lock_dir/pid" 2>/dev/null)"
    _lock_gone "$lock_dir" "$holder" || return 1
    if ! _lock_new "$lock_dir.break"; then
        # Breaking takes a moment: a breaker there for 10 s was killed.
        _lock_old "$lock_dir.break" && rm -rf "$lock_dir.break"
        return 1
    fi
    [ "$(cat "$lock_dir/pid" 2>/dev/null)" = "$holder" ] && _lock_gone "$lock_dir" "$holder" && rm -rf "$lock_dir"
    rm -f "$lock_dir.break"
    mkdir "$lock_dir" 2>/dev/null && _lock_new "$lock_dir/pid"
}
# _lock_new FILE: make FILE holding our pid, only if no one has made it.
_lock_new() { ( set -C; echo $$ > "$1" ) 2>/dev/null; }
# _lock_gone DIR PID: the lock DIR, whose pid file holds PID, has no holder.
_lock_gone() {
    if [ -n "$2" ]; then ! alive "$2" ctl.sh; else _lock_old "$1"; fi
}
# _lock_old PATH: PATH is there and last changed 10 s or more ago.
_lock_old() {
    local changed_at
    changed_at="$(stat -c %Y "$1" 2>/dev/null)" || return 1
    [ -n "$changed_at" ] && [ $(( $(now) - changed_at )) -ge 10 ]
}
unlock() { rm -rf "$RUN/$1.lock"; }
# lock_wait NAME SECS: lock, waiting up to SECS seconds for whoever has it.
lock_wait() {
    local waited
    waited=0
    until lock "$1"; do
        [ "$waited" -ge "$2" ] && return 1
        sleep 1; waited=$((waited + 1))
    done
}
locked() { [ -d "$RUN/$1.lock" ] && alive "$(cat "$RUN/$1.lock/pid" 2>/dev/null)" ctl.sh; }

# leave_app_cgroups: a command started from the WebUI runs in the root
# manager app's cgroups, and Android freezes or kills everything in them
# when it stops the app. Work that must outlive the call (the supervisor,
# list updates) moves itself to the top of each hierarchy first, as the root
# managers do for module scripts.
leave_app_cgroups() {
    local cgroup
    for cgroup in ${UNBOUND_CGROUPS:-/acct /dev/cg2_bpf /sys/fs/cgroup /dev/memcg}; do
        [ -f "$cgroup/cgroup.procs" ] && { echo "$$" >> "$cgroup/cgroup.procs"; } 2>/dev/null
    done
    return 0
}
