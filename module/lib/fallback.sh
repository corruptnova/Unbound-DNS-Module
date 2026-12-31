# The network DNS fallback: when Unbound cannot resolve on a network, it asks
# the network's own DNS servers, so the blocklist keeps working.
# shellcheck shell=sh

# netdns_read: the default network's DNS servers, from "dumpsys connectivity".
# Returns 0 when there is at least one. Sets:
#   $net_id            the network's id, empty if there is none
#   $net_none          1 when Android says there is no default network
#   $net_dns           at most four servers, space-separated, in Android's
#                      order: IPv6 ones only when Unbound may use IPv6
#                      (ipv6_upstream), never link-local ones
#   $net_is_lan        1 when its transports include WIFI or ETHERNET, not VPN
#   $net_is_vpn        1 when they include VPN
#   $net_transports    all of them, space-separated: WIFI, CELLULAR, VPN...
#   $net_domains       the domains it announces, space-separated
#   $net_capabilities  its capabilities, "&"-separated, as Android prints them
#   $net_name          what it is called ("wifi NAME", "mobile ACCESS-POINT"), to
#                      know it again: its id is another at each connection. Empty
#                      for others, and where Android does not say
#   $net_others        what the other networks are called that the phone is
#                      connected to, one per line
#   $net_has_vpn       1 while a VPN is on, whatever goes through it
#
# Android lists each network as one line, "NetworkAgentInfo{network{100} ...
# ni{WIFI CONNECTED extra: "<Wi-Fi name>"} ... lp{{... DnsAddresses: [
# /10.0.2.3,/10.0.2.4 ] ...}} ...}". The servers are the first
# " DnsAddresses: [" after " lp{" (stacked links come later, and
# ValidatedPrivateDnsAddresses has no space before "Dns"), so a Wi-Fi name with
# that text in it is not read as them. One that has " lp{" in it too could set
# its own network's servers, which whoever runs that network sets anyway; its 32
# bytes are too few to also pass for another network's line and name a server.
# The transports come from the same line's last " nc{[ Transports: ... ]" and
# the domains from "Domains:" inside the link, before the last " nc{": nothing
# before " lp{" is read as either, and the domains (a VPN app sets its own) are
# not read as the transports. Text Android prints inside nc{} after the
# transports could still pass for them.
netdns_read() {
    local networks
    net_id=""; net_none=0; net_dns=""; net_is_lan=0; net_is_vpn=0
    net_transports=""; net_domains=""; net_capabilities=""; net_name=""; net_others=""; net_has_vpn=0
    # "adn" starts the line that names the default network, "nai" each
    # network's own.
    networks="$(dumpsys connectivity 2>/dev/null | sed -n \
        -e 's/^[[:space:]]*Active default network:[[:space:]]*/adn /p' \
        -e '/ lp{/s/^/nai /p')"
    _net_find_default "$networks"
    _net_read_names "$networks"
    [ -n "$net_id" ] || return 1
    _net_find_line "$networks"
    glob_off
    _net_read_domains "$net_line"
    _net_read_transports "$net_line"
    _net_read_dns "$net_line"
    glob_back
    [ -n "$net_dns" ]
}

# _net_find_default NETWORKS: $net_id and $net_none, from the first "adn" line.
_net_find_default() {
    local line
    while IFS= read -r line; do
        case "$line" in
            "adn none") net_none=1; return 0 ;;
            "adn "[0-9]*) line="${line#adn }"; net_id="${line%%[!0-9]*}"; return 0 ;;
            "adn "*) return 0 ;;
        esac
    done <<EOT
$1
EOT
}

