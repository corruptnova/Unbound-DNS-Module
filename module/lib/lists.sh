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
    LC_ALL=C awk '{ count = split($2, label, "."); reversed = label[count]
                    for (i = count - 1; i >= 1; i--) reversed = reversed "!" label[i]
                    rank = $1 == "A" ? 1 : $1 == "U" ? 2 : $1 == "E" ? 3 : 4
                    print reversed " " rank " " $1 }' \
        | LC_ALL=C sort -u \
        | LC_ALL=C awk -v countfile="$2" -v blocktype="${3:-always_nxdomain}" -f "$LIB_DIR/merge.awk" > "$1"
}

# --- sources: lists/sources.list is "id<TAB>enabled<TAB>name<TAB>url" -------

url_id() { printf '%s' "$1" | md5sum | cut -c1-12; }

# meta_get ID KEY
meta_get() { sed -n "s/^$2=//p" "$CACHE/$1.meta" 2>/dev/null | tail -n 1; }

# meta_write ID key=value...
meta_write() {
    local id
    id="$1"; shift
    printf '%s\n' "$@" > "$CACHE/$id.meta.tmp" && mv -f "$CACHE/$id.meta.tmp" "$CACHE/$id.meta"
}

# meta_set ID key=value...: change these, and leave the others as they are.
meta_set() {
    local id
    id="$1"; shift
    {
        printf '%s\n' "$@"
        printf '%s\n' "$@" | awk -F= 'NR == FNR { new[$1] = 1; next } !($1 in new)' - "$CACHE/$id.meta" 2>/dev/null
    } > "$CACHE/$id.meta.tmp" && mv -f "$CACHE/$id.meta.tmp" "$CACHE/$id.meta"
}

source_exists() { [ -f "$SOURCES" ] && cut -f1 "$SOURCES" | grep -qx "$1"; }

# source_add URL NAME, source_remove ID, source_enable ID 0|1: with the storage full
# they fail, and the lists are as they were.

source_add() {
    local url name id
    url="$1"; name="$2"
    id="$(url_id "$url")"
    source_exists "$id" && die "that list is already added"
    { cat "$SOURCES" 2>/dev/null; printf '%s\t1\t%s\t%s\n' "$id" "$name" "$url"; } > "$SOURCES.tmp" 2>/dev/null
    put_file "$SOURCES" || { storage_full; return 1; }
    log "lists: added $name ($url)"
    printf '%s' "$id"
}

source_remove() {
    source_exists "$1" || die "no such list"
    grep -v "^$1$TAB" "$SOURCES" > "$SOURCES.tmp" 2>/dev/null
    put_file "$SOURCES" || { storage_full; return 1; }
    if [ -f "$MIRRORS" ]; then grep -v "^$1$TAB" "$MIRRORS" > "$MIRRORS.tmp" 2>/dev/null; put_file "$MIRRORS"; fi
    rm -f "$CACHE/$1.parsed" "$CACHE/$1.meta"
    log "lists: removed $1"
}

source_enable() {
    source_exists "$1" || die "no such list"
    awk -F '\t' -v OFS='\t' -v id="$1" -v enabled="$2" '$1 == id { $2 = enabled } { print }' \
        "$SOURCES" > "$SOURCES.tmp" 2>/dev/null
    put_file "$SOURCES" || { storage_full; return 1; }
}

# --- downloading --------------------------------------------------------------

