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
# $_cache_nosave is 1. Nor from an Unbound whose start has not loaded the
# saved cache (run/cache.loaded names the one that has): one stopped just
# as it began to answer would replace it with an empty cache. A dump cut
# short (no EOF line at its end) never replaces the file either. One save
# at a time (ctl.sh and the supervisor both save), and none while the
# saved cache is forgotten (cache_forget). Returns 0 when it wrote it.
cache_save() {
    [ "${_cache_nosave:-0}" != 1 ] || return 1
    # Busy (2) goes on: this save writes the cache Unbound has now, after
    # any trip, and the holder's cache_forget waits for it and deletes it.
    unwanted_scan && return 1
    [ "$(setting_get CACHE_KEEP 1)" = 1 ] || return 1
    _csp="$(unbound_pid)"
    [ -n "$_csp" ] && [ "$(cat "$RUN/cache.loaded" 2>/dev/null)" = "$_csp" ] || return 1
    [ ! -f "$RUN/netdns" ] || return 1
    ubctl status >/dev/null 2>&1 || return 1
    lock_wait cachesave 30 || return 1
    _cst="$CACHE_DUMP.tmp.$$"; _csr=1
    if { echo "$(cache_header) saved $(now)"; ubctl dump_cache; } > "$_cst" 2>/dev/null \
            && [ "$(tail -n 1 "$_cst")" = EOF ]; then
        chmod 0600 "$_cst" && mv -f "$_cst" "$CACHE_DUMP" && _csr=0
    fi
    rm -f "$_cst"
    unlock cachesave
    return "$_csr"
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
    [ "$(setting_get CACHE_KEEP 1)" = 1 ] && [ -f "$CACHE_DUMP" ] || return 0
    _clh="$(head -n 1 "$CACHE_DUMP" 2>/dev/null)"
    if [ "${_clh% saved *}" != "$(cache_header)" ]; then
        log "cache: saved by another Unbound version; not used"
        cache_forget
        return 0
    fi
    _clt="${_clh##* saved }"
    case "$_clt" in
        ''|*[!0-9]*)
            log "cache: saved cache not understood; deleted it"
            cache_forget
            return 0 ;;
    esac
    # Its TTLs were read in the second it was saved, or later: one more
    # second, so that none outlives its TTL.
    _cla=$(( $(now) - _clt + 1 ))
    if [ "$_cla" -lt 1 ]; then
        log "cache: saved in the future (clock changed); not used"
        cache_forget
        return 0
    fi
    _cls="$CACHE_DUMP.tmp.$$"
    if ! tail -n +2 "$CACHE_DUMP" | LC_ALL=C awk -v age="$_cla" -f "$LIB_DIR/cacheage.awk" > "$_cls" 2>/dev/null; then
        log "cache: saved cache not understood; deleted it"
        cache_forget
        return 0
    fi
    _cln="$(grep -c '^msg ' "$_cls")"
    _clp="$(unbound_pid)"; _clr=0
    if [ "$(ubctl load_cache 2>/dev/null < "$_cls")" = ok ]; then
        log "cache: $_cln answers kept from $((_cla / 60)) minutes ago"
    elif [ -n "$_clp" ] && [ "$(cat "$RUN/unbound.stopped" 2>/dev/null)" = "$_clp" ]; then
        _clr=1
    else
        log "cache: Unbound refused the saved cache; deleted it"
        cache_forget
    fi
    rm -f "$_cls"
    return "$_clr"
}

# cache_saved_info: one line on the saved cache, for ctl.sh diag.
cache_saved_info() {
    _csb="$(wc -c 2>/dev/null < "$CACHE_DUMP")"
    if [ -z "$_csb" ]; then
        echo "saved cache: none"
        return 0
    fi
    _csh="$(head -n 1 "$CACHE_DUMP" 2>/dev/null)"
    _cst="${_csh##* saved }"
    case "$_cst" in
        ''|*[!0-9]*) echo "saved cache: $_csb bytes, age unknown" ;;
        *) echo "saved cache: $_csb bytes, $(( ($(now) - _cst) / 60 )) minutes old" ;;
    esac
}

# --- Unbound's spoofing defence --------------------------------------------------
# With unwanted-reply-threshold on, Unbound empties its cache after that many
# unwanted replies and says so in its log. A saved copy would bring back
# what it just threw away, so the supervisor looks for the warning and deletes it.

# unwanted_setpos N: the scan position, replaced in one step.
unwanted_setpos() {
    printf '%s\n' "$1" > "$UNWANTED_POS.tmp" && mv -f "$UNWANTED_POS.tmp" "$UNWANTED_POS"
}

