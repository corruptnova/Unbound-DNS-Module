# Devices on the phone's hotspot (Wi-Fi, USB, Bluetooth): their ordinary
# lookups go to Unbound, on a port of its own (HOT_PORT, see
# write_runtime_conf), whether they ask the phone, as Android tells them to, or
# a server of their own. Sourced; needs common.sh, apps.sh and redirect.sh.
# shellcheck shell=sh
#
# Unbound listens on loopback only, and the firewall hands it what comes in by
# the hotspot's interfaces, and by no other:
#   nat UNBOUND_HOTSPOT (from PREROUTING): port 53 to 127.0.0.1 or ::1;
#   route_localnet on the interface: without it the kernel drops what is for
#     127.x and came from a network. mangle UNBOUND_HOTSPOT drops what a device
#     sends to or from 127.x itself, so that nothing else on the phone opens;
#   for ::1 the same is done by "approute linklocal" (redirect_linklocal);
#   ip6tables filter UNBOUND_HOTSPOT (from OUTPUT): Unbound's answers, which
#     Android's firewall drops as long as they come from ::1;
#   routing rules for what comes from 127.0.0.1 and ::1: to the hotspot's own
#     networks by Android's tables for them. With a VPN on the phone, Unbound's
#     answers would go into the VPN;
#   a tc rule before Android's fast path (IPv6 packets forwarded before the
#     firewall sees them): port 53 takes the normal path.
# Android's own server for these devices (dnsmasq, a user of its own) forwards
# its lookups like an app: the redirect sends them to the same port of Unbound
# (redirect.sh). So a device is right from its first lookup on, and where one
# of the above cannot be had. HOTSPOT=0: none of it, and dnsmasq is let past.
# With the redirect gone (Unbound down or held off), all of this is too.

HOT_CHAIN=UNBOUND_HOTSPOT
HOT_UID=1052               # "dns_tether", dnsmasq's user since Android 10 or 11
HOT_PREF=5339              # our routing rule's priority: before Android's (10000 and up)
HOT_TABLE=97               # Android's table "local_network", see _hot_replies
SYSNET="${UNBOUND_SYSNET:-/proc/sys/net}"

# hotspot_on: the setting. Builtins only.
hotspot_on() {
    setting_var HOTSPOT 1
    [ "$setting_value" = 1 ]
}

# hotspot_flipped: the redirect in place was built with the other setting.
# Builtins only.
hotspot_flipped() {
    local exempt
    exempt=""
    read -r exempt 2>/dev/null < "$RUN/exempt.uids"
    case " $exempt " in *" $HOT_UID "*) hotspot_on ;; *) ! hotspot_on ;; esac
}

_hot_ip() { "${UNBOUND_IP:-/system/bin/ip}" "$@" 2>/dev/null; }
_hot_tc() { "${UNBOUND_TC:-/system/bin/tc}" "$@" 2>/dev/null; }

# _hot_forwarding: the phone forwards for others (Android switches it on with
# a hotspot): $hot_forwarding is 1. Builtins only.
_hot_forwarding() {
    hot_forwarding=""
    read -r hot_forwarding 2>/dev/null < "$SYSNET/ipv4/ip_forward"
    [ "$hot_forwarding" = 1 ]
}

# hotspot_ifaces: the interfaces hotspot devices come in by, on one line: those
# with a routing rule of Android's for tethering (netd's RouteController.h:
# priority 21000, 18000 up to Android 11).
hotspot_ifaces() {
    _hot_ip -4 rule show | awk '
        $1 == "21000:" || $1 == "18000:" {
            for (i = 2; i < NF; i++) {
                name = $(i + 1)
                if ($i != "iif" || name == "lo" || name !~ /^[A-Za-z0-9_.-]+$/ || $(i + 2) == "[detached]" || seen[name]++) continue
                printf "%s%s", space, name; space = " "
            }
        }'
}

