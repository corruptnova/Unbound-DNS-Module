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
    ublog_state "$BLOCKED_POS"
    ublog_setpos "$BLOCKED_POS" "$log_size"
}

# blocked_fold: the new complete lines of unbound.log into the tally. Does
# nothing while LOG_BLOCKED is 0 (no process started then) or when the log
# has not changed (no lock taken then). Always returns 0.
blocked_fold() {
    setting_var LOG_BLOCKED 0
    [ "$setting_value" = 1 ] && [ -f "$UBLOG" ] || return 0
    ublog_state "$BLOCKED_POS"
    [ "$log_size" -ne "$log_read_to" ] || return 0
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
    local new_lines
    setting_var LOG_BLOCKED 0
    [ "$setting_value" = 1 ] && [ -f "$UBLOG" ] || return 0
    ublog_state "$BLOCKED_POS"
    [ "$log_size" -ge "$log_read_to" ] || ublog_setpos "$BLOCKED_POS" 0
    [ "$log_size" -gt "$log_from" ] || return 0
    new_lines="$BLOCKED_FILE.tmp.$$.in"
    ublog_new "$new_lines"
    _blocked_count "$new_lines" && [ "$whole_bytes" -gt 0 ] && ublog_setpos "$BLOCKED_POS" "$((log_from + whole_bytes))"
    rm -f "$new_lines"
    return 0
}

# _blocked_count FILE: FILE's complete lines (up to its last newline) into the
# tally, for a caller that holds the blocked lock; $whole_bytes: how many bytes
# those are. Returns 1, having counted nothing, when the new tally could not be
# written.
_blocked_count() {
    local new_tally header
    whole_lines "$1"
    [ "$whole_bytes" -gt 0 ] || return 0
    new_tally="$BLOCKED_FILE.tmp.$$"
    true > "$new_tally"; chmod 0600 "$new_tally"
    # BusyBox awk exits 0 when its writes fail (a full disk): the new
    # tally must be there and start with its header line.
    if head -c "$whole_bytes" "$1" | LC_ALL=C awk -v tally="$BLOCKED_FILE" -v now="$(now)" \
            -f "$LIB_DIR/blocked.awk" > "$new_tally" 2>/dev/null \
            && [ -s "$new_tally" ] && IFS= read -r header < "$new_tally" && case "$header" in "#$TAB"*) true ;; *) false ;; esac; then
        if cmp -s "$new_tally" "$BLOCKED_FILE" 2>/dev/null; then rm -f "$new_tally"
        else mv -f "$new_tally" "$BLOCKED_FILE"; fi
        return 0
    fi
    rm -f "$new_tally"
    return 1
}

# blocked_clear: an empty tally from now, the log's end as the new start.
blocked_clear() {
    local new_tally
    lock_wait blocked 10 || return 1
    new_tally="$BLOCKED_FILE.tmp.$$"
    true > "$new_tally"; chmod 0600 "$new_tally"
    printf '#\t%s\t0\t0\n' "$(now)" > "$new_tally"
    mv -f "$new_tally" "$BLOCKED_FILE"
    _blocked_mark
    unlock blocked
}

# blocked_json: {"on":BOOL,"since":EPOCH,"total":N,"names":[...]}, the
# newest first. Names, zones and times are escaped here, in one pass.
blocked_json() {
    printf '{"on":%s,' "$(json_bool "$(opt LOG_BLOCKED)")"
    LC_ALL=C awk -v now="$(now)" '
        function escaped(text,    i, char, result) {
            result = ""
            for (i = 1; i <= length(text); i++) {
                char = substr(text, i, 1)
                if (char < " ") continue
                if (char == "\\") result = result "\\\\"
                else if (char == "\"") result = result "\\\""
                else result = result char
            }
            return result
        }
        BEGIN { FS = "\t"; since = now; total = 0; names = 0 }
        NR == 1 && $1 == "#" { since = $2 + 0; total = $3 + 0; next }
        $4 != "" { names++; name[names] = $4; zone[names] = $5; count[names] = $2 + 0; last[names] = $3 }
        END {
            printf "\"since\":%d,\"total\":%d,\"names\":[", since, total
            for (i = names; i >= 1; i--)
                printf "%s{\"name\":\"%s\",\"zone\":\"%s\",\"count\":%d,\"last\":\"%s\"}", \
                    (i < names ? "," : ""), escaped(name[i]), escaped(zone[i]), count[i], escaped(last[i])
            printf "]}\n"
        }' "$(if [ -f "$BLOCKED_FILE" ]; then echo "$BLOCKED_FILE"; else echo /dev/null; fi)" \
        || printf '"since":0,"total":0,"names":[]}\n'
}

# ublog_filter: stdin to stdout without the local-action lines that
# log-local-actions writes (the blocked lookups live in the tally; the other
# answers for local zones are not Unbound's own messages either). The inform
# types stay: a user adds those to custom.conf on purpose. Nor what Android's C
# library prints there when Unbound first asks it for UTC: locked into its folder,
# it cannot open the time zone files, and takes UTC for what it is. Always succeeds.
ublog_filter() {
    grep -v -E ' info: [^ ]+ (always_[a-z]+|static|transparent|typetransparent|redirect|refuse|deny|nodata|noview|block_a|block_aaaa) [^ ]+@[0-9]+ |^__bionic_open_tzdata: .* when looking for (Etc/UTC|posixrules)!' || :
}