# _meta_failed ID MESSAGE: a download failed. The last good copy stays in
# use; "failing" keeps when the downloads started failing (for the
# supervisor's notification about lists that keep failing).
_meta_failed() {
    local failing_since
    failing_since="$(meta_get "$1" failing)"
    [ -n "$failing_since" ] || failing_since="$(now)"
    meta_set "$1" "status=error" "message=$2" "failing=$failing_since" "from="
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

# list_addresses ID URL: where that list can be had, the first to ask first: its
# own address, the user's mirrors for it, and those the module knows of.
list_addresses() { { echo "$2"; list_mirrors "$1"; builtin_mirrors "$2"; } | awk '!seen[$0]++'; }

# list_mirrors ID: the user's own mirrors of that list, in the order they were
# added.
list_mirrors() { [ ! -f "$MIRRORS" ] || sed -n "s/^$1$TAB//p" "$MIRRORS"; }

# builtin_mirrors URL: the mirrors of a list at that address that the module knows
# of, by the same path.
# - HaGeZi's lists on GitHub (and on jsDelivr, which has them from there): those he
#   names himself. GitHub has suspended his account more than once, the last time
#   on 2026-12-31.
# - StevenBlack's: jsDelivr has the same files.
builtin_mirrors() {
    local path hosts
    path=""; hosts=""
    case "$1" in
        https://raw.githubusercontent.com/hagezi/dns-blocklists/refs/heads/main/*) path="${1#*/refs/heads/main/}" ;;
        https://raw.githubusercontent.com/hagezi/dns-blocklists/main/*) path="${1#*/dns-blocklists/main/}" ;;
        https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/*) path="${1#*@latest/}" ;;
        https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@main/*) path="${1#*@main/}" ;;
        https://raw.githubusercontent.com/StevenBlack/hosts/refs/heads/master/*) hosts="${1#*/refs/heads/master/}" ;;
        https://raw.githubusercontent.com/StevenBlack/hosts/master/*) hosts="${1#*/hosts/master/}" ;;
    esac
    case "$path$hosts" in ''|*..*|*[!A-Za-z0-9._/-]*) return 0 ;; esac
    if [ -n "$hosts" ]; then echo "https://cdn.jsdelivr.net/gh/StevenBlack/hosts@master/$hosts"; return 0; fi
    echo "https://hagezi-mirror.dnsbunker.org/$path"
    echo "https://gitlab.com/hagezi/mirror/-/raw/main/dns-blocklists/$path"
}

# mirror_add ID ADDRESS, mirror_remove ID ADDRESS: with the storage full they fail,
# and the mirrors are as they were.
mirror_add() {
    { cat "$MIRRORS" 2>/dev/null; printf '%s\t%s\n' "$1" "$2"; } > "$MIRRORS.tmp" 2>/dev/null
    put_file "$MIRRORS" || { storage_full; return 1; }
    log "lists: $2 added as a mirror of $1"
}
mirror_remove() {
    grep -vxF -- "$1$TAB$2" "$MIRRORS" > "$MIRRORS.tmp" 2>/dev/null
    put_file "$MIRRORS" || { storage_full; return 1; }
    log "lists: $2 is no longer a mirror of $1"
}

# Only what has changed is fetched. A server says of a file what tells one version
# from another, an ETag or its date; sent along with the next question, it answers
# "not modified" (304) instead of the file. .meta keeps that, with what it is about:
#   address=   where the copy came from
#   etag=, modified=
#   parser=    a checksum of the blocklist.awk that made the copy
#   whole=     when it was last fetched whole

# _condition ID ADDRESS: the header that asks for that list only if it has changed;
# none when the copy in use is not what blocklist.awk would make of what that
# address had. Nor after a week: some servers might say "not modified" forever.
_condition() {
    local etag modified
    [ -s "$CACHE/$1.parsed" ] && [ "$(meta_get "$1" address)" = "$2" ] \
        && [ "$(meta_get "$1" parser)" = "$(_parser)" ] || return 0
    [ $(( $(now) - $(json_num "$(meta_get "$1" whole)") )) -lt "${UNBOUND_LISTS_WHOLE:-604800}" ] || return 0
    etag="$(meta_get "$1" etag)"; modified="$(meta_get "$1" modified)"
    if [ -n "$etag" ]; then printf 'If-None-Match: %s' "$etag"
    elif [ -n "$modified" ]; then printf 'If-Modified-Since: %s' "$modified"; fi
}
_parser() { md5sum < "$LIB_DIR/blocklist.awk" | cut -c1-12; }

