# The network DNS fallback: when Unbound cannot resolve on a network, it asks
# the network's own DNS servers, so the blocklist keeps working.
# shellcheck shell=sh

# netdns_read: the default network's DNS servers, from "dumpsys connectivity".
# Sets net_id (the network's id, empty if there is none), net_none (1 when
# Android says there is no default network) and net_dns (at most four,
# space-separated, in Android's order). IPv6 servers only when Unbound may
# use IPv6 (ipv6_upstream), never link-local ones. Returns 0 when there is
# at least one. Also sets net_is_lan (1 when its transports include WIFI or
# ETHERNET and not VPN), net_is_vpn (1 when they include VPN) and net_domains
# (the domains it announces, space-separated; Android prints "null" for none),
# net_transports (its transports, space-separated: WIFI, CELLULAR, VPN...) and
# net_capabilities (its capabilities, "&"-separated, as Android prints them).
#
# Android lists each network as one line, "NetworkAgentInfo{network{100} ...
# ni{WIFI CONNECTED extra: "<Wi-Fi name>"} ... lp{{... DnsAddresses: [
# /10.0.2.3,/10.0.2.4 ] ...}} ...}". The servers are the first
# " DnsAddresses: [" after " lp{" (stacked links come later, and
# ValidatedPrivateDnsAddresses has no space before "Dns"), so a Wi-Fi name
# with that text in it is not read as them. One that has " lp{" in it too
# could set its own network's servers, which whoever runs that network sets
# anyway; its 32 bytes are too few to also pass for another network's line
# and name a server. The transports come from the same line's last
# " nc{[ Transports: ... ]" and the domains from "Domains:" inside the link,
# before the last " nc{": nothing before " lp{" is read as either, and the
# domains (a VPN app sets its own) are not read as the transports. Text
# Android prints inside nc{} after the transports could still pass for them.
netdns_read() {
    local dns_list count default_seen networks line id link noglob domains part
    local transports wired word ipv6 rest address
    net_id=""; net_none=0; net_dns=""; dns_list=""; count=0; default_seen=0; net_is_lan=0; net_is_vpn=0; net_domains=""
    net_transports=""; net_capabilities=""
    networks="$(dumpsys connectivity 2>/dev/null | sed -n \
        -e 's/^[[:space:]]*Active default network:[[:space:]]*/adn /p' \
        -e '/ lp{/s/^/nai /p')"
    while IFS= read -r line; do
        case "$line" in
            "adn "*)
                [ "$default_seen" = 0 ] || continue
                default_seen=1; line="${line#adn }"
                case "$line" in
                    none) net_none=1 ;;
                    [0-9]*) net_id="${line%%[!0-9]*}" ;;
                esac ;;
        esac
    done <<EOT
$networks
EOT
    [ -n "$net_id" ] || return 1
    while IFS= read -r line; do
        case "$line" in "nai "*) ;; *) continue ;; esac
        # Its id: the first "network{N}", before its link.
        id="${line%%" lp{"*}"; id="${id#*"network{"}"; id="${id%%"}"*}"
        [ "$id" = "$net_id" ] || continue
        line="${line#*" lp{"}"
        link="${line%" nc{"*}"
        # Split without expanding: a domain of "*" is text, not file names.
        case "$-" in *f*) noglob=1 ;; *) noglob=0; set -f ;; esac
        case "$link" in
            *" Domains: "*)
                domains="${link#*" Domains: "}"
                domains="${domains%%" MTU:"*}"; domains="${domains%%" Routes:"*}"
                domains="${domains%%" TcpBufferSizes:"*}"; domains="${domains%%" Stacked:"*}"
                domains="${domains%%"}"*}"
                while :; do case "$domains" in *,*) domains="${domains%%,*} ${domains#*,}" ;; *) break ;; esac; done
                for part in $domains; do
                    [ "$part" = null ] || net_domains="$net_domains $part"
                done
                net_domains="${net_domains# }" ;;
        esac
        case "$line" in
            *" nc{[ Transports: "*)
                transports="${line##*" nc{[ Transports: "}"; transports="${transports%%"]"*}"
                # Its capabilities ("&"-separated), for the Network card.
                case "$transports" in
                    *"Capabilities: "*) net_capabilities="${transports#*"Capabilities: "}"; net_capabilities="${net_capabilities%%" "*}" ;;
                esac
                net_is_vpn=0; wired=0
                transports="$transports|"
                while [ -n "$transports" ]; do
                    part="${transports%%|*}"; transports="${transports#*|}"
                    # "WIFI|VPN Capabilities: ..." or "WIFI VPN": words up to
                    # the capabilities.
                    for word in $part; do
                        case "$word" in *:) break 2 ;; VPN) net_is_vpn=1 ;; WIFI|ETHERNET) wired=1 ;; esac
                        net_transports="${net_transports:+$net_transports }$word"
                    done
                done
                [ "$wired" = 1 ] && [ "$net_is_vpn" = 0 ] && net_is_lan=1 ;;
        esac
        [ "$noglob" = 1 ] || set +f
        case "$line" in *" DnsAddresses: ["*) ;; *) break ;; esac
        line="${line#*" DnsAddresses: ["}"
        dns_list="${line%%"]"*}"
        break
    done <<EOT
