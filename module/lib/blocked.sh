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

# _blocked_mark: the same, for a caller that holds the blocked lock.
_blocked_mark() {
    _bme="$(wc -c < "$UBLOG" 2>/dev/null)"
    printf '%s\n' "$((${_bme:-0} + 0))" > "$BLOCKED_POS"
}

# blocked_fold: the new complete lines of unbound.log into the tally. Does
# nothing while LOG_BLOCKED is 0. A smaller log than before is a new one (it
# was rotated). A last line still being written waits for the next fold.
# Always returns 0.
blocked_fold() {
    [ "$(opt LOG_BLOCKED)" = 1 ] && [ -f "$UBLOG" ] || return 0
    lock_wait blocked 10 || return 0
    _bfs="$(wc -c < "$UBLOG" 2>/dev/null)"; _bfs="$((${_bfs:-0} + 0))"
    _bfp="$(json_num "$(cat "$BLOCKED_POS" 2>/dev/null)")"
    [ "$_bfs" -ge "$_bfp" ] || _bfp=0
    _bft="$BLOCKED_FILE.tmp.$$"
    if [ "$_bfs" -gt "$_bfp" ]; then
        # Only the bytes seen above, up to the last newline.
        tail -c +"$((_bfp + 1))" "$UBLOG" 2>/dev/null | head -c "$((_bfs - _bfp))" > "$_bft.in" 2>/dev/null
        _bfc="$(wc -c < "$_bft.in")"
        if [ -z "$(tail -c 1 "$_bft.in")" ]; then _bfk="$_bfc"
        else _bfk="$((_bfc - $(tail -n 1 "$_bft.in" | wc -c)))"; fi
        if [ "$_bfk" -gt 0 ]; then
            : > "$_bft"; chmod 0600 "$_bft"
            if head -c "$_bfk" "$_bft.in" | LC_ALL=C awk -v tally="$BLOCKED_FILE" -v now="$(now)" \
                    -f "$LIB_DIR/blocked.awk" > "$_bft" 2>/dev/null; then
                if cmp -s "$_bft" "$BLOCKED_FILE" 2>/dev/null; then rm -f "$_bft"
                else mv -f "$_bft" "$BLOCKED_FILE"; fi
                printf '%s\n' "$((_bfp + _bfk))" > "$BLOCKED_POS"
            fi
        fi
        rm -f "$_bft" "$_bft.in"
    fi
    unlock blocked
    return 0
}

# blocked_clear: an empty tally from now, the log's end as the new start.
blocked_clear() {
    lock_wait blocked 10 || return 1
    _bct="$BLOCKED_FILE.tmp.$$"
    : > "$_bct"; chmod 0600 "$_bct"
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

# ublog_filter: stdin to stdout without the blocked-lookup lines, so they
# stay out of unbound.log (they live in the tally). Always succeeds.
ublog_filter() { grep -v -E ' info: [^ ]+ always_(nxdomain|null) ' || :; }