# unwanted_scan: the complete lines of unbound.log from the saved position
# are searched for the warning; the position moves past them. A last line
# still being written waits for the next scan; a log that shrank (rotated,
# emptied) starts again from 0. On the warning: the saved cache goes, a log
# line, the time in $UNWANTED_LAST. Returns 0 when it found it, 1 when not,
# 2 when another scan holds the lock for over 10 s (nothing was scanned).
# Locks: blocked, then unwanted, then cachesave, never the other way.
unwanted_scan() {
    [ -f "$UBLOG" ] || return 1
    lock_wait unwanted 10 || return 2
    _unwanted_scan_locked; _uwq=$?
    unlock unwanted
    return "$_uwq"
}

# unwanted_found FILE: FILE ("-": stdin) has Unbound's warning; then the
# saved cache goes, and it is logged (the saved copy named when there was
# one) and its time kept, replaced in one step. 0 when it was there.
unwanted_found() {
    grep -qF 'unwanted reply total reached threshold' "$1" || return 1
    cache_forget
    _uwd=""; [ "$_cf_had" = 1 ] && _uwd="; the saved copy is deleted too"
    log "unbound: emptied its cache after a flood of unwanted replies, a sign of a spoofing attempt$_uwd"
    now > "$UNWANTED_LAST.tmp" && mv -f "$UNWANTED_LAST.tmp" "$UNWANTED_LAST"
    return 0
}

# _unwanted_scan_locked: the same for a caller that holds the unwanted lock
# (the lock is not re-entrant). 0 when it found the warning, else 1.
_unwanted_scan_locked() {
    _uwp="$(cat "$UNWANTED_POS" 2>/dev/null)"
    case "$_uwp" in ''|*[!0-9]*) _uwp=0 ;; esac
    _uws="$(wc -c 2>/dev/null < "$UBLOG")"
    case "$_uws" in ''|*[!0-9]*) _uws=0 ;; esac
    [ "$_uws" -ge "$_uwp" ] || _uwp=0
    _uwr=1; _uwk=0
    if [ "$_uws" -gt "$_uwp" ]; then
        _uwf="$RUN/unwanted.tmp.$$"
        # Only the bytes seen above, up to the last newline.
        tail -c +"$((_uwp + 1))" "$UBLOG" 2>/dev/null | head -c "$((_uws - _uwp))" > "$_uwf" 2>/dev/null
        _uwc="$(wc -c < "$_uwf")"
        if [ -z "$(tail -c 1 "$_uwf")" ]; then _uwk="$_uwc"
        else _uwk="$((_uwc - $(tail -n 1 "$_uwf" | wc -c)))"; fi
        if [ "$_uwk" -gt 0 ] && head -c "$_uwk" "$_uwf" | unwanted_found -; then
            _uwr=0
        fi
        rm -f "$_uwf"
    fi
    [ "$(cat "$UNWANTED_POS" 2>/dev/null)" = "$((_uwp + _uwk))" ] || unwanted_setpos "$((_uwp + _uwk))"
    return "$_uwr"
}

# unwanted_info: one line for ctl.sh diag.
unwanted_info() {
    _uwl="$(cat "$UNWANTED_LAST" 2>/dev/null)"
    case "$_uwl" in
        ''|*[!0-9]*) echo "spoofing defence: no flood of unwanted replies seen" ;;
        *) echo "spoofing defence: Unbound emptied its cache after a flood of unwanted replies, $(( ($(now) - _uwl) / 60 )) minutes ago" ;;
    esac
}

# cache_forget: no saved cache. A save under way ends first, so that it
# does not land after. $_cf_had: 1 when there was one.
cache_forget() {
    lock_wait cachesave 30; _cfl=$?
    _cf_had=0; [ -e "$CACHE_DUMP" ] && _cf_had=1
    rm -f "$CACHE_DUMP" "$CACHE_DUMP".tmp.*
    [ "$_cfl" = 0 ] && unlock cachesave
    return 0
}

# cache_leftovers: at the supervisor's start, the files of saves, loads and
# spoofing scans cut short (the phone shut down meanwhile) go; one a live
# process is writing stays.
cache_leftovers() {
    for _clf in "$CACHE_DUMP".tmp.* "$RUN"/unwanted.tmp.*; do
        [ -e "$_clf" ] || continue
        alive "${_clf##*.}" || rm -f "$_clf"
    done
}

# cache_tick: in the supervisor's maintenance pass, after stats_bank (which
# leaves the number of cached answers in $_uc_ca): a save every
# UNBOUND_CACHE_SAVE seconds, skipped when that number has not changed
# since the last one.
# shellcheck disable=SC2154  # _now and _uc_ca are the supervisor's (daemon.sh)
cache_tick() {
    [ "$_now" -ge "${_cs_next:-0}" ] || return 0
    _cs_next=$((_now + ${UNBOUND_CACHE_SAVE:-1800}))
    [ "${_uc_ca:-}" != "${_cs_count:-}" ] || return 0
    cache_save && _cs_count="$_uc_ca"
}
