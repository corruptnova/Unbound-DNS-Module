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
    _rp="${1:-$UB_PORT}"; _rf="${2:-$DATA/runtime.conf}"
    {
        echo "# Generated at every start by ctl.sh; do not edit."
        echo "server:"
        echo "    interface: 127.0.0.1@$_rp"
        if loopback6; then
            # The phone's IPv6 DNS is redirected to ::1, and Unbound listens
            # there only with do-ip6. Without IPv6 to servers, it then sends
            # from IPv4 alone.
            echo "    interface: ::1@$_rp"
            [ "$_rf" != "$DATA/runtime.conf" ] || echo "    interface: ::1@$HOT_PORT"
            echo "    do-ip6: yes"
            ipv6_upstream || echo "    outgoing-interface: 0.0.0.0"
        elif ipv6_upstream; then
            echo "    do-ip6: yes"
        else
            echo "    do-ip6: no"
        fi
        if [ "$_rf" = "$DATA/runtime.conf" ]; then
            echo "    interface: 127.0.0.1@$HOT_PORT"
            # Who may ask, and with which view, by port. No access-control
            # line for every address: one that matches wins over the port's.
            # So 127.x and ::1, which the ctl.sh and apps on the phone ask
            # from, need lines of their own.
            _ri="127.0.0.1"; loopback6 && _ri="$_ri ::1"
            for _rz in $_ri; do
                echo "    interface-action: $_rz@$_rp allow"
                echo "    interface-view: $_rz@$_rp phone"
                echo "    interface-action: $_rz@$HOT_PORT allow"
            done
            echo "    access-control: 127.0.0.0/8 allow"
            echo "    access-control-view: 127.0.0.0/8 phone"
            # Apps left out of the blocking (apps.sh): what comes from their
            # addresses is answered without the lists, but with Unbound's own
            # zones (localhost and such), for which the view needs a zone of
            # its own. Home network names are not among them: these go where
            # localnames.sh forwards them.
            for _rz in "$APP_SRC4/32" "$APP_SRC6/128"; do
                echo "    access-control: $_rz allow"
                echo "    access-control-view: $_rz apps"
            done
            echo "view:"
            echo '    name: "apps"'
            echo "    view-first: no"
            echo '    local-zone: "apps.invalid." static'
            for _rz in $LOCAL_BUILTIN; do echo "    local-zone: \"$_rz\" nodefault"; done
        fi
    } > "$_rf.tmp.$$" && conf_install "$_rf.tmp.$$" "$_rf"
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
        BEGIN { n = split(locked, a, " "); for (i = 1; i <= n; i++) lk[a[i]] = 1 }
        {
            s = ""; q = ""; word = 0        # word: inside an unquoted one
            for (i = 1; i <= length($0); i++) {
                c = substr($0, i, 1)
                if (c == "\\") { i++; s = s "\\"; if (q == "") word = 1; continue }
                if (q != "") { if (c == q) { q = ""; s = s c } else s = s " "; continue }
                if (c == "#" && !word) break
                word = 1
                if (c == "\"" || c == "\047") { q = c; word = 0 }
                else if (c ~ /[ \t\r]/) word = 0
                s = s c
            }
            s = tolower(s)
            while (match(s, /(^|[^a-z0-9_-])[a-z][a-z0-9-]*[ \t]*:/)) {
                w = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
                sub(/^[^a-z]*/, "", w); sub(/[ \t]*:$/, "", w)
                if ((w in lk) && !(w in seen)) { seen[w] = 1; out = out (out == "" ? "" : " ") w }
            }
        }
        END { printf "%s", out }' "$1" 2>/dev/null
}

# write_main_conf: unbound.conf from the module, without custom.conf when it
# sets a locked option ($RUN/custom.refused says which, for status).
write_main_conf() {
    _mc="$CONF.tmp.$$"
    cp -f "$MODDIR/conf/unbound.conf" "$_mc" || { rm -f "$_mc"; return 1; }
    # A reload reads custom.conf as the Unbound user: readable to it, even
    # after an edit by hand as root.
    if [ -f "$DATA/custom.conf" ]; then
        chown 0:"$UB_UID" "$DATA/custom.conf" 2>/dev/null
        chmod 0640 "$DATA/custom.conf"
    fi
    _cl="$(custom_locked "$DATA/custom.conf")"
    if [ -n "$_cl" ]; then
        sed -i '/^include: "[^"]*\/custom\.conf"$/d' "$_mc"
        if [ "$(cat "$RUN/custom.refused" 2>/dev/null)" != "$_cl" ]; then
            log "custom.conf: not used, it sets $_cl (the module's)"
        fi
        printf '%s\n' "$_cl" > "$RUN/custom.refused"
    else
        rm -f "$RUN/custom.refused"
    fi
    conf_install "$_mc" "$CONF"
}

# setup_data: create the data/chroot directory and refresh shipped config.
# Safe to run any number of times; never touches user files. While a supervisor
# and its Unbound run, what Unbound reads stays as it is: an update may wait for
# a reboot, and that Unbound reads these files again at each list update. New
# ones could end it (rules for a port it does not have) or make it refuse every
# app. A supervisor writes its own as it starts, when none of that runs.
setup_data() {
    _sd_new=1
    if daemon_running && unbound_running && [ -s "$CONF" ] && [ -s "$DATA/runtime.conf" ] && [ -s "$OPTIONS_CONF" ]; then
        _sd_new=0
    fi
    umask 022
    mkdir -p "$DATA" "$VAR" "$RUN" "$LOGDIR" "$LISTS" "$CACHE" "$LOCAL_LISTS"
    chmod 0700 "$RUN" "$LOGDIR" "$LISTS"
    chown "$UB_UID:$UB_UID" "$VAR" 2>/dev/null
    chmod 0750 "$VAR"
    migrate_var
    [ "$_sd_new" = 0 ] || write_main_conf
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
    if [ "$_sd_new" = 1 ]; then write_runtime_conf; write_options_conf; fi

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
    _new="$RUN/root.key.new"
    rm -f "$_new"
    cp "$1" "$_new" || return 1
    chown "$UB_UID:$UB_UID" "$_new" 2>/dev/null
    chmod 0644 "$_new"
    if ! mv -f -T "$_new" "$VAR/root.key" 2>/dev/null; then
        remove_owned "$VAR/root.key" "$UB_UID"
        mv -f -T "$_new" "$VAR/root.key" 2>/dev/null || { rm -f "$_new"; return 1; }
    fi
}

# migrate_var: earlier versions kept logs and the control socket in var/.
# Old logs are read with the Unbound user's rights, then the names removed
# (rm never follows a link).
migrate_var() {
    for _o in module unbound; do
        [ -e "$LOGDIR/$_o.log" ] && continue
        { ub_read "$_o.log.1"; ub_read "$_o.log"; } > "$LOGDIR/$_o.log" 2>/dev/null
    done
    rm -f "$VAR/module.log" "$VAR/module.log.1" "$VAR/unbound.log" "$VAR/unbound.log.1" \
        "$VAR/unbound.stderr" "$VAR/unbound.sock"
}

# --- Private DNS (DNS-over-TLS in Android settings) bypasses port 53 --------

private_dns_disable() {
    _mode="$(settings get global private_dns_mode 2>/dev/null)" || return 1
    [ -n "$_mode" ] || return 1
    [ "$_mode" = off ] && return 0
    if [ -z "$(setting_get PRIVATE_DNS_SAVED)" ]; then
        setting_set PRIVATE_DNS_SAVED "$_mode"
        _spec="$(settings get global private_dns_specifier 2>/dev/null)"
        case "$_spec" in ''|null) ;; *) setting_set PRIVATE_DNS_SAVED_SPEC "$_spec" ;; esac
    fi
    settings put global private_dns_mode off >/dev/null 2>&1 || return 1
    log "private dns: turned off (was $_mode); it would bypass Unbound"
}