# _net_find_line NETWORKS: in $net_line, what the default network's own line
# says from its link (" lp{") on; empty when there is no such line.
_net_find_line() {
    local line id
    net_line=""
    while IFS= read -r line; do
        case "$line" in "nai "*) ;; *) continue ;; esac
        # Its id: the first "network{N}", before its link.
        id="${line%%" lp{"*}"; id="${id#*"network{"}"; id="${id%%"}"*}"
        [ "$id" = "$net_id" ] || continue
        net_line="${line#*" lp{"}"
        return 0
    done <<EOT
$1
EOT
}

# _net_read_names NETWORKS: $net_name, $net_others and $net_has_vpn. A Wi-Fi's name
# stands after its capabilities, as SSID: "NAME" with little behind it, up to
# Android 11 also after "extra:", before its link; mobile data's access point only
# there. A Wi-Fi can be given a name that reads as another's here: it could as well
# have that name.
_net_read_names() {
    local line id transports name
    while IFS= read -r line; do
        case "$line" in "nai "*" nc{[ Transports: "*) ;; *) continue ;; esac
        id="${line%%" lp{"*}"; id="${id#*"network{"}"; id="${id%%"}"*}"
        transports="${line##*" nc{[ Transports: "}"; transports="${transports%%[!A-Z_|]*}"
        name=""
        case "$transports" in
            *VPN*) net_has_vpn=1 ;;
            *WIFI*)
                case "$line" in
                    *' SSID: "'*'"'*) name="${line##*' SSID: "'}"; name="wifi ${name%'"'*}" ;;
                    *' extra: "'*'" lp{'*|*' extra: "'*'"}'*' lp{'*) name="${line%%" lp{"*}"; name="${name#*' extra: "'}"; name="wifi ${name%'"'*}" ;;
                esac ;;
            *CELLULAR*)
                name="${line%%" lp{"*}"
                case "$name" in *" extra: "*) name="${name##*" extra: "}"; name="${name%%[!A-Za-z0-9._-]*}" ;; *) name="" ;; esac
                [ -z "$name" ] || name="mobile $name" ;;
        esac
        case "$name" in ''|"wifi "|*[[:cntrl:]]*) continue ;; esac
        if [ "$id" = "$net_id" ]; then net_name="$name"; else net_others="$net_others$name$NL"; fi
    done <<EOT
$1
EOT
}

# _net_read_domains LINE: $net_domains. Android prints "null" for none.
_net_read_domains() {
    local link domains next domain IFS
    link="${1%" nc{"*}"
    case "$link" in *" Domains: "*) domains="${link#*" Domains: "}" ;; *) return 0 ;; esac
    # They end where the next field starts, which one depends on the version.
    for next in " MTU:" " Routes:" " TcpBufferSizes:" " Stacked:" "}"; do
        domains="${domains%%"$next"*}"
    done
    IFS=" ,$TAB"
    for domain in $domains; do
        case "$domain" in ''|null) ;; *) net_domains="${net_domains:+$net_domains }$domain" ;; esac
    done
}

# _net_read_transports LINE: $net_transports, $net_is_lan, $net_is_vpn and
# $net_capabilities, from "WIFI|VPN Capabilities: A&B ..." (or "WIFI VPN ...").
_net_read_transports() {
    local transports word is_wired IFS
    case "$1" in *" nc{[ Transports: "*) ;; *) return 0 ;; esac
    transports="${1##*" nc{[ Transports: "}"; transports="${transports%%"]"*}"
    case "$transports" in
        *"Capabilities: "*)
            net_capabilities="${transports#*"Capabilities: "}"
            net_capabilities="${net_capabilities%%" "*}" ;;
    esac
    is_wired=0
    IFS=" |$TAB"
    for word in $transports; do
        case "$word" in
            '') continue ;;
            *:) break ;;                    # the transports end here
            VPN) net_is_vpn=1 ;;
            WIFI|ETHERNET) is_wired=1 ;;
        esac
        net_transports="${net_transports:+$net_transports }$word"
    done
    [ "$is_wired" = 0 ] || [ "$net_is_vpn" = 1 ] || net_is_lan=1
}

