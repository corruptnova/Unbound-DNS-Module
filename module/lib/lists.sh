# Blocklist parsing and merging. Sourced; needs LIB_DIR.
# shellcheck shell=sh

# lists_parse IN OUT: normalise any supported list format to "B d"/"A d".
lists_parse() {
    LC_ALL=C awk -v bom="$(printf '\357\273\277')" -f "$LIB_DIR/blocklist.awk" "$1" > "$2.tmp" \
        && mv -f "$2.tmp" "$2"
}

# lists_merge OUTCONF COUNTFILE [BLOCKTYPE] < tagged lines
# Lines are "A d" (your allowlist), "U d" (your own block), "E d" (an
# exception in a list) or "B d" (a list's block); see merge.awk. Writes
# Unbound local-zone config and the blocked-zone count. BLOCKTYPE is
# always_nxdomain (default) or always_null (answer 0.0.0.0 / ::).
# Entries for one name sort strongest first (A, U, E, B): only that one counts.
lists_merge() {
    LC_ALL=C awk '{ n = split($2, l, "."); r = l[n]
                    for (i = n - 1; i >= 1; i--) r = r "!" l[i]
                    rank = $1 == "A" ? 1 : $1 == "U" ? 2 : $1 == "E" ? 3 : 4
                    print r " " rank " " $1 }' \
        | LC_ALL=C sort -u \
        | LC_ALL=C awk -v countfile="$2" -v blocktype="${3:-always_nxdomain}" -f "$LIB_DIR/merge.awk" > "$1"
}

# --- sources: lists/sources.list is "id<TAB>enabled<TAB>name<TAB>url" -------

url_id() { printf '%s' "$1" | md5sum | cut -c1-12; }

# meta_get ID KEY
meta_get() { sed -n "s/^$2=//p" "$CACHE/$1.meta" 2>/dev/null | tail -n 1; }

# meta_write ID key=value...
meta_write() {
    _id="$1"; shift
    printf '%s\n' "$@" > "$CACHE/$_id.meta.tmp" && mv -f "$CACHE/$_id.meta.tmp" "$CACHE/$_id.meta"
}

source_exists() { [ -f "$SOURCES" ] && cut -f1 "$SOURCES" | grep -qx "$1"; }

source_add() {
    _url="$1"; _name="$2"
    _id="$(url_id "$_url")"
    source_exists "$_id" && die "that list is already added"
    printf '%s\t1\t%s\t%s\n' "$_id" "$_name" "$_url" >> "$SOURCES"
    log "lists: added $_name ($_url)"
    printf '%s' "$_id"
}

source_remove() {
    source_exists "$1" || die "no such list"
    grep -v "^$1$TAB" "$SOURCES" > "$SOURCES.tmp"; mv -f "$SOURCES.tmp" "$SOURCES"
    rm -f "$CACHE/$1.parsed" "$CACHE/$1.meta"
    log "lists: removed $1"
}

source_enable() {
    source_exists "$1" || die "no such list"
    awk -F '\t' -v OFS='\t' -v id="$1" -v en="$2" '$1 == id { $2 = en } { print }' \
        "$SOURCES" > "$SOURCES.tmp" && mv -f "$SOURCES.tmp" "$SOURCES"
}

# --- downloading --------------------------------------------------------------

# _meta_failed ID MESSAGE: a download failed. The last good copy stays in
# use; "failing" keeps when the downloads started failing (for the
# supervisor's notification about lists that keep failing).
_meta_failed() {
    _fs="$(meta_get "$1" failing)"
    [ -n "$_fs" ] || _fs="$(now)"
    meta_write "$1" "updated=$(meta_get "$1" updated)" "status=error" \
        "message=$2" "count=$(meta_get "$1" count)" "failing=$_fs"
}

# limit_words CODE: what a program stopped by one of dropexec's limits (exit
# status 152, 153: 128 + SIGXCPU, SIGXFSZ) should be reported as saying.
limit_words() {
    case "$1" in
        152) echo "stopped: used too much CPU time" ;;
        153) echo "stopped: the download grew too big" ;;
    esac
    return 0
}