private_dns_restore() {
    _mode="$(setting_get PRIVATE_DNS_SAVED)"
    [ -n "$_mode" ] || return 0
    _spec="$(setting_get PRIVATE_DNS_SAVED_SPEC)"
    [ -n "$_spec" ] && settings put global private_dns_specifier "$_spec" >/dev/null 2>&1
    if [ "$_mode" = null ]; then
        settings delete global private_dns_mode >/dev/null 2>&1
    else
        settings put global private_dns_mode "$_mode" >/dev/null 2>&1
    fi
    setting_set PRIVATE_DNS_SAVED ""
    setting_set PRIVATE_DNS_SAVED_SPEC ""
    log "private dns: restored to $_mode"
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

# start_unbound: launch in the foreground mode under us and wait until it
# answers on the control socket. Blocklist loading can take a while.
start_unbound() {
    # custom.conf may have been edited by hand since the last start.
    write_main_conf
    rm -f "$RUN/cache.max"      # the cache's limit, read again from this run
    # Only this Unbound, once it has loaded the saved cache, may save it: a
    # mark left by an earlier one could name it (pids repeat across reboots).
    rm -f "$RUN/cache.loaded"
    # Unbound logs to stderr (see unbound.conf). Only what this start wrote
    # is looked at when it fails.
    _mark="$(ublog_mark)"
    # The blocklist this start reads, kept as the last one loaded once it
    # answers (whatever replaces blocklist.conf meanwhile).
    blocklist_keep blocklist.starting
    listen_lines > "$RUN/unbound.listen"
    # The certificate bundle this Unbound reads (only at its start): the
    # supervisor restarts it for DNS-over-TLS when the copy changes (trust.sh).
    { cksum < "$CA_IN_CHROOT" > "$RUN/ca.started.tmp" && mv -f "$RUN/ca.started.tmp" "$RUN/ca.started"; } 2>/dev/null \
        || rm -f "$RUN/ca.started" "$RUN/ca.started.tmp"
    # Started by a keeper, our child, that waits for it and wakes us at its
    # end: the supervisor has no SIGCHLD handler (see "supervisor" below).
    rm -f "$RUN/unbound.pid"
    (
        "$BIN/unbound" -d -c "$CONF" >> "$UBLOG" 2>&1 &
        echo $! > "$RUN/unbound.pid"
        wait $!
        wake_daemon
    ) &
    _keeper=$!
    until [ -s "$RUN/unbound.pid" ] || ! proc_alive "$_keeper"; do sleep 0.1; done
    _ub="$(cat "$RUN/unbound.pid" 2>/dev/null)"
    _t=0
    while [ "$_t" -lt "${UNBOUND_START_TIMEOUT:-90}" ]; do
        if ! alive "$_ub"; then
            wait "$_ub" 2>/dev/null
            # Stopped on purpose (a restart asked for meanwhile, as when
            # settings apply): no failure, for status or for the waiting
            # settings change to take for its own.
            if [ "$(cat "$RUN/unbound.stopped" 2>/dev/null)" = "$_ub" ]; then
                log "unbound: stopped while starting"
                rm -f "$RUN/unbound.pid" "$RUN/blocklist.starting" "$RUN/blocklist.starting.count"
                return 1
            fi
            _out="$(ublog_since "$_mark")"
            log "unbound: failed to start: $(printf '%s\n' "$_out" | tail -n 3 | tr '\n' ' ')"
            # Kept until a start succeeds, for status and rollback messages.
            # Replaced in one step so a status read never sees it empty.
            [ -n "$_out" ] || _out="Unbound exited during start without a message"
            printf '%s\n' "$_out" | tail -n 2 | tr '\n' ' ' > "$RUN/start_error.new"
            mv -f "$RUN/start_error.new" "$RUN/start_error"
            rm -f "$RUN/unbound.pid" "$RUN/blocklist.starting" "$RUN/blocklist.starting.count"
            return 1
        fi
        if ubctl status >/dev/null 2>&1; then
            rm -f "$RUN/start_error"
            log "unbound: running (pid $_ub)"
            # Two names for one file cannot be renamed onto each other.
            if [ "$(blocklist_id "$RUN/blocklist.starting")" != "$(blocklist_id "$BLOCK_GOOD")" ]; then
                mv -f "$RUN/blocklist.starting" "$BLOCK_GOOD" 2>/dev/null
            fi
            mv -f "$RUN/blocklist.starting.count" "$BLOCK_GOOD.count" 2>/dev/null
            rm -f "$RUN/blocklist.starting"
            cache_load                      # before the redirect is back
            return 0
        fi
        # The way out works during a start too, which can take a minute or
        # more: a redirect kept while Unbound is not running goes at once
        # when falling back is turned on, the redirect off, or the module
        # disabled. Builtins only, as long as none of that happens.
        if [ "$_applied" = 1 ] && { module_off || ! fail_closed; }; then
            redirect_drop
        fi
        sleep 1
        _t=$((_t + 1))
    done
    log "unbound: not ready after ${_t}s; stopping it"
    stop_unbound
    rm -f "$RUN/blocklist.starting" "$RUN/blocklist.starting.count"
    return 1
}

# start_failed_again: Unbound did not start. True once it has failed three
# times in a row with the same blocklist, the supervisor's back-off apart
# (5 s, then 10 s): only then is the blocklist blamed (blocklist_fallback),
# which keeps it out until the next list update. A start can fail for a
# reason that passes: memory short for a moment at boot, its port not free
# yet.
start_failed_again() {
    _sf_id="$(blocklist_id)"
    if [ "$_sf_id" = "$_sf_last" ]; then
        _sf_count=$((_sf_count + 1))
    else
        _sf_last="$_sf_id"; _sf_count=1
    fi
    [ "$_sf_count" -ge 3 ]
}

# blocklist_fallback: Unbound did not start, again (start_failed_again).
# The blocklist may be why: one written while Unbound was not running, or
# one too big for the memory free now. Start Unbound with the last
# blocklist it loaded, if that is another one, else with none; succeeds
# once Unbound runs. If it does not start without a blocklist either, the
# blocklist is not why: it goes back, and is not tried without again until
# it changes or Unbound has started ($_bl_cleared). Never while a settings
# change or a list update runs: they check what they change themselves.
blocklist_fallback() {
    _bid="$(blocklist_id)"
    _bn="$(json_num "$(cat "$BLOCK_COUNT" 2>/dev/null)")"
    { [ "$_bn" -gt 0 ] && [ -n "$_bid" ] && [ "$_bid" != "$_bl_cleared" ]; } || return 1
    lock apply || return 1
    lock update || { unlock apply; return 1; }
    blocklist_keep blocklist.held
    _fb=""
    if [ -f "$BLOCK_GOOD" ] && [ "$(blocklist_id "$BLOCK_GOOD")" != "$_bid" ]; then
        log "lists: Unbound did not start with the blocklist ($_bn domains) three times; trying the last one it loaded"
        blocklist_install blocklist.good
        start_unbound && _fb=previous
    fi
    if [ -z "$_fb" ]; then
        log "lists: Unbound did not start with the blocklist ($_bn domains) three times; trying without one"
        blocklist_empty
        start_unbound && _fb=none
    fi
    case "$_fb" in
        previous) _msg="Unbound could not load the new blocklist ($_bn domains), most likely for lack of memory, so the previous one ($(cat "$BLOCK_COUNT") domains) is in use again. Use fewer or smaller lists." ;;
        none) _msg="Unbound could not start with the blocklist ($_bn domains), most likely for lack of memory, so it runs without one. Use fewer or smaller lists; the blocklist is tried again with the next list update." ;;
        *)
            blocklist_install blocklist.held
            _bl_cleared="$(blocklist_id)"
            log "lists: Unbound does not start without a blocklist either, so the blocklist is not why; it is back" ;;
    esac
    rm -f "$RUN/blocklist.held" "$RUN/blocklist.held.count"
    if [ -n "$_fb" ]; then
        printf '%s\n' "$_msg" > "$RUN/blocklist.error"
        log "lists: $_msg"
    fi
    unlock update
    unlock apply
    [ -n "$_fb" ]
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
    _sw=0
    until lock stats; do
        [ "$_sw" -ge 10 ] && return 1
        sleep 1; _sw=$((_sw + 1))
    done
}