# _net_read_dns LINE: $net_dns.
_net_read_dns() {
    local list address use_ipv6 count IFS
    case "$1" in *" DnsAddresses: ["*) ;; *) return 0 ;; esac
    list="${1#*" DnsAddresses: ["}"; list="${list%%"]"*}"
    use_ipv6=0; ipv6_upstream && use_ipv6=1
    count=0
    IFS=,
    for address in $list; do
        [ "$count" -lt 4 ] || break
        address="${address#"${address%%[! ]*}"}"    # the spaces before it
        address="${address%"${address##*[! ]}"}"    # and after it
        address="${address##*/}"                    # "/10.0.2.3", or "host/10.0.2.3"
        _net_usable_server "$address" "$use_ipv6" || continue
        net_dns="${net_dns:+$net_dns }$address"
        count=$((count + 1))
    done
}

# _net_usable_server ADDRESS USE_IPV6: an IPv4 address, or, where Unbound may
# use IPv6, an IPv6 one that is not link-local.
_net_usable_server() {
    case "$1" in
        *[!0-9.]*|*.*.*.*.*) ;;
        [0-9]*.[0-9]*.[0-9]*.[0-9]*) return 0 ;;
    esac
    case "$1" in
        *[!0-9A-Fa-f:.]*|[Ff][Ee][89AaBb][0-9A-Fa-f]:*) return 1 ;;
        *:*:*) [ "$2" = 1 ] ;;
        *) return 1 ;;
    esac
}

