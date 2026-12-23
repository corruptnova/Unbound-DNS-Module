# Blocked lookups: what Unbound's log-local-actions says it blocked, folded
# into a small tally (names, counts, last time) while LOG_BLOCKED is 1, and
# kept out of unbound.log. Sourced by ctl.sh, after cachesave.sh.
# shellcheck shell=sh

BLOCKED_FILE="$LOGDIR/blocked"      # the tally; format in blocked.awk
BLOCKED_POS="$RUN/blocked.pos"      # how far into unbound.log it has been read

# blocked_mark_end: the log as it is now counts as read.
blocked_mark_end() {
    lock_wait blocked 10 || return 1
    _blocked_mark
    unlock blocked
}

# _blocked_setpos N: the read position, replaced in one step (a power cut
# leaves the old one or the new one, never an empty file).
_blocked_setpos() {
    printf '%s\n' "$1" > "$BLOCKED_POS.tmp" && mv -f "$BLOCKED_POS.tmp" "$BLOCKED_POS"
}

# _blocked_mark: the same, for a caller that holds the blocked lock.
_blocked_mark() {
    _bme="$(wc -c 2>/dev/null < "$UBLOG")"
    _blocked_setpos "$((${_bme:-0} + 0))"
}

# _blocked_state: the log's size in $_bfs and how far it has been read in
# $_bfp ($_bfr: as stored). A log smaller than the position is a new one (it
# was rotated), read from its start.
_blocked_state() {
    _bfs="$(wc -c 2>/dev/null < "$UBLOG")"; _bfs="$((${_bfs:-0} + 0))"
    _bfp=""
    [ -f "$BLOCKED_POS" ] && read -r _bfp < "$BLOCKED_POS"
    case "$_bfp" in ""|*[!0-9]*) _bfp=0 ;; esac
    _bfr="$_bfp"
    [ "$_bfs" -ge "$_bfp" ] || _bfp=0
}

# blocked_fold: the new complete lines of unbound.log into the tally. Does
# nothing while LOG_BLOCKED is 0 (no process started then) or when the log
# has not changed (no lock taken then). Always returns 0.
blocked_fold() {
    setting_var LOG_BLOCKED 0
    # shellcheck disable=SC2154  # _sv is set by setting_var (common.sh)
    [ "$_sv" = 1 ] && [ -f "$UBLOG" ] || return 0
    _blocked_state
    [ "$_bfs" -ne "$_bfr" ] || return 0
    lock_wait blocked 10 || return 0
    _blocked_fold
    unlock blocked
    return 0
}
# _blocked_fold: the same for a caller that holds the blocked lock (taking
# it twice would deadlock). The tally is replaced only by a whole new one,
# then the position moves; the new bytes are copied first so that what is
# counted is exactly what the position covers. A last line still being
# written waits for the next fold.
_blocked_fold() {
    setting_var LOG_BLOCKED 0
    # shellcheck disable=SC2154  # _sv is set by setting_var (common.sh)
    [ "$_sv" = 1 ] && [ -f "$UBLOG" ] || return 0
    _blocked_state
    [ "$_bfs" -ge "$_bfr" ] || _blocked_setpos 0
    [ "$_bfs" -gt "$_bfp" ] || return 0
    _bfi="$BLOCKED_FILE.tmp.$$.in"
    # Only the bytes seen above, up to the last newline.
    tail -c +"$((_bfp + 1))" "$UBLOG" 2>/dev/null | head -c "$((_bfs - _bfp))" > "$_bfi" 2>/dev/null
    _blocked_count "$_bfi" && [ "$_bfk" -gt 0 ] && _blocked_setpos "$((_bfp + _bfk))"
    rm -f "$_bfi"
    return 0
}

# _blocked_count FILE: FILE's complete lines (up to its last newline) into
# the tally, for a caller that holds the blocked lock. Sets $_bfk to the
# bytes counted. Returns 1, having counted nothing, when the new tally
# could not be written.
_blocked_count() {
    _bfc="$(wc -c < "$1")"
    if [ -z "$(tail -c 1 "$1")" ]; then _bfk="$_bfc"
    else _bfk="$((_bfc - $(tail -n 1 "$1" | wc -c)))"; fi
    [ "$_bfk" -gt 0 ] || return 0
    _bft="$BLOCKED_FILE.tmp.$$"
    true > "$_bft"; chmod 0600 "$_bft"
    # BusyBox awk exits 0 when its writes fail (a full disk): the new
    # tally must be there and start with its header line.
    if head -c "$_bfk" "$1" | LC_ALL=C awk -v tally="$BLOCKED_FILE" -v now="$(now)" \
            -f "$LIB_DIR/blocked.awk" > "$_bft" 2>/dev/null \
            && [ -s "$_bft" ] && IFS= read -r _bfh < "$_bft" && case "$_bfh" in "#$TAB"*) true ;; *) false ;; esac; then
        if cmp -s "$_bft" "$BLOCKED_FILE" 2>/dev/null; then rm -f "$_bft"
        else mv -f "$_bft" "$BLOCKED_FILE"; fi
        return 0
    fi
    rm -f "$_bft"; _bfk=0
    return 1
}

# blocked_clear: an empty tally from now, the log's end as the new start.
blocked_clear() {
    lock_wait blocked 10 || return 1
    _bct="$BLOCKED_FILE.tmp.$$"
    true > "$_bct"; chmod 0600 "$_bct"
    printf '#\t%s\t0\t0\n' "$(now)" > "$_bct"
    mv -f "$_bct" "$BLOCKED_FILE"
    _blocked_mark
    unlock blocked
}

# blocked_json: {"on":BOOL,"since":EPOCH,"total":N,"names":[...]}, the
# newest first. Names, zones and times are escaped here, in one pass.
blocked_json() {
    printf '{"on":%s,' "$(json_bool "$(opt LOG_BLOCKED)")"
    LC_ALL=C awk -v now="$(now)" '
        function esc(s,   i, c, o) {
            o = ""
            for (i = 1; i <= length(s); i++) {
                c = substr(s, i, 1)
                if (c < " ") continue
                if (c == "\\") o = o "\\\\"
                else if (c == "\"") o = o "\\\""
                else o = o c
            }
            return o
        }
        BEGIN { FS = "\t"; since = now; total = 0; n = 0 }
        NR == 1 && $1 == "#" { since = $2 + 0; total = $3 + 0; next }
        $4 != "" { n++; nm[n] = $4; zn[n] = $5; ct[n] = $2 + 0; tm[n] = $3 }
        END {
            printf "\"since\":%d,\"total\":%d,\"names\":[", since, total
            for (i = n; i >= 1; i--)
                printf "%s{\"name\":\"%s\",\"zone\":\"%s\",\"count\":%d,\"last\":\"%s\"}", \
                    (i < n ? "," : ""), esc(nm[i]), esc(zn[i]), ct[i], esc(tm[i])
            printf "]}\n"
        }' "$(if [ -f "$BLOCKED_FILE" ]; then echo "$BLOCKED_FILE"; else echo /dev/null; fi)" \
        || printf '"since":0,"total":0,"names":[]}\n'
}

# ublog_filter: stdin to stdout without the local-action lines that
# log-local-actions writes (the blocked lookups live in the tally; the other
# answers for local zones are not Unbound's own messages either). The inform
# types stay: a user adds those to custom.conf on purpose. Always succeeds.
ublog_filter() {
    grep -v -E ' info: [^ ]+ (always_[a-z]+|static|transparent|typetransparent|redirect|refuse|deny|nodata|noview|block_a|block_aaaa) [^ ]+@[0-9]+ ' || :
}