# ub_counters [stats]: Unbound's counters since they were last zeroed, read
# with "stats_noreset" (or "stats", which zeroes them in the same step):
# $_uc_q queries, $_uc_h answered from the cache, $_uc_m needed the network,
# $_uc_f answered SERVFAIL or dropped for want of room, $_uc_e answered from
# an expired cache entry, $_uc_up seconds up, $_uc_cb bytes in the cache
# (answers and the records in them) and $_uc_ca answers in it. 0 for what
# Unbound does not say. One unbound-control call, no other process.
ub_counters() {
    _uc_q=0; _uc_h=0; _uc_m=0; _uc_f=0; _uc_e=0; _uc_up=0; _uc_cb=0; _uc_ca=0
    _ucs="$(ubctl "${1:-stats_noreset}" 2>/dev/null)" || return 1
    while IFS='=' read -r _uck _ucv; do
        [ "$_uck" = time.up ] && _ucv="${_ucv%%.*}"
        case "$_ucv" in ''|*[!0-9]*) continue ;; esac
        case "$_uck" in
            total.num.queries) _uc_q="$_ucv" ;;
            total.num.cachehits) _uc_h="$_ucv" ;;
            total.num.cachemiss) _uc_m="$_ucv" ;;
            num.answer.rcode.SERVFAIL|total.requestlist.exceeded) _uc_f=$((_uc_f + _ucv)) ;;
            total.num.expired) _uc_e="$_ucv" ;;
            time.up) _uc_up="$_ucv" ;;
            mem.cache.message|mem.cache.rrset) _uc_cb=$((_uc_cb + _ucv)) ;;
            msg.cache.count) _uc_ca="$_ucv" ;;
        esac
    done <<EOF
$_ucs
EOF
}

stats_bank() {
    unbound_running || return 0
    ub_counters stats || return 0
    _stats_lock || return 0
    _since="$(stat_get SINCE)"; [ "$_since" = 0 ] && _since="$(now)"
    _stats_write $(( $(stat_get QUERIES) + _uc_q )) $(( $(stat_get CACHE_HITS) + _uc_h )) "$_since"
    unlock stats
}

stats_reset() {
    stats_bank
    _stats_lock || return 1
    _stats_write 0 0 "$(now)"
    unlock stats
}

stop_unbound() {
    _ub="$(unbound_pid)"
    if alive "$_ub" unbound; then
        # Stopped on purpose: a reload waiting for this Unbound must not
        # take its end for a configuration it could not load.
        echo "$_ub" > "$RUN/unbound.stopped"
        stats_bank
        cache_save                          # loaded back at the next start
        ubctl stop >/dev/null 2>&1 || kill "$_ub" 2>/dev/null
        _t=0
        while alive "$_ub" && [ "$_t" -lt 10 ]; do sleep 1; _t=$((_t + 1)); done
        alive "$_ub" && kill -9 "$_ub" 2>/dev/null
    fi
    [ -n "$_ub" ] && wait "$_ub" 2>/dev/null
    # Drop the pid file only if it is still the one we stopped: the
    # supervisor reacts to the exit at once and may already have started a
    # new Unbound and written its pid.
    [ "$(unbound_pid)" = "$_ub" ] && rm -f "$RUN/unbound.pid"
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
    _rl="$(unbound_pid)"
    _t=0
    # Still starting: it answers once it is up.
    until ubctl status >/dev/null 2>&1; do
        alive "$_rl" unbound && [ "$_t" -lt "${UNBOUND_START_TIMEOUT:-90}" ] || return 2
        sleep 1; _t=$((_t + 1))
    done
    _rlo=0
    # Also marked before it: the reload drops the local zones' forwards, so
    # the supervisor lifts none of Unbound's own zones meanwhile (_ln_make).
    true > "$RUN/localnames.reload"
    if [ "${1:-}" = fresh ]; then
        ubctl reload >/dev/null 2>&1 || _rlo=1
    else
        ubctl reload_keep_cache >/dev/null 2>&1 || ubctl reload >/dev/null 2>&1 || _rlo=1
    fi
    if [ "$_rlo" = 0 ]; then
        _t=0
        # Asked while it reloads, Unbound answers once the reload is done.
        while [ "$_t" -le "${UNBOUND_START_TIMEOUT:-90}" ] && alive "$_rl" unbound; do
            ubctl status >/dev/null 2>&1 && alive "$_rl" unbound && { netdns_reloaded; localnames_reloaded; return 0; }
            sleep 1; _t=$((_t + 1))
        done
    fi
    [ "$(cat "$RUN/unbound.stopped" 2>/dev/null)" = "$_rl" ] && return 2
    return 1
}

# restart_unbound_wait [failfast]: have the supervisor start Unbound afresh
# and wait until it answers, with the redirect back if it is on. Whatever
# Unbound runs or is still starting is stopped first, so the one that
# answers has read the configuration as it is now. "failfast": give up as
# soon as the module log says this start failed.
restart_unbound_wait() {
    _mark="$(wc -l 2>/dev/null < "$MODLOG")"
    _lim="$(apply_timeout)"
    touch "$RUN/restart"
    stop_unbound
    wake_daemon
    _t=0
    while [ "$_t" -lt "$_lim" ]; do
        if unbound_running && ubctl status >/dev/null 2>&1; then
            redirect_settled && return 0
        fi
        if [ "${1:-}" = failfast ] && tail -n +"$(( ${_mark:-0} + 1 ))" "$MODLOG" 2>/dev/null \
                | grep -q 'unbound: failed to start\|unbound: not ready'; then
            return 1
        fi
        sleep 1; _t=$((_t + 1))
    done
    return 1
}

# apply_timeout: seconds a restart may take until the redirect is settled.
# While Unbound cannot resolve, the supervisor asks the new one, and then
# the network's DNS servers twice: up to three probes more.
apply_timeout() {
    _at="${UNBOUND_APPLY_TIMEOUT:-30}"
    [ -f "$RUN/health.error" ] && _at=$((_at + 3 * ${UNBOUND_PROBE_TIMEOUT:-10}))
    echo "$_at"
}

# look_timeout: seconds one health look may take at the most. The longest
# is in the network DNS fallback, once a check points at the server's name:
# the test Unbound's start and two probes of it, and two of Unbound itself
# (hidename_try); then the test Unbound again with two, and two of the
# network's servers.
look_timeout() {
    echo $(( 2 * ${UNBOUND_TEST_START_TIMEOUT:-10} + 8 * ${UNBOUND_PROBE_TIMEOUT:-10} ))
}

# redirect_settled: with Unbound up, the redirect is as it should be: on, off
# by choice, or held off because this very Unbound cannot resolve
# (health_tick asks a new one at once and writes its pid to run/bypass; a
# hold from before is no answer: that start may not even be over).
redirect_settled() {
    if [ "$(setting_get REDIRECT 1)" != 1 ] || redirect_active; then return 0; fi
    _bp=""
    read -r _bp 2>/dev/null < "$RUN/bypass"
    [ -n "$_bp" ] && [ "$_bp" = "$(unbound_pid)" ]
}

