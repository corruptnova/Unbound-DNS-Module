#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): hotspot devices' lookups to Unbound.
# What the rules do on a real kernel: test_hotspot_kernel.sh.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"

# Android's routing rules, the tc rules and /proc/sys/net of this test's phone.
export UNBOUND_SYSNET="$TMP/sysnet" UNBOUND_IPV6_ROUTE="$TMP/ipv6_route"
export UNBOUND_IP="$TMP/bin/ip" UNBOUND_TC="$TMP/bin/tc"
mkdir -p "$TMP/bin" "$UNBOUND_SYSNET/ipv4"
echo 0 > "$UNBOUND_SYSNET/ipv4/ip_forward"; : > "$UNBOUND_IPV6_ROUTE"
RULES="$STUB_STATE/iprule"; TC="$STUB_STATE/tc"
cat > "$UNBOUND_IP" <<'X'
#!/bin/sh
# ip -4|-6 rule show|add|del: $STUB_STATE/iprule-4 and -6, a rule a line.
echo "ip $*" >> "$STUB_STATE/calls.log"
f="$STUB_STATE/iprule$1"; op="$3"; shift 3; touch "$f"
case "$op" in
    show) cat "$f" ;;
    add) p="$2"; shift 2; printf '%s:\t%s\n' "$p" "$*" >> "$f" ;;
    del) grep -q "^$2:" "$f" || exit 2; awk -v p="$2:" '$1 == p && !d++ { next } 1' "$f" > "$f.tmp"; mv "$f.tmp" "$f" ;;
esac
X
cat > "$UNBOUND_TC" <<'X'
#!/bin/sh
# tc qdisc|filter show|add|del dev IFACE ...: $STUB_STATE/tc.IFACE is there while
# the interface has a clsact qdisc, and holds its filters.
echo "tc $*" >> "$STUB_STATE/calls.log"
f="$STUB_STATE/tc.$4"
case "$1 $2" in
    "qdisc show") [ ! -e "$f" ] || echo "qdisc clsact ffff: parent ffff:fff1" ;;
    "filter show") cat "$f" 2>/dev/null ;;
    "filter add") echo "filter protocol $9 pref $7 u32 chain 0" >> "$f" ;;
    "filter del") grep -v "protocol $9 pref $7 " "$f" > "$f.tmp"; mv "$f.tmp" "$f" ;;
esac
true
X
chmod +x "$TMP/bin/"*
ctl_fixture

