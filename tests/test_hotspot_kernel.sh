#!/bin/sh
# Hotspot devices' lookups on a real kernel: the module's own rules, the real
# iptables, ip, tc and approute, a real Unbound, and a device behind the phone
# in a network of its own, with Android's routing rules (RouteController.cpp)
# and its firewall rule for ::1 (FirewallController.cpp).
. "${TESTS_DIR:-$(dirname "$0")}/lib.sh"

# By path: busybox in standalone mode puts its own ip and unshare first.
tool() { for _d in /usr/sbin /sbin /usr/bin /bin /usr/local/bin; do [ -x "$_d/$1" ] && { echo "$_d/$1"; return; }; done; }
IPT="$(tool iptables)"; IPT6="$(tool ip6tables)"; IP="$(tool ip)"; TCB="$(tool tc)"; UNSHARE="$(tool unshare)"; NSENTER="$(tool nsenter)"; UNBOUND="$(tool unbound)"
CC="${CC:-$(command -v cc || command -v gcc || command -v clang)}"
if [ -z "$IPT" ] || [ -z "$IP" ] || [ -z "$TCB" ] || [ -z "$UNSHARE" ] || [ -z "$NSENTER" ] || [ -z "$UNBOUND" ] || [ "$(id -u)" != 0 ] \
        || [ -z "$CC" ] || ! command -v python3 >/dev/null 2>&1 || ! command -v dig >/dev/null 2>&1 || ! "$UNSHARE" -n true 2>/dev/null; then
    [ "${CI:-}" != true ] || fail "hotspot, real kernel: cannot run here (iptables '$IPT', ip '$IP', tc '$TCB', unshare '$UNSHARE', nsenter '$NSENTER', unbound '$UNBOUND', compiler '$CC')"
    echo "test_hotspot_kernel.sh: skipped (needs root, iptables, ip, tc, unshare, nsenter, unbound, dig, python3, a C compiler)"
    [ "$FAILS" = 0 ]; exit
fi
if [ -z "${IN_NETNS:-}" ]; then
    export TESTS_DIR IN_NETNS=1
    # shellcheck disable=SC2086
    "$UNSHARE" -n ${SHELL_CMD:-sh} "$0"; exit
fi

cp "$UNBOUND" "$TMP/unbound"                # AppArmor confines it by path
DATA="$TMP/data"
export UNBOUND_MODDIR="$TMP/module" UNBOUND_DATA="$DATA" UNBOUND_USERDE="$TMP/none" UNBOUND_APPDATA="$TMP/none" UNBOUND_USERDATA="$TMP/none"
export UNBOUND_IP="$IP" UNBOUND_TC="$TCB"
cp -R "$REPO_DIR/module" "$TMP/module"; mkdir -p "$TMP/module/bin" "$DATA/run" "$DATA/lists" "$DATA/log" "$TMP/w"
assert_ok "approute builds" "$CC" -O2 -o "$TMP/module/bin/approute" "$REPO_DIR/src/approute.c"
for f in common settings lists localnames apps login redirect hotspot daemon; do
    # shellcheck disable=SC1090
    . "$LIB_DIR/$f.sh"