# --- health: running, but unable to resolve -------------------------------------
#
# Unbound can run and still answer SERVFAIL to everything it has not
# cached: on a network that lets DNS through to its own servers only (some
# hotel, school and office Wi-Fi), one that blocks DNS-over-TLS, or with a
# clock so wrong that DNSSEC and TLS fail. Android need not notice: its own
# check asks Unbound too, which may still have the answer in its cache.
#
# While the redirect is on, the supervisor reads Unbound's counters every
# UNBOUND_HEALTH seconds (60; one unbound-control call). When most lookups
# that needed the network failed, it asks Unbound for a name it cannot have
# cached (health_probe). If Unbound cannot answer that either, and Android
# has a network, Unbound cannot resolve on it. With NETWORK_FALLBACK=1 (the
# default), Unbound then forwards to the network's DNS servers, so blocking
# goes on (the network DNS fallback, health_report); where that does not
# work either, the redirect is held off, so apps use the network's DNS
# without blocking, as while Unbound is down. With that setting off, this
# is only reported. The probe is asked again after UNBOUND_HEALTH_RETRY
# seconds (30), then less and less often, up to every UNBOUND_MAINT
# seconds; once Unbound can resolve again (in the fallback, a test Unbound
# shows it, see fallback.sh), all is as before. "ctl.sh redirect on" asks
# again at once (run/recheck).

# A name in .com, whose "no such name" proofs (NSEC3) Unbound cannot reuse
# from its cache for other names: each probe has to reach the network.
HEALTH_ZONE=com

# health_suspect: since the last look, most lookups that needed the network
# failed (at least UNBOUND_HEALTH_MIN, 5). Blocked names count as answered
# from the cache, so they do not count here.
health_suspect() {
    ub_counters || return 1
    # Zeroed meanwhile (statistics snapshot, reload, restart): from zero.
    if [ "$_uc_m" -lt "$_h_m" ] || [ "$_uc_f" -lt "$_h_f" ] || [ "$_uc_e" -lt "$_h_e" ]; then
        _h_m=0; _h_f=0; _h_e=0
    fi
    _hd_m=$((_uc_m - _h_m)); _hd_f=$((_uc_f - _h_f)); _hd_e=$((_uc_e - _h_e))
    _h_m="$_uc_m"; _h_f="$_uc_f"; _h_e="$_uc_e"
    # An expired answer counts as a lookup that needed the network, but
    # not as a failure.
    [ "$_hd_f" -ge "${UNBOUND_HEALTH_MIN:-5}" ] && [ $((_hd_f * 2)) -ge $((_hd_m - _hd_e)) ]
}

# health_probe: Unbound resolves a name it cannot have cached ("no such
# name" or an answer, either will do). Unbound avoids servers that stopped
# answering for a while, and remembers failed DNSSEC checks; both are
# forgotten first, so the answer says how things are now. The question is
# asked as the download user, which may use the network (group inet).
# health_probe PORT asks the Unbound on that port instead (the test Unbound,
# fresh, so it has nothing to forget).
# shellcheck disable=SC2120  # fallback.sh passes it, for the test Unbound
health_probe() {
    _hpp="${1:-$UB_PORT}"
    if [ "$_hpp" = "$UB_PORT" ]; then
        ubctl flush_infra all >/dev/null 2>&1
        ubctl flush_bogus >/dev/null 2>&1
    fi
    _hp="$(od -An -N6 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
    [ -n "$_hp" ] || _hp="p$$x$(now)"
    _hr="$("$BIN/dropexec" probe "$DL_UID" "$DL_UID" "$UB_UID" "$_hpp" \
        "$_hp.$HEALTH_ZONE" "${UNBOUND_PROBE_TIMEOUT:-10}" 2>/dev/null)"
    case "$_hr" in 0|3) return 0 ;; esac
    return 1
}

# health_network: Android has a network that apps could use instead. Where
# that cannot be told, it counts as yes. Its DNS servers are read with it
# (netdns_read): health_report uses them if it comes right after.
# shellcheck disable=SC2154  # _nd_none is set by netdns_read (fallback.sh)
health_network() {
    netdns_read
    _nd_fresh=1
    [ "$_nd_none" != 1 ]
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

# shellcheck disable=SC2154  # set by netdns_read (fallback.sh)
# health_netkey: in $_hnk, what a look at the network depends on: which one,
# its DNS servers, and whether it waits for a sign-in.
health_netkey() {
    _hnk="$_nd_net $_nd_dns"
    case "&$_nd_caps&" in *"&CAPTIVE_PORTAL&"*) _hnk="$_hnk captive" ;; esac
}

# health_over WHY: Unbound resolves again.
health_over() {
    health_clear
    # What failed before does not count again.
    ub_counters && { _h_m="$_uc_m"; _h_f="$_uc_f"; _h_e="$_uc_e"; }
    log "health: $1"
    uptime_now; _h_next=$((_now + ${UNBOUND_HEALTH:-60}))
}

# health_report: Unbound cannot resolve. As NETWORK_FALLBACK says now (it
# may have changed meanwhile): Unbound forwards to the network's DNS
# servers, so blocking goes on (the network DNS fallback, run/netdns); where
# that does not work either, the redirect is held off; or, with falling
# back off, this is only reported. Also called at each check while in the
# fallback, so the network's servers failing too is found then. Each time, a
# check of the network is started (netcheck.sh) that tells why, unless
# "nocheck": one has just told (hidename_act).
# shellcheck disable=SC2154,SC2120  # _nd_net and _nd_dns are set by netdns_read (fallback.sh); hidename.sh passes it
health_report() {
    _hr_ok=0; _hr_why=""
    [ "${_nd_fresh:-0}" = 1 ] || netdns_read
    _nd_fresh=0
    health_netkey; _h_netkey="$_hnk"
    hidename_failed
    if [ "$(opt NETWORK_FALLBACK)" = 1 ]; then
        if [ -z "$_nd_dns" ]; then
            _hr_why="no DNS servers found for this network"
        else
            # Switched again at each check, as a reload drops it. Written
            # first, so that netdns_end switches back a half-done switch too.
            _hr_new=1; [ "$(cat "$RUN/netdns" 2>/dev/null)" = "$_child $_nd_dns" ] && _hr_new=0
            echo "$_child $_nd_dns" > "$RUN/netdns"
            if ! upstream_network $_nd_dns; then
                _hr_why="Unbound did not take the network's DNS servers"
            elif health_probe || { ! stopping && health_probe; }; then
                _hr_ok=1
                [ "$_hr_new" = 0 ] || log "health: switched to the network's DNS servers ($_nd_dns)"
            fi
        fi
        # Stopping: the supervisor's exit puts Unbound back as it was.
        stopping && return 0
        [ "$_hr_ok" = 1 ] || [ -n "$_hr_why" ] || _hr_why="the network's DNS servers do not answer either"
    fi
    if hidename_is blocked; then
        _hw="This network blocks encrypted DNS, and hiding the server's name did not help"
        _hw_u="until Unbound can resolve again"
    else
        _hw="Unbound cannot resolve names on this network ($(health_why))"
        _hw_u="until it can again"
    fi
    if [ "$_hr_ok" = 1 ]; then
        rm -f "$RUN/bypass"
        _h_said=""
        # What failed before does not count again.
        ub_counters && { _h_m="$_uc_m"; _h_f="$_uc_f"; _h_e="$_uc_e"; }
        _hm="$_hw, so the network's DNS servers answer. Blocking still works, but DNSSEC is off and the network sees your lookups."
    elif [ "$(opt NETWORK_FALLBACK)" = 1 ]; then
        netdns_end
        echo "$_child" > "$RUN/bypass"
        if [ "$_h_said" != "$_hr_why" ]; then
            log "health: $_hr_why; redirect held off"
            _h_said="$_hr_why"
        fi
        _hm="$_hw, so apps use the network's DNS, without blocking, $_hw_u."
    else
        netdns_end
        rm -f "$RUN/bypass"
        _hm="$_hw. DNS fails $_hw_u, as falling back to the network's DNS is off in Settings."
    fi
    if [ "$(cat "$RUN/health.error" 2>/dev/null)" != "$_hm" ]; then
        printf '%s\n' "$_hm" > "$RUN/health.error"
        log "health: $_hm"
    fi
    [ "${1:-}" = nocheck ] || [ "$(opt RESOLVER)" = recursive ] || netcheck_start
}

