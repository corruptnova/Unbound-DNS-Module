# Data directory setup, Private DNS handling and the supervisor loop.
# shellcheck shell=sh

module_version() { sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null; }
unbound_version() { sed -n 's/^unbound=\([^ ]*\).*/\1/p' "$BIN/BUILDINFO" 2>/dev/null; }

# ipv6_upstream: Unbound may reach servers over IPv6 (the phone has IPv6,
# and it is wanted).
ipv6_upstream() { [ -f "${UNBOUND_IF_INET6:-/proc/net/if_inet6}" ] && [ "$(opt UPSTREAM_IPV6)" = 1 ]; }

# conf_install TMP FILE: TMP replaces FILE in one step, readable by the
# Unbound user: a start, or a list update's reload, never reads a file
# half-written.
conf_install() {
    chown 0:"$UB_UID" "$1" 2>/dev/null
    if chmod 0640 "$1" && mv -f "$1" "$2"; then return 0; fi
    rm -f "$1"
    return 1
}

# write_runtime_conf [PORT FILE]: where Unbound listens (runtime.conf, port
# 5335, unless given), and whether it reaches servers over IPv6. The main one
# listens on 5339 too, for hotspot devices (hotspot.sh): both have the lists,
# only 5335 the zones for encrypted DNS servers (doh_zones), in view "phone".
# shellcheck disable=SC2120  # fallback.sh passes them, for the test Unbound
write_runtime_conf() {
    local port file addresses address zone
    port="${1:-$UB_PORT}"; file="${2:-$DATA/runtime.conf}"
    {
        echo "# Generated at every start by ctl.sh; do not edit."
        echo "server:"
        echo "    interface: 127.0.0.1@$port"
        if loopback6; then
            # The phone's IPv6 DNS is redirected to ::1, and Unbound listens
            # there only with do-ip6. Without IPv6 to servers, it then sends
            # from IPv4 alone.
            echo "    interface: ::1@$port"
            [ "$file" != "$DATA/runtime.conf" ] || echo "    interface: ::1@$HOT_PORT"
            echo "    do-ip6: yes"
            ipv6_upstream || echo "    outgoing-interface: 0.0.0.0"
        elif ipv6_upstream; then
            echo "    do-ip6: yes"
        else
            echo "    do-ip6: no"
        fi
        if [ "$file" = "$DATA/runtime.conf" ]; then
            echo "    interface: 127.0.0.1@$HOT_PORT"
            # Who may ask, and with which view, by port. No access-control
            # line for every address: one that matches wins over the port's.
            # So 127.x and ::1, which the ctl.sh and apps on the phone ask
            # from, need lines of their own.
            addresses="127.0.0.1"; loopback6 && addresses="$addresses ::1"
            for address in $addresses; do
                echo "    interface-action: $address@$port allow"
                echo "    interface-view: $address@$port phone"
                echo "    interface-action: $address@$HOT_PORT allow"
            done
            echo "    access-control: 127.0.0.0/8 allow"
            echo "    access-control-view: 127.0.0.0/8 phone"
            # Apps left out of the blocking (apps.sh): what comes from their
            # addresses is answered without the lists, but with Unbound's own
            # zones (localhost and such), for which the view needs a zone of
            # its own. Home network names are not among them: these go where
            # localnames.sh forwards them.
            for address in "$APP_SRC4/32" "$APP_SRC6/128"; do
                echo "    access-control: $address allow"
                echo "    access-control-view: $address apps"
            done
            echo "view:"
            echo '    name: "apps"'
            echo "    view-first: no"
            echo '    local-zone: "apps.invalid." static'
            for zone in $LOCAL_BUILTIN; do echo "    local-zone: \"$zone\" nodefault"; done
        fi
    } > "$file.tmp.$$" && conf_install "$file.tmp.$$" "$file"
}

# --- custom.conf ------------------------------------------------------------------
# Options custom.conf may not set: they would undo the chroot or the switch
# to the inet user (username, chroot, directory), make Unbound open files as
# root before it switches (pidfile, logfile, include), take it away from the
# supervisor (do-daemonize), or move it off loopback port 5335, where every
# source is allowed (port, interface, remote-control). unbound.conf also
# sets the scalar ones again after custom.conf.
CUSTOM_LOCKED="username chroot directory pidfile logfile do-daemonize port interface interface-automatic interface-automatic-ports include include-toplevel remote-control"

# custom_locked FILE: the locked options FILE sets, space-separated; nothing
# when there are none. Comments and quoted text do not count, told apart as
# Unbound does (util/configlexer.lex): # starts a comment only where a word
# could start, and \ takes the next character with it, a quote too. In doubt
# (a word like x:port:) it counts: this also checks what a backup brings.
custom_locked() {
    LC_ALL=C awk -v locked="$CUSTOM_LOCKED" '
        BEGIN { count = split(locked, name, " "); for (i = 1; i <= count; i++) is_locked[name[i]] = 1 }
        {
            # The line without its comment, and with what is quoted blanked.
            bare = ""; quote = ""; in_word = 0      # in_word: an unquoted one
            for (i = 1; i <= length($0); i++) {
                char = substr($0, i, 1)
                if (char == "\\") { i++; bare = bare "\\"; if (quote == "") in_word = 1; continue }
                if (quote != "") {
                    if (char == quote) { quote = ""; bare = bare char } else bare = bare " "
                    continue
                }
                if (char == "#" && !in_word) break
                in_word = 1
                if (char == "\"" || char == "\047") { quote = char; in_word = 0 }
                else if (char ~ /[ \t\r]/) in_word = 0
                bare = bare char
            }
            # Each option in it ("name:").
            bare = tolower(bare)
            while (match(bare, /(^|[^a-z0-9_-])[a-z][a-z0-9-]*[ \t]*:/)) {
                option = substr(bare, RSTART, RLENGTH); bare = substr(bare, RSTART + RLENGTH)
                sub(/^[^a-z]*/, "", option); sub(/[ \t]*:$/, "", option)
                if ((option in is_locked) && !(option in seen)) {
                    seen[option] = 1
                    found = found (found == "" ? "" : " ") option
                }
            }
        }
        END { printf "%s", found }' "$1" 2>/dev/null
}

# write_main_conf: unbound.conf from the module, without custom.conf when it
# sets a locked option ($RUN/custom.refused says which, for status). And which
# servers this configuration has on local networks (localnet.sh).
write_main_conf() {
    local new_conf locked_options
    new_conf="$CONF.tmp.$$"
    cp -f "$MODDIR/conf/unbound.conf" "$new_conf" || { rm -f "$new_conf"; return 1; }
    # A reload reads custom.conf as the Unbound user: readable to it, even
    # after an edit by hand as root.
    if [ -f "$DATA/custom.conf" ]; then
        chown 0:"$UB_UID" "$DATA/custom.conf" 2>/dev/null
        chmod 0640 "$DATA/custom.conf"
    fi
    locked_options="$(custom_locked "$DATA/custom.conf")"
    if [ -n "$locked_options" ]; then
        sed -i '/^include: "[^"]*\/custom\.conf"$/d' "$new_conf"
        if [ "$(cat "$RUN/custom.refused" 2>/dev/null)" != "$locked_options" ]; then
            log "custom.conf: not used, it sets $locked_options (the module's)"
        fi
        printf '%s\n' "$locked_options" > "$RUN/custom.refused"
    else
        rm -f "$RUN/custom.refused"
    fi
    localnet_servers
    conf_install "$new_conf" "$CONF"
}

# setup_data: create the data/chroot directory and refresh shipped config.
# Safe to run any number of times; never touches user files. While a supervisor
# and its Unbound run, what Unbound reads stays as it is: an update may wait for
# a reboot, and that Unbound reads these files again at each list update. New
# ones could end it (rules for a port it does not have) or make it refuse every
# app. A supervisor writes its own as it starts, when none of that runs.
setup_data() {
    local may_write
    may_write=1
    if daemon_running && unbound_running && [ -s "$CONF" ] && [ -s "$DATA/runtime.conf" ] && [ -s "$OPTIONS_CONF" ]; then
        may_write=0
    fi
    umask 022
    mkdir -p "$DATA" "$VAR" "$RUN" "$LOGDIR" "$LISTS" "$CACHE" "$LOCAL_LISTS"
    chmod 0700 "$RUN" "$LOGDIR" "$LISTS"
    chown "$UB_UID:$UB_UID" "$VAR" 2>/dev/null
    chmod 0750 "$VAR"
    migrate_var
    [ "$may_write" = 0 ] || write_main_conf
    cp -f "$MODDIR/conf/control.conf" "$CTRL_CONF.tmp.$$" && conf_install "$CTRL_CONF.tmp.$$" "$CTRL_CONF"
    [ -f "$DATA/custom.conf" ] || cp "$MODDIR/conf/custom.conf" "$DATA/custom.conf"
    [ -n "$(ub_read root.key 2>/dev/null)" ] || install_root_key "$MODDIR/conf/root.key"
    [ -f "$SOURCES" ] || true > "$SOURCES"
    [ -f "$ALLOW" ] || true > "$ALLOW"
    [ -f "$OWN_BLOCK" ] || true > "$OWN_BLOCK"
    [ -f "$STATS_FILE" ] || _stats_write 0 0 "$(now)"
    [ -f "$BLOCK_CONF" ] || printf 'server:\n' > "$BLOCK_CONF"
    [ -f "$BLOCK_COUNT" ] || echo 0 > "$BLOCK_COUNT"
    install_ca_bundle
    if [ "$may_write" = 1 ]; then write_runtime_conf; write_options_conf; fi

    # Unbound chroots here and runs as uid/gid $UB_UID: it may read the
    # config files and write only var/, which holds nothing but root.key.
    # Everything else stays root-only, and root never follows anything the
    # Unbound user could have put in var/ (see ub_read, install_root_key).
    chown 0:"$UB_UID" "$DATA" "$CONF" "$CTRL_CONF" "$DATA/custom.conf" \
        "$DATA/runtime.conf" "$BLOCK_CONF" 2>/dev/null
    chmod 0750 "$DATA"
    chmod 0640 "$CONF" "$CTRL_CONF" "$DATA/custom.conf" "$DATA/runtime.conf" "$BLOCK_CONF"
}

# install_root_key SRC: make SRC (a root-only file) the trust anchor that
# Unbound keeps up to date. Prepared in run/ and renamed over var/root.key,
# so a link left there is replaced, never followed; a folder left there is
# removed with remove_owned first.
install_root_key() {
    local new_key
    new_key="$RUN/root.key.new"
    rm -f "$new_key"
    cp "$1" "$new_key" || return 1
    chown "$UB_UID:$UB_UID" "$new_key" 2>/dev/null
    chmod 0644 "$new_key"
    if ! mv -f -T "$new_key" "$VAR/root.key" 2>/dev/null; then
        remove_owned "$VAR/root.key" "$UB_UID"
        mv -f -T "$new_key" "$VAR/root.key" 2>/dev/null || { rm -f "$new_key"; return 1; }
    fi
}