done
fail_context() {
    "$IP" rule show; "$IP" -6 rule show; "$IPT6" -vnL OUTPUT; "$IPT6" -vnL UNBOUND_HOTSPOT; "$IPT" -t nat -S PREROUTING; "$IPT" -t nat -S UNBOUND_HOTSPOT; "$IPT" -t mangle -S UNBOUND_HOTSPOT
    cat "$DATA/run/hotspot"; tail -n 5 "$DATA/log/module.log" "$TMP"/*.out
}
pids=""
trap 'kill $pids 2>/dev/null; wait; rm -rf "$TMP"' EXIT

# --- the phone, a device on its hotspot, and the internet -------------------------------
V6=0; [ -e /proc/net/if_inet6 ] && V6=1
if [ "$V6" = 0 ]; then
    [ "${CI:-}" != true ] || fail "hotspot, real kernel: no IPv6 here"
    echo "note: test_hotspot_kernel.sh: no IPv6 here; its IPv6 part is left out"
fi
"$UNSHARE" -n /bin/sleep 600 & dev=$!; "$UNSHARE" -n /bin/sleep 600 & net=$!; pids="$dev $net"
mine="$(readlink /proc/self/ns/net)"
for _p in $dev $net; do
    tries=0; until [ "$(readlink "/proc/$_p/ns/net")" != "$mine" ] || [ "$tries" -ge 50 ]; do sleep 0.1; tries=$((tries + 1)); done
done
on_dev() { "$NSENTER" -t "$dev" -n "$@"; }
on_net() { "$NSENTER" -t "$net" -n "$@"; }
S4=8.8.8.8; S6=2001:4860:4860::8888; P4=192.168.43.1; P6=2001:db8:43::1
# hotspot_up TABLE: Android has the routes to the hotspot's devices in TABLE: 97
# ("local_network"), or since Android 17 one of the interface's own.
hotspot_up() {
    "$IP" link add wlan1 type veth peer name eth0 netns "$dev" && "$IP" link set wlan1 up && on_dev "$IP" link set eth0 up
    "$IP" addr add "$P4/24" dev wlan1; "$IP" route add 192.168.43.0/24 dev wlan1 table "$1"
    on_dev "$IP" addr add 192.168.43.17/24 dev eth0; on_dev "$IP" route add default via "$P4"
    "$IP" rule add pref 21000 iif wlan1 lookup 1010; "$IP" rule add pref 17000 iif lo oif wlan1 lookup "$1"
    [ "$1" = 97 ] || "$IP" rule add pref 20000 lookup "$1"
    if [ "$V6" = 1 ]; then
        "$IP" -6 addr add "$P6/64" dev wlan1 nodad; "$IP" -6 route add 2001:db8:43::/64 dev wlan1 table "$1"
        on_dev "$IP" -6 addr add 2001:db8:43::17/64 dev eth0 nodad; on_dev "$IP" -6 route add default via "$P6"
        "$IP" -6 rule add pref 21000 iif wlan1 lookup 1010; "$IP" -6 rule add pref 17000 iif lo oif wlan1 lookup "$1"
        [ "$1" = 97 ] || "$IP" -6 rule add pref 20000 lookup "$1"
        echo 1 > /proc/sys/net/ipv6/conf/all/forwarding
    fi
    echo 1 > /proc/sys/net/ipv4/ip_forward
}
{
    for _w in "" on_dev on_net; do $_w "$IP" link set lo up; done
    "$IP" link add wlan0 type veth peer name eth0 netns "$net"
    "$IP" link set wlan0 up; on_net "$IP" link set eth0 up
    "$IP" addr add 10.0.0.2/24 dev wlan0; on_net "$IP" addr add 10.0.0.1/24 dev eth0; on_net "$IP" addr add "$S4/32" dev lo
    for _f in -4 -6; do
        [ "$_f$V6" = -60 ] && continue
        "$IP" $_f rule add pref 20000 lookup 97; "$IP" $_f rule add pref 29000 lookup 1010
    done
    "$IP" route add default via 10.0.0.1 dev wlan0 table 1010
    "$IPT" -t nat -A POSTROUTING -o wlan0 -j MASQUERADE
    if [ "$V6" = 1 ]; then
        "$IP" -6 addr add 2001:db8::2/64 dev wlan0 nodad; on_net "$IP" -6 addr add 2001:db8::1/64 dev eth0 nodad
        on_net "$IP" -6 addr add "$S6/128" dev lo nodad; on_net "$IP" -6 route add 2001:db8:43::/64 via 2001:db8::2
        "$IP" -6 route add default via 2001:db8::1 dev wlan0 table 1010
        # Android's firewall, since Android 13.
        "$IPT6" -N fw_OUTPUT; "$IPT6" -A OUTPUT -j fw_OUTPUT; "$IPT6" -A fw_OUTPUT ! -o lo -s ::1 -j DROP
    fi
} || fail "hotspot, real kernel: setup: the network"

# The internet's DNS server knows every name; also on port 853 (as an encrypted
# one would be reached) and 5399 (for the module's Unbound).
{
    echo "server:"
    for _p in 53 853 5399; do echo "    interface: $S4@$_p"; [ "$V6" = 0 ] || echo "    interface: $S6@$_p"; done
    cat <<X
    access-control: 0.0.0.0/0 allow
    access-control: ::/0 allow
    directory: "$TMP/w"
    chroot: ""
    username: ""
    pidfile: ""
    use-syslog: no
    do-daemonize: no
    local-data: "shop.ads.example.com. A 192.0.2.9"
    local-data: "dns.google. A 192.0.2.10"
    local-data: "ok.example.com. A 192.0.2.7"
X
} > "$TMP/net.conf"
# (Not with on_net: $! would be a shell of its own, and Unbound stay when that ends.)
"$NSENTER" -t "$net" -n "$TMP/unbound" -c "$TMP/net.conf" > "$TMP/net.out" 2>&1 & pids="$pids $!"

# --- the module's Unbound, with its own unbound.conf and runtime.conf ------------------------
# It gives up root for a user of its own, as on a phone.
sed -e "s|/data/adb/unbound|$DATA|g" -e 's|^\( *username:\).*|\1 "nobody"|' -e 's|^\( *chroot:\).*|\1 ""|' \
    "$REPO_DIR/module/conf/unbound.conf" > "$DATA/unbound.conf"
for_host_unbound "$DATA/unbound.conf"
sed "s|/data/adb/unbound|$DATA|g" "$REPO_DIR/module/conf/control.conf" > "$DATA/control.conf"
: > "$DATA/custom.conf"
{
    printf 'server:\n    module-config: "iterator"\nforward-zone:\n    name: "."\n    forward-addr: %s@5399\n' "$S4"
    printf 'view:\n    name: "phone"\n    view-first: yes\n'; doh_zones | sed 's/^/    /'
} > "$DATA/options.conf"
printf 'server:\n    local-zone: "ads.example.com." always_nxdomain\n' > "$DATA/blocklist.conf"
write_runtime_conf
chmod 755 "$TMP"; chmod -R a+rX "$DATA"; chown -R nobody "$DATA"
"$TMP/unbound" -dd -c "$DATA/unbound.conf" > "$TMP/unbound.out" 2>&1 & pids="$pids $!"

hotspot_up 97
if [ "$V6" = 1 ]; then python3 "$TESTS_DIR/stubs/dns_forward.py" 1052 "$S4" "$P4" "$P6" > "$TMP/dnsmasq.out" 2>&1 &
else python3 "$TESTS_DIR/stubs/dns_forward.py" 1052 "$S4" "$P4" > "$TMP/dnsmasq.out" 2>&1 & fi
pids="$pids $!"

# ask WHERE SERVER NAME [dig options]: the address, or what went wrong.
ask() {
    _where="$1"; _server="$2"; _name="$3"; shift 3
    _answer="$($_where dig +time=2 +tries=1 "@$_server" "$_name" A "$@" 2>&1)"
    case "$_answer" in
        *"status: NOERROR"*) printf '%s\n' "$_answer" | awk '$4 == "A" { print $5; exit }' ;;
        *"status: "*) printf '%s\n' "$_answer" | sed -n 's/.*status: \([A-Z]*\).*/\1/p' ;;
        *) echo "no answer" ;;
    esac
}
BAD=shop.ads.example.com; GOOD=ok.example.com; DOH=dns.google
tries=0; until [ "$(ask "" 127.0.0.1 $GOOD -p 5335)" = 192.0.2.7 ] && [ "$(ask on_dev "$P4" $GOOD)" = 192.0.2.7 ]; do tries=$((tries + 1)); [ "$tries" -lt 20 ] || break; sleep 0.25; done
[ "$tries" -lt 20 ] && pass || fail "hotspot, real kernel: setup: Unbound and the device's lookups answer"
servers="$P4 $S4"
if [ "$V6" = 1 ]; then
    device_linklocal="$("$IP" -6 -o addr show dev wlan1 scope link | awk '{ sub(/\/.*/, "", $4); print $4; exit }')"
    servers="$P4 $S4 $P6 $S6 $device_linklocal%eth0"
