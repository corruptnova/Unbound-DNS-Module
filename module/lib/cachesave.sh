# The DNS cache kept across restarts and reboots. Unbound's cache is saved to
# run/cache.dump when Unbound stops on purpose and every UNBOUND_CACHE_SAVE
# seconds (30 minutes), and loaded back at each start, every answer aged by
# the time since (cacheage.awk), so none outlives its TTL. CACHE_KEEP=0
# turns it off. Sourced by ctl.sh, after daemon.sh.
# shellcheck shell=sh

CACHE_DUMP="$RUN/cache.dump"
UNWANTED_POS="$RUN/unwanted.pos"        # how far into unbound.log it has been scanned
UNWANTED_LAST="$RUN/unwanted.last"      # when Unbound last emptied its cache that way

# cache_header: the start of the file's first line, which names the Unbound
# that wrote it: a dump is loaded only into the same version (its format
# could change). " saved TIME" follows: when the dump began, which ages it
# (not the file's own time, which a copy from a backup makes new).
cache_header() { echo "# unbound $(unbound_version)"; }

# cache_save: the running Unbound's cache to $CACHE_DUMP (root's, 0600, in
# the root-only run/). First the log is scanned for Unbound's spoofing
# defence (unwanted_scan): when it emptied its cache, nothing is saved, and
# the copy there was is deleted. Not when turned off, not while Unbound does not
# answer, not in the network DNS fallback (answers from the network's
# servers, not checked with DNSSEC, are not kept), and not while
# $cache_nosave is 1. Nor from an Unbound whose start has not loaded the
# saved cache (run/cache.loaded names the one that has): one stopped just
# as it began to answer would replace it with an empty cache. A dump cut
# short (no EOF line at its end) never replaces the file either. One save
# at a time (ctl.sh and the supervisor both save), and none while the
# saved cache is forgotten (cache_forget). Returns 0 when it wrote it.
cache_save() {
    local pid dump result
    [ "${cache_nosave:-0}" != 1 ] || return 1
    # Busy (2) goes on: this save writes the cache Unbound has now, after
    # any trip, and the holder's cache_forget waits for it and deletes it.
    unwanted_scan && return 1
    [ "$(setting_get CACHE_KEEP 1)" = 1 ] || return 1
    pid="$(unbound_pid)"
    [ -n "$pid" ] && [ "$(cat "$RUN/cache.loaded" 2>/dev/null)" = "$pid" ] || return 1
    [ ! -f "$RUN/netdns" ] || return 1
    ubctl status >/dev/null 2>&1 || return 1
    lock_wait cachesave 30 || return 1
    dump="$CACHE_DUMP.tmp.$$"; result=1
    if { echo "$(cache_header) saved $(now)"; ubctl dump_cache; } > "$dump" 2>/dev/null \
            && [ "$(tail -n 1 "$dump")" = EOF ]; then
        chmod 0600 "$dump" && mv -f "$dump" "$CACHE_DUMP" && result=0
    fi
    rm -f "$dump"
    unlock cachesave
    return "$result"
}

# cache_load: $CACHE_DUMP into the Unbound that has just started, aged by the
# time since it was saved. The log is scanned first (unwanted_scan), so a
# copy saved before Unbound emptied its cache never comes back; a scan that
# cannot have its lock loads nothing. A file "from the future" (the clock went back),
# one another Unbound version wrote, one the ageing does not understand and
# one Unbound refuses are deleted, not loaded. Then this Unbound's cache may
# be saved (run/cache.loaded). Never fails a start.
cache_load() {
    # Never loaded unscanned: a scan that could not have its lock (2) leaves
    # the file for the next start, and this Unbound's cache is not saved.
    unwanted_scan
    if [ $? = 2 ]; then
        if [ "$(setting_get CACHE_KEEP 1)" = 1 ] && [ -f "$CACHE_DUMP" ]; then
            log "cache: the log could not be checked for a spoofing flood; the saved cache is not loaded"
        fi
        return 0
    fi
    _cache_load_file && unbound_pid > "$RUN/cache.loaded" 2>/dev/null
    return 0
}

# _cache_load_file: returns 1 when Unbound was stopped on purpose while it
# loaded (a restart): the file stays, for the next start.
_cache_load_file() {
    local header saved_at age aged_dump answers pid result
    [ "$(setting_get CACHE_KEEP 1)" = 1 ] && [ -f "$CACHE_DUMP" ] || return 0
    header="$(head -n 1 "$CACHE_DUMP" 2>/dev/null)"
    if [ "${header% saved *}" != "$(cache_header)" ]; then
        log "cache: saved by another Unbound version; not used"
        cache_forget
        return 0
    fi
    saved_at="${header##* saved }"
    case "$saved_at" in
        ''|*[!0-9]*)
            log "cache: saved cache not understood; deleted it"
            cache_forget
            return 0 ;;
    esac
    # Its TTLs were read in the second it was saved, or later: one more
    # second, so that none outlives its TTL.
    age=$(( $(now) - saved_at + 1 ))
    if [ "$age" -lt 1 ]; then
        log "cache: saved in the future (clock changed); not used"
        cache_forget
        return 0
    fi
    aged_dump="$CACHE_DUMP.tmp.$$"
    if ! tail -n +2 "$CACHE_DUMP" | LC_ALL=C awk -v age="$age" -f "$LIB_DIR/cacheage.awk" > "$aged_dump" 2>/dev/null; then
        log "cache: saved cache not understood; deleted it"
        cache_forget
        return 0
    fi
    answers="$(grep -c '^msg ' "$aged_dump")"
    pid="$(unbound_pid)"; result=0
    if [ "$(ubctl load_cache 2>/dev/null < "$aged_dump")" = ok ]; then
        log "cache: $answers answers kept from $((age / 60)) minutes ago"
    elif [ -n "$pid" ] && [ "$(cat "$RUN/unbound.stopped" 2>/dev/null)" = "$pid" ]; then
        result=1
    else
        log "cache: Unbound refused the saved cache; deleted it"
        cache_forget
    fi
    rm -f "$aged_dump"
    return "$result"
}

