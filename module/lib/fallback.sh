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

# upstream_network ADDR...: Unbound forwards everything to these servers, with
# DNSSEC off for them (the network's servers often strip what it needs).
# Unbound keeps its blocklist and cache. Returns 0 only if Unbound took it.
upstream_network() {
    [ "$(ubctl forward_add +i . "$@" 2>/dev/null)" = ok ]
}

# upstream_restore: back to the upstream the settings name: recursive, or
# DNS-over-TLS to the configured servers with DNSSEC on again. Then the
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
    ubctl flush_zone . >/dev/null 2>&1
    ubctl flush_bogus >/dev/null 2>&1
    ubctl flush_negative >/dev/null 2>&1
    [ "$_ur" = ok ]
}