# _hot_v6 IFACES: those of them where ::1 is the phone itself (approute
# linklocal), so where a lookup sent there arrives. None before the interface
# has its link-local address, a moment after it appears.
_hot_v6() {
    _apps_v6 || return 0
    awk -v wanted=" $1 " '$1 ~ /^0+1$/ && $2 == "80" && index(wanted, " " $10 " ") && !seen[$10]++ {
            printf "%s%s", space, $10; space = " " }' \
        "${UNBOUND_IPV6_ROUTE:-/proc/net/ipv6_route}" 2>/dev/null
}

# hotspot_sync: the rules as the setting and the hotspot are now, put back where
# something else removed them. Only with the redirect in place, after
# redirect_linklocal. While something has just changed, $hot_looks_left says how
# many more looks to take soon: Android sets a hotspot up in steps.
hotspot_sync() {
    local ifaces_before ifaces6_before ifaces6 families iface
    hot_ifaces=""; hot_forwarding=""
    if hotspot_on && _hot_forwarding; then hot_ifaces="$(hotspot_ifaces)"; fi
    if [ "$hot_forwarding/$hot_ifaces" != "${hot_seen:-/}" ]; then
        hot_seen="$hot_forwarding/$hot_ifaces"; hot_looks_left=5
    elif [ "${hot_looks_left:-0}" -gt 0 ]; then
        hot_looks_left=$((hot_looks_left - 1))
    fi
    [ "$hot_forwarding" = 1 ] || hot_looks_left=0
    [ -n "$hot_ifaces" ] || { hotspot_clear; return 0; }

    ifaces_before=""; ifaces6_before=""
    if [ -e "$RUN/hotspot" ]; then { read -r ifaces_before; read -r ifaces6_before; } < "$RUN/hotspot"; fi
    hot_ifaces_new=0
    if [ "$hot_ifaces" != "$ifaces_before" ]; then
        [ -z "$ifaces_before" ] || hotspot_clear quiet
        hot_ifaces_new=1; ifaces6_before=""
    fi
    ifaces6="$(_hot_v6 "$hot_ifaces")"
    printf '%s\n%s\n' "$hot_ifaces" "$ifaces6" > "$RUN/hotspot"

    _hot_replies -4 127.0.0.1; _hot_replies -6 ::1
    families=""
    if _hot_v4; then
        families="IPv4"; rm -f "$RUN/hotspot.failed"
    else
        _hot_v4_del
        [ -e "$RUN/hotspot.failed" ] || log "hotspot: IPv4 lookups cannot be sent to Unbound directly; those of devices that ask the phone still get there"
        true > "$RUN/hotspot.failed"
    fi
    if [ -z "$ifaces6" ]; then
        [ -z "$ifaces6_before" ] || _hot_v6_del
    elif { [ "$ifaces6" = "$ifaces6_before" ] && _hot_in_place ip6tables filter && _hot_in_place ip6tables nat; } \
            || { _hot_out "$ifaces6" && _hot_nat ip6tables "[::1]:$HOT_PORT" "$ifaces6"; }; then
        families="${families:+$families and }IPv6"
        for iface in $ifaces6; do _hot_off_fast_path "$iface"; done
    else
        _hot_v6_del
        printf '%s\n\n' "$hot_ifaces" > "$RUN/hotspot"
    fi
    if [ "$hot_ifaces/$families" != "${hot_said:-}" ]; then
        [ -z "$families" ] || log "hotspot: devices on $hot_ifaces go to Unbound ($families)"
        hot_said="$hot_ifaces/$families"
    fi
}