fi
# lls_wait: the kernel makes sure for a second or two that nobody else has a new
# link-local address, and until then answers nobody who looks for it.
lls_wait() {
    tries=0
    while [ -n "$("$IP" -6 -o addr show dev wlan1 tentative; on_dev "$IP" -6 -o addr show dev eth0 tentative)" ]; do
        tries=$((tries + 1)); [ "$tries" -le 50 ] || return 1; sleep 0.2
    done
}
# all_answer LABEL: whatever server the device asks, it is Unbound that answers.
all_answer() {
    [ "$V6" = 0 ] || lls_wait || fail "$1: setup: the link-local addresses are not ready"
    for _s in $servers; do
        for _t in "" +tcp; do
            [ "$(ask on_dev "$_s" $BAD $_t)/$(ask on_dev "$_s" $GOOD $_t)/$(ask on_dev "$_s" $DOH $_t)" = NXDOMAIN/192.0.2.7/192.0.2.10 ] && pass \
                || fail "$1: asking $_s $_t: blocked name $(ask on_dev "$_s" $BAD $_t), other name $(ask on_dev "$_s" $GOOD $_t), encrypted server's name $(ask on_dev "$_s" $DOH $_t)"
        done
    done
}

# --- without the module; with its redirect alone ------------------------------------------------
assert_eq "without the module: nothing blocked" "192.0.2.9 192.0.2.9" "$(ask on_dev "$P4" $BAD) $(ask on_dev "$S4" $BAD)"
maintenance=1; redirect_apply && pass || fail "redirect up"
assert_eq "asking the phone, before the hotspot's own rules: blocked" NXDOMAIN "$(ask on_dev "$P4" $BAD)"
assert_eq "asking the phone, before them: its encrypted DNS server's name resolves" 192.0.2.10 "$(ask on_dev "$P4" $DOH)"
assert_eq "the phone's own apps: that name refused" NXDOMAIN "$(ask "" "$S4" $DOH)"