HOT="$STUB_STATE/iptables/nat/UNBOUND_HOTSPOT"; HOT6="$STUB_STATE/ip6tables/nat/UNBOUND_HOTSPOT"
DROP="$STUB_STATE/iptables/mangle/UNBOUND_HOTSPOT"
PRE="$STUB_STATE/iptables/nat/PREROUTING"; PRE6="$STUB_STATE/ip6tables/nat/PREROUTING"; PREM="$STUB_STATE/iptables/mangle/PREROUTING"
JUMP="-j UNBOUND_HOTSPOT"
localnet() { cat "$UNBOUND_SYSNET/ipv4/conf/$1/route_localnet"; }
# hotspot IFACE...: the phone's hotspot now has these interfaces (none: it is off).
hotspot() {
    printf '0:\tfrom all lookup local\n18000:\tfrom all fwmark 0x0/0x10000 iif lo lookup legacy_system\n' > "$RULES-4"
    printf '20000:\tfrom all fwmark 0x0/0x10000 lookup local_network\n' >> "$RULES-4"
    grep '^5339:' "$RULES-4.keep" >> "$RULES-4" 2>/dev/null
    for _hi in "$@"; do
        printf '21000:\tfrom all iif %s lookup rmnet1\n' "$_hi" >> "$RULES-4"
        [ -e "$UNBOUND_SYSNET/ipv4/conf/$_hi" ] || { mkdir -p "$UNBOUND_SYSNET/ipv4/conf/$_hi"; echo 0 > "$UNBOUND_SYSNET/ipv4/conf/$_hi/route_localnet"; }
    done
    if [ $# = 0 ]; then echo 0; else echo 1; fi > "$UNBOUND_SYSNET/ipv4/ip_forward"
}
# v6_ready IFACE...: ::1 is the phone itself on these (approute linklocal).
v6_ready() {
    for _vi in lo "$@"; do
        echo "00000000000000000000000000000001 80 00000000000000000000000000000000 00 00000000000000000000000000000000 00000000 00000002 00000000 80200001       $_vi"
    done > "$UNBOUND_IPV6_ROUTE"
}
want4() { for _w in "$@"; do for _wp in udp tcp; do echo "-i $_w -p $_wp --dport 53 -j DNAT --to-destination 127.0.0.1:5339"; done; done; }
want6() { for _w in "$@"; do for _wp in udp tcp; do echo "-i $_w -p $_wp --dport 53 -j DNAT --to-destination [::1]:5339"; done; done; }
wantdrop() { for _w in "$@"; do echo "-i $_w -d 127.0.0.0/8 -j DROP"; echo "-i $_w -s 127.0.0.0/8 -j DROP"; done; }
v4_whole() {
    [ "$(grep -v ipv4only "$HOT" 2>/dev/null)" = "$(want4 "$@")" ] && grep -qxF -- "$JUMP" "$PRE" \
        && [ "$(cat "$DROP" 2>/dev/null)" = "$(wantdrop "$@")" ] && grep -qxF -- "$JUMP" "$PREM" \
        && for _w in "$@"; do [ "$(localnet "$_w")" = 1 ] || return 1; done
}
v6_whole() { [ "$(grep -v ipv4only "$HOT6" 2>/dev/null)" = "$(want6 "$@")" ] && grep -qxF -- "$JUMP" "$PRE6"; }
replies() { grep -qx '5339:.from 127.0.0.1 lookup 97' "$RULES-4" && grep -qx '5339:.from ::1 lookup 97' "$RULES-6"; }
nothing() {
    [ ! -e "$HOT" ] && [ ! -e "$HOT6" ] && [ ! -e "$DROP" ] && ! grep -qs HOTSPOT "$PRE" "$PRE6" "$PREM" \
        && ! grep -qs '^5339:' "$RULES-4" "$RULES-6" && [ ! -e "$D/run/hotspot" ] && ! grep -qs 'pref 1 ' "$TC".*
}
show() { head -n 9 "$PREM" "$DROP" "$PRE" "$HOT" "$PRE6" "$HOT6" "$RULES"-? "$D/run/hotspot" 2>&1; tail -n 4 "$D/log/module.log"; }
start() { UNBOUND_POLL=60 UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 & wait_for 10 jump_present || fail "hotspot: setup: redirect up"; passes; }
out() { cat "$STUB_STATE/$1/nat/UNBOUND_DNS"; }

# --- no hotspot: nothing of ours, and dnsmasq's own lookups to Unbound's second port ----------
hotspot
start
nothing && pass || fail "hotspot: none running: no rules: $(show)"
_m="$(calls_mark)"; passes
calls_after "$_m" | grep -q '^ip \|^tc \|PREROUTING' && fail "hotspot: none running: nothing run for it" || pass
for _f in iptables ip6tables; do
    out $_f | awk '/uid-owner 1052 -p (udp|tcp) --dport 53 -j REDIRECT --to-ports 5339/ { n++; next } /--to-ports 5335/ && !d { d = n } END { exit d != 2 }' \
        && pass || fail "hotspot: $_f: the lookups of Android's server for devices go to the second port: $(out $_f)"
done
assert_contains "hotspot: diag: on, none running" "hotspot: on, none running (forwarding: 0)" "$(ctl diag)"

# --- one appears: acted on at once (this supervisor looks every 60 s only) ----------------------
_m="$(calls_mark)"; hotspot wlan2
wait_for 10 v4_whole wlan2 && pass || fail "hotspot: appears: IPv4 rules at once: $(show)"
passes; replies && pass || fail "hotspot: appears: the rule for replies: $(show)"
nl() { calls_after "$_m" | grep -nF -- "$1" | head -n 1 | cut -d: -f1; }
[ "$(nl 'mangle -I PREROUTING')" -lt "$(nl 'nat -I PREROUTING')" ] && pass || fail "hotspot: 127.x closed before anything is sent there"
[ ! -e "$HOT6" ] && pass || fail "hotspot: IPv6 only once ::1 answers on the interface"
[ ! -e "$TC.wlan2" ] && pass || fail "hotspot: no fast path, no tc rule"
# A moment later: the interface's IPv6 address, and Android's fast path.
v6_ready wlan2 rmnet1; echo "filter protocol ipv6 pref 2 bpf chain 0" > "$TC.wlan2"
wait_for 10 v6_whole wlan2 && pass || fail "hotspot: IPv6 rules soon after its address: $(show)"
wait_for 5 grep -q 'protocol ipv6 pref 1 u32' "$TC.wlan2" && pass || fail "hotspot: port 53 out of the fast path"
grep -q 'pref 2 bpf' "$TC.wlan2" && pass || fail "hotspot: the fast path itself left alone"
grep -q 'hotspot: devices on wlan2 go to Unbound (IPv4 and IPv6)' "$D/log/module.log" && pass || fail "hotspot: logged"
grep -q ipv4only "$HOT" && grep -q ipv4only "$HOT6" && pass || fail "hotspot: NAT64 discovery let past"
assert_contains "hotspot: diag: its interfaces" "hotspot: on, rules for wlan2; IPv6: wlan2" "$(ctl diag)"
grep -q -- '-i rmnet1' "$HOT" "$HOT6" && fail "hotspot: nothing for the mobile network" || pass

# --- in place: looked at without the firewall's lock, and not built again -------------------------
passes; _m="$(calls_mark)"; passes 2
calls_after "$_m" | grep -Eq '^ip6?tables ' && fail "hotspot: in place: only looked at: $(calls_after "$_m" | grep -E '^ip6?tables ' | head -n 3)" || pass
calls_after "$_m" | grep -q ' add \| del ' && fail "hotspot: in place: no rule set again" || pass

# --- removed by something else: put back -----------------------------------------------------------
iptables -w -t nat -D PREROUTING -j UNBOUND_HOTSPOT; ip6tables -w -t nat -F UNBOUND_HOTSPOT
iptables -w -t mangle -F UNBOUND_HOTSPOT; echo 0 > "$UNBOUND_SYSNET/ipv4/conf/wlan2/route_localnet"
: > "$RULES-6"; echo "filter protocol ipv6 pref 2 bpf chain 0" > "$TC.wlan2"
passes; v4_whole wlan2 && v6_whole wlan2 && replies && grep -q 'pref 1 u32' "$TC.wlan2" && pass || fail "hotspot: put back: $(show)"

# --- a second interface (USB), then the first one gone ----------------------------------------------
cp "$RULES-4" "$RULES-4.keep"; hotspot wlan2 rndis0; v6_ready wlan2 rndis0; passes
v4_whole wlan2 rndis0 && v6_whole wlan2 rndis0 && replies && pass || fail "hotspot: two interfaces: $(show)"
assert_eq "hotspot: two interfaces: the rule for replies there once" 1 "$(grep -c '^5339:' "$RULES-4")"
cp "$RULES-4" "$RULES-4.keep"; hotspot rndis0; passes
v4_whole rndis0 && v6_whole rndis0 && pass || fail "hotspot: one gone: $(show)"
assert_eq "hotspot: one gone: route_localnet off there again" 0 "$(localnet wlan2)"
grep -q 'pref 1 ' "$TC.wlan2" && fail "hotspot: one gone: its tc rule too" || pass

# --- the redirect off, Unbound held off, the hotspot off, Stop: gone ---------------------------------
_m="$(calls_mark)"; ctl redirect off >/dev/null
nothing && pass || fail "hotspot: redirect off: nothing left: $(show)"
[ "$(nl 'nat -D PREROUTING')" -lt "$(nl 'nat -D OUTPUT')" ] && pass || fail "hotspot: redirect off: gone before it"
assert_eq "hotspot: redirect off: route_localnet too" 0 "$(localnet rndis0)"
ctl redirect on >/dev/null; passes; v4_whole rndis0 && v6_whole rndis0 && pass || fail "hotspot: redirect on again: $(show)"
hotspot; wait_for 10 nothing && pass || fail "hotspot: over: nothing left, at once: $(show)"
hotspot wlan2; v6_ready wlan2; passes; v4_whole wlan2 && pass || fail "hotspot: on again: $(show)"
echo 1 > "$UNBOUND_SYSNET/ipv4/conf/wlan2/route_localnet"
ctl stop >/dev/null; wait_for 10 daemon_gone
nothing && [ "$(localnet wlan2)" = 0 ] && pass || fail "hotspot: stopped: nothing left: $(show)"

# --- the setting ----------------------------------------------------------------------------------------
start
v4_whole wlan2 && pass || fail "hotspot: started with one running: $(show)"
assert_contains "hotspot: on by default" '"HOTSPOT":"1"' "$(ctl settings)"
_u="$(reloads_since 0)"
assert_contains "hotspot: turned off" '"applied":true' "$(ctl settings-apply HOTSPOT=0)"
wait_for 10 nothing && pass || fail "hotspot: off: no rules, at once: $(show)"
let_past() { grep -qxF -- '-m owner --uid-owner 1052 -j RETURN' "$STUB_STATE/$1/nat/UNBOUND_DNS" && ! grep -q 5339 "$STUB_STATE/$1/nat/UNBOUND_DNS"; }
wait_for 10 let_past iptables && let_past ip6tables && pass || fail "hotspot: off: Android's own server let past: $(out iptables)"
assert_eq "hotspot: off: without a reload of Unbound" "$_u" "$(reloads_since 0)"
assert_contains "hotspot: diag: off" "hotspot: devices use the network's DNS (turned off)" "$(ctl diag)"
assert_fails "hotspot: only 0 or 1" ctl settings-apply HOTSPOT=2
ctl settings-apply HOTSPOT=1 >/dev/null
wait_for 10 v4_whole wlan2 && wait_for 10 eval '! let_past iptables' && pass || fail "hotspot: on again: $(show)"
ctl stop >/dev/null; wait_for 10 daemon_gone

# --- no mangle table: 127.x cannot be closed, so it is not opened --------------------------------------
echo 0 > "$UNBOUND_SYSNET/ipv4/conf/wlan2/route_localnet"; : > "$STUB_STATE/iptables.nomangle"
log_mark="$(wc -l < "$D/log/module.log")"; start; passes 2
[ ! -e "$HOT" ] && [ "$(localnet wlan2)" = 0 ] && v6_whole wlan2 && pass || fail "hotspot: no mangle table: no IPv4 rules, IPv6 as ever: $(show)"
assert_eq "hotspot: no mangle table: said once" 1 "$(new_log_count 'hotspot: IPv4 lookups cannot be sent')"
rm -f "$STUB_STATE/iptables.nomangle"; ctl stop >/dev/null; wait_for 10 daemon_gone

# --- no IPv6 NAT: IPv4 alone -----------------------------------------------------------------------------
: > "$STUB_STATE/ip6tables.nonat"; start
v4_whole wlan2 && [ ! -e "$HOT6" ] && pass || fail "hotspot: no IPv6 NAT: IPv4 alone: $(show)"
rm -f "$STUB_STATE/ip6tables.nonat"; ctl stop >/dev/null; wait_for 10 daemon_gone

# --- an inotifyd that cannot watch ip_forward still watches for "disable" ---------------------------------
if command -v toybox >/dev/null 2>&1; then
    rm -f "$UNBOUND_SYSNET/ipv4/ip_forward"; ln -s nowhere "$UNBOUND_SYSNET/ipv4/ip_forward"
    start; wait_for 10 eval '[ -s "$D/run/daemon.watch" ] && kill -0 "$(cat "$D/run/daemon.watch")"' && pass || fail "hotspot: the watch for disable is there"
    passes 2; touch "$MOD/disable"; wait_for 10 daemon_gone && pass || fail "hotspot: disabled in the manager: noticed at once"
    rm -f "$MOD/disable"
fi
done_testing