# _hot_replies -4|-6 ADDRESS: what comes from ADDRESS goes out by the tables
# Android itself uses for what leaves by the hotspot's interfaces ("oif"):
# "local_network", and since Android 17 one of each interface's own.
_hot_replies() {
    local tables table
    _hot_ip "$1" rule show | awk -v ifaces=" $hot_ifaces " -v our_pref="$HOT_PREF:" -v default_table="$HOT_TABLE" '
        {
            table = ""; by_hotspot = 0
            for (i = 2; i < NF; i++) {
                if ($i == "lookup") table = $(i + 1)
                else if ($i == "oif" && index(ifaces, " " $(i + 1) " ")) by_hotspot = 1
            }
        }
        $1 == our_pref { have = have " " table; next }
        by_hotspot && table != "" && !seen[table]++ { want = want " " table }
        END {
            if (want == "") want = have == "" ? " " default_table : have
            if (want != have) print want
        }' | {
        read -r tables && _ip_rules_del "$1 rule del pref $HOT_PREF"
        for table in $tables; do _hot_ip "$1" rule add pref "$HOT_PREF" from "$2" lookup "$table"; done
    }
}

# _hot_in_place IPT TABLE: our chain and its jump are there, or it cannot be
# told.
_hot_in_place() { _hot_find_hook "$2"; _in_place "$1" "$2" "$HOT_CHAIN" "$hot_hook"; [ $? != 1 ]; }

# _hot_find_hook TABLE: the chain that jumps to ours there, in $hot_hook.
_hot_find_hook() { case "$1" in filter) hot_hook=OUTPUT ;; *) hot_hook=PREROUTING ;; esac; }

_hot_jump() {
    _hot_find_hook "$2"
    _ipt "$1" -w -t "$2" -C "$hot_hook" -j "$HOT_CHAIN" || _ipt "$1" -w -t "$2" -I "$hot_hook" -j "$HOT_CHAIN"
}

# _hot_out IFACES: Unbound's IPv6 answers let out by IFACES. They get the
# address the device asked only after the firewall, and Android's drops what
# leaves from ::1 (netd's fw_OUTPUT, since Android 13). "DNAT": only those
# that do get another.
_hot_out() {
    local iface protocol
    _chain_open ip6tables filter "$HOT_CHAIN" || return 1
    for iface in $1; do
        for protocol in udp tcp; do
            _ipt ip6tables -w -t filter -A "$HOT_CHAIN" -s ::1 -o "$iface" -p "$protocol" --sport "$HOT_PORT" -m conntrack --ctstate DNAT -j ACCEPT || return 1
        done
    done
    _chain_close ip6tables filter "$HOT_CHAIN"
    _hot_jump ip6tables filter
}

# _hot_v4: IPv4. What a device sends to 127.x is dropped before the kernel is
# told to take any of it.
_hot_v4() {
    local iface direction
    if [ "$hot_ifaces_new" = 1 ] || ! _hot_in_place iptables mangle; then
        _chain_open iptables mangle "$HOT_CHAIN" || return 1
        for iface in $hot_ifaces; do
            for direction in -d -s; do
                _ipt iptables -w -t mangle -A "$HOT_CHAIN" -i "$iface" "$direction" 127.0.0.0/8 -j DROP || return 1
            done
        done
        _chain_close iptables mangle "$HOT_CHAIN"
        _hot_jump iptables mangle || return 1
    fi
    for iface in $hot_ifaces; do _hot_localnet "$iface" || return 1; done
    if [ "$hot_ifaces_new" = 1 ] || ! _hot_in_place iptables nat; then
        _hot_nat iptables "127.0.0.1:$HOT_PORT" "$hot_ifaces" || return 1
    fi
}

# _hot_localnet IFACE: route_localnet on; run/hotspot.localnet has those where
# it was off, for _hot_v4_del.
_hot_localnet() {
    local value file
    value=""; file="$SYSNET/ipv4/conf/$1/route_localnet"
    read -r value 2>/dev/null < "$file"
    [ "$value" != 1 ] || return 0
    echo "$1" >> "$RUN/hotspot.localnet"
    { echo 1 > "$file"; } 2>/dev/null
}