# migrate_var: earlier versions kept logs and the control socket in var/.
# Old logs are read with the Unbound user's rights, then the names removed
# (rm never follows a link).
migrate_var() {
    local name
    for name in module unbound; do
        [ -e "$LOGDIR/$name.log" ] && continue
        { ub_read "$name.log.1"; ub_read "$name.log"; } > "$LOGDIR/$name.log" 2>/dev/null
    done
    rm -f "$VAR/module.log" "$VAR/module.log.1" "$VAR/unbound.log" "$VAR/unbound.log.1" \
        "$VAR/unbound.stderr" "$VAR/unbound.sock"
}

# --- Private DNS (DNS-over-TLS in Android settings) bypasses port 53 --------

private_dns_disable() {
    local mode_now spec_now
    mode_now="$(settings get global private_dns_mode 2>/dev/null)" || return 1
    [ -n "$mode_now" ] || return 1
    [ "$mode_now" = off ] && return 0
    if [ -z "$(setting_get PRIVATE_DNS_SAVED)" ]; then
        setting_set PRIVATE_DNS_SAVED "$mode_now"
        spec_now="$(settings get global private_dns_specifier 2>/dev/null)"
        case "$spec_now" in ''|null) ;; *) setting_set PRIVATE_DNS_SAVED_SPEC "$spec_now" ;; esac
    fi
    settings put global private_dns_mode off >/dev/null 2>&1 || return 1
    log "private dns: turned off (was $mode_now); it would bypass Unbound"
}

private_dns_restore() {
    local saved_mode saved_spec
    saved_mode="$(setting_get PRIVATE_DNS_SAVED)"
    [ -n "$saved_mode" ] || return 0
    saved_spec="$(setting_get PRIVATE_DNS_SAVED_SPEC)"
    [ -n "$saved_spec" ] && settings put global private_dns_specifier "$saved_spec" >/dev/null 2>&1
    if [ "$saved_mode" = null ]; then
        settings delete global private_dns_mode >/dev/null 2>&1
    else
        settings put global private_dns_mode "$saved_mode" >/dev/null 2>&1
    fi
    setting_set PRIVATE_DNS_SAVED ""
    setting_set PRIVATE_DNS_SAVED_SPEC ""
    log "private dns: restored to $saved_mode"
}

# --- Unbound process ------------------------------------------------------------

# ublog_mark: where Unbound's log ends now, for ublog_since.
ublog_mark() { true >> "$UBLOG"; echo $(( $(wc -c < "$UBLOG") + 1 )); }

# ublog_since MARK: the lines Unbound has logged since ublog_mark gave MARK,
# without the blocked lookups (blocked.sh keeps those).
ublog_since() { tail -c +"$1" "$UBLOG" 2>/dev/null | ublog_filter | grep -v '^[[:space:]]*$'; }

# listen_lines: what in runtime.conf only a start takes: where Unbound
# listens (its addresses, and do-ip6: with "no", not on ::1 either), and
# where it sends from.
listen_lines() { grep -E '^[[:space:]]*(interface|do-ip6|outgoing-interface):' "$DATA/runtime.conf" 2>/dev/null; }

# listen_changed: runtime.conf would have Unbound listen or send otherwise
# than the running one started with, or that is not known. Only a start
# opens addresses; a reload does not.
listen_changed() {
    [ -f "$RUN/unbound.listen" ] || return 0
    [ "$(listen_lines)" != "$(cat "$RUN/unbound.listen")" ]
}

# start_unbound: start Unbound ($spawned_pid) and wait until it answers. Fails
# when it does not; why is in run/start_error then (unless it was stopped on
# purpose).
start_unbound() {
    local mark pid waited
    # custom.conf may have been edited by hand since the last start.
    write_main_conf
    localnet_tick               # its servers may be others now
    rm -f "$RUN/cache.max"      # the cache's limit, read again from this run
    # Only this Unbound, once it has loaded the saved cache, may save it: a
    # mark left by an earlier one could name it (pids repeat across reboots).
    rm -f "$RUN/cache.loaded"
    # Unbound logs to stderr (see unbound.conf). Only what this start wrote
    # is looked at when it fails.
    mark="$(ublog_mark)"
    # The blocklist this start reads, kept as the last one loaded once it
    # answers (whatever replaces blocklist.conf meanwhile).
    blocklist_keep blocklist.starting
    listen_lines > "$RUN/unbound.listen"
    # The certificate bundle this Unbound reads (only at its start): the
    # supervisor restarts it for DNS-over-TLS when the copy changes (trust.sh).
    { cksum < "$CA_IN_CHROOT" > "$RUN/ca.started.tmp" && mv -f "$RUN/ca.started.tmp" "$RUN/ca.started"; } 2>/dev/null \
        || rm -f "$RUN/ca.started" "$RUN/ca.started.tmp"
    _spawn_unbound
    pid="$spawned_pid"
    waited=0
    while [ "$waited" -lt "${UNBOUND_START_TIMEOUT:-90}" ]; do
        if ! alive "$pid"; then
            wait "$pid" 2>/dev/null
            _start_failed "$pid" "$mark"
            return 1
        fi
        if ubctl status >/dev/null 2>&1; then
            _start_succeeded "$pid"
            return 0
        fi
        # The way out works during a start too, which can take a minute or
        # more: a redirect kept while Unbound is not running goes at once
        # when falling back is turned on, the redirect off, or the module
        # disabled. Builtins only, as long as none of that happens.
        if [ "$redirect_applied" = 1 ] && { module_off || ! fail_closed; }; then
            redirect_drop
        fi
        sleep 1
        waited=$((waited + 1))
    done
    log "unbound: not ready after ${waited}s; stopping it"
    stop_unbound
    rm -f "$RUN/blocklist.starting" "$RUN/blocklist.starting.count"
    return 1
}

# _spawn_unbound: Unbound in the background, its pid in $spawned_pid and
# run/unbound.pid. It is started by a keeper ($keeper_pid), our child, that
# waits for it and wakes us at its end: the supervisor has no SIGCHLD handler
# (see "supervisor" below). The pid comes to us by way of the file. Should that
# be gone after a second (removed by something else), or empty (/data is full),
# Unbound is found as the keeper's child, and the file written again: waiting
# for it once left the phone without Unbound for good.
_spawn_unbound() {
    local tries
    rm -f "$RUN/unbound.pid"
    (
        "$BIN/unbound" -d -c "$CONF" >> "$UBLOG" 2>&1 &
        echo $! > "$RUN/unbound.pid"
        wait $!
        wake_daemon
    ) &
    keeper_pid=$!
    tries=0
    until _read_spawned_pid || ! proc_alive "$keeper_pid"; do
        sleep 0.1; tries=$((tries + 1))
        if [ "$tries" -ge 10 ] && _find_spawned_pid; then
            echo "$spawned_pid" > "$RUN/unbound.pid"
            return 0
        fi
    done
    _read_spawned_pid           # written just before the keeper ended
}

# _read_spawned_pid: $spawned_pid from run/unbound.pid. Fails while there is none.
_read_spawned_pid() {
    spawned_pid=""
    [ -s "$RUN/unbound.pid" ] && read -r spawned_pid 2>/dev/null < "$RUN/unbound.pid"
    [ -n "$spawned_pid" ]
}

# _find_spawned_pid: the same from /proc: the keeper has one child, Unbound.
_find_spawned_pid() {
    local process
    for process in /proc/[0-9]*; do
        spawned_pid="${process#/proc/}"
        child_of "$spawned_pid" "$keeper_pid" && proc_alive "$spawned_pid" && return 0
    done
    spawned_pid=""
    return 1
}

# _start_succeeded PID: Unbound answers. The blocklist it read is the last good
# one now, and it gets its cache back (before the redirect is).
_start_succeeded() {
    rm -f "$RUN/start_error"
    log "unbound: running (pid $1)"
    # Two names for one file cannot be renamed onto each other.
    if [ "$(blocklist_id "$RUN/blocklist.starting")" != "$(blocklist_id "$BLOCK_GOOD")" ]; then
        mv -f "$RUN/blocklist.starting" "$BLOCK_GOOD" 2>/dev/null
    fi
    mv -f "$RUN/blocklist.starting.count" "$BLOCK_GOOD.count" 2>/dev/null
    rm -f "$RUN/blocklist.starting"
    cache_load
}

# _start_failed PID MARK: Unbound ended before it answered. What it said since
# MARK is logged and kept until a start succeeds, for status and rollback
# messages.
_start_failed() {
    local output
    if [ "$(cat "$RUN/unbound.stopped" 2>/dev/null)" = "$1" ]; then
        # Stopped on purpose (a restart asked for meanwhile, as when settings
        # apply): no failure, for status or for the waiting settings change to
        # take for its own.
        log "unbound: stopped while starting"
    else
        output="$(ublog_since "$2")"
        log "unbound: failed to start: $(printf '%s\n' "$output" | tail -n 3 | tr '\n' ' ')"
        [ -n "$output" ] || output="Unbound exited during start without a message"
        # Replaced in one step so a status read never sees it empty.
        printf '%s\n' "$output" | tail -n 2 | tr '\n' ' ' > "$RUN/start_error.new"
        mv -f "$RUN/start_error.new" "$RUN/start_error"
    fi
    rm -f "$RUN/unbound.pid" "$RUN/blocklist.starting" "$RUN/blocklist.starting.count"
}

# start_failed_again: Unbound did not start. True once it has failed three
# times in a row with the same blocklist, the supervisor's back-off apart
# (5 s, then 10 s): only then is the blocklist blamed (blocklist_fallback),
# which keeps it out until the next list update. A start can fail for a
# reason that passes: memory short for a moment at boot, its port not free
# yet.
start_failed_again() {
    local blocklist
    blocklist="$(blocklist_id)"
    if [ "$blocklist" = "$failed_blocklist" ]; then
        failed_starts=$((failed_starts + 1))
    else
        failed_blocklist="$blocklist"; failed_starts=1
    fi
    [ "$failed_starts" -ge 3 ]
}