# What curl reports beside its errors, in lines of their own (it makes them of
# each \n), and _reported KEY TEXT: one of these, as far as it is what it should be.
CURL_REPORT='%{stderr}\nunbound-dns http=%{http_code}\nunbound-dns etag=%header{etag}\nunbound-dns modified=%header{last-modified}\n'
_reported() {
    local value
    value="$(printf '%s\n' "$2" | sed -n "s/^unbound-dns $1=//p" | tail -n 1 | tr -d '\r')"
    [ "${#value}" -le 200 ] || return 0
    case "$1" in
        etag) case "$value" in *[!\!-~]*) return 0 ;; esac ;;
        modified) case "$value" in *[!A-Za-z0-9\ ,:]*) return 0 ;; esac ;;
    esac
    printf '%s' "$value"
}

# download_source ID URL: fetch + parse into the cache, from the first of its
# addresses that has it, unless the copy there is the same. Keeps the previous copy
# on any failure.
download_source() {
    local id url ca_file address result why_not mirror count
    id="$1"; url="$2"; why_not=""; mirror=""; result=1
    ca_file="$(ca_bundle)" || { _meta_failed "$id" "no CA certificates found"; return 1; }
    while IFS= read -r address; do
        # The first is the list's own; the mirrors stand in for it.
        [ "$address" = "$url" ] || { mirror="${address#https://}"; mirror="${mirror%%/*}"; }
        _download_from "$address" "$id" "$ca_file" "$mirror" < /dev/null; result=$?
        [ "$result" = 1 ] || [ "$result" = 2 ] || break
        # What is said of a failure is why its own address failed.
        [ -n "$why_not" ] || why_not="$download_error"
        [ "$result" = 1 ] || break
    done <<EOF
$(list_addresses "$id" "$url")
EOF
    case "$result" in
        0)
            count="$(grep -c '^B ' "$CACHE/$id.parsed")"
            meta_write "$id" "updated=$(now)" "status=ok" "message=" "count=$count" "from=$mirror" \
                "address=$address" "etag=$download_etag" "modified=$download_modified" "parser=$(_parser)" "whole=$(now)"
            log "lists: updated $url ($count domains${mirror:+, from $mirror: $why_not})" ;;
        3)
            meta_set "$id" "updated=$(now)" "status=ok" "message=" "failing=" "from=$mirror"
            log "lists: $url has not changed${mirror:+ on $mirror ($why_not)}" ;;
        *)
            _meta_failed "$id" "$why_not"
            log "lists: failed $url: $why_not"
            return 1 ;;
    esac
}

# _download_from ADDRESS ID CA_FILE [MIRROR]: that list from one address. A mirror
# is asked once only, as the network itself may be why the first one failed, and
# has to have something in the list. Returns 0 with a new copy and what tells it
# from another ($download_etag, $download_modified), and 3 when it is the one there
# is. Otherwise $download_error says why, and it returns 1 when another address may
# have it, 2 when that would not help (too big, no room).
#
# curl (TLS, HTTP, whatever server the address or its redirects lead to) runs as
# the unprivileged DL_UID, with only the "inet" group for network access.
# It cannot open anything under /data/adb itself: root hands it the CA
# bundle on fd 3 and takes the download from its stdout into run/.
# Android 17 keeps that user off local networks: let past to a list's server
# at home for as long as the download takes (localnet.sh).
_download_from() {
    local url id ca_file from_mirror retries download condition home_server at_home curl_status error result
    url="$1"; id="$2"; ca_file="$3"; from_mirror="$4"; download="$RUN/dl.$id"
    retries=2; [ -z "$from_mirror" ] || retries=0
    condition="$(_condition "$id" "$url")"; at_home=0
    set --
    [ -z "$condition" ] || set -- -H "$condition"
    ! home_server_open "$url" || { at_home=1; set -- "$@" --connect-to "$home_server"; }
    curl_status=0
    error="$("$BIN/dropexec" run "$DL_UID" "$DL_UID" "$UB_UID" \
            "$BIN/curl" -q --fail --silent --show-error --location \
            --proto '=https' --proto-redir '=https' --cacert /proc/self/fd/3 \
            --connect-timeout 20 --max-time 300 --retry "$retries" --retry-delay 3 \
            --max-filesize 104857600 --user-agent "unbound-dns-module" --compressed -w "$CURL_REPORT" \
            "$@" "$url" 3< "$ca_file" 2>&1 > "$download")" || curl_status=$?
    [ "$at_home" = 0 ] || home_server_close
    if [ "$curl_status" = 0 ] && [ -n "$condition" ] && [ "$(_reported http "$error")" = 304 ]; then
        result=3
    elif [ "$curl_status" = 0 ] && lists_parse "$download" "$CACHE/$id.parsed.new"; then
        if [ -s "$CACHE/$id.parsed.new" ] || [ -z "$from_mirror" ]; then
            mv -f "$CACHE/$id.parsed.new" "$CACHE/$id.parsed"
            download_etag="$(_reported etag "$error")"; download_modified="$(_reported modified "$error")"
            result=0
        else
            rm -f "$CACHE/$id.parsed.new"
            download_error="no domains in it"; result=1
        fi
    else
        rm -f "$CACHE/$id.parsed.new"
        download_error="$(limit_words "$curl_status")"; result=2
        if [ -z "$download_error" ]; then
            [ "$curl_status" = 0 ] || result=1
            download_error="$(printf '%s\n' "$error" | sed '/^unbound-dns /d; /^$/d' | awk '/^curl: \(/ { of_curl = $0 } { last = $0 } END { print (of_curl != "" ? of_curl : last) }' | tr -d '\000-\037' | cut -c1-160)"
            [ -n "$download_error" ] || download_error="download failed"
        fi
    fi
    rm -f "$download"
    return $result
}