# download_source ID URL: fetch + parse into the cache. Keeps the previous
# copy on any failure.
#
# curl (TLS, HTTP, whatever server the URL or its redirects lead to) runs as
# the unprivileged DL_UID, with only the "inet" group for network access.
# It cannot open anything under /data/adb itself: root hands it the CA
# bundle on fd 3 and takes the download from its stdout into run/.
#
# Android 17 keeps that user off local networks. A list on a server at home
# is downloaded as Unbound's user, which may go there (localnet.sh), and that
# curl can connect to that one server only, wherever a redirect points.
download_source() {
    _id="$1"; _url="$2"; _tmp="$RUN/dl.$_id"
    download_user="$DL_UID"; set --
    if home_server="$(home_server_address "$_url")"; then
        download_user="$UB_UID"; set -- --connect-to "::$home_server:"
    fi
    _ca="$(ca_bundle)" || { _meta_failed "$_id" "no CA certificates found"; return 1; }
    _cx=0
    _err="$("$BIN/dropexec" run "$download_user" "$download_user" "$UB_UID" \
            "$BIN/curl" -q --fail --silent --show-error --location \
            --proto '=https' --proto-redir '=https' --cacert /proc/self/fd/3 \
            --connect-timeout 20 --max-time 300 --retry 2 --retry-delay 3 \
            --max-filesize 104857600 --user-agent "unbound-dns-module" \
            "$@" "$_url" 3< "$_ca" 2>&1 > "$_tmp")" || _cx=$?
    if [ "$_cx" = 0 ] && lists_parse "$_tmp" "$CACHE/$_id.parsed.new"; then
        _count="$(grep -c '^B ' "$CACHE/$_id.parsed.new")"
        mv -f "$CACHE/$_id.parsed.new" "$CACHE/$_id.parsed"
        meta_write "$_id" "updated=$(now)" "status=ok" "message=" "count=$_count"
        log "lists: updated $_url ($_count domains)"
        _rc=0
    else
        rm -f "$CACHE/$_id.parsed.new"
        _err="$(printf '%s\n' "$_err" | awk '/^curl: \(/ { c = $0 } { l = $0 } END { print (c != "" ? c : l) }' | tr -d '\000-\037' | cut -c1-160)"
        _lw="$(limit_words "$_cx")"
        [ -n "$_lw" ] && _err="$_lw"
        _meta_failed "$_id" "${_err:-download failed}"
        log "lists: failed $_url: $_err"
        _rc=1
    fi
    rm -f "$_tmp"
    return $_rc
}

# --- rebuilding blocklist.conf ------------------------------------------------