# blocklist_fallback: Unbound did not start, again (start_failed_again).
# The blocklist may be why: one written while Unbound was not running, or
# one too big for the memory free now. Start Unbound with the last
# blocklist it loaded, if that is another one, else with none; succeeds
# once Unbound runs. If it does not start without a blocklist either, the
# blocklist is not why: it goes back, and is not tried without again until
# it changes or Unbound has started ($cleared_blocklist). Never while a settings
# change or a list update runs: they check what they change themselves.
blocklist_fallback() {
    local blocklist domains started_with message
    blocklist="$(blocklist_id)"
    domains="$(json_num "$(cat "$BLOCK_COUNT" 2>/dev/null)")"
    { [ "$domains" -gt 0 ] && [ -n "$blocklist" ] && [ "$blocklist" != "$cleared_blocklist" ]; } || return 1
    lock apply || return 1
    lock update || { unlock apply; return 1; }
    blocklist_keep blocklist.held
    started_with=""
    if [ -f "$BLOCK_GOOD" ] && [ "$(blocklist_id "$BLOCK_GOOD")" != "$blocklist" ]; then
        log "lists: Unbound did not start with the blocklist ($domains domains) three times; trying the last one it loaded"
        blocklist_install blocklist.good
        start_unbound && started_with=previous
    fi
    if [ -z "$started_with" ]; then
        log "lists: Unbound did not start with the blocklist ($domains domains) three times; trying without one"
        blocklist_empty
        start_unbound && started_with=none
    fi
    case "$started_with" in
        previous) message="Unbound could not load the new blocklist ($domains domains), most likely for lack of memory, so the previous one ($(cat "$BLOCK_COUNT") domains) is in use again. Use fewer or smaller lists." ;;
        none) message="Unbound could not start with the blocklist ($domains domains), most likely for lack of memory, so it runs without one. Use fewer or smaller lists; the blocklist is tried again with the next list update." ;;
        *)
            blocklist_install blocklist.held
            cleared_blocklist="$(blocklist_id)"
            log "lists: Unbound does not start without a blocklist either, so the blocklist is not why; it is back" ;;
    esac
    rm -f "$RUN/blocklist.held" "$RUN/blocklist.held.count"
    if [ -n "$started_with" ]; then
        printf '%s\n' "$message" > "$RUN/blocklist.error"
        log "lists: $message"
    fi
    unlock update
    unlock apply
    [ -n "$started_with" ]
}

# --- statistics that survive restarts -------------------------------------------
# Unbound zeroes its counters on every restart and reload. stats.conf keeps
# running totals: before anything that resets Unbound, and every 5 minutes,
# the counters are added to it. "unbound-control stats" (unlike
# stats_noreset) reads and zeroes in one step, so nothing is counted twice.

STATS_FILE="$DATA/stats.conf"

stat_get() { setting_value="$(sed -n "s/^$1=//p" "$STATS_FILE" 2>/dev/null | tail -n 1)"; json_num "$setting_value"; }

_stats_write() {
    printf 'QUERIES=%s\nCACHE_HITS=%s\nSINCE=%s\n' "$1" "$2" "$3" > "$STATS_FILE.tmp" \
        && mv -f "$STATS_FILE.tmp" "$STATS_FILE"
}

_stats_lock() {
    local waited
    waited=0
    until lock stats; do
        [ "$waited" -ge 10 ] && return 1
        sleep 1; waited=$((waited + 1))
    done
}

# ub_counters [stats]: Unbound's counters since they were last zeroed, read with
# "stats_noreset" (or "stats", which zeroes them in the same step):
# $counted_queries queries, $counted_hits answered from the cache,
# $counted_misses needed the network, $counted_replies of those got a reply of
# any kind (in time: one that took Unbound longer than discard-timeout, 1.9 s,
# is not sent, nor counted), $counted_failures answered SERVFAIL or dropped for
# want of room, $counted_expired answered from an expired cache entry,
# $unbound_uptime seconds up, $cache_bytes bytes in the cache (answers and the
# records in them), $cache_answers answers and $cache_records records in it. 0
# for what Unbound does not say. One unbound-control call, no other process.
ub_counters() {
    local stats key value
    counted_queries=0; counted_hits=0; counted_misses=0; counted_replies=0; counted_failures=0; counted_expired=0
    unbound_uptime=0; cache_bytes=0; cache_answers=0; cache_records=0
    stats="$(ubctl "${1:-stats_noreset}" 2>/dev/null)" || return 1
    while IFS='=' read -r key value; do
        [ "$key" = time.up ] && value="${value%%.*}"
        case "$value" in ''|*[!0-9]*) continue ;; esac
        case "$key" in
            total.num.queries) counted_queries="$value" ;;
            total.num.cachehits) counted_hits="$value" ;;
            total.num.cachemiss) counted_misses="$value" ;;
            total.num.recursivereplies) counted_replies="$value" ;;
            num.answer.rcode.SERVFAIL|total.requestlist.exceeded) counted_failures=$((counted_failures + value)) ;;
            total.num.expired) counted_expired="$value" ;;
            time.up) unbound_uptime="$value" ;;
            mem.cache.message|mem.cache.rrset) cache_bytes=$((cache_bytes + value)) ;;
            msg.cache.count) cache_answers="$value" ;;
            rrset.cache.count) cache_records="$value" ;;
        esac
    done <<EOF
$stats
EOF
}

stats_bank() {
    local since
    unbound_running || return 0
    ub_counters stats || return 0
    _stats_lock || return 0
    since="$(stat_get SINCE)"; [ "$since" = 0 ] && since="$(now)"
    _stats_write $(( $(stat_get QUERIES) + counted_queries )) $(( $(stat_get CACHE_HITS) + counted_hits )) "$since"
    unlock stats
}

stats_reset() {
    stats_bank
    _stats_lock || return 1
    _stats_write 0 0 "$(now)"
    unlock stats
}

stop_unbound() {
    local pid waited
    pid="$(unbound_pid)"
    if alive "$pid" unbound; then
        # Stopped on purpose: a reload waiting for this Unbound must not
        # take its end for a configuration it could not load.
        echo "$pid" > "$RUN/unbound.stopped"
        stats_bank
        cache_save                          # loaded back at the next start
        ubctl stop >/dev/null 2>&1 || kill "$pid" 2>/dev/null
        waited=0
        while alive "$pid" && [ "$waited" -lt 10 ]; do sleep 1; waited=$((waited + 1)); done
        alive "$pid" && kill -9 "$pid" 2>/dev/null
    fi
    [ -n "$pid" ] && wait "$pid" 2>/dev/null
    # A running supervisor reacts to the exit at once: by now it may have
    # started a new Unbound, whose pid is in the file. So the file is left to it
    # (a start drops the old one; a pid that is gone counts as not running).
    if [ "${is_supervisor:-0}" = 1 ] || ! daemon_running; then rm -f "$RUN/unbound.pid"; fi
    return 0
}

# reload_unbound [fresh]: have Unbound read its configuration again, keeping
# its cache ("fresh": emptying it), and wait until it answers. Returns 0
# once it has loaded it.
# Returns 1 when it could not: "unbound-control reload" says "ok" before
# Unbound reads anything, and when Unbound then cannot load the
# configuration (or the phone has no memory for it), it exits; or it does
# not answer within UNBOUND_START_TIMEOUT seconds. Returns 2 when there is
# nothing to judge: Unbound did not get up to be asked, or was stopped on
# purpose meanwhile (a restart, a settings change). Its next start reads the
# configuration, and the supervisor deals with one it cannot start with.
reload_unbound() {
    local pid waited refused
    pid="$(unbound_pid)"
    waited=0
    # Still starting: it answers once it is up.
    until ubctl status >/dev/null 2>&1; do
        alive "$pid" unbound && [ "$waited" -lt "${UNBOUND_START_TIMEOUT:-90}" ] || return 2
        sleep 1; waited=$((waited + 1))
    done
    refused=0
    # Also marked before it: the reload drops the local zones' forwards, so the
    # supervisor lifts none of Unbound's own zones meanwhile (_localnames_make).
    true > "$RUN/localnames.reload"
    if [ "${1:-}" = fresh ]; then
        ubctl reload >/dev/null 2>&1 || refused=1
    else
        ubctl reload_keep_cache >/dev/null 2>&1 || ubctl reload >/dev/null 2>&1 || refused=1
    fi
    if [ "$refused" = 0 ]; then
        waited=0
        # Asked while it reloads, Unbound answers once the reload is done.
        while [ "$waited" -le "${UNBOUND_START_TIMEOUT:-90}" ] && alive "$pid" unbound; do
            ubctl status >/dev/null 2>&1 && alive "$pid" unbound && { netdns_reloaded; localnames_reloaded; return 0; }
            sleep 1; waited=$((waited + 1))
        done
    fi
    [ "$(cat "$RUN/unbound.stopped" 2>/dev/null)" = "$pid" ] && return 2
    return 1
}

# restart_unbound_wait [failfast]: have the supervisor start Unbound afresh
# and wait until it answers, with the redirect back if it is on. Whatever
# Unbound runs or is still starting is stopped first, so the one that
# answers has read the configuration as it is now. "failfast": give up as
# soon as the module log says this start failed.
restart_unbound_wait() {
    local log_lines limit waited
    log_lines="$(wc -l 2>/dev/null < "$MODLOG")"
    limit="$(apply_timeout)"
    touch "$RUN/restart"
    stop_unbound
    wake_daemon
    waited=0
    while [ "$waited" -lt "$limit" ]; do
        if unbound_running && ubctl status >/dev/null 2>&1; then
            redirect_settled && return 0
        fi
        if [ "${1:-}" = failfast ] && tail -n +"$(( ${log_lines:-0} + 1 ))" "$MODLOG" 2>/dev/null \
                | grep -q 'unbound: failed to start\|unbound: not ready'; then
            return 1
        fi
        sleep 1; waited=$((waited + 1))
    done
    return 1
}

# apply_timeout: seconds a restart may take until the redirect is settled.
# While Unbound cannot resolve, the supervisor asks the network's DNS servers
# themselves (up to 7 s), then the new Unbound, and that one twice through them:
# up to three probes more.
apply_timeout() {
    local seconds
    seconds="${UNBOUND_APPLY_TIMEOUT:-30}"
    [ -f "$RUN/health.error" ] && seconds=$((seconds + 3 * ${UNBOUND_PROBE_TIMEOUT:-10} + 7))
    echo "$seconds"
}

# look_timeout: seconds one health look may take at the most. The longest is in
# the network DNS fallback, once a check points at the server's name. For that
# check: the test Unbound's start and two probes of it, two of Unbound itself
# (hidename_try), and two through the network's servers (health_report). Then,
# for the look: those servers themselves (5 s), the test Unbound's start and two
# probes of it, and two through the network's servers.
look_timeout() {
    echo $(( 2 * ${UNBOUND_TEST_START_TIMEOUT:-10} + 10 * ${UNBOUND_PROBE_TIMEOUT:-10} + 5 ))
}

# redirect_settled: with Unbound up, the redirect is as it should be: on, off
# by choice, or held off because this very Unbound cannot resolve
# (health_tick asks a new one at once and writes its pid to run/bypass; a
# hold from before is no answer: that start may not even be over).
redirect_settled() {
    local held_for
    if [ "$(setting_get REDIRECT 1)" != 1 ] || redirect_active; then return 0; fi
    held_for=""
    read -r held_for 2>/dev/null < "$RUN/bypass"
    [ -n "$held_for" ] && [ "$held_for" = "$(unbound_pid)" ]
}