# --- rebuilding blocklist.conf ------------------------------------------------

# Tagged lines (see lists_merge) from every enabled source, local file, the
# allowlist and your own blocklist. A list's exceptions are parsed as "A";
# they are passed on as "E", so that they never count as your allowlist.
_all_entries() {
    local id enabled name url file
    {
        [ -f "$SOURCES" ] && while IFS="$TAB" read -r id enabled name url; do
            [ "$enabled" = 1 ] && [ -f "$CACHE/$id.parsed" ] && cat "$CACHE/$id.parsed"
        done < "$SOURCES"
        for file in "$LOCAL_LISTS"/*; do
            [ -f "$file" ] || continue
            lists_parse "$file" "$RUN/local.parsed" && cat "$RUN/local.parsed"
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

# _inputs: a checksum of all that blocklist.conf is made from.
_inputs() {
    local id enabled name url file
    {
        block_type
        cat "$LIB_DIR/blocklist.awk" "$LIB_DIR/merge.awk"
        # shellcheck disable=SC2034  # only skipped
        [ ! -f "$SOURCES" ] || while IFS="$TAB" read -r id enabled name url; do
            [ "$enabled" = 1 ] && echo "list $id" && cat "$CACHE/$id.parsed"
        done < "$SOURCES"
        for file in "$LOCAL_LISTS"/* "$ALLOW" "$OWN_BLOCK"; do
            [ -f "$file" ] && echo "file $file" && cat "$file"
        done
    } 2>/dev/null | md5sum | cut -d' ' -f1
}

# blocklist_current: blocklist.conf is the one made from what there is now.
blocklist_current() { [ -f "$BLOCK_CONF" ] && [ "$(cat "$BLOCK_MADE" 2>/dev/null)" = "$(blocklist_id) $(_inputs)" ]; }

# lists_rebuild [noreload]: regenerate blocklist.conf and have Unbound load
# it (cache kept). "noreload" when the caller restarts Unbound anyway.
# Returns 1 when no new blocklist could be made (the old one stays), and 2
# when Unbound could not load it: the last one it loaded is then back in
# use, and run/blocklist.error (shown in the WebUI) says so until one loads.
# The supervisor is woken afterwards: the module list shows the count.
# shellcheck disable=SC2120  # ctl.sh passes "noreload"
lists_rebuild() {
    local result
    _lists_rebuild "$@"; result=$?
    wake_daemon
    return $result
}

_lists_rebuild() {
    local new_conf load_now inputs
    new_conf="$BLOCK_CONF.new"
    inputs="$(_inputs)"         # before it is read: a file changed meanwhile is seen next time
    _all_entries | lists_merge "$new_conf" "$RUN/count.new" "$(block_type)" || { rm -f "$new_conf"; return 1; }
    # Belt and braces: every line must be one we generate.
    if grep -Ev '^(server:|local-zone: "[a-z0-9_.-]+\." (always_nxdomain|always_null|transparent))$' "$new_conf" | grep -q .; then
        log "lists: generated config failed validation; keeping the old one"
        rm -f "$new_conf"; return 1
    fi
    chmod 0644 "$new_conf"
    load_now=0
    [ "${1:-}" != noreload ] && unbound_running && load_now=1
    # Kept by every start and reload; not by module versions before this one.
    [ "$load_now" = 1 ] && [ ! -f "$BLOCK_GOOD" ] && blocklist_keep blocklist.good
    mv -f "$new_conf" "$BLOCK_CONF"
    mv -f "$RUN/count.new" "$BLOCK_COUNT"
    # Whatever puts another one in its place (_blocklist_restore, say) gives it
    # another blocklist_id: then the next update makes it again.
    echo "$(blocklist_id) $inputs" > "$BLOCK_MADE"
    # Newer than one a fallback cut short held aside (daemon_main).
    rm -f "$RUN/blocklist.held" "$RUN/blocklist.held.count"
    rm -f "$RUN/blocklist.error"
    log "lists: blocklist rebuilt ($(cat "$BLOCK_COUNT") zones)"
    [ "$load_now" = 1 ] || return 0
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
    local message
    if [ -f "$BLOCK_GOOD" ]; then blocklist_install blocklist.good; else blocklist_empty; fi
    message="Unbound could not load the new blocklist ($1 domains), most likely for lack of memory, so the previous one ($(cat "$BLOCK_COUNT") domains) is in use again. Use fewer or smaller lists."
    printf '%s\n' "$message" > "$RUN/blocklist.error"
    log "lists: $message"
    restart_unbound_wait \
        || log "lists: Unbound does not answer yet with the previous blocklist; see the Unbound log"
    printf 'error: %s\n' "$message" >&2
}

# lists_update [force]: download due (or all, with force) enabled sources, then
# rebuild, if anything that goes into the blocklist has changed. Returns non-zero
# if any download failed, or Unbound could not load the result. That alone is no
# failed update: the next try then comes with the next regular refresh and fresh
# lists, not within the hour with the very blocklist Unbound just could not load.
lists_update() {
    local force hours failed rows id enabled name url updated rebuild_status
    force="${1:-0}"
    lock update || { echo "an update is already running" >&2; return 2; }
    hours="$(refresh_hours)"
    failed=0
    if [ -f "$SOURCES" ]; then
        # Read the list up front; downloads get no stdin, so none can take
        # the rest of it.
        rows="$(cat "$SOURCES")"
        while IFS="$TAB" read -r id enabled name url; do
            [ "$enabled" = 1 ] || continue
            updated="$(meta_get "$id" updated)"
            if [ "$force" != 1 ] && [ -n "$updated" ] && [ -f "$CACHE/$id.parsed" ] \
                && [ $(( $(now) - updated )) -lt $(( hours * 3600 )) ]; then
                continue
            fi
            download_source "$id" "$url" < /dev/null || failed=1
        done <<EOR
$rows
EOR
    fi
    if blocklist_current; then rebuild_status=0; log "lists: nothing has changed, so the blocklist stays as it is"
    else lists_rebuild; rebuild_status=$?; fi
    [ "$rebuild_status" = 0 ] || [ "$rebuild_status" = 2 ] || failed=1
    setting_set LAST_UPDATE "$(now)"
    setting_set LAST_UPDATE_OK "$([ $failed = 0 ] && echo 1 || echo 0)"
    unlock update
    wake_daemon
    [ "$rebuild_status" = 2 ] && return 1
    return $failed
}