# netdns_answers SECONDS: one of the network's DNS servers ($net_dns) answers
# within that time when asked itself, as Unbound's user: the redirect leaves its
# questions alone, and Unbound would reach the same servers.
netdns_answers() {
    # shellcheck disable=SC2086  # one server per word
    [ -n "$net_dns" ] && dns_answers "$UB_UID" 53 "$1" $net_dns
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

# custom_sets_root: the custom.conf in use sets something for the root that the
# switch to the network's servers replaces: a forward or stub zone for ".",
# domain-insecure "." or val-permissive-mode. Switching back with commands would
# put the settings' upstream and DNSSEC handling in their place. A refused
# custom.conf is not in use (write_main_conf leaves it out).
custom_sets_root() {
    _custom_in_use || return 1
    LC_ALL=C awk -v ask=root -f "$LIB_DIR/customconf.awk" "$DATA/custom.conf"
}

_custom_in_use() { [ -f "$DATA/custom.conf" ] && [ -z "$(custom_locked "$DATA/custom.conf")" ]; }

# custom_zones: the zones the custom.conf in use sets up itself, lowercase with a
# final dot, space-separated, each with a space before it: the name of a forward
# or stub zone, a local-zone and a domain-insecure.
custom_zones() {
    _custom_in_use || return 0
    LC_ALL=C awk -v ask=zones -f "$LIB_DIR/customconf.awk" "$DATA/custom.conf"
}

# upstream_restore: back to the upstream the settings name: recursive, or
# DNS-over-TLS to the configured servers, and DNSSEC as set. Then the
# answers from the network's servers are dropped from the cache, so none
# outlive the fallback. Returns 0 only if Unbound took the switch back.
# Where custom.conf sets these for the root itself, Unbound reads its files
# again instead, which puts back exactly what they say and empties the
# cache too; it also reads the blocklist again, so only then. The local
# zones' forwards (localnames.sh) are left alone; a reload drops them, and
# the supervisor makes them again (localnames_reloaded).
upstream_restore() {
    local result permissive
    if custom_sets_root; then
        write_main_conf
        stats_bank                      # a reload zeroes Unbound's counters
        reload_unbound fresh; result=$?
        # 2: Unbound was restarted meanwhile, and starts on its own upstream.
        [ "$result" = 0 ] || [ "$result" = 2 ]
        return
    fi
    if [ "$(opt RESOLVER)" = recursive ]; then
        result="$(ubctl forward_remove +i . 2>/dev/null)"
    else
        # shellcheck disable=SC2046  # one server per word
        result="$(ubctl forward_add +t . $(configured_forwarders) 2>/dev/null)"
        [ "$result" = ok ] && result="$(ubctl insecure_remove . 2>/dev/null)"
    fi
    permissive=no
    [ "$(opt DNSSEC)" = 1 ] && permissive="$(yes_or_no "$(opt DNSSEC_PERMISSIVE)")"
    [ "$result" = ok ] && result="$(ubctl set_option val-permissive-mode: "$permissive" 2>/dev/null)"
    ubctl flush_zone . >/dev/null 2>&1
    ubctl flush_bogus >/dev/null 2>&1
    ubctl flush_negative >/dev/null 2>&1
    [ "$result" = ok ]
}

# --- the test Unbound -------------------------------------------------------------
# While the main Unbound forwards to the network's servers, whether it could
# resolve on its own again is asked of a second, short-lived Unbound: the
# main one's settings and custom.conf, but no control socket and no
# blocklist (so it starts at once, in about 8 MB), on port 5336, with a copy
# of the trust anchor it reads but never writes back. It is stopped after
# every check.

# write_test_conf [hide]: test.conf, test-runtime.conf and test-root.key, from
# the main configuration as it is now. "hide": with options that hide the
# server's name (test-options.conf), whatever the main one does.
write_test_conf() {
    local anchor options
    anchor="$(ub_read root.key 2>/dev/null)"
    # Without an anchor it would not validate, and so pass where the main
    # one fails: the shipped one is used instead.
    [ -n "$anchor" ] || anchor="$(cat "$MODDIR/conf/root.key" 2>/dev/null)"
    printf '%s\n' "$anchor" > "$DATA/test-root.key" || return 1
    write_runtime_conf "$TEST_PORT" "$DATA/test-runtime.conf" || return 1
    options=options.conf
    if [ "${1:-}" = hide ]; then
        options=test-options.conf
        awk '/^[ \t]*tls-use-sni:/ { next }
            { print }
            /^server:$/ && !hidden { print "    tls-use-sni: no"; hidden = 1 }' "$OPTIONS_CONF" > "$DATA/$options" || return 1
        chown 0:"$UB_UID" "$DATA/$options" 2>/dev/null
        chmod 0640 "$DATA/$options"
    fi
    sed -e '/^include: "[^"]*\/control\.conf"$/d' \
        -e '/^include: "[^"]*\/blocklist\.conf"$/d' \
        -e 's|^include: "\(.*\)/runtime\.conf"$|include: "\1/test-runtime.conf"|' \
        -e 's|^include: "\(.*\)/options\.conf"$|include: "\1/'"$options"'"|' \
        -e 's|^\([[:space:]]*\)auto-trust-anchor-file:[[:space:]]*"\(.*\)/var/root\.key"|\1trust-anchor-file: "\2/test-root.key"|' \
        "$CONF" > "$TEST_CONF.tmp" && mv -f "$TEST_CONF.tmp" "$TEST_CONF" || return 1
    chown 0:"$UB_UID" "$TEST_CONF" "$DATA/test-runtime.conf" "$DATA/test-root.key" 2>/dev/null
    chmod 0640 "$TEST_CONF" "$DATA/test-runtime.conf" "$DATA/test-root.key"
}

# test_unbound_nap: a short wait (whole seconds where sleep has no fractions).
test_unbound_nap() { sleep 0.2 2>/dev/null || sleep 1; }

# test_unbound_check [hide]: start the test Unbound ("hide": it hides the
# server's name, see write_test_conf), ask it once it listens (twice:
# one lost packet is no answer), and stop it. Returns 0 if it answered, 1 if
# it did not, 2 if it never listened: it exited (its port taken, say), was
# not listening within UNBOUND_TEST_START_TIMEOUT (10) s, or the supervisor
# is stopping.
test_unbound_check() {
    local pid deadline result
    test_unbound_stop
    write_test_conf "${1:-}" || return 1
    "$BIN/unbound" -d -c "$TEST_CONF" > "$RUN/test-unbound.log" 2>&1 &
    pid=$!
    echo "$pid" > "$RUN/test-unbound.pid"
    deadline=$(( $(now) + ${UNBOUND_TEST_START_TIMEOUT:-10} ))
    test_socket="$(printf '0100007F:%04X' "$TEST_PORT")"   # 127.0.0.1:5336 in /proc/net/udp
    result=2                                        # it never listened
    while alive "$pid" && ! stopping; do
        if test_unbound_listens; then
            result=1
            if health_ask "$TEST_PORT" || { ! stopping && health_ask "$TEST_PORT"; }; then
                result=0
            fi
            break
        fi
        [ "$(now)" -lt "$deadline" ] || break
        test_unbound_nap
    done
    test_unbound_stop
    return "$result"
}

# test_unbound_listens: 127.0.0.1:5336 ($test_socket) is in /proc/net/udp, owned
# by root (Unbound opens its ports before it switches user) or by the
# Unbound user. Something else on that port, an app (its own uid), is not
# the test Unbound.
test_unbound_listens() {
    local file _slot address _remote _state _queues _timer _retransmits uid _rest
    file="${UNBOUND_PROC_NET_UDP:-/proc/net/udp}"
    [ -r "$file" ] || return 1
    # shellcheck disable=SC2034  # the fields before the uid are only skipped
    while read -r _slot address _remote _state _queues _timer _retransmits uid _rest; do
        [ "$address" = "$test_socket" ] || continue
        case "$uid" in 0|"$UB_UID") return 0 ;; esac
    done < "$file"
    return 1
}