# --- health: running, but unable to resolve -------------------------------------
#
# Unbound can run and still not resolve what it has not cached: on a network
# that lets DNS through to its own servers only (some hotel, school and office
# Wi-Fi), one that blocks DNS-over-TLS, or with a clock so wrong that DNSSEC and
# TLS fail. Where the network says no, lookups fail with SERVFAIL; where it
# swallows them without a word, they get no answer at all, for minutes. Android
# need not notice: its own check asks Unbound too, which may still have the
# answer in its cache.
#
# While the redirect is on, the supervisor reads Unbound's counters every
# UNBOUND_HEALTH seconds (60; one unbound-control call). When the lookups that
# needed the network look like trouble (health_suspect), it asks Unbound for a
# name it cannot have cached. If Unbound cannot answer that either, and Android
# has a network, Unbound cannot resolve on it (_health_confirm, which tells
# that from a dead spot). With NETWORK_FALLBACK=1 (the default), Unbound then
# forwards to the network's DNS servers, so blocking goes on (the network DNS
# fallback, health_report); where that does not work either, the redirect is
# held off, so apps use the network's DNS without blocking, as while Unbound
# is down. With that setting off, this is only reported. Unbound is asked again
# after UNBOUND_HEALTH_RETRY seconds (30), then less and less often, up to every
# UNBOUND_MAINT seconds; once it can resolve again (in the fallback, a test
# Unbound shows it, see fallback.sh), all is as before. "ctl.sh redirect on"
# asks again at once (run/recheck).

# A name in .com, whose "no such name" proofs (NSEC3) Unbound cannot reuse
# from its cache for other names: each probe has to reach the network.
HEALTH_ZONE=com
# Why the redirect is held off in a dead spot ($health_said).
NOBODY_ANSWERS="the network's DNS servers do not answer either"

# health_suspect: the lookups since the last look that needed the network look
# like trouble. Either most of them failed ($health_failing is 1 then), or
# hardly any got an answer, one in five at the most: a server that does not
# answer is asked again and again, so SERVFAIL comes only after minutes, if at
# all. At least UNBOUND_HEALTH_MIN (5) of them, either way. On a slow network,
# too, replies may come too late to be counted, but the records in them are
# cached: with new ones there, it works. Blocked names count as answered from
# the cache, so they do not count here, nor do answers from an expired entry.
health_suspect() {
    local least lookups failures answers records
    ub_counters || return 1
    # Zeroed meanwhile (statistics snapshot, reload, restart): from zero.
    if [ "$counted_misses" -lt "$misses_seen" ] || [ "$counted_replies" -lt "$replies_seen" ] \
            || [ "$counted_failures" -lt "$failures_seen" ] || [ "$counted_expired" -lt "$expired_seen" ]; then
        misses_seen=0; replies_seen=0; failures_seen=0; expired_seen=0
    fi
    # The first look: which records are new, nobody knows.
    [ "$records_seen" -ge 0 ] || records_seen="$cache_records"
    # An expired answer counts as a lookup that needed the network and as a
    # reply, but not as a failure.
    lookups=$((counted_misses - misses_seen - (counted_expired - expired_seen)))
    failures=$((counted_failures - failures_seen))
    answers=$((counted_replies - replies_seen - (counted_expired - expired_seen) - failures))
    records=$((cache_records - records_seen))
    health_mark
    [ "$answers" -le 0 ] || unanswered_looks=0
    least="${UNBOUND_HEALTH_MIN:-5}"
    health_failing=0
    if [ "$failures" -ge "$least" ] && [ $((failures * 2)) -ge "$lookups" ]; then health_failing=1; return 0; fi
    [ "$lookups" -ge "$least" ] && [ $((answers * 5)) -le "$lookups" ] && [ $((records * 5)) -le "$lookups" ]
}

# health_mark: what Unbound has counted until now (ub_counters) does not count
# at the next look.
health_mark() {
    misses_seen="$counted_misses"; replies_seen="$counted_replies"
    failures_seen="$counted_failures"; expired_seen="$counted_expired"
    records_seen="$cache_records"
}

# health_ask [PORT]: Unbound (the one on PORT: the test Unbound) resolves a name
# it cannot have cached. The question is asked as the download user, which may
# use the network (group inet).
health_ask() { dns_answers "$DL_UID" "${1:-$UB_PORT}" "${UNBOUND_PROBE_TIMEOUT:-10}"; }

# dns_answers UID PORT SECONDS [ADDRESS...]: the DNS server on that port of
# this phone, or one of those at ADDRESS..., answers a question for such a name
# within SECONDS ("no such name" or an answer, either will do).
dns_answers() {
    local uid port seconds name
    uid="$1"; port="$2"; seconds="$3"; shift 3
    name="$(od -An -N6 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
    [ -n "$name" ] || name="p$$x$(now)"
    case "$("$BIN/dropexec" probe "$uid" "$uid" "$UB_UID" "$port" "$name.$HEALTH_ZONE" "$seconds" "$@" 2>/dev/null)" in
        0|3) return 0 ;;
    esac
    return 1
}

# health_forget: Unbound forgets what it knows of the servers it asks: it leaves
# one that stopped answering alone for a while, and remembers failed DNSSEC
# checks. Its next answers say how things are now.
health_forget() {
    ubctl flush_infra all >/dev/null 2>&1
    ubctl flush_bogus >/dev/null 2>&1
}

# health_probe: health_ask, once Unbound has forgotten all that and dropped the
# lookups it is working on: one from a dead spot can go on for minutes after it,
# and new questions for that name wait for it. The apps ask again.
health_probe() { health_drop; health_ask; }
health_drop() {
    health_forget
    ubctl flush_requestlist >/dev/null 2>&1
}

# health_ask_network: in $network_answers, 1 when one of the network's own DNS
# servers ($net_dns) answers when asked itself; 0 also when they are not to be
# used at all. Each look asks them before it asks Unbound for the last time:
# the other way round, a connection that comes back in between would look like
# a network that lets lookups through to its own servers only.
health_ask_network() {
    network_answers=0
    [ "$(opt NETWORK_FALLBACK)" = 1 ] || return 0
    ! netdns_answers 5 || network_answers=1
}

# health_network: Android has a network that apps could use instead. Where
# that cannot be told, it counts as yes. Its DNS servers are read with it
# (netdns_read): health_report uses them if it comes right after
# ($net_just_read 1).
health_network() {
    netdns_read
    net_just_read=1
    [ "$net_none" != 1 ]
}

# health_why: the likely causes, for the upstream in use. DNS-over-TLS can be
# blocked on its own (port 853) where plain DNS gets through, so Recursive is
# suggested then. Whether the server's name is why, the module finds out
# itself (hidename.sh).
health_why() {
    if [ "$(opt RESOLVER)" = recursive ]; then
        echo "the network may let DNS through only to its own servers, or the phone's clock may be wrong"
    else
        echo "the network may block encrypted DNS, or the phone's clock may be wrong; choosing Recursive in Settings may help"
    fi
}

# health_netkey: in $health_key, what a look at the network depends on: which
# one, its DNS servers, and whether it waits for a sign-in.
health_netkey() {
    health_key="$net_id $net_dns"
    case "&$net_capabilities&" in *"&CAPTIVE_PORTAL&"*) health_key="$health_key captive" ;; esac
}

# health_over WHY: Unbound resolves again.
health_over() {
    health_clear
    # What failed before does not count again.
    ub_counters && health_mark
    log "health: $1"
    uptime_now; health_next=$((uptime + ${UNBOUND_HEALTH:-60}))
}

# health_report [nocheck]: Unbound cannot resolve: fall back as the settings
# say, and say so in run/health.error and the log. Then a check of the network,
# for the reason (not with "nocheck").
health_report() {
    local cause until_when message
    [ "${net_just_read:-0}" = 1 ] || netdns_read
    net_just_read=0
    health_netkey; health_key_seen="$health_key"
    hidename_failed
    fallback_works=0; fallback_why_not=""
    if [ "$(opt NETWORK_FALLBACK)" = 1 ]; then
        _fall_back_to_network
        # Stopping: the supervisor's exit puts Unbound back as it was.
        stopping && return 0
    fi
    if hidename_is blocked; then
        cause="This network blocks encrypted DNS, and hiding the server's name did not help"
        until_when="until Unbound can resolve again"
    else
        cause="Unbound cannot resolve names on this network ($(health_why))"
        until_when="until it can again"
    fi
    if [ "$fallback_works" = 1 ]; then
        rm -f "$RUN/bypass"
        health_said=""
        # What failed before does not count again.
        ub_counters && health_mark
        message="$cause, so the network's DNS servers answer. Blocking still works, but DNSSEC is off and the network sees your lookups."
    elif [ "$(opt NETWORK_FALLBACK)" = 1 ]; then
        netdns_end
        echo "$child_pid" > "$RUN/bypass"
        if [ "$health_said" != "$fallback_why_not" ]; then
            log "health: $fallback_why_not; redirect held off"
            health_said="$fallback_why_not"
        fi
        message="$cause, so apps use the network's DNS, without blocking, $until_when."
    else
        netdns_end
        rm -f "$RUN/bypass"
        health_said=""
        message="$cause. DNS fails $until_when, as falling back to the network's DNS is off in Settings."
    fi
    if [ "$(cat "$RUN/health.error" 2>/dev/null)" != "$message" ]; then
        printf '%s\n' "$message" > "$RUN/health.error"
        log "health: $message"
    fi
    [ "${1:-}" = nocheck ] || [ "$(opt RESOLVER)" = recursive ] || netcheck_start
}

# _fall_back_to_network: have Unbound ask the network's DNS servers ($net_dns).
# $fallback_works is 1 when that resolves; if not, $fallback_why_not says why.
_fall_back_to_network() {
    local is_new
    if [ -z "$net_dns" ]; then
        fallback_why_not="no DNS servers found for this network"
        return 0
    fi
    # Not when they did not answer themselves (health_ask_network): a switch,
    # and back, empties Unbound's cache.
    if [ "$network_answers" != 1 ]; then
        fallback_why_not="$NOBODY_ANSWERS"
        return 0
    fi
    # Switched again at each check, as a reload drops it. Written first, so
    # that netdns_end switches back a half-done switch too.
    is_new=1; [ "$(cat "$RUN/netdns" 2>/dev/null)" = "$child_pid $net_dns" ] && is_new=0
    echo "$child_pid $net_dns" > "$RUN/netdns"
    if ! upstream_network $net_dns; then
        fallback_why_not="Unbound did not take the network's DNS servers"
    elif _health_probe_twice; then
        fallback_works=1
        [ "$is_new" = 0 ] || log "health: switched to the network's DNS servers ($net_dns)"
    else
        fallback_why_not="Unbound cannot resolve through the network's DNS servers either"
    fi
}