# _hot_nat IPT TO IFACES: port 53 of what comes in by IFACES, to TO. NAT64
# discovery is let past, as in the redirect.
_hot_nat() {
    local iface protocol
    _chain_open "$1" nat "$HOT_CHAIN" || return 1
    _nat64_return "$1" nat "$HOT_CHAIN"
    for iface in $3; do
        for protocol in udp tcp; do
            _ipt "$1" -w -t nat -A "$HOT_CHAIN" -i "$iface" -p "$protocol" --dport 53 -j DNAT --to-destination "$2" || return 1
        done
    done
    _chain_close "$1" nat "$HOT_CHAIN"
    _hot_jump "$1" nat
}

# _hot_off_fast_path IFACE: where Android's fast path is (it needs a clsact
# qdisc, which Android adds), IPv6 packets for port 53 leave it at priority 1,
# before the fast path's own rule at 2. The offset is right after an IPv6
# header, which is where a lookup has its ports.
_hot_off_fast_path() {
    _hot_tc qdisc show dev "$1" | grep -q clsact || return 0
    _hot_is_off_fast_path "$1" && return 0
    _hot_tc filter add dev "$1" ingress prio 1 protocol ipv6 u32 match ip6 dport 53 0xffff classid ffff:1 && return 0
    [ -e "$RUN/hotspot.notc" ] || log "hotspot: IPv6 lookups to a device's own DNS server may get past on $1 (tc)"
    true > "$RUN/hotspot.notc"
}
_hot_is_off_fast_path() { _hot_tc filter show dev "$1" ingress | grep -q 'protocol ipv6 pref 1 u32'; }

# hotspot_clear [quiet]: none of it, before the redirect goes. Builtins only
# when there is nothing to do.
hotspot_clear() {
    local iface
    [ -e "$RUN/hotspot" ] || return 0
    _hot_v6_del
    _hot_v4_del
    for iface in $(head -n 1 "$RUN/hotspot"); do
        _hot_is_off_fast_path "$iface" && _hot_tc filter del dev "$iface" ingress prio 1 protocol ipv6
    done
    _ip_rules_del "-4 rule del pref $HOT_PREF"; _ip_rules_del "-6 rule del pref $HOT_PREF"
    rm -f "$RUN/hotspot" "$RUN/hotspot.failed" "$RUN/hotspot.notc"
    [ "${1:-}" = quiet ] || log "hotspot: no rules for devices any more"
    hot_said=""
}

# _hot_v4_del: IPv4's, the way in first and the drop rules last.
_hot_v4_del() {
    local iface file
    _hot_chain_del iptables nat
    if [ -e "$RUN/hotspot.localnet" ]; then
        while read -r iface; do
            file="$SYSNET/ipv4/conf/$iface/route_localnet"
            [ ! -e "$file" ] || { echo 0 > "$file"; } 2>/dev/null
        done < "$RUN/hotspot.localnet"
        rm -f "$RUN/hotspot.localnet"
    fi
    _hot_chain_del iptables mangle
}

_hot_v6_del() { _hot_chain_del ip6tables nat; _hot_chain_del ip6tables filter; }

_hot_chain_del() {
    _hot_find_hook "$2"
    while _ipt "$1" -w -t "$2" -C "$hot_hook" -j "$HOT_CHAIN"; do
        _ipt "$1" -w -t "$2" -D "$hot_hook" -j "$HOT_CHAIN" || break
    done
    _ipt "$1" -w -t "$2" -F "$HOT_CHAIN"; _ipt "$1" -w -t "$2" -X "$HOT_CHAIN"
    return 0
}

# hotspot_info: for the diagnostics: the setting, and the interfaces our rules
# are for.
hotspot_info() {
    local ifaces ifaces6
    if ! hotspot_on; then echo "hotspot: devices use the network's DNS (turned off)"; return 0; fi
    if [ ! -e "$RUN/hotspot" ]; then
        _hot_forwarding; echo "hotspot: on, none running (forwarding: ${hot_forwarding:-unknown})"
        return 0
    fi
    { read -r ifaces; read -r ifaces6; } < "$RUN/hotspot"
    echo "hotspot: on, rules for $ifaces; IPv6: ${ifaces6:-none}$([ ! -e "$RUN/hotspot.failed" ] || echo '; IPv4 failed')"
}