# --- with them -------------------------------------------------------------------------------------
tries=0; until [ "$V6" = 0 ] || [ -n "$(_hot_v6 wlan1)" ] || [ "$tries" -ge 20 ]; do redirect_linklocal; sleep 0.3; tries=$((tries + 1)); done
hotspot_sync
all_answer "hotspot"
assert_eq "its encrypted DNS (port 853) let through" 192.0.2.9 "$(ask on_dev "$S4" $BAD -p 853 +tcp)"
assert_eq "the phone's own apps as before" "NXDOMAIN NXDOMAIN 192.0.2.7" "$(ask "" "$S4" $BAD) $(ask "" "$S4" $DOH) $(ask "" "$S4" $GOOD)"
assert_eq "the diagnostics name the interface" "hotspot: on, rules for wlan1; IPv6: $([ "$V6" = 1 ] && echo wlan1 || echo none)" "$(hotspot_info)"

# --- nobody else gets in ----------------------------------------------------------------------------
for _p in 53 5335 5339; do
    assert_eq "from the network the phone is on: port $_p closed" "no answer" "$(ask on_net 10.0.0.2 $GOOD -p $_p)"
    [ "$V6" = 0 ] || assert_eq "over IPv6: port $_p closed" "no answer" "$(ask on_net 2001:db8::2 $GOOD -p $_p)"
done
assert_eq "a device: the phone's port 5335 closed" "no answer" "$(ask on_dev "$P4" $GOOD -p 5335)"
# A device that sends to the phone's 127.0.0.1 itself. 5335 stands for any
# service on the phone's loopback.
on_dev "$IP" addr del 127.0.0.1/8 dev lo; on_dev "$IP" link set lo down
on_dev sh -c 'echo 1 > /proc/sys/net/ipv4/conf/all/route_localnet'
on_dev "$IP" route add 127.0.0.1/32 via "$P4" dev eth0 src 192.168.43.17
assert_eq "a device: the phone's loopback closed" "no answer" "$(ask on_dev 127.0.0.1 $GOOD -p 5335)"
"$IPT" -t mangle -D PREROUTING -j UNBOUND_HOTSPOT
assert_eq "(it is our rule that closes it)" 192.0.2.7 "$(ask on_dev 127.0.0.1 $GOOD -p 5335)"
hotspot_sync
assert_eq "the rule put back: closed again" "no answer" "$(ask on_dev 127.0.0.1 $GOOD -p 5335)"
on_dev "$IP" route del 127.0.0.1/32; on_dev "$IP" link set lo up

# --- a VPN on the phone: its rule takes what any app sends, Unbound's answers too -----------------
"$IP" link add tun0 type dummy 2>/dev/null || "$IP" link add tun0 type veth peer name tun0far
"$IP" link set tun0 up; "$IP" addr add 10.9.0.2/32 dev tun0; "$IP" route add default dev tun0 table 1050
[ "$V6" = 0 ] || { "$IP" -6 addr add fd09::2/128 dev tun0 nodad; "$IP" -6 route add default dev tun0 table 1050; }
vpn_on() {
    "$IP" rule add pref 13000 iif lo uidrange 0-99999 lookup 1050
    "$IP" rule add pref 12999 to "$S4" ipproto tcp dport 5399 lookup 1010 2>/dev/null    # Unbound's own way out
    "$IP" rule add pref 12998 to "$S4" ipproto udp dport 5399 lookup 1010 2>/dev/null || "$IP" rule add pref 12998 to "$S4" lookup 1010
    [ "$V6" = 0 ] || "$IP" -6 rule add pref 13000 iif lo uidrange 0-99999 lookup 1050
}
vpn_off() { for _p in 12998 12999 13000; do "$IP" rule del pref $_p; done 2>/dev/null; [ "$V6" = 0 ] || "$IP" -6 rule del pref 13000; }
vpn_on
all_answer "a VPN on the phone"
"$IP" rule del pref 5339
assert_eq "(it is our rule that brings the answers back)" "no answer" "$(ask on_dev "$S4" $GOOD)"
hotspot_sync
assert_eq "the rule put back: answered again" 192.0.2.7 "$(ask on_dev "$S4" $GOOD)"
vpn_off