# health_clear: nothing to report (it resolves again, or the redirect was
# turned off). Unbound goes back to its own upstream.
health_clear() {
    netdns_end
    hidename_clear
    cannot_resolve=0; unanswered_looks=0; health_said=""; test_start_said=""
    misses_seen=0; replies_seen=0; failures_seen=0; expired_seen=0; records_seen=-1
    rm -f "$RUN/bypass" "$RUN/health.error" "$RUN/recheck" "$RUN/reloaded"
}

# health_tick: on each pass while Unbound runs and the redirect is wanted: can
# Unbound resolve? Every UNBOUND_HEALTH seconds (60) while it can, more and more
# seldom while it cannot ($health_wait), and at once when something says so.
health_tick() {
    [ -f "$RUN/reloaded" ] && netdns_reapply
    if [ "$cannot_resolve" = 1 ]; then _health_tick_down; else _health_tick_up; fi
}

# _health_tick_up: it could resolve at the last look. Asked only when its own
# counters look like trouble (health_suspect). If it cannot any more,
# $cannot_resolve becomes 1, and $health_wait is how long until it is asked
# again: longer each time.
_health_tick_up() {
    local confirmed
    rm -f "$RUN/recheck"        # asked for just as it resolved again: nothing to look at
    [ "$uptime" -ge "$health_next" ] || return 0
    health_next=$((uptime + ${UNBOUND_HEALTH:-60}))
    health_suspect || return 0
    if hidename_suspect; then ub_counters && health_mark; return 0; fi
    _health_confirm; confirmed=$?
    stopping && return 0                # cut short: stopping
    # The questions asked here are lookups too, but no app's.
    ub_counters && health_mark
    [ "$confirmed" = 0 ] || return 0
    cannot_resolve=1; health_wait="${UNBOUND_HEALTH_RETRY:-30}"
    rm -f "$RUN/netcheck.new"           # the user's own, from before
    health_report
    uptime_now; health_next=$((uptime + health_wait)); health_wait=$((health_wait * 2))
}

# _health_confirm: Unbound's lookups look like trouble. Returns 0 when it cannot
# resolve on this network, and something has to be done about it. Asked in turn:
# - Unbound. It answers when only some sites' servers are gone, or when the
#   network is slow; what it knows of its servers is worth keeping then.
# - The network's own DNS servers, unless they are not to be used at all.
# - Unbound again, from scratch: the connection may just have come back, and no
#   lookup should go to the network's servers for nothing.
# When nobody answers, that is most likely a dead spot, and passes. Holding the
# redirect off then would let lookups through unblocked after it, until the next
# look, so that waits until nobody answers at UNBOUND_HEALTH_LOOKS (3) looks in a
# row.
_health_confirm() {
    # SERVFAIL can come from what Unbound remembers: forgotten first, though not
    # again and again while a few names go on failing.
    if [ "$health_failing" = 1 ] && [ "$uptime" -ge "$health_forget_next" ]; then
        health_forget
        health_forget_next=$((uptime + maintenance_every))
    fi
    if health_ask; then unanswered_looks=0; return 1; fi
    # No network at all: falling back would not help, and coming back would
    # wait for the next look.
    if stopping || ! health_network; then return 1; fi
    health_ask_network
    stopping && return 1
    if health_probe; then unanswered_looks=0; return 1; fi
    # Asked again: that took a while.
    if stopping || ! health_network; then return 1; fi
    # With falling back off nothing is held off, so there is nothing to wait for.
    if [ "$network_answers" = 1 ] || [ "$(opt NETWORK_FALLBACK)" != 1 ]; then return 0; fi
    # No server that Unbound can use is known: then lookups that fail tell a
    # network that refuses them, as in a dead spot they get no answer.
    if [ -z "$net_dns" ] && [ "$health_failing" = 1 ]; then return 0; fi
    unanswered_looks=$((unanswered_looks + 1))
    [ "$unanswered_looks" != 1 ] || log "health: no DNS server answers (a dead spot?)"
    [ "$unanswered_looks" -ge "${UNBOUND_HEALTH_LOOKS:-3}" ]
}

# _health_probe_twice: twice, so that one lost packet on the way out does not
# decide; not a second time once the supervisor is stopping.
_health_probe_twice() { health_probe || { ! stopping && health_probe; }; }

# _health_tick_down: it could not resolve at the last look. Can it again?
_health_tick_down() {
    [ -f "$RUN/recheck" ] && health_next=0
    # A check of the network has ended, and says why it cannot resolve. Before
    # the next lines: what is done about it is a look at this network, so it is
    # not looked at again at once if it is another one, or has other servers.
    if [ -e "$RUN/netcheck.new" ]; then
        if hidename_act; then
            health_over "this network blocks encrypted DNS by the server's name; with the name hidden, Unbound resolves again"
            return 0
        fi
        stopping && return 0
        uptime_now
    fi
    # Another network, or other servers, or signed in: looked at within a
    # pass, not at the next check (dumpsys once every UNBOUND_POLL seconds). So
    # is the end of a dead spot: until then, lookups go unblocked.
    if [ "$uptime" -ge "$health_netlook_next" ]; then
        health_netlook_next=$((uptime + poll_every))
        netdns_read; health_netkey
        if [ -z "$net_id" ]; then :
        elif [ "$health_key" != "$health_key_seen" ]; then health_next=0
        elif [ "$health_said" = "$NOBODY_ANSWERS" ] && netdns_answers 2; then health_next=0
        fi
    fi
    [ "$uptime" -ge "$health_next" ] || return 0
    # No network (between two networks): nothing to find out, so all stays as
    # it is, the fallback too, until the next check.
    if ! health_network; then
        rm -f "$RUN/recheck"
        uptime_now; health_next=$((uptime + health_wait))
        return 0
    fi
    health_ask_network
    stopping && return 0
    if _health_resolves_again; then
        stopping || health_over "Unbound resolves again; all DNS goes to it"
        return 0
    fi
    stopping && return 0                # cut short: stopping
    health_report
    rm -f "$RUN/recheck"
    uptime_now; health_next=$((uptime + health_wait))
    health_wait=$(( health_wait * 2 > maintenance_every ? maintenance_every : health_wait * 2 ))
}

# _health_resolves_again: Unbound could resolve on its own upstream. In the
# fallback it asks the network's servers, so the test Unbound tells.
_health_resolves_again() {
    local status
    if ! netdns_switched; then health_probe; return; fi
    test_unbound_check; status=$?
    if [ "$status" = 2 ] && ! stopping; then
        # It did not start (something else has its port, say): Unbound itself
        # is asked, on its own upstream, for one probe, so the fallback cannot
        # outlast what caused it.
        if [ -z "$test_start_said" ]; then
            log "health: the test Unbound did not start ($(test_unbound_why)); asking Unbound itself"
            test_start_said=1
        fi
        status=1
        upstream_restore && { health_probe; status=$?; }
        # Back on its own upstream and resolving: nothing is left to switch
        # back (a second switch back could mean a second reload). Not
        # resolving, it is switched again by the caller's health_report.
        [ "$status" = 0 ] && rm -f "$RUN/netdns"
    fi
    return "$status"
}

# --- scheduled list refresh -----------------------------------------------------

refresh_due() {
    local hours interval
    grep -q "^[0-9a-f]*${TAB}1${TAB}" "$SOURCES" 2>/dev/null || return 1
    locked update && return 1
    hours="$(refresh_hours)"
    interval=$((hours * 3600))
    # After a failed refresh, try again within the hour.
    [ "$(setting_get LAST_UPDATE_OK 1)" = 1 ] || [ "$interval" -le 3600 ] || interval=3600
    [ $(( $(now) - $(setting_get LAST_UPDATE 0) )) -ge "$interval" ]
}

# rotate_logs: both live in the root-only log/ folder. Unbound keeps
# unbound.log open as its stderr, so that one is copied and emptied. The
# blocked lookups are counted first and left out of the copy.
rotate_logs() {
    local unwanted_done blocked_done
    if [ -f "$MODLOG" ] && [ "$(wc -c < "$MODLOG")" -gt 524288 ]; then
        mv -f "$MODLOG" "$MODLOG.1"
    fi
    if [ -f "$UBLOG" ] && [ "$(wc -c < "$UBLOG")" -gt 524288 ]; then
        # One lock from the count to the emptying: nothing written between them
        # is lost. Without the lock (busy), the log waits for the next check.
        lock_wait blocked 10 || return 0
        _blocked_fold
        # The lines about to move away are scanned for Unbound's spoofing
        # warning (cachesave.sh): before the copy, and once more for what
        # arrived meanwhile, all under the unwanted lock to the emptying and
        # the new positions. Busy: the log waits for the next check.
        lock_wait unwanted 10 || { unlock blocked; return 0; }
        _unwanted_scan_locked
        if ublog_filter < "$UBLOG" > "$UBLOG.1.tmp" && mv -f "$UBLOG.1.tmp" "$UBLOG.1"; then
            _unwanted_scan_locked
            # The blocked lookups logged since the first count: the copy
            # leaves them out.
            _blocked_fold
            # What Unbound wrote after that scan is taken just before the
            # emptying, scanned, kept in the copy, and its blocked lookups
            # past the count above are counted.
            ublog_pos "$UNWANTED_POS"
            unwanted_done="$log_read_to"
            ublog_pos "$BLOCKED_POS"; blocked_done="$log_read_to"
            tail -c +"$((unwanted_done + 1))" "$UBLOG" > "$RUN/ublog.tail" 2>/dev/null
            if true > "$UBLOG"; then
                ublog_setpos "$BLOCKED_POS" 0
                ublog_setpos "$UNWANTED_POS" 0
                if [ -s "$RUN/ublog.tail" ]; then
                    ublog_filter < "$RUN/ublog.tail" >> "$UBLOG.1"
                    unwanted_found "$RUN/ublog.tail" || :
                    setting_var LOG_BLOCKED 0
                    if [ "$setting_value" = 1 ] && [ "$blocked_done" -ge "$unwanted_done" ]; then
                        tail -c +"$((blocked_done - unwanted_done + 1))" "$RUN/ublog.tail" > "$RUN/ublog.tail.b" 2>/dev/null
                        _blocked_count "$RUN/ublog.tail.b" || :
                    fi
                fi
            fi
            rm -f "$RUN/ublog.tail" "$RUN/ublog.tail.b"
        fi
        unlock unwanted
        unlock blocked
    fi
}

module_off() { [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ]; }

# --- status in the root manager's module list -----------------------------------
# The manager shows the description from module.prop. The supervisor puts a
# short status in front of it, "[status] description", like the WebUI's
# status card, so that a problem shows without opening the WebUI. The file
# is only written when the status changes.