# health_clear: nothing to report (it resolves again, or the redirect was
# turned off). Unbound goes back to its own upstream.
health_clear() {
    netdns_end
    hidename_clear
    _h_down=0; _h_m=0; _h_f=0; _h_e=0; _h_said=""; _h_tusaid=""
    rm -f "$RUN/bypass" "$RUN/health.error" "$RUN/recheck" "$RUN/reloaded"
}

# health_tick: one look, when due. Called on each pass while Unbound runs
# and the redirect is wanted, before the redirect is put in place.
health_tick() {
    [ -f "$RUN/reloaded" ] && netdns_reapply
    if [ "$_h_down" = 1 ]; then
        [ -f "$RUN/recheck" ] && _h_next=0
    else
        rm -f "$RUN/recheck"        # asked for just as it resolved again: nothing to look at
    fi
    # Another network, or other servers, or signed in: looked at within a
    # pass, not at the next check (dumpsys once every UNBOUND_POLL seconds).
    if [ "$_h_down" = 1 ] && [ "$_now" -ge "$_h_netlook" ]; then
        _h_netlook=$((_now + _poll))
        netdns_read; health_netkey
        [ -z "$_nd_net" ] || [ "$_hnk" = "$_h_netkey" ] || _h_next=0
    fi
    # A check of the network has ended, and says why it cannot resolve.
    if [ "$_h_down" = 1 ] && [ -e "$RUN/netcheck.new" ]; then
        if hidename_act; then
            health_over "this network blocks encrypted DNS by the server's name; with the name hidden, Unbound resolves again"
            return 0
        fi
        stopping && return 0
        uptime_now
    fi
    [ "$_now" -ge "$_h_next" ] || return 0
    if [ "$_h_down" = 1 ]; then
        # No network (between two networks): nothing to find out, so all
        # stays as it is, the fallback too, until the next check.
        if ! health_network; then
            rm -f "$RUN/recheck"
            uptime_now; _h_next=$((_now + _h_wait))
            return 0
        fi
        # In the fallback, Unbound itself asks the network's servers: the
        # test Unbound tells whether it could resolve on its own again.
        if netdns_switched; then
            test_unbound_check; _ht=$?
            if [ "$_ht" = 2 ] && ! stopping; then
                # It did not start (something else has its port, say): Unbound
                # itself is asked, on its own upstream, for one probe, so the
                # fallback cannot outlast what caused it.
                if [ -z "$_h_tusaid" ]; then
                    log "health: the test Unbound did not start ($(test_unbound_why)); asking Unbound itself"
                    _h_tusaid=1
                fi
                _ht=1
                upstream_restore && { health_probe; _ht=$?; }
                # Back on its own upstream and resolving: nothing is left
                # to switch back (a second switch back could mean a second
                # reload). Not resolving, it is switched again just below.
                [ "$_ht" = 0 ] && rm -f "$RUN/netdns"
            fi
        else
            health_probe; _ht=$?
        fi
        stopping && return 0            # cut short: stopping
        if [ "$_ht" = 0 ]; then
            health_over "Unbound resolves again; all DNS goes to it"
        else
            health_report
            rm -f "$RUN/recheck"
            uptime_now; _h_next=$((_now + _h_wait))
            _h_wait=$(( _h_wait * 2 > _maint_every ? _maint_every : _h_wait * 2 ))
        fi
        return 0
    fi
    _h_next=$((_now + ${UNBOUND_HEALTH:-60}))
    health_suspect || return 0
    [ "$_now" -ge "$_h_quiet" ] || return 0
    # Twice, so that one lost packet on the way out does not decide; not a
    # second time once the supervisor is stopping.
    if health_probe || { ! stopping && health_probe; }; then
        # Failures of a few names only; probed again in UNBOUND_MAINT at the soonest.
        _h_quiet=$((_now + _maint_every))
        return 0
    fi
    stopping && return 0                # cut short: stopping
    # No network at all: falling back would not help, and coming back
    # would wait for the next probe.
    health_network || return 0
    _h_down=1; _h_wait="${UNBOUND_HEALTH_RETRY:-30}"
    rm -f "$RUN/netcheck.new"           # the user's own, from before
    health_report
    uptime_now; _h_next=$((_now + _h_wait)); _h_wait=$((_h_wait * 2))
}

# --- scheduled list refresh -----------------------------------------------------

refresh_due() {
    grep -q "^[0-9a-f]*${TAB}1${TAB}" "$SOURCES" 2>/dev/null || return 1
    locked update && return 1
    _h="$(refresh_hours)"
    _interval=$((_h * 3600))
    # After a failed refresh, try again within the hour.
    [ "$(setting_get LAST_UPDATE_OK 1)" = 1 ] || [ "$_interval" -le 3600 ] || _interval=3600
    [ $(( $(now) - $(setting_get LAST_UPDATE 0) )) -ge "$_interval" ]
}

# rotate_logs: both live in the root-only log/ folder. Unbound keeps
# unbound.log open as its stderr, so that one is copied and emptied. The
# blocked lookups are counted first and left out of the copy.
rotate_logs() {
    if [ -f "$MODLOG" ] && [ "$(wc -c < "$MODLOG")" -gt 524288 ]; then
        mv -f "$MODLOG" "$MODLOG.1"
    fi
    if [ -f "$UBLOG" ] && [ "$(wc -c < "$UBLOG")" -gt 524288 ]; then
        # One lock from the count to the emptying: nothing written between
        # them is lost. Without the lock (busy), the log waits for the next check.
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
            # shellcheck disable=SC2154  # log_read_to: ublog_pos (common.sh)
            _rl_p="$log_read_to"
            ublog_pos "$BLOCKED_POS"; _rl_b="$log_read_to"
            tail -c +"$((_rl_p + 1))" "$UBLOG" > "$RUN/ublog.tail" 2>/dev/null
            if true > "$UBLOG"; then
                ublog_setpos "$BLOCKED_POS" 0
                ublog_setpos "$UNWANTED_POS" 0
                if [ -s "$RUN/ublog.tail" ]; then
                    ublog_filter < "$RUN/ublog.tail" >> "$UBLOG.1"
                    unwanted_found "$RUN/ublog.tail" || :
                    setting_var LOG_BLOCKED 0
                    if [ "$setting_value" = 1 ] && [ "$_rl_b" -ge "$_rl_p" ]; then
                        tail -c +"$((_rl_b - _rl_p + 1))" "$RUN/ublog.tail" > "$RUN/ublog.tail.b" 2>/dev/null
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
    _mp="$MODDIR/module.prop"
    [ -f "$_mp" ] || return 0
    if {
        while IFS= read -r _ml || [ -n "$_ml" ]; do
            case "$_ml" in
                description=*)
                    _ml="${_ml#description=}"
                    printf 'description=%s%s\n' "${1:+[$1] }" "${_ml#\[*\] }" ;;
                *) printf '%s\n' "$_ml" ;;
            esac
        done < "$_mp"
    } > "$_mp.new"; then
        sync -d "$_mp.new" 2>/dev/null || sync
        mv -f "$_mp.new" "$_mp"
    else
        rm -f "$_mp.new"
    fi
}

