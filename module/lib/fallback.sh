# The network DNS fallback: when Unbound cannot resolve on a network, it asks
# the network's own DNS servers, so the blocklist keeps working.
# shellcheck shell=sh

# netdns_read: the default network's DNS servers, from "dumpsys connectivity".
# Sets _nd_net (the network's id, empty if there is none) and _nd_dns (at
# most four, space-separated, in Android's order). IPv6 servers only when
# Unbound may use IPv6 (ipv6_upstream), never link-local ones. Returns 0 when
# there is at least one.
#
# Android lists each network as one line, "NetworkAgentInfo{network{100} ...
# lp{{... DnsAddresses: [ /10.0.2.3,/10.0.2.4 ] ...}} ...}". Its first
# " DnsAddresses: [" is the network's own (stacked links follow it, and
# ValidatedPrivateDnsAddresses has no space before "Dns").
netdns_read() {
    _nd_net=""; _nd_dns=""; _nd_list=""; _nd_n=0
    _nd_out="$(dumpsys connectivity 2>/dev/null | sed -n \
        -e 's/^[[:space:]]*Active default network:[[:space:]]*\([0-9][0-9]*\).*/net \1/p' \
        -e '/ DnsAddresses: \[/{s/ DnsAddresses: \[\([^]]*\)\]/<nd>\1<dn>/;s/.*network{\([0-9][0-9]*\)}.*<nd>\(.*\)<dn>.*/dns \1 \2/p;}')"
    while IFS= read -r _nd_l; do
        case "$_nd_l" in "net "*) [ -n "$_nd_net" ] || _nd_net="${_nd_l#net }" ;; esac
    done <<EOT
$_nd_out
EOT
    [ -n "$_nd_net" ] || return 1
    while IFS= read -r _nd_l; do
        case "$_nd_l" in "dns $_nd_net "*) _nd_list="${_nd_l#"dns $_nd_net "}"; break ;; esac
    done <<EOT
$_nd_out
EOT
    ipv6_upstream && _nd_v6=1 || _nd_v6=0
    _nd_rest="$_nd_list,"
    while [ -n "$_nd_rest" ] && [ "$_nd_n" -lt 4 ]; do
        _nd_a="${_nd_rest%%,*}"; _nd_rest="${_nd_rest#*,}"
        _nd_a="${_nd_a#"${_nd_a%%[! ]*}"}"; _nd_a="${_nd_a%"${_nd_a##*[! ]}"}"
        _nd_a="${_nd_a##*/}"                    # "/10.0.2.3", or "host/10.0.2.3"
        case "$_nd_a" in
            *[!0-9.]*|*.*.*.*.*) ;;
            [0-9]*.[0-9]*.[0-9]*.[0-9]*) _nd_dns="$_nd_dns $_nd_a"; _nd_n=$((_nd_n + 1)); continue ;;
        esac
        case "$_nd_a" in
            *[!0-9A-Fa-f:.]*|[Ff][Ee][89AaBb][0-9A-Fa-f]:*) ;;
            *:*:*) [ "$_nd_v6" = 1 ] && { _nd_dns="$_nd_dns $_nd_a"; _nd_n=$((_nd_n + 1)); } ;;
        esac
    done
    _nd_dns="${_nd_dns# }"
    [ -n "$_nd_dns" ]
}

# upstream_network ADDR...: Unbound forwards everything to these servers, and
# lets through the answers it cannot validate (the network's servers often
# strip what DNSSEC needs; "+i" alone does not do that while the root trust
# anchor is loaded). Unbound keeps its blocklist and cache. Returns 0 only
# if Unbound took both. A reload undoes both.
upstream_network() {
    [ "$(ubctl forward_add +i . "$@" 2>/dev/null)" = ok ] \
        && [ "$(ubctl set_option val-permissive-mode: yes 2>/dev/null)" = ok ]
}

# upstream_restore: back to the upstream the settings name: recursive, or
# DNS-over-TLS to the configured servers, and DNSSEC as set. Then the
# answers from the network's servers are dropped from the cache, so none
# outlive the fallback. Returns 0 only if Unbound took the switch back.
upstream_restore() {
    if [ "$(opt RESOLVER)" = recursive ]; then
        _ur="$(ubctl forward_remove +i . 2>/dev/null)"
    else
        # shellcheck disable=SC2046  # one server per word
        _ur="$(ubctl forward_add +t . $(configured_forwarders) 2>/dev/null)"
        [ "$_ur" = ok ] && _ur="$(ubctl insecure_remove . 2>/dev/null)"
    fi
    _ur_pm=no
    [ "$(opt DNSSEC)" = 1 ] && _ur_pm="$(_yn "$(opt DNSSEC_PERMISSIVE)")"
    [ "$_ur" = ok ] && _ur="$(ubctl set_option val-permissive-mode: "$_ur_pm" 2>/dev/null)"
    ubctl flush_zone . >/dev/null 2>&1
    ubctl flush_bogus >/dev/null 2>&1
    ubctl flush_negative >/dev/null 2>&1
    [ "$_ur" = ok ]
}

# --- the test Unbound -------------------------------------------------------------
# While the main Unbound forwards to the network's servers, whether it could
# resolve on its own again is asked of a second, short-lived Unbound: the
# main one's settings and custom.conf, but no control socket and no
# blocklist (so it starts at once, in about 8 MB), on port 5336, with a copy
# of the trust anchor it reads but never writes back. It is stopped after
# every check.