# module_status [TEXT]: show "[TEXT] " before the module's own description;
# without TEXT, the description alone. TEXT holds no "]". Replaced in one
# step, so the manager never reads half a file, and written to disk before
# that, so a power cut leaves the old file or the new one, never an empty
# one: without module.prop the manager no longer knows the module.
module_status() {
    local prop_file line
    prop_file="$MODDIR/module.prop"
    [ -f "$prop_file" ] || return 0
    if {
        while IFS= read -r line || [ -n "$line" ]; do
            case "$line" in
                description=*)
                    line="${line#description=}"
                    printf 'description=%s%s\n' "${1:+[$1] }" "${line#\[*\] }" ;;
                *) printf '%s\n' "$line" ;;
            esac
        done < "$prop_file"
    } > "$prop_file.new"; then
        sync -d "$prop_file.new" 2>/dev/null || sync
        mv -f "$prop_file.new" "$prop_file"
    else
        rm -f "$prop_file.new"
    fi
}

# thousands N: N with commas between groups of three digits, in $with_commas.
thousands() {
    local rest
    rest="$1"; with_commas=""
    while [ "${#rest}" -gt 3 ]; do
        with_commas=",${rest#"${rest%???}"}$with_commas"
        rest="${rest%???}"
    done
    with_commas="$rest$with_commas"
}

# module_status_line: the status as things are now, in $status_line, and the
# kind of problem it shows, if any, in $problem (see problem_tick). Runs on
# every pass of the supervisor, so it starts no process. $resolver_shown is the
# resolver Unbound started with.
module_status_line() {
    local domains
    problem=""
    if ! child_alive; then
        # fail_closed is called only here: it overwrites $setting_value, read
        # below.
        if [ "$redirect_applied" = 1 ] && fail_closed; then
            status_line="⚠ Not running · DNS is blocked until Unbound runs (falling back is off)"
        else
            status_line="⚠ Not running · Unbound does not start, so apps use the network's DNS"
        fi
        problem=notrunning
        return 0
    fi
    domains=""
    read -r domains 2>/dev/null < "$BLOCK_COUNT"
    case "$domains" in ''|*[!0-9]*) domains=0 ;; esac
    setting_var REDIRECT 1
    if [ "$setting_value" != 1 ]; then
        status_line="Redirect off · Unbound runs, but apps use the network's DNS"
    elif [ -f "$RUN/bypass" ]; then
        status_line="⚠ Not blocking · Unbound cannot resolve on this network, so apps use the network's DNS"
        problem=heldoff
        if hidename_is blocked; then
            status_line="⚠ Not blocking · This network blocks encrypted DNS, so apps use the network's DNS"
            problem=dotblocked
        fi
    elif [ -f "$RUN/netdns" ]; then
        # Before health.error, which says why while in the fallback too.
        _blocking_text "$domains" "still blocked"
        status_line="⚠ Network DNS fallback · Unbound cannot resolve here · $blocking_text"
        problem=netdns
        if hidename_is blocked; then
            status_line="⚠ Network DNS fallback · This network blocks encrypted DNS · $blocking_text"
            problem=dotblocked
        fi
    elif [ -f "$RUN/health.error" ]; then
        status_line="⚠ Cannot resolve on this network · DNS lookups fail until Unbound can resolve"
        problem=dnsfail
        if hidename_is blocked; then
            status_line="⚠ DNS lookups fail · This network blocks encrypted DNS"
            problem=dotblocked
        fi
    elif [ "$redirect_applied" != 1 ]; then
        status_line="Running · Applying the redirect"
    else
        _status_line_running "$domains"
    fi
}

# _status_line_running DOMAINS: the same ($status_line, and $problem) where all
# works, or only a list does not.
_status_line_running() {
    _blocking_text "$1" blocked
    if [ -f "$RUN/blocklist.error" ]; then
        if [ "$1" = 0 ]; then blocking_text="Not blocking: the blocklist did not load"
        else blocking_text="$blocking_text; the new blocklist did not load"; fi
        problem=blocklist
    fi
    status_line="${problem:+⚠ }Running · ${resolver_shown:+$resolver_shown · }$blocking_text"
    setting_var LAST_UPDATE_OK 1
    if [ "$setting_value" != 1 ]; then
        status_line="$status_line · Last list update failed"
        [ -z "$problem" ] && [ -n "$late_lists" ] && problem=lists
    fi
}

# _blocking_text DOMAINS WORDS: "12,345 domains WORDS", in $blocking_text.
_blocking_text() {
    thousands "$1"
    case "$1" in
        0) blocking_text="No blocklist" ;;
        1) blocking_text="1 domain $2" ;;
        *) blocking_text="$with_commas domains $2" ;;
    esac
}

# --- notifications for lasting problems ------------------------------------------
# A problem the module list shows that lasts UNBOUND_NOTIFY_AFTER seconds
# (10 minutes) is posted as an Android notification as well: Unbound not
# starting, DNS failing, held off or going through the network's DNS
# servers on a network, a blocklist that did not load, and lists that have
# failed to download for a day. That the network blocks encrypted DNS is
# certain once it is shown (hidename.sh), so it is posted at once, in place
# of the general one. Once per problem, and the same kind again only after
# UNBOUND_NOTIFY_AGAIN seconds (6 hours), so a network that keeps failing
# does not keep notifying. Android lets no script take a notification back:
# it stays until dismissed, and the module list shows how things are now.

NOTIFY_TAG=unbound-dns

# notify_post TITLE TEXT: post the module's notification, replacing the one
# before. As the shell user, so that it comes from the Shell app on every
# version (where it can be turned off): recent Android files a root
# caller's under a made-up package, "root". Returns 2 before Android 10,
# which has no command for it.
notify_post() {
    local cmd_path
    [ "${android_sdk:-0}" -ge 29 ] 2>/dev/null || return 2
    cmd_path="$(command -v cmd)" || return 1
    "$BIN/dropexec" run 2000 2000 - "$cmd_path" notification post -S bigtext \
        -i @stat_sys_warning -t "$1" "$NOTIFY_TAG" "$2" >/dev/null 2>&1 3<&-
}

# lists_late_check: in $late_lists, the enabled lists whose downloads have
# failed for UNBOUND_NOTIFY_LISTS_AFTER seconds (a day), and in
# $late_list_name the first one's name.
lists_late_check() {
    local time_now id enabled name _url failing_since
    late_lists=""; late_list_name=""
    setting_var LAST_UPDATE_OK 1
    [ "$setting_value" = 1 ] || [ ! -f "$SOURCES" ] && return 0
    time_now="$(now)"
    while IFS="$TAB" read -r id enabled name _url; do
        [ "$enabled" = 1 ] && [ "$(meta_get "$id" status)" = error ] || continue
        failing_since="$(json_num "$(meta_get "$id" failing)")"
        [ "$failing_since" -gt 0 ] && [ $((time_now - failing_since)) -ge "${UNBOUND_NOTIFY_LISTS_AFTER:-86400}" ] || continue
        late_lists=$((${late_lists:-0} + 1))
        [ -n "$late_list_name" ] || late_list_name="$name"
    done < "$SOURCES"
}

# notify_problem KIND: post the notification for a kind of problem.
notify_problem() {
    local title text
    case "$1" in
        notrunning) title="Unbound DNS is not running"
            if [ "$redirect_applied" = 1 ] && fail_closed; then
                text="Unbound keeps failing to start, and falling back to the network's DNS is off, so DNS is blocked until it runs. The module's WebUI shows why."
            else
                text="Unbound keeps failing to start, so apps use the network's DNS without blocking. The module's WebUI shows why."
            fi ;;
        netdns) title="Network DNS fallback"
            text="Unbound cannot resolve names on this network, so the network's DNS servers answer. Blocking still works, but DNSSEC is off and the network sees your lookups." ;;
        heldoff) title="Blocking is off on this network"
            text="Unbound cannot resolve names on this network, so apps use the network's DNS without blocking until it can again." ;;
        dnsfail) title="DNS fails on this network"
            text="Unbound cannot resolve names on this network, and falling back to the network's DNS is off in the module's settings." ;;
        dotblocked) title="This network blocks encrypted DNS"
            text="Hiding the server's name did not help."
            if [ -f "$RUN/bypass" ]; then
                text="$text Apps use the network's DNS for now, without blocking."
            elif [ -f "$RUN/netdns" ]; then
                text="$text The network's own DNS answers for now: your blocklists still work, but the network can see your lookups."
            else
                text="$text Lookups fail here, as falling back to the network's DNS is off in the module's settings. Choosing Recursive there may help."
            fi ;;
        blocklist) title="The blocklist did not load"
            text="$(cat "$RUN/blocklist.error" 2>/dev/null)"
            [ -n "$text" ] || text="Unbound runs with an older blocklist or none. The module's WebUI shows why." ;;
        lists)
            if [ "$late_lists" = 1 ]; then title="A blocklist does not download"
                text="\"$late_list_name\" has failed to download for a day. The module's WebUI shows why."
            else title="$late_lists blocklists do not download"
                text="\"$late_list_name\" and $((late_lists - 1)) more have failed to download for a day. The module's WebUI shows why."
            fi ;;
        *) return 1 ;;
    esac
    notify_post "$title" "$text"
    case $? in
        0) log "notify: $title" ;;
        2) log "notify: not posted, as Android before 10 cannot: $title"; return 1 ;;
        *) log "notify: could not post: $title"; return 1 ;;
    esac
}

# problem_tick: run after module_status_line; posts once a problem has
# lasted long enough.
problem_tick() {
    local last_posted
    if [ "$problem" != "$problem_timed" ]; then
        problem_timed="$problem"; problem_since="$uptime"; problem_posted=0
    fi
    [ -n "$problem" ] && [ "$problem_posted" = 0 ] || return 0
    [ "$problem" = dotblocked ] || [ $((uptime - problem_since)) -ge "${UNBOUND_NOTIFY_AFTER:-600}" ] || return 0
    # Off: looked at again on each pass, so turning notifications on while
    # the problem lasts still posts it.
    setting_var NOTIFY 1
    [ "$setting_value" = 1 ] || return 0
    problem_posted=1
    # When this kind was last posted (kinds are the fixed names above).
    eval "last_posted=\"\${problem_posted_at_$problem:-}\""
    if [ -n "$last_posted" ] && [ $((uptime - last_posted)) -lt "${UNBOUND_NOTIFY_AGAIN:-21600}" ]; then
        return 0
    fi
    notify_problem "$problem" && eval "problem_posted_at_$problem=\$uptime"
}

