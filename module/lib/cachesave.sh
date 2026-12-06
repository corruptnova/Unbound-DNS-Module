# The DNS cache kept across restarts and reboots. Unbound's cache is saved to
# run/cache.dump when Unbound stops on purpose and every UNBOUND_CACHE_SAVE
# seconds (30 minutes), and loaded back at each start, every answer aged by
# the time since (cacheage.awk), so none outlives its TTL. CACHE_KEEP=0
# turns it off. Sourced by ctl.sh, after daemon.sh.
# shellcheck shell=sh

CACHE_DUMP="$RUN/cache.dump"

# cache_header: the file's first line, which names the Unbound that wrote it:
# a dump is loaded only into the same version (its format could change).
cache_header() { echo "# unbound $(unbound_version)"; }

# cache_save: the running Unbound's cache to $CACHE_DUMP (root's, 0600, in
# the root-only run/). Not when turned off, not while Unbound does not
# answer, not in the network DNS fallback (answers from the network's
# servers, not checked with DNSSEC, are not kept), and not while
# $_cache_nosave is 1. Nor from an Unbound whose start has not loaded the
# saved cache (run/cache.loaded names the one that has): one stopped just
# as it began to answer would replace it with an empty cache. A dump cut
# short (no EOF line at its end) never replaces the file either. Returns 0
# when it wrote it.
cache_save() {
    [ "${_cache_nosave:-0}" != 1 ] || return 1
    [ "$(setting_get CACHE_KEEP 1)" = 1 ] || return 1
    _csp="$(unbound_pid)"
    [ -n "$_csp" ] && [ "$(cat "$RUN/cache.loaded" 2>/dev/null)" = "$_csp" ] || return 1
    [ ! -f "$RUN/netdns" ] || return 1
    ubctl status >/dev/null 2>&1 || return 1
    _cst="$CACHE_DUMP.tmp.$$"            # ctl.sh and the supervisor both save
    if { cache_header; ubctl dump_cache; } > "$_cst" 2>/dev/null && [ "$(tail -n 1 "$_cst")" = EOF ]; then
        chmod 0600 "$_cst" && mv -f "$_cst" "$CACHE_DUMP" && return 0
    fi
    rm -f "$_cst"
    return 1
}

# cache_load: $CACHE_DUMP into the Unbound that has just started, aged by the
# time since it was saved. A file "from the future" (the clock went back),
# one another Unbound version wrote, one the ageing does not understand and
# one Unbound refuses are deleted, not loaded. Then this Unbound's cache may
# be saved (run/cache.loaded). Never fails a start.
cache_load() {
    _cache_load_file
    unbound_pid > "$RUN/cache.loaded" 2>/dev/null
    return 0
}

_cache_load_file() {
    [ "$(setting_get CACHE_KEEP 1)" = 1 ] && [ -f "$CACHE_DUMP" ] || return 0
    _clt="$(stat -c %Y "$CACHE_DUMP" 2>/dev/null)" || return 0
    _cla=$(( $(now) - _clt ))
    if [ "$_cla" -lt 0 ]; then
        log "cache: saved in the future (clock changed); not used"
        cache_forget
        return 0
    fi
    if [ "$(head -n 1 "$CACHE_DUMP")" != "$(cache_header)" ]; then
        log "cache: saved by another Unbound version; not used"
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
    if [ "$(ubctl load_cache < "$_cls" 2>/dev/null)" = ok ]; then
        log "cache: $_cln answers kept from $((_cla / 60)) minutes ago"
    else
        log "cache: Unbound refused the saved cache; deleted it"
        cache_forget
    fi
    rm -f "$_cls"
    return 0
}

# cache_saved_info: one line on the saved cache, for ctl.sh diag.
cache_saved_info() {
    if [ -f "$CACHE_DUMP" ]; then
        echo "saved cache: $(wc -c < "$CACHE_DUMP") bytes, $(( ($(now) - $(stat -c %Y "$CACHE_DUMP")) / 60 )) minutes old"
    else
        echo "saved cache: none"
    fi
}

# cache_forget: no saved cache.
cache_forget() { rm -f "$CACHE_DUMP" "$CACHE_DUMP".tmp.*; }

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