# --- Android's firewall drops what leaves from ::1: let past for these answers, and for nothing else ----
if [ "$V6" = 1 ]; then
    "$IPT6" -D OUTPUT -j UNBOUND_HOTSPOT
    assert_eq "(it is our rule that lets the answers past Android's firewall)" "no answer" "$(ask on_dev "$S6" $GOOD)"
    hotspot_sync
    assert_eq "that rule put back: answered again" 192.0.2.7 "$(ask on_dev "$S6" $GOOD)"
    _d0="$("$IPT6" -vxnL fw_OUTPUT | awk '/DROP/ { print $1 }')"
    dig +time=1 +tries=1 -b ::1 "@2001:db8:43::17" $GOOD > /dev/null 2>&1
    [ "$("$IPT6" -vxnL fw_OUTPUT | awk '/DROP/ { print $1 }')" -gt "$_d0" ] && pass || fail "from ::1 to a device, not an answer: still dropped"
fi

# --- Android's fast path for IPv6: past the firewall -------------------------------------------------
if [ "$V6" = 1 ] && "$TCB" qdisc add dev wlan1 clsact 2>/dev/null \
        && "$TCB" filter add dev wlan1 ingress prio 2 protocol ipv6 u32 match ip6 dst "$S6/128" action mirred egress redirect dev wlan0 2>/dev/null; then
    assert_eq "(the fast path takes the lookup past the firewall)" "no answer" "$(ask on_dev "$S6" $BAD)"
    hotspot_sync
    assert_eq "the fast path: a device's own IPv6 server: Unbound answers" NXDOMAIN "$(ask on_dev "$S6" $BAD)"
    hotspot_sync; assert_eq "the fast path: our rule there once" 1 "$("$TCB" filter show dev wlan1 ingress | grep -c 'pref 1 u32.*fh .*flowid')"
elif [ "$V6" = 1 ]; then
    echo "note: test_hotspot_kernel.sh: this kernel has no clsact or u32; the fast path is left out"
fi

# --- turned off in the settings; on again ---------------------------------------------------------------
echo "HOTSPOT=0" > "$SETTINGS"; hotspot_flipped && pass || fail "off: noticed"
redirect_apply; hotspot_sync
assert_eq "off: devices use the network's DNS" "192.0.2.9 192.0.2.9" "$(ask on_dev "$P4" $BAD) $(ask on_dev "$S4" $BAD)"
assert_eq "off: the phone's own apps still filtered" NXDOMAIN "$(ask "" "$S4" $BAD)"
rm -f "$SETTINGS"; redirect_apply; hotspot_sync; all_answer "on again"

# --- the hotspot over, and a new one -------------------------------------------------------------------------
for _p in 21000 17000; do "$IP" rule del pref $_p; [ "$V6" = 0 ] || "$IP" -6 rule del pref $_p; done
hotspot_sync
assert_eq "over: route_localnet off again" 0 "$(cat /proc/sys/net/ipv4/conf/wlan1/route_localnet)"
"$IPT" -t nat -S | grep -q HOTSPOT && fail "over: no rule left" || pass
{ "$IPT6" -S; "$IPT6" -t nat -S; "$IP" -6 rule show; } 2>/dev/null | grep -q 'HOTSPOT\|^5339:' && fail "over: no rule left for IPv6" || pass
"$IP" link del wlan1; hotspot_up 1048
tries=0; until [ "$V6" = 0 ] || [ -n "$(_hot_v6 wlan1)" ] || [ "$tries" -ge 20 ]; do redirect_linklocal; sleep 0.3; tries=$((tries + 1)); done
hotspot_sync
servers="$S4"; [ "$V6" = 0 ] || servers="$S4 $S6"
all_answer "a new hotspot, as Android 17 routes it"
vpn_on; all_answer "as Android 17 routes it, a VPN on the phone"; vpn_off

# --- Unbound held off or the module stopped: the network's DNS, nothing of ours left ------------------------------
redirect_remove
assert_eq "without the redirect: devices use the network's DNS" 192.0.2.9 "$(ask on_dev "$S4" $BAD)"
{ "$IP" rule show; "$IP" -6 rule show 2>/dev/null; } | grep '^53[0-9][0-9]:' && fail "without the redirect: no routing rule of ours" || pass
{ "$IPT" -t nat -S; "$IPT" -t mangle -S; } | grep -q UNBOUND && fail "without the redirect: no firewall rule of ours" || pass
done_testing