# --- supervisor -------------------------------------------------------------------
#
# Event-driven so it costs next to nothing while the phone is awake:
#   - Between passes we wait for a sleep of ours. Whatever should have us
#     look at once cuts it short (wake_daemon: a "wake" file, and the sleep
#     stopped): ctl.sh (WebUI, Action button) after changing anything, a list
#     update at its end, and Unbound's end (its keeper, start_unbound).
#   - inotifyd watches the module folder and wakes us the moment the manager
#     creates "disable" or "remove". Without inotifyd we look every 10 s.
#   - We keep no signal handlers while we run. In busybox 1.38's ash, a
#     signal with a trap leaves a flag set that nothing clears; from then on
#     "read" goes round forever at full CPU. So no SIGCHLD; SIGUSR1, which
#     versions before this one sent to wake us, is ignored; SIGTERM and
#     SIGINT have us exec a fresh shell for the cleanup (daemon_exit_cmd).
#     "wait -n" is no way out either: busybox 1.38's returns only for a job
#     that exited with 0.
#   - Every UNBOUND_POLL seconds (30) we look for stop/disable flags (shell
#     builtins) and check that the redirect's jump is still in the small nat
#     table (one iptables-save, which takes no lock). Legacy iptables
#     announces no rule changes, so rules removed by something else can only
#     be found by looking; only the missing parts are put back. The phone's
#     addresses are read too (shell builtins): the network is read only when
#     they change, for the local names (localnames.sh). With a DNS server at
#     home, Android's exceptions for it are looked at (localnet.sh).
#   - Every UNBOUND_MAINT seconds (300) we do the heavier checks: the IPv6
#     and DoT-block rules (the filter table is large), list refresh due,
#     statistics, logs, the network for the local names.

# uptime_now: whole seconds since boot in $uptime, without starting a process.
uptime_now() {
    local seconds _idle
    read -r seconds _idle < /proc/uptime
    uptime="${seconds%%.*}"
}

# proc_alive PID: the process exists and is not a zombie (builtins only).
proc_alive() {
    local stat_line
    [ -n "$1" ] || return 1
    stat_line=""
    read -r stat_line 2>/dev/null < "/proc/$1/stat" || return 1
    case "$stat_line" in *") Z "*) return 1 ;; esac
    return 0
}

# child_alive: our Unbound child is running.
child_alive() { proc_alive "$child_pid"; }

# fail_closed: falling back to the network's DNS is off and the redirect is
# on, so apps' DNS must never reach the network's servers, not even while
# Unbound is not running. Shell builtins only (its default, 1, is on).
fail_closed() {
    setting_var NETWORK_FALLBACK 1
    [ "$setting_value" = 0 ] || return 1
    setting_var REDIRECT 1
    [ "$setting_value" = 1 ]
}

# redirect_tick: on each pass while the redirect is wanted: applied if it is
# not; rebuilt on a maintenance pass when the apps it lets past changed; our
# rules that something else removed put back (the IPv4 jump on each pass,
# everything on maintenance passes); IPv6 as NETWORK_FALLBACK says now. Then
# the apps left out of the blocking, on maintenance passes (one installed
# again has a new uid) and when one was chosen or taken back (ctl.sh app-add);
# the Wi-Fi login app's rules on maintenance passes and after a repair.
# redirect_apply sees to both itself. Where it fails, nothing of ours is left:
# so does a repair that fails, by way of it. Last, hotspot devices' rules.
redirect_tick() {
    local scope sync_apps was_applied
    scope=dns; [ "$maintenance" = 1 ] && scope=all
    sync_apps="$maintenance"; was_applied="$redirect_applied"
    if [ "$redirect_applied" = 0 ]; then
        redirect_apply && redirect_applied=1; sync_apps=0
    elif [ "$maintenance" = 1 ] && exempt_changed; then
        redirect_apply "redirect: rebuilt, as the apps it lets past changed (uids $exempt_now)" || redirect_applied=0
        sync_apps=0
    elif hotspot_flipped; then
        redirect_apply "redirect: rebuilt, as the setting for hotspot devices changed" || redirect_applied=0
        sync_apps=0
    elif redirect_missing "$scope"; then
        if redirect_repair; then sync_apps=1    # IPv6 may be without it now
        else redirect_apply || redirect_applied=0; sync_apps=0; fi
    fi
    [ "$redirect_applied" = 1 ] || return 0
    if [ "$maintenance" = 1 ]; then redirect_v6_sync retry; else redirect_v6_sync; fi
    [ "$was_applied" = 0 ] || redirect_linklocal      # redirect_apply just did it
    if [ "$sync_apps" = 1 ] || [ -e "$RUN/apps.changed" ]; then
        rm -f "$RUN/apps.changed"           # before the list is read
        apps_sync
        [ "$sync_apps" = 0 ] || login_sync
    fi
    hotspot_sync
}

# redirect_drop: no redirect while Unbound is not running (falling back on,
# the redirect turned off, or the module disabled during a start).
redirect_drop() {
    redirect_remove; redirect_applied=0
    setting_var REDIRECT 1
    if [ "$setting_value" = 1 ]; then log "redirect: removed because Unbound is not running"
    else log "redirect: off (turned off by user)"; fi
}

# nap SECONDS: the supervisor's sleep, which wake_daemon cuts short. Always
# with SIGKILL: for a moment after the fork the child still has the
# supervisor's traps, and a SIGTERM then is lost.
nap() {
    local sleep_pid
    sleep "$1" &
    sleep_pid=$!
    echo "$sleep_pid" > "$RUN/daemon.sleep"
    # A wake since the caller's last look found no sleep to cut short.
    [ -f "$RUN/wake" ] && kill -9 "$sleep_pid" 2>/dev/null
    wait "$sleep_pid" 2>/dev/null
    rm -f "$RUN/daemon.sleep"
}

# watch_start: run inotifyd (busybox or toybox); it sleeps in the kernel until
# something happens to one of so many of these ($watch_count):
#   1. the module folder: a file is created ("n") or renamed into it ("y");
#   2. ip_forward: Android writes it ("c") as a hotspot starts or ends;
#   3. rt_tables: netd writes it ("w") as a network comes up or goes (for
#      localnet.sh, and networks remembered in hidename.sh).
# One that cannot watch them all ends (_watch_check).
# The masks start with a spare letter because toybox 0.8.9 skips the first
# one after ":".
watch_start() {
    set -- "$MODDIR:nny"
    [ "$watch_count" -lt 2 ] || set -- "$@" "$SYSNET/ipv4/ip_forward:cc"
    [ "$watch_count" -lt 3 ] || set -- "$@" "$RT_TABLES:ww"
    inotifyd "$LIB_DIR/notify.sh" "$@" >/dev/null 2>&1 &
    watch_pid=$!
    echo "$watch_pid" > "$RUN/daemon.watch"        # for daemon_exit_cmd
}

# all_down [keep]: no redirect (first, so apps use the network's DNS at once),
# no Unbound, no test Unbound, no exceptions for them, and nothing left to
# report. "keep" leaves the redirect in place.
all_down() {
    [ "$1" = keep ] || redirect_remove
    stop_unbound
    test_unbound_stop
    localnet_clear
    health_clear
}

# takeover_keeps: a hot install is switching supervisors (run/takeover) and
# falling back is off, so the redirect must stay across the switch-over. Never
# when the module is disabled or removed.
takeover_keeps() {
    [ -f "$RUN/takeover" ] && ! module_off && fail_closed
}

# down_for_takeover: all_down, keeping the redirect during a takeover.
down_for_takeover() {
    if takeover_keeps; then all_down keep; else all_down; fi
}

# daemon_main: "ctl.sh daemon", the supervisor, until it is stopped or the
# module disabled.
daemon_main() {
    setup_data
    if daemon_running; then echo "daemon already running" >&2; return 0; fi
    # No signal handlers while we run (see above): SIGUSR1 ignored, and a
    # stop by signal done by a fresh shell, which ignores any further one.
    # Set before our pid is there for anyone to signal.
    trap '' USR1
    trap 'trap "" TERM INT; exec sh "$MODDIR/ctl.sh" daemon-exit' TERM INT
    echo $$ > "$RUN/daemon.pid"
    _supervisor_start
    while ! stopping && ! module_off; do
        _supervisor_pass || break
        _supervisor_sleep
    done
    daemon_exit
}

# _supervisor_start: nothing left over from an earlier run, and what the passes
# keep between them.
_supervisor_start() {
    rm -f "$RUN/stop" "$RUN/wake" "$RUN/daemon.sleep" "$RUN/daemon.watch" \
        "$RUN/apps.kernel" "$RUN/apps.old" "$RUN/apps.failed" "$RUN/login.failed" \
        "$RUN/linklocal.failed" "$RUN/hotspot.failed" "$RUN/hotspot.notc"
    is_supervisor=1
    log "daemon: started ($(module_version), unbound $(unbound_version))"
    # What the root manager's module list shows, and the resolver named in it.
    status_shown="Starting"; resolver_shown=""
    module_status "$status_shown"
    android_sdk="$(getprop ro.build.version.sdk 2>/dev/null)"

    # Start from a clean slate: Unbound must be our own child, and rules
    # left behind by an earlier run must not point at nothing. A takeover
    # keeps the redirect (if falling back is off) and is done with its marker.
    down_for_takeover
    localnet_start
    rm -f "$RUN/takeover" "$RUN/redirect.seen"
    rm -f "$RUN/blocklist.starting" "$RUN/blocklist.starting.count"
    cache_leftovers
    hidename_start
    _blocklist_held_back

    poll_every="${UNBOUND_POLL:-30}"            # seconds, as all of these
    maintenance_every="${UNBOUND_MAINT:-300}"

    # What the passes keep between them. "..._next" and "..._until" are times
    # ($uptime, in seconds); "..._said" keeps a line from being logged again on
    # every pass.
    #
    # Unbound and its keeper; when to start it again after a failure, and the
    # wait after the next one.
    child_pid=""; keeper_pid=""
    next_start=0; start_backoff=5
    # How often in a row it did not start with one blocklist, and which
    # (blocklist_id); the one it did not start without either, so that is not
    # why (blocklist_fallback).
    failed_starts=0; failed_blocklist=""; cleared_blocklist=""
    # 1: our firewall rules are in; 1: Private DNS was seen to since the boot.
    redirect_applied=0; kept_said=""; private_dns_done=0
    # The problem on hand (problem_tick), since when, and whether its
    # notification is out; how many lists have not downloaded for a day.
    problem_timed=""; problem_since=0; problem_posted=0; late_lists=""
    tab_checked=0; tab_failure_said=""          # see logintab_tick
    watch_restarted=0               # 1: look soon whether the new one stays
    watch_count=2; [ ! -e "$RT_TABLES" ] || watch_count=3
    watch_start
    uptime_now; next_maintenance="$uptime"
    # The next save of the cache, and how many answers the last one held.
    cache_save_next=$((uptime + ${UNBOUND_CACHE_SAVE:-1800})); cache_saved_count=""
    # The health check: its next look, and when Unbound may be told again to
    # forget what it knows of its servers. While Unbound cannot resolve: the next
    # look at the network, and the network it was last asked on ($health_key).
    health_next=$((uptime + ${UNBOUND_HEALTH:-60})); health_forget_next=0
    health_netlook_next=0; health_key_seen=""; health_said=""; test_start_said=""
    network_answers=0
}