# test_unbound_why: the last line the test Unbound wrote, without its time
# and process prefix.
test_unbound_why() {
    local line
    line="$(tail -n 1 "$RUN/test-unbound.log" 2>/dev/null | tr -d '\r' | sed 's/^\[[0-9]*\] [^ ]* //' | cut -c1-200)"
    echo "${line:-no output}"
}

# test_unbound_stop: stop the test Unbound named in run/, if it is one (a
# pid left from before a reboot may be someone else's now).
test_unbound_stop() {
    local pid deadline
    pid="$(cat "$RUN/test-unbound.pid" 2>/dev/null)"
    case "$pid" in
        ''|*[!0-9]*) ;;
        *)
            if alive "$pid" test.conf; then
                kill "$pid" 2>/dev/null
                deadline=$(( $(now) + 5 ))
                while alive "$pid" && [ "$(now)" -lt "$deadline" ]; do test_unbound_nap; done
                alive "$pid" && kill -9 "$pid" 2>/dev/null
                wait "$pid" 2>/dev/null
            elif ! alive "$pid"; then
                wait "$pid" 2>/dev/null          # collects it, if it was ours
            fi ;;
    esac
    rm -f "$RUN/test-unbound.pid"
}

# --- in and out of the fallback ---------------------------------------------------
# run/netdns ("PID ADDR...") says which Unbound forwards to which of the
# network's servers. It exists only in the network DNS fallback.

# netdns_switched: the Unbound running now forwards to the network's servers.
netdns_switched() {
    local pid
    pid=""
    read -r pid netdns_servers 2>/dev/null < "$RUN/netdns"
    [ -n "$pid" ] && [ "$pid" = "${child_pid:-}" ] && child_alive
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
    true > "$RUN/reloaded"
    wake_daemon || :
}

# netdns_reapply: in the supervisor, after such a reload. An Unbound that
# does not take it is checked at once.
netdns_reapply() {
    rm -f "$RUN/reloaded"
    netdns_switched || return 0
    # shellcheck disable=SC2086  # one server per word
    upstream_network $netdns_servers || health_next=0
}