# thousands N: N with commas between groups of three digits, in $_tg.
thousands() {
    _tn="$1"; _tg=""
    while [ "${#_tn}" -gt 3 ]; do
        _tg=",${_tn#"${_tn%???}"}$_tg"
        _tn="${_tn%???}"
    done
    _tg="$_tn$_tg"
}

# module_status_line: the status as things are now, in $_ms, and the kind
# of problem it shows, if any, in $_pk (see problem_tick). Runs on every
# pass of the supervisor, so it starts no process. $_ms_res is the
# resolver's name, kept when Unbound starts or settings reload it.
module_status_line() {
    _pk=""
    if ! child_alive; then
        # fail_closed is called only here: it overwrites $setting_value, read below.
        if [ "$_applied" = 1 ] && fail_closed; then
            _ms="⚠ Not running · DNS is blocked until Unbound runs (falling back is off)"
        else
            _ms="⚠ Not running · Unbound does not start, so apps use the network's DNS"
        fi
        _pk=notrunning
        return 0
    fi
    _mbn=""
    read -r _mbn 2>/dev/null < "$BLOCK_COUNT"
    case "$_mbn" in ''|*[!0-9]*) _mbn=0 ;; esac
    thousands "$_mbn"
    setting_var REDIRECT 1
    if [ "$setting_value" != 1 ]; then
        _ms="Redirect off · Unbound runs, but apps use the network's DNS"
    elif [ -f "$RUN/bypass" ]; then
        _ms="⚠ Not blocking · Unbound cannot resolve on this network, so apps use the network's DNS"
        _pk=heldoff
        if hidename_is blocked; then
            _ms="⚠ Not blocking · This network blocks encrypted DNS, so apps use the network's DNS"
            _pk=dotblocked
        fi
    elif [ -f "$RUN/netdns" ]; then
        # Before health.error, which says why while in the fallback too.
        case "$_mbn" in
            0) _mb="No blocklist" ;;
            1) _mb="1 domain still blocked" ;;
            *) _mb="$_tg domains still blocked" ;;
        esac
        _ms="⚠ Network DNS fallback · Unbound cannot resolve here · $_mb"
        _pk=netdns
        if hidename_is blocked; then
            _ms="⚠ Network DNS fallback · This network blocks encrypted DNS · $_mb"
            _pk=dotblocked
        fi
    elif [ -f "$RUN/health.error" ]; then
        _ms="⚠ Cannot resolve on this network · DNS lookups fail until Unbound can resolve"
        _pk=dnsfail
        if hidename_is blocked; then
            _ms="⚠ DNS lookups fail · This network blocks encrypted DNS"
            _pk=dotblocked
        fi
    elif [ "$_applied" != 1 ]; then
        _ms="Running · Applying the redirect"
    else
        case "$_mbn" in
            0) _mb="No blocklist" ;;
            1) _mb="1 domain blocked" ;;
            *) _mb="$_tg domains blocked" ;;
        esac
        if [ -f "$RUN/blocklist.error" ]; then
            if [ "$_mbn" = 0 ]; then _mb="Not blocking: the blocklist did not load"
            else _mb="$_mb; the new blocklist did not load"; fi
            _pk=blocklist
        fi
        _ms="${_pk:+⚠ }Running · ${_ms_res:+$_ms_res · }$_mb"
        setting_var LAST_UPDATE_OK 1
        if [ "$setting_value" != 1 ]; then
            _ms="$_ms · Last list update failed"
            [ -z "$_pk" ] && [ -n "$_lists_late" ] && _pk=lists
        fi
    fi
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
    [ "${_sdk:-0}" -ge 29 ] 2>/dev/null || return 2
    _cmd="$(command -v cmd)" || return 1
    "$BIN/dropexec" run 2000 2000 - "$_cmd" notification post -S bigtext \
        -i @stat_sys_warning -t "$1" "$NOTIFY_TAG" "$2" >/dev/null 2>&1 3<&-
}

# lists_late_check: in $_lists_late, the enabled lists whose downloads have
# failed for UNBOUND_NOTIFY_LISTS_AFTER seconds (a day), and in
# $_lists_late_name the first one's name.
lists_late_check() {
    _lists_late=""; _lists_late_name=""
    setting_var LAST_UPDATE_OK 1
    [ "$setting_value" = 1 ] || [ ! -f "$SOURCES" ] && return 0
    _ln="$(now)"
    while IFS="$TAB" read -r _ll_id _ll_en _ll_name _ll_url; do
        [ "$_ll_en" = 1 ] && [ "$(meta_get "$_ll_id" status)" = error ] || continue
        _lfs="$(json_num "$(meta_get "$_ll_id" failing)")"
        [ "$_lfs" -gt 0 ] && [ $((_ln - _lfs)) -ge "${UNBOUND_NOTIFY_LISTS_AFTER:-86400}" ] || continue
        _lists_late=$((${_lists_late:-0} + 1))
        [ -n "$_lists_late_name" ] || _lists_late_name="$_ll_name"
    done < "$SOURCES"
}

# notify_problem KIND: post the notification for a kind of problem.
notify_problem() {
    case "$1" in
        notrunning) _nt="Unbound DNS is not running"
            if [ "$_applied" = 1 ] && fail_closed; then
                _nx="Unbound keeps failing to start, and falling back to the network's DNS is off, so DNS is blocked until it runs. The module's WebUI shows why."
            else
                _nx="Unbound keeps failing to start, so apps use the network's DNS without blocking. The module's WebUI shows why."
            fi ;;
        netdns) _nt="Network DNS fallback"
            _nx="Unbound cannot resolve names on this network, so the network's DNS servers answer. Blocking still works, but DNSSEC is off and the network sees your lookups." ;;
        heldoff) _nt="Blocking is off on this network"
            _nx="Unbound cannot resolve names on this network, so apps use the network's DNS without blocking until it can again." ;;
        dnsfail) _nt="DNS fails on this network"
            _nx="Unbound cannot resolve names on this network, and falling back to the network's DNS is off in the module's settings." ;;
        dotblocked) _nt="This network blocks encrypted DNS"
            _nx="Hiding the server's name did not help."
            if [ -f "$RUN/bypass" ]; then
                _nx="$_nx Apps use the network's DNS for now, without blocking."
            elif [ -f "$RUN/netdns" ]; then
                _nx="$_nx The network's own DNS answers for now: your blocklists still work, but the network can see your lookups."
            else
                _nx="$_nx Lookups fail here, as falling back to the network's DNS is off in the module's settings. Choosing Recursive there may help."
            fi ;;
        blocklist) _nt="The blocklist did not load"
            _nx="$(cat "$RUN/blocklist.error" 2>/dev/null)"
            [ -n "$_nx" ] || _nx="Unbound runs with an older blocklist or none. The module's WebUI shows why." ;;
        lists)
            if [ "$_lists_late" = 1 ]; then _nt="A blocklist does not download"
                _nx="\"$_lists_late_name\" has failed to download for a day. The module's WebUI shows why."
            else _nt="$_lists_late blocklists do not download"
                _nx="\"$_lists_late_name\" and $((_lists_late - 1)) more have failed to download for a day. The module's WebUI shows why."
            fi ;;
        *) return 1 ;;
    esac
    notify_post "$_nt" "$_nx"
    case $? in
        0) log "notify: $_nt" ;;
        2) log "notify: not posted, as Android before 10 cannot: $_nt"; return 1 ;;
        *) log "notify: could not post: $_nt"; return 1 ;;
    esac
}