# _blocklist_held_back: a fallback cut short (the phone shut down meanwhile)
# held the full blocklist aside: it goes back, unless a list update has written
# a newer one since (lists_rebuild drops it then). Without its count, the
# fallback had not changed blocklist.conf yet.
_blocklist_held_back() {
    [ -f "$RUN/blocklist.held" ] && lock update || return 0
    if [ -f "$RUN/blocklist.held" ] && [ -f "$RUN/blocklist.held.count" ]; then
        blocklist_install blocklist.held
        log "lists: the blocklist a cut-short fallback held aside is back"
    fi
    rm -f "$RUN/blocklist.held" "$RUN/blocklist.held.count"
    unlock update
}

# _supervisor_pass: one look at everything. Fails when the supervisor was
# stopped meanwhile and nothing more is to be put in place.
_supervisor_pass() {
    [ -f "$RUN/wake" ] && rm -f "$RUN/wake"     # this pass looks at everything
    # ctl.sh redirect waits for a pass that began after its change (one
    # under way may have read the old setting and still be applying it).
    [ -e "$RUN/redirect.asked" ] && mv -f "$RUN/redirect.asked" "$RUN/redirect.seen"
    uptime_now
    maintenance=0
    if [ "$uptime" -ge "$next_maintenance" ]; then
        maintenance=1; next_maintenance=$((uptime + maintenance_every))
    fi
    if [ -f "$RUN/restart" ]; then          # user asked: retry right away
        rm -f "$RUN/restart"
        next_start=0; start_backoff=5
    fi

    localnet_tick                           # before Unbound asks anyone
    child_alive || _pass_unbound_down
    if child_alive; then _pass_unbound_up || return 1; fi
    # No redirect, no app's rule: an app would be without any DNS. For one
    # that could not be removed with it (builtins only if there is none).
    [ "$redirect_applied" = 1 ] || { hotspot_clear; apps_clear; login_clear; linklocal_clear; }
    localnet_hotspot
    # The redirect is as this pass's setting wants: ctl.sh redirect may
    # answer.
    [ -e "$RUN/redirect.seen" ] && rm -f "$RUN/redirect.seen"
    logintab_tick

    [ "$maintenance" = 1 ] && lists_late_check
    # Settings applied with a reload (ctl.sh): the resolver now in use.
    if [ -f "$RUN/settings.reloaded" ]; then
        rm -f "$RUN/settings.reloaded"
        resolver_shown="$(resolver_label "$(opt RESOLVER)")"
    fi
    blocked_fold
    child_alive && localnames_tick
    module_status_line
    if [ "$status_line" != "$status_shown" ]; then
        module_status "$status_line"
        status_shown="$status_line"
    fi
    problem_tick

    if [ "$maintenance" = 1 ]; then
        rotate_logs
        unwanted_scan
        stats_bank
        cache_tick
        ca_tick
    fi
    _watch_check
    return 0
}

# _pass_unbound_down: Unbound is not running: the redirect stays or goes, as the
# settings say, and Unbound is started when it is time to.
_pass_unbound_down() {
    # Its keeper is done with it, or about to be: reaped if done.
    proc_alive "$keeper_pid" || { [ -n "$keeper_pid" ] && wait "$keeper_pid" 2>/dev/null; }
    child_pid=""
    if fail_closed; then
        # Falling back is off: while Unbound is down, apps' DNS fails
        # (nothing listens on its port) instead of going to the network's
        # servers. At the supervisor's start it goes in before Unbound first
        # answers. A hold from before is over.
        rm -f "$RUN/bypass"
        redirect_tick
        if [ "$redirect_applied" = 1 ] && [ -z "$kept_said" ]; then
            log "redirect: kept while Unbound is not running (falling back is off)"
            kept_said=1
        fi
    elif [ "$redirect_applied" = 1 ]; then
        redirect_drop
    fi
    [ "$uptime" -ge "$next_start" ] || return 0
    if start_unbound || { start_failed_again && blocklist_fallback; }; then
        child_pid="$spawned_pid"
        start_backoff=5; cleared_blocklist=""; failed_starts=0; kept_said=""
        # The resolver it started with (see also settings.reloaded).
        resolver_shown="$(resolver_label "$(opt RESOLVER)")"
        # A new Unbound (new settings, perhaps): ask it at once.
        [ "$cannot_resolve" = 1 ] && health_next=0
        # It forwards no local zone yet: localnames_apply force, later in
        # this pass, once the redirect is back.
        true > "$RUN/localnames.reload"
    else
        uptime_now
        next_start=$((uptime + start_backoff))
        start_backoff=$(( start_backoff * 2 > 300 ? 300 : start_backoff * 2 ))
    fi
}

# _pass_unbound_up: Unbound is running: can it resolve, and the redirect as that
# and the settings say. Fails when the supervisor was stopped meanwhile: no
# redirect for an Unbound about to go.
_pass_unbound_up() {
    # Its pid, by which ctl.sh knows that it runs: the file can have been removed, or
    # be empty since /data was full.
    [ -s "$RUN/unbound.pid" ] || echo "$child_pid" > "$RUN/unbound.pid"
    hidename_tick
    setting_var REDIRECT 1
    if [ "$setting_value" = 1 ]; then
        health_tick
        stopping && return 1
        if [ ! -f "$RUN/bypass" ]; then
            redirect_tick
        elif [ "$redirect_applied" = 1 ]; then
            redirect_remove; redirect_applied=0
            log "redirect: held off while Unbound cannot resolve"
        fi
        if [ "$private_dns_done" = 0 ] && [ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ]; then
            private_dns_disable && private_dns_done=1
        fi
    else
        [ "$cannot_resolve" = 1 ] && health_clear
        if [ "$redirect_applied" = 1 ]; then
            redirect_remove; redirect_applied=0
            log "redirect: off (turned off by user)"
        fi
    fi
    if [ "$maintenance" = 1 ] && refresh_due; then
        log "lists: scheduled refresh"
        sh "$MODDIR/ctl.sh" update-lists >/dev/null 2>&1 &
    fi
    return 0
}

# _watch_check: inotifyd ended, or there is none: started again with one thing
# less to watch; if the last of them ends too, we look for "disable" every
# 10 s instead.
_watch_check() {
    [ -n "$watch_pid" ] && ! proc_alive "$watch_pid" || return 0
    wait "$watch_pid" 2>/dev/null
    watch_pid=""; rm -f "$RUN/daemon.watch"
    if [ "$watch_count" -gt 1 ]; then
        watch_count=$((watch_count - 1))
        watch_start
        watch_restarted=1           # look soon whether this one stays
    else
        [ "$poll_every" -gt 10 ] && poll_every=10
        log "daemon: inotifyd not available; checking for disable every $poll_every s"
    fi
}

# _supervisor_sleep: until the next poll, a retry is due or a wake comes
# (Unbound's end is one), whichever comes first. Not at all when woken during
# the pass (a long health look, say): that wake would be lost.
_supervisor_sleep() {
    local pause
    [ -f "$RUN/wake" ] && return 0
    pause="$poll_every"
    # A hotspot or a network just appeared: Android sets them up in steps.
    if { [ "$redirect_applied" = 1 ] && [ "${hot_looks_left:-0}" -gt 0 ]; } || [ "$localnet_looks_left" -gt 0 ] \
            || [ "$hidename_looks_left" -gt 0 ]; then
        [ "$pause" -le 2 ] || pause=2
    elif [ "$hidename_near" = 1 ] && [ "$uptime" -lt "$hidename_near_until" ]; then
        [ "$pause" -le 10 ] || pause=10
    fi
    # The network is to be checked before that.
    if [ "$hidename_check" != 0 ] && [ "$cannot_resolve" != 1 ]; then
        uptime_now
        [ $((hidename_check - uptime)) -ge "$pause" ] || pause=$((hidename_check - uptime))
        [ "$pause" -ge 1 ] || pause=1
    fi
    if ! child_alive; then
        uptime_now
        pause=$((next_start - uptime))
        [ "$pause" -lt 1 ] && pause=1
        [ "$pause" -gt "$poll_every" ] && pause="$poll_every"
    fi
    [ "$watch_restarted" = 0 ] || { watch_restarted=0; [ "$pause" -le 2 ] || pause=2; }
    nap "$pause"
}

# daemon_exit: the supervisor's end. Unbound, inotifyd and the redirect go
# (the redirect stays during a takeover with falling back off), and the
# module list says so. A SIGTERM now (stop_daemon's, after 3 s) would only
# start it over in a fresh shell: ignored.
daemon_exit() {
    trap '' TERM INT
    if [ -n "$watch_pid" ]; then
        kill "$watch_pid" 2>/dev/null
        wait "$watch_pid" 2>/dev/null
    fi
    if takeover_keeps; then
        # The new supervisor takes over the redirect, and writes its own
        # status: none here, as apps do not use the network's DNS.
        all_down keep
    else
        all_down
        logintab_restore
        if module_off; then
            module_status           # the description alone, as installed
            private_dns_restore
            log "daemon: module disabled or removed"
        else
            module_status "Stopped · Apps use the network's DNS"
        fi
    fi
    rm -f "$RUN/daemon.pid" "$RUN/stop" "$RUN/wake" "$RUN/daemon.sleep" "$RUN/daemon.watch"
    log "daemon: stopped"
}

# daemon_exit_cmd: "ctl.sh daemon-exit", which the supervisor's SIGTERM and
# SIGINT trap execs: the same process in a fresh shell, so the cleanup does
# not depend on what the old shell was doing. Our children are still ours;
# what the cut-short pass held (a lock, its sleep) is let go first.
daemon_exit_cmd() {
    local lock_dir sleep_pid
    [ "$(cat "$RUN/daemon.pid" 2>/dev/null)" = "$$" ] || return 0
    is_supervisor=1
    for lock_dir in "$RUN"/*.lock; do
        [ "$(cat "$lock_dir/pid" 2>/dev/null)" = "$$" ] && rm -rf "$lock_dir"
    done
    sleep_pid="$(cat "$RUN/daemon.sleep" 2>/dev/null)"
    child_of "$sleep_pid" $$ && kill -9 "$sleep_pid" 2>/dev/null
    watch_pid="$(cat "$RUN/daemon.watch" 2>/dev/null)"
    child_of "$watch_pid" $$ || watch_pid=""
    daemon_exit
}