# cache_saved_info: one line on the saved cache, for ctl.sh diag.
cache_saved_info() {
    local bytes header saved_at
    bytes="$(wc -c 2>/dev/null < "$CACHE_DUMP")"
    if [ -z "$bytes" ]; then
        echo "saved cache: none"
        return 0
    fi
    header="$(head -n 1 "$CACHE_DUMP" 2>/dev/null)"
    saved_at="${header##* saved }"
    case "$saved_at" in
        ''|*[!0-9]*) echo "saved cache: $bytes bytes, age unknown" ;;
        *) echo "saved cache: $bytes bytes, $(( ($(now) - saved_at) / 60 )) minutes old" ;;
    esac
}

# --- Unbound's spoofing defence --------------------------------------------------
# With unwanted-reply-threshold on, Unbound empties its cache after that many
# unwanted replies and says so in its log. A saved copy would bring back
# what it just threw away, so the supervisor looks for the warning and deletes it.

# unwanted_scan: the complete lines of unbound.log from the saved position
# are searched for the warning; the position moves past them. A last line
# still being written waits for the next scan; a log that shrank (rotated,
# emptied) starts again from 0. On the warning: the saved cache goes, a log
# line, the time in $UNWANTED_LAST. Returns 0 when it found it, 1 when not,
# 2 when another scan holds the lock for over 10 s (nothing was scanned).
# Locks: blocked, then unwanted, then cachesave, never the other way. Taken
# even when the log has not grown: a rotation resets the position before it
# has searched the last lines it moved away.
unwanted_scan() {
    local result
    [ -f "$UBLOG" ] || return 1
    lock_wait unwanted 10 || return 2
    _unwanted_scan_locked; result=$?
    unlock unwanted
    return "$result"
}

# unwanted_found FILE: FILE ("-": stdin) has Unbound's warning; then the
# saved cache goes, and it is logged (the saved copy named when there was
# one) and its time kept, replaced in one step. 0 when it was there.
unwanted_found() {
    local note
    grep -qF 'unwanted reply total reached threshold' "$1" || return 1
    cache_forget
    note=""; [ "$had_saved_cache" = 1 ] && note="; the saved copy is deleted too"
    log "unbound: emptied its cache after a flood of unwanted replies, a sign of a spoofing attempt$note"
    now > "$UNWANTED_LAST.tmp" && mv -f "$UNWANTED_LAST.tmp" "$UNWANTED_LAST"
    return 0
}

# _unwanted_scan_locked: the same for a caller that holds the unwanted lock
# (the lock is not re-entrant). 0 when it found the warning, else 1.
# shellcheck disable=SC2154  # _ub*: ublog_state, whole_lines (common.sh)
_unwanted_scan_locked() {
    local result new_lines
    ublog_state "$UNWANTED_POS"
    result=1; whole_bytes=0
    if [ "$log_size" -gt "$log_from" ]; then
        new_lines="$RUN/unwanted.tmp.$$"
        ublog_new "$new_lines"
        whole_lines "$new_lines"
        if [ "$whole_bytes" -gt 0 ] && head -c "$whole_bytes" "$new_lines" | unwanted_found -; then
            result=0
        fi
        rm -f "$new_lines"
    fi
    [ "$log_read_to" = "$((log_from + whole_bytes))" ] || ublog_setpos "$UNWANTED_POS" "$((log_from + whole_bytes))"
    return "$result"
}

# unwanted_info: one line for ctl.sh diag.
unwanted_info() {
    local last
    last="$(cat "$UNWANTED_LAST" 2>/dev/null)"
    case "$last" in
        ''|*[!0-9]*) echo "spoofing defence: no flood of unwanted replies seen" ;;
        *) echo "spoofing defence: Unbound emptied its cache after a flood of unwanted replies, $(( ($(now) - last) / 60 )) minutes ago" ;;
    esac
}

# cache_forget: no saved cache. A save under way ends first, so that it
# does not land after. $had_saved_cache: 1 when there was one.
cache_forget() {
    local lock_status
    lock_wait cachesave 30; lock_status=$?
    had_saved_cache=0; [ -e "$CACHE_DUMP" ] && had_saved_cache=1
    rm -f "$CACHE_DUMP" "$CACHE_DUMP".tmp.*
    [ "$lock_status" = 0 ] && unlock cachesave
    return 0
}

# cache_leftovers: at the supervisor's start, the files of saves, loads and
# spoofing scans cut short (the phone shut down meanwhile) go; one a live
# process is writing stays.
cache_leftovers() {
    local file
    for file in "$CACHE_DUMP".tmp.* "$RUN"/unwanted.tmp.*; do
        [ -e "$file" ] || continue
        alive "${file##*.}" || rm -f "$file"
    done
}

# cache_tick: in the supervisor's maintenance pass, after stats_bank (which
# leaves the number of cached answers in $_uc_ca): a save every
# UNBOUND_CACHE_SAVE seconds, skipped when that number has not changed
# since the last one.
# shellcheck disable=SC2154  # _now and _uc_ca are the supervisor's (daemon.sh)
cache_tick() {
    [ "$_now" -ge "${cache_save_next:-0}" ] || return 0
    cache_save_next=$((_now + ${UNBOUND_CACHE_SAVE:-1800}))
    [ "${_uc_ca:-}" != "${cache_saved_count:-}" ] || return 0
    cache_save && cache_saved_count="$_uc_ca"
}