# problem_tick: run after module_status_line; posts once a problem has
# lasted long enough.
problem_tick() {
    if [ "$_pk" != "$_pk_cur" ]; then
        _pk_cur="$_pk"; _pk_since="$_now"; _pk_done=0
    fi
    [ -n "$_pk" ] && [ "$_pk_done" = 0 ] || return 0
    [ "$_pk" = dotblocked ] || [ $((_now - _pk_since)) -ge "${UNBOUND_NOTIFY_AFTER:-600}" ] || return 0
    # Off: looked at again on each pass, so turning notifications on while
    # the problem lasts still posts it.
    setting_var NOTIFY 1
    [ "$setting_value" = 1 ] || return 0
    _pk_done=1
    # When this kind was last posted (kinds are the fixed names above).
    eval "_pkl=\"\${_pk_at_$_pk:-}\""
    if [ -n "$_pkl" ] && [ $((_now - _pkl)) -lt "${UNBOUND_NOTIFY_AGAIN:-21600}" ]; then
        return 0
    fi
    notify_problem "$_pk" && eval "_pk_at_$_pk=\$_now"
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
#     they change, for the local names (localnames.sh).
#   - Every UNBOUND_MAINT seconds (300) we do the heavier checks: the IPv6
#     and DoT-block rules (the filter table is large), list refresh due,
#     statistics, logs, the network for the local names, Unbound's permission
#     for local networks (localnet.sh).

# uptime_now: whole seconds since boot in $_now, without starting a process.
uptime_now() { read -r _upt _x < /proc/uptime; _now="${_upt%%.*}"; }

# proc_alive PID: the process exists and is not a zombie (builtins only).
proc_alive() {
    [ -n "$1" ] || return 1
    _st=""
    read -r _st 2>/dev/null < "/proc/$1/stat" || return 1
    case "$_st" in *") Z "*) return 1 ;; esac
    return 0
}

# child_alive: our Unbound child is running.
child_alive() { proc_alive "$_child"; }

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
    _scope=dns; [ "$_maint" = 1 ] && _scope=all
    _rt_a="$_maint"; _rt_l="$_applied"
    if [ "$_applied" = 0 ]; then
        redirect_apply && _applied=1; _rt_a=0
    elif [ "$_maint" = 1 ] && exempt_changed; then
        # shellcheck disable=SC2154  # _eu is set by exempt_changed (redirect.sh)
        redirect_apply "redirect: rebuilt, as the apps it lets past changed (uids $_eu)" || _applied=0
        _rt_a=0
    elif hotspot_flipped; then
        redirect_apply "redirect: rebuilt, as the setting for hotspot devices changed" || _applied=0
        _rt_a=0
    elif redirect_missing "$_scope"; then
        if redirect_repair; then _rt_a=1    # IPv6 may be without it now
        else redirect_apply || _applied=0; _rt_a=0; fi
    fi
    [ "$_applied" = 1 ] || return 0
    if [ "$_maint" = 1 ]; then redirect_v6_sync retry; else redirect_v6_sync; fi
    [ "$_rt_l" = 0 ] || redirect_linklocal      # redirect_apply just did it
    if [ "$_rt_a" = 1 ] || [ -e "$RUN/apps.changed" ]; then
        rm -f "$RUN/apps.changed"           # before the list is read
        apps_sync
        [ "$_rt_a" = 0 ] || login_sync
    fi
    hotspot_sync
}

# redirect_drop: no redirect while Unbound is not running (falling back on,
# the redirect turned off, or the module disabled during a start).
redirect_drop() {
    redirect_remove; _applied=0
    setting_var REDIRECT 1
    if [ "$setting_value" = 1 ]; then log "redirect: removed because Unbound is not running"
    else log "redirect: off (turned off by user)"; fi
}

# nap SECONDS: the supervisor's sleep, which wake_daemon cuts short. Always
# with SIGKILL: for a moment after the fork the child still has the
# supervisor's traps, and a SIGTERM then is lost.
nap() {
    sleep "$1" &
    _sl=$!
    echo "$_sl" > "$RUN/daemon.sleep"
    # A wake since the caller's last look found no sleep to cut short.
    [ -f "$RUN/wake" ] && kill -9 "$_sl" 2>/dev/null
    wait "$_sl" 2>/dev/null
    rm -f "$RUN/daemon.sleep"
}

# watch_start [module]: run inotifyd (busybox or toybox) on the module folder;
# it sleeps in the kernel until a file is created ("n") or renamed into it
# ("y"). And on ip_forward, which Android writes ("c") as a hotspot starts or
# ends (hotspot.sh), unless told "module": one that cannot watch it ends.
# The masks start with a spare letter because toybox 0.8.9 skips the first
# one after ":".
watch_start() {
    _watch_fw=0
    if [ "${1:-}" != module ]; then
        _watch_fw=1
        inotifyd "$LIB_DIR/notify.sh" "$MODDIR:nny" "$SYSNET/ipv4/ip_forward:cc" >/dev/null 2>&1 &
    else
        inotifyd "$LIB_DIR/notify.sh" "$MODDIR:nny" >/dev/null 2>&1 &
    fi
    _watch=$!
    echo "$_watch" > "$RUN/daemon.watch"        # for daemon_exit_cmd
}

# all_down [keep]: no redirect (first, so apps use the network's DNS at once),
# no Unbound, no test Unbound, no permission for them, and nothing left to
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