$networks
EOT
    ipv6_upstream && ipv6=1 || ipv6=0
    rest="$dns_list,"
    while [ -n "$rest" ] && [ "$count" -lt 4 ]; do
        address="${rest%%,*}"; rest="${rest#*,}"
        address="${address#"${address%%[! ]*}"}"; address="${address%"${address##*[! ]}"}"
        address="${address##*/}"                    # "/10.0.2.3", or "host/10.0.2.3"
        case "$address" in
            *[!0-9.]*|*.*.*.*.*) ;;
            [0-9]*.[0-9]*.[0-9]*.[0-9]*) net_dns="$net_dns $address"; count=$((count + 1)); continue ;;
        esac
        case "$address" in
            *[!0-9A-Fa-f:.]*|[Ff][Ee][89AaBb][0-9A-Fa-f]:*) ;;
            *:*:*) [ "$ipv6" = 1 ] && { net_dns="$net_dns $address"; count=$((count + 1)); } ;;
        esac
    done
    net_dns="${net_dns# }"
    [ -n "$net_dns" ]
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

# custom_sets_root: the custom.conf in use sets something for the root that
# the switch to the network's servers replaces: a forward or stub zone for
# ".", domain-insecure "." or val-permissive-mode. Switching back with
# commands would put the settings' upstream and DNSSEC handling in their
# place. Comments and quoted text do not count, and a refused custom.conf
# is not in use (write_main_conf leaves it out).
custom_sets_root() {
    [ -f "$DATA/custom.conf" ] && [ -z "$(custom_locked "$DATA/custom.conf")" ] || return 1
    LC_ALL=C awk '
        # One word of the file: an option or clause (it ends with a colon,
        # unless quoted), or a value for the option before it.
        function word(w, quoted) {
            if (!quoted && w ~ /:$/) {
                k = tolower(w)
                if (k == "forward-zone:" || k == "stub-zone:") zone = 1
                else if (k ~ /^(server|remote-control|auth-zone|view|rpz|python|dynlib|cachedb|dnstap|dnscrypt|ipset):$/) zone = 0
                if (k == "val-permissive-mode:") found = 1
                return
            }
            if (w == "." && ((k == "name:" && zone) || k == "domain-insecure:")) found = 1
        }
        {
            t = ""; q = ""
            for (i = 1; i <= length($0); i++) {
                c = substr($0, i, 1)
                if (q != "") {
                    if (c == q) { word(t, 1); t = ""; q = "" } else t = t c
                    continue
                }
                if (c == "#") break
                if (c == "\"" || c == "\047") { if (t != "") word(t, 0); t = ""; q = c; continue }
                if (c == " " || c == "\t" || c == "\r") { if (t != "") word(t, 0); t = ""; continue }
                t = t c
                # "name:value" without a space: an option ends at its colon
                # (an IPv6 address, starting with a digit, does not).
                if (c == ":" && t ~ /^[A-Za-z][A-Za-z0-9-]*:$/) { word(t, 0); t = "" }
            }
            if (t != "") word(t, 0)
        }
        END { exit !found }' "$DATA/custom.conf"
}

# custom_zones: the zones the custom.conf in use sets up itself, lowercase
# with a final dot, space-separated, each with a space before it: the name
# of a forward or stub zone, a local-zone and a domain-insecure. Read as
# custom_sets_root does: comments and quoted text do not count, and a
# refused custom.conf is not in use.
custom_zones() {
    [ -f "$DATA/custom.conf" ] && [ -z "$(custom_locked "$DATA/custom.conf")" ] || return 0
    LC_ALL=C awk '
        function word(w, quoted) {
            if (!quoted && w ~ /:$/) {
                k = tolower(w); nv = 0
                if (k == "forward-zone:" || k == "stub-zone:") zone = 1
                else if (k ~ /^(server|remote-control|auth-zone|view|rpz|python|dynlib|cachedb|dnstap|dnscrypt|ipset):$/) zone = 0
                return
            }
            nv++
            if ((k == "name:" && zone) || k == "domain-insecure:" || (k == "local-zone:" && nv == 1)) {
                w = tolower(w); sub(/\.$/, "", w)
                if (w != "") out = out " " w "."
            }
        }
        {
            t = ""; q = ""
            for (i = 1; i <= length($0); i++) {
                c = substr($0, i, 1)
                if (q != "") {
                    if (c == q) { word(t, 1); t = ""; q = "" } else t = t c
                    continue
                }
                if (c == "#") break
                if (c == "\"" || c == "\047") { if (t != "") word(t, 0); t = ""; q = c; continue }
                if (c == " " || c == "\t" || c == "\r") { if (t != "") word(t, 0); t = ""; continue }
                t = t c
                if (c == ":" && t ~ /^[A-Za-z][A-Za-z0-9-]*:$/) { word(t, 0); t = "" }
            }
            if (t != "") word(t, 0)
        }
        END { print out }' "$DATA/custom.conf"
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
            /^server:$/ && !d { print "    tls-use-sni: no"; d = 1 }' "$OPTIONS_CONF" > "$DATA/$options" || return 1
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
            if health_probe "$TEST_PORT" || { ! stopping && health_probe "$TEST_PORT"; }; then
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