# write_test_conf: test.conf, test-runtime.conf and test-root.key, from the
# main configuration as it is now.
write_test_conf() {
    _tk="$(ub_read root.key 2>/dev/null)"
    # Without an anchor it would not validate, and so pass where the main
    # one fails: the shipped one is used instead.
    [ -n "$_tk" ] || _tk="$(cat "$MODDIR/conf/root.key" 2>/dev/null)"
    printf '%s\n' "$_tk" > "$DATA/test-root.key" || return 1
    write_runtime_conf "$TEST_PORT" "$DATA/test-runtime.conf" || return 1
    sed -e '/^include: "[^"]*\/control\.conf"$/d' \
        -e '/^include: "[^"]*\/blocklist\.conf"$/d' \
        -e 's|^include: "\(.*\)/runtime\.conf"$|include: "\1/test-runtime.conf"|' \
        -e 's|^\([[:space:]]*\)auto-trust-anchor-file:[[:space:]]*"\(.*\)/var/root\.key"|\1trust-anchor-file: "\2/test-root.key"|' \
        "$CONF" > "$TEST_CONF.tmp" && mv -f "$TEST_CONF.tmp" "$TEST_CONF" || return 1
    chown 0:"$UB_UID" "$TEST_CONF" "$DATA/test-runtime.conf" "$DATA/test-root.key" 2>/dev/null
    chmod 0640 "$TEST_CONF" "$DATA/test-runtime.conf" "$DATA/test-root.key"
}

# test_unbound_nap: a short wait (whole seconds where sleep has no fractions).
test_unbound_nap() { sleep 0.2 2>/dev/null || sleep 1; }

# test_unbound_check: start the test Unbound, ask it once it listens (twice:
# one lost packet is no answer), and stop it. Returns 0 if it answered, 1 if
# it did not, 2 if it never listened: it exited (its port taken, say), was
# not listening within UNBOUND_TEST_START_TIMEOUT (10) s, or the supervisor
# is stopping.
test_unbound_check() {
    test_unbound_stop
    write_test_conf || return 1
    "$BIN/unbound" -d -c "$TEST_CONF" > "$RUN/test-unbound.log" 2>&1 &
    _tu=$!
    echo "$_tu" > "$RUN/test-unbound.pid"
    _tu_end=$(( $(now) + ${UNBOUND_TEST_START_TIMEOUT:-10} ))
    _tu_at="$(printf '0100007F:%04X' "$TEST_PORT")"   # 127.0.0.1:5336 in /proc/net/udp
    _tu_ok=2                                        # it never listened
    while alive "$_tu" && [ "${_stop:-0}" != 1 ]; do
        if grep -q "^ *[0-9]*: $_tu_at " "${UNBOUND_PROC_NET_UDP:-/proc/net/udp}" 2>/dev/null; then
            _tu_ok=1
            if health_probe "$TEST_PORT" || { [ "${_stop:-0}" != 1 ] && health_probe "$TEST_PORT"; }; then
                _tu_ok=0
            fi
            break
        fi
        [ "$(now)" -lt "$_tu_end" ] || break
        test_unbound_nap
    done
    test_unbound_stop
    return "$_tu_ok"
}

# test_unbound_why: the last line the test Unbound wrote, without its time
# and process prefix.
test_unbound_why() {
    _tw="$(tail -n 1 "$RUN/test-unbound.log" 2>/dev/null | tr -d '\r' | sed 's/^\[[0-9]*\] [^ ]* //' | cut -c1-200)"
    echo "${_tw:-no output}"
}

# test_unbound_stop: stop the test Unbound named in run/, if it is one (a
# pid left from before a reboot may be someone else's now).
test_unbound_stop() {
    _ts="$(cat "$RUN/test-unbound.pid" 2>/dev/null)"
    case "$_ts" in
        ''|*[!0-9]*) ;;
        *)
            if alive "$_ts" test.conf; then
                kill "$_ts" 2>/dev/null
                _ts_end=$(( $(now) + 5 ))
                while alive "$_ts" && [ "$(now)" -lt "$_ts_end" ]; do test_unbound_nap; done
                alive "$_ts" && kill -9 "$_ts" 2>/dev/null
                wait "$_ts" 2>/dev/null
            elif ! alive "$_ts"; then
                wait "$_ts" 2>/dev/null          # collects it, if it was ours
            fi ;;
    esac
    rm -f "$RUN/test-unbound.pid"
}

# --- in and out of the fallback ---------------------------------------------------
# run/netdns ("PID ADDR...") says which Unbound forwards to which of the
# network's servers. It exists only in the network DNS fallback.

# netdns_switched: the Unbound running now forwards to the network's servers.
netdns_switched() {
    _ns_pid=""
    read -r _ns_pid _ns_rest 2>/dev/null < "$RUN/netdns"
    [ -n "$_ns_pid" ] && [ "$_ns_pid" = "${_child:-}" ] && child_alive
}

# netdns_end: Unbound back to its own upstream. One that does not take it
# is restarted, so it never stays on the network's servers unnoticed.
netdns_end() {
    if netdns_switched && ! upstream_restore; then
        log "health: Unbound did not switch back from the network's DNS servers; restarting it"
        stop_unbound
    fi
    rm -f "$RUN/netdns"
}

# netdns_reloaded: called once Unbound has reloaded, which drops the switch
# to the network's servers: the supervisor makes it again at once.
netdns_reloaded() {
    [ -f "$RUN/netdns" ] || return 0
    : > "$RUN/reloaded"
    wake_daemon || :
}

# netdns_reapply: in the supervisor, after such a reload. An Unbound that
# does not take it is checked at once.
netdns_reapply() {
    rm -f "$RUN/reloaded"
    netdns_switched || return 0
    # shellcheck disable=SC2086  # one server per word
    upstream_network $_ns_rest || _h_next=0
}