daemon_main() {
    setup_data
    if daemon_running; then echo "daemon already running" >&2; return 0; fi
    # No signal handlers while we run (see above): SIGUSR1 ignored, and a
    # stop by signal done by a fresh shell, which ignores any further one.
    # Set before our pid is there for anyone to signal.
    trap '' USR1
    trap 'trap "" TERM INT; exec sh "$MODDIR/ctl.sh" daemon-exit' TERM INT
    echo $$ > "$RUN/daemon.pid"
    rm -f "$RUN/stop" "$RUN/wake" "$RUN/daemon.sleep" "$RUN/daemon.watch" "$RUN/apps.kernel" "$RUN/apps.old" "$RUN/apps.failed" "$RUN/login.failed" "$RUN/linklocal.failed" "$RUN/hotspot.failed" "$RUN/hotspot.notc" "$RUN/localnet.failed"
    is_supervisor=1
    log "daemon: started ($(module_version), unbound $(unbound_version))"
    _ms_shown="Starting"; _ms_res=""
    module_status "$_ms_shown"
    _sdk="$(getprop ro.build.version.sdk 2>/dev/null)"
    _pk_cur=""; _pk_since=0; _pk_done=0; _lists_late=""

    # Start from a clean slate: Unbound must be our own child, and rules
    # left behind by an earlier run must not point at nothing. A takeover
    # keeps the redirect (if falling back is off) and is done with its marker.
    down_for_takeover
    rm -f "$RUN/takeover" "$RUN/redirect.seen"
    # A fallback cut short (the phone shut down meanwhile) held the full
    # blocklist aside: it goes back, unless a list update has written a
    # newer one since (lists_rebuild drops it then). Without its count, the
    # fallback had not changed blocklist.conf yet.
    rm -f "$RUN/blocklist.starting" "$RUN/blocklist.starting.count"
    cache_leftovers
    hidename_start
    if [ -f "$RUN/blocklist.held" ] && lock update; then
        if [ -f "$RUN/blocklist.held" ] && [ -f "$RUN/blocklist.held.count" ]; then
            blocklist_install blocklist.held
            log "lists: the blocklist a cut-short fallback held aside is back"
        fi
        rm -f "$RUN/blocklist.held" "$RUN/blocklist.held.count"
        unlock update
    fi

    _poll="${UNBOUND_POLL:-30}"
    _maint_every="${UNBOUND_MAINT:-300}"
    _child=""; _keeper=""; _applied=0; _pd_done=0; _backoff=5; _next_try=0; _bl_cleared=""
    _sf_last=""; _sf_count=0; _kept_said=""; _watch_new=0; _lnet=ask
    tab_checked=0; tab_failure_said=""
    watch_start
    uptime_now; _next_maint="$_now"
    cache_save_next=$((_now + ${UNBOUND_CACHE_SAVE:-1800})); cache_saved_count=""
    _h_next=$((_now + ${UNBOUND_HEALTH:-60})); _h_quiet=0
    _h_netlook=0; _h_netkey=""; _h_said=""; _h_tusaid=""
    while ! stopping && ! module_off; do
        [ -f "$RUN/wake" ] && rm -f "$RUN/wake"     # this pass looks at everything
        # ctl.sh redirect waits for a pass that began after its change (one
        # under way may have read the old setting and still be applying it).
        [ -e "$RUN/redirect.asked" ] && mv -f "$RUN/redirect.asked" "$RUN/redirect.seen"
        uptime_now
        _maint=0
        if [ "$_now" -ge "$_next_maint" ]; then
            _maint=1; _next_maint=$((_now + _maint_every))
        fi
        if [ -f "$RUN/restart" ]; then          # user asked: retry right away
            rm -f "$RUN/restart"
            _next_try=0; _backoff=5
        fi

        localnet_tick                           # before Unbound asks anyone
        if ! child_alive; then
            # Its keeper is done with it, or about to be: reaped if done.
            proc_alive "$_keeper" || { [ -n "$_keeper" ] && wait "$_keeper" 2>/dev/null; }
            _child=""
            if fail_closed; then
                # Falling back is off: while Unbound is down, apps' DNS fails
                # (nothing listens on its port) instead of going to the
                # network's servers. At the supervisor's start it goes in
                # before Unbound first answers. A hold from before is over.
                rm -f "$RUN/bypass"
                redirect_tick
                if [ "$_applied" = 1 ] && [ -z "$_kept_said" ]; then
                    log "redirect: kept while Unbound is not running (falling back is off)"
                    _kept_said=1
                fi
            elif [ "$_applied" = 1 ]; then
                redirect_drop
            fi
            if [ "$_now" -ge "$_next_try" ]; then
                if start_unbound || { start_failed_again && blocklist_fallback; }; then
                    read -r _child < "$RUN/unbound.pid"
                    _backoff=5; _bl_cleared=""; _sf_count=0; _kept_said=""
                    # The resolver it started with (see also settings.reloaded).
                    _ms_res="$(resolver_label "$(opt RESOLVER)")"
                    # A new Unbound (new settings, perhaps): ask it at once.
                    [ "$_h_down" = 1 ] && _h_next=0
                    # It forwards no local zone yet: localnames_apply force,
                    # later in this pass, once the redirect is back.
                    true > "$RUN/localnames.reload"
                else
                    uptime_now
                    _next_try=$((_now + _backoff))
                    _backoff=$(( _backoff * 2 > 300 ? 300 : _backoff * 2 ))
                fi
            fi
        fi

        if child_alive; then
            hidename_tick
            setting_var REDIRECT 1
            if [ "$setting_value" = 1 ]; then
                health_tick
                stopping && break       # stopping: no redirect for an Unbound about to go
                if [ -f "$RUN/bypass" ]; then
                    if [ "$_applied" = 1 ]; then
                        redirect_remove; _applied=0
                        log "redirect: held off while Unbound cannot resolve"
                    fi
                else
                    redirect_tick
                fi
                if [ "$_pd_done" = 0 ] && [ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ]; then
                    private_dns_disable && _pd_done=1
                fi
            else
                [ "$_h_down" = 1 ] && health_clear
                if [ "$_applied" = 1 ]; then
                    redirect_remove; _applied=0
                    log "redirect: off (turned off by user)"
                fi
            fi
            if [ "$_maint" = 1 ] && refresh_due; then
                log "lists: scheduled refresh"
                sh "$MODDIR/ctl.sh" update-lists >/dev/null 2>&1 &
            fi
        fi
        # No redirect, no app's rule: an app would be without any DNS. For one
        # that could not be removed with it (builtins only if there is none).
        [ "$_applied" = 1 ] || { hotspot_clear; apps_clear; login_clear; linklocal_clear; }
        # The redirect is as this pass's setting wants: ctl.sh redirect may answer.
        [ -e "$RUN/redirect.seen" ] && rm -f "$RUN/redirect.seen"
        logintab_tick

        [ "$_maint" = 1 ] && lists_late_check
        # Settings applied with a reload (ctl.sh): the resolver now in use.
        if [ -f "$RUN/settings.reloaded" ]; then
            rm -f "$RUN/settings.reloaded"
            _ms_res="$(resolver_label "$(opt RESOLVER)")"
        fi
        blocked_fold
        child_alive && localnames_tick
        module_status_line
        if [ "$_ms" != "$_ms_shown" ]; then
            module_status "$_ms"
            _ms_shown="$_ms"
        fi
        problem_tick

        if [ "$_maint" = 1 ]; then
            rotate_logs
            unwanted_scan
            stats_bank
            cache_tick
            ca_tick
        fi

        # No inotifyd (or it ended): we look for "disable" every 10 s instead.
        if [ -n "$_watch" ] && ! proc_alive "$_watch"; then
            wait "$_watch" 2>/dev/null
            _watch=""; rm -f "$RUN/daemon.watch"
            if [ "$_watch_fw" = 1 ]; then
                watch_start module          # perhaps it was ip_forward
                _watch_new=1                # look soon whether this one stays
            else
                [ "$_poll" -gt 10 ] && _poll=10
                log "daemon: inotifyd not available; checking for disable every $_poll s"
            fi
        fi

        # Sleep until the next poll, a retry is due or a wake comes (Unbound's
        # end is one), whichever comes first. Not at all when woken during
        # this pass (a long health look, say): that wake would be lost.
        [ -f "$RUN/wake" ] && continue
        _wait="$_poll"
        # A hotspot just appeared: Android sets it up in steps.
        [ "$_applied" = 1 ] && [ "${_hot_soon:-0}" -gt 0 ] && [ "$_wait" -gt 2 ] && _wait=2
        if ! child_alive; then
            uptime_now
            _wait=$((_next_try - _now))
            [ "$_wait" -lt 1 ] && _wait=1
            [ "$_wait" -gt "$_poll" ] && _wait="$_poll"
        fi
        [ "$_watch_new" = 0 ] || { _watch_new=0; [ "$_wait" -le 2 ] || _wait=2; }
        nap "$_wait"
    done
    daemon_exit
}

# daemon_exit: the supervisor's end. Unbound, inotifyd and the redirect go
# (the redirect stays during a takeover with falling back off), and the
# module list says so. A SIGTERM now (stop_daemon's, after 3 s) would only
# start it over in a fresh shell: ignored.
daemon_exit() {
    trap '' TERM INT
    if [ -n "$_watch" ]; then
        kill "$_watch" 2>/dev/null
        wait "$_watch" 2>/dev/null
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
    [ "$(cat "$RUN/daemon.pid" 2>/dev/null)" = "$$" ] || return 0
    is_supervisor=1
    for _l in "$RUN"/*.lock; do
        [ "$(cat "$_l/pid" 2>/dev/null)" = "$$" ] && rm -rf "$_l"
    done
    _sl="$(cat "$RUN/daemon.sleep" 2>/dev/null)"
    child_of "$_sl" $$ && kill -9 "$_sl" 2>/dev/null
    _watch="$(cat "$RUN/daemon.watch" 2>/dev/null)"
    child_of "$_watch" $$ || _watch=""
    daemon_exit
}