# Tagged lines (see lists_merge) from every enabled source, local file, the
# allowlist and your own blocklist. A list's exceptions are parsed as "A";
# they are passed on as "E", so that they never count as your allowlist.
_all_entries() {
    {
        [ -f "$SOURCES" ] && while IFS="$TAB" read -r _id _en _name _url; do
            [ "$_en" = 1 ] && [ -f "$CACHE/$_id.parsed" ] && cat "$CACHE/$_id.parsed"
        done < "$SOURCES"
        for _f in "$LOCAL_LISTS"/*; do
            [ -f "$_f" ] || continue
            lists_parse "$_f" "$RUN/local.parsed" && cat "$RUN/local.parsed"
        done
        rm -f "$RUN/local.parsed"
    } | sed 's/^A /E /'
    [ -f "$ALLOW" ] && sed 's/^/A /' "$ALLOW"
    [ -f "$OWN_BLOCK" ] && sed 's/^/U /' "$OWN_BLOCK"
}

# --- blocklist.conf as Unbound loaded it ----------------------------------------
# run/blocklist.good is a second name (no copy) for the last blocklist.conf
# Unbound loaded, at a start or a reload, with its count in .count. It is
# what goes back when Unbound cannot load a new one (_blocklist_restore,
# blocklist_fallback in daemon.sh).

# blocklist_id [FILE]: tells one blocklist file from another.
blocklist_id() { stat -c '%i:%Y:%s' "${1:-$BLOCK_CONF}" 2>/dev/null; }

# blocklist_keep NAME: keep blocklist.conf as it is now as run/NAME, with
# its count as run/NAME.count, whatever replaces it later.
blocklist_keep() {
    ln -f "$BLOCK_CONF" "$RUN/$1" 2>/dev/null && cp -f "$BLOCK_COUNT" "$RUN/$1.count" 2>/dev/null
}

# blocklist_install NAME: make the kept run/NAME blocklist.conf again.
blocklist_install() {
    if [ "$(blocklist_id "$RUN/$1")" != "$(blocklist_id)" ]; then
        ln -f "$RUN/$1" "$BLOCK_CONF.tmp" && mv -f "$BLOCK_CONF.tmp" "$BLOCK_CONF"
    fi
    cp -f "$RUN/$1.count" "$BLOCK_COUNT" 2>/dev/null || echo 0 > "$BLOCK_COUNT"
}

# blocklist_empty: no blocklist.
blocklist_empty() {
    printf 'server:\n' > "$BLOCK_CONF.tmp" && chmod 0644 "$BLOCK_CONF.tmp" \
        && mv -f "$BLOCK_CONF.tmp" "$BLOCK_CONF"
    echo 0 > "$BLOCK_COUNT"
}

block_type() {
    if [ "$(setting_get BLOCK_ANSWER nxdomain)" = null ]; then echo always_null; else echo always_nxdomain; fi
}

# lists_rebuild [noreload]: regenerate blocklist.conf and have Unbound load
# it (cache kept). "noreload" when the caller restarts Unbound anyway.
# Returns 1 when no new blocklist could be made (the old one stays), and 2
# when Unbound could not load it: the last one it loaded is then back in
# use, and run/blocklist.error (shown in the WebUI) says so until one loads.
# The supervisor is woken afterwards: the module list shows the count.
# shellcheck disable=SC2120  # ctl.sh passes "noreload"
lists_rebuild() {
    _lists_rebuild "$@"; _lr=$?
    wake_daemon
    return $_lr
}

_lists_rebuild() {
    _new="$BLOCK_CONF.new"
    _all_entries | lists_merge "$_new" "$RUN/count.new" "$(block_type)" || { rm -f "$_new"; return 1; }
    # Belt and braces: every line must be one we generate.
    if grep -Ev '^(server:|local-zone: "[a-z0-9_.-]+\." (always_nxdomain|always_null|transparent))$' "$_new" | grep -q .; then
        log "lists: generated config failed validation; keeping the old one"
        rm -f "$_new"; return 1
    fi
    chmod 0644 "$_new"
    _load=0
    [ "${1:-}" != noreload ] && unbound_running && _load=1
    # Kept by every start and reload; not by module versions before this one.
    [ "$_load" = 1 ] && [ ! -f "$BLOCK_GOOD" ] && blocklist_keep blocklist.good
    mv -f "$_new" "$BLOCK_CONF"
    mv -f "$RUN/count.new" "$BLOCK_COUNT"
    # Newer than one a fallback cut short held aside (daemon_main).
    rm -f "$RUN/blocklist.held" "$RUN/blocklist.held.count"
    rm -f "$RUN/blocklist.error"
    log "lists: blocklist rebuilt ($(cat "$BLOCK_COUNT") zones)"
    [ "$_load" = 1 ] || return 0
    stats_bank                          # a reload zeroes Unbound's counters
    reload_unbound
    case $? in
        0) blocklist_keep blocklist.good ;;
        1) _blocklist_restore "$(cat "$BLOCK_COUNT")"; return 2 ;;
        # 2: Unbound is not up; it loads the new blocklist when it starts,
        # and the supervisor falls back if it cannot (blocklist_fallback).
    esac
    return 0
}

# _blocklist_restore NEWCOUNT: Unbound could not load the blocklist just put
# in place. Put the last one it loaded back (an empty one if there is none)
# and have Unbound started afresh with it.
_blocklist_restore() {
    if [ -f "$BLOCK_GOOD" ]; then blocklist_install blocklist.good; else blocklist_empty; fi
    _msg="Unbound could not load the new blocklist ($1 domains), most likely for lack of memory, so the previous one ($(cat "$BLOCK_COUNT") domains) is in use again. Use fewer or smaller lists."
    printf '%s\n' "$_msg" > "$RUN/blocklist.error"
    log "lists: $_msg"
    restart_unbound_wait \
        || log "lists: Unbound does not answer yet with the previous blocklist; see the Unbound log"
    printf 'error: %s\n' "$_msg" >&2
}

# lists_update [force]: download due (or all, with force) enabled sources,
# then rebuild. Returns non-zero if any download failed, or Unbound could
# not load the result. That alone is no failed update: the next try then
# comes with the next regular refresh and fresh lists, not within the hour
# with the very blocklist Unbound just could not load.
lists_update() {
    _force="${1:-0}"
    lock update || { echo "an update is already running" >&2; return 2; }
    _hours="$(refresh_hours)"
    _failed=0
    if [ -f "$SOURCES" ]; then
        # Read the list up front; downloads get no stdin, so none can take
        # the rest of it.
        _rows="$(cat "$SOURCES")"
        while IFS="$TAB" read -r _id _en _name _url; do
            [ "$_en" = 1 ] || continue
            _upd="$(meta_get "$_id" updated)"
            if [ "$_force" != 1 ] && [ -n "$_upd" ] && [ -f "$CACHE/$_id.parsed" ] \
                && [ $(( $(now) - _upd )) -lt $(( _hours * 3600 )) ]; then
                continue
            fi
            download_source "$_id" "$_url" < /dev/null || _failed=1
        done <<EOR
$_rows
EOR
    fi
    lists_rebuild; _rb=$?
    [ "$_rb" = 0 ] || [ "$_rb" = 2 ] || _failed=1
    setting_set LAST_UPDATE "$(now)"
    setting_set LAST_UPDATE_OK "$([ $_failed = 0 ] && echo 1 || echo 0)"
    unlock update
    wake_daemon
    [ "$_rb" = 2 ] && return 1
    return $_failed
}
