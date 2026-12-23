#!/bin/sh
# Wi-Fi login pages on a real kernel: the module's own rules, the real
# iptables and approute, and a phone on two networks, a Wi-Fi to sign in to
# and mobile data, each with a DNS server of its own, chosen by the socket's
# mark as Android's netd does it. Three real Unbounds give the same name
# another address each, so an answer says who was asked.
. "${TESTS_DIR:-$(dirname "$0")}/lib.sh"

# By path: busybox in standalone mode puts its own ip and unshare first.
tool() { for _d in /usr/sbin /sbin /usr/bin /bin /usr/local/bin; do [ -x "$_d/$1" ] && { echo "$_d/$1"; return; }; done; }
IPT="$(tool iptables)"; IP="$(tool ip)"; UNSHARE="$(tool unshare)"; UNBOUND="$(tool unbound)"; NSENTER="$(tool nsenter)"
CC="${CC:-$(command -v cc || command -v gcc || command -v clang)}"
if [ -z "$IPT" ] || [ -z "$IP" ] || [ -z "$UNSHARE" ] || [ -z "$UNBOUND" ] || [ -z "$NSENTER" ] || [ "$(id -u)" != 0 ] \
        || [ -z "$CC" ] || ! command -v python3 >/dev/null 2>&1 || ! "$UNSHARE" -n true 2>/dev/null; then
    [ "${CI:-}" != true ] || fail "login, real kernel: cannot run here (iptables '$IPT', ip '$IP', unshare '$UNSHARE', nsenter '$NSENTER', unbound '$UNBOUND', compiler '$CC')"
    echo "test_login_kernel.sh: skipped (needs root, iptables, ip, unshare, nsenter, unbound, python3, a C compiler)"
    [ "$FAILS" = 0 ]; exit
fi
if [ -z "${IN_NETNS:-}" ]; then
    export TESTS_DIR IN_NETNS=1
    # shellcheck disable=SC2086
    "$UNSHARE" -n ${SHELL_CMD:-sh} "$0"; exit
fi

# Ubuntu confines /usr/sbin/unbound with AppArmor; profiles attach by path.
cp "$UNBOUND" "$TMP/unbound"
T="$TMP/data"
export UNBOUND_MODDIR="$TMP/module" UNBOUND_DATA="$T" UNBOUND_USERDE="$TMP/userde" \
    UNBOUND_APPDATA="$TMP/none" UNBOUND_USERDATA="$TMP/none"
cp -R "$REPO_DIR/module" "$TMP/module"; mkdir -p "$TMP/module/bin" "$T/run" "$T/lists" "$T/log" "$TMP/w"
AR="$TMP/module/bin/approute"
"$CC" -O2 -o "$AR" "$REPO_DIR/src/approute.c" || fail "login, real kernel: setup: approute builds"
for f in common settings apps login redirect hotspot; do
    # shellcheck disable=SC1090
    . "$LIB_DIR/$f.sh"
done

pids=""; wifi=""; cell=""
fail_context() {
    "$IP" rule show; "$IP" route show table 533754; "$IP" route show table local
    "$IPT" -t mangle -vnL; "$IPT" -t nat -vnL; tail -n 5 "$T/log/module.log" "$TMP"/*.log
}
# shellcheck disable=SC2086  # a pid per word
trap 'kill $pids 2>/dev/null; wait; rm -rf "$TMP"' EXIT

# --- a phone on a Wi-Fi and on mobile data ---------------------------------------
# net NAME DEV PREFIX TABLE: a network of its own at the other end of DEV.
net() {
    "$UNSHARE" -n sleep 300 & _np=$!; pids="$pids $_np"
    _n=0; while [ "$(readlink "/proc/$_np/ns/net")" = "$(readlink /proc/self/ns/net)" ] && [ "$_n" -lt 50 ]; do
        _n=$((_n + 1)); sleep 0.1; done
    "$IP" link add "$2" type veth peer name "far-$2" && "$IP" link set "far-$2" netns "$_np" \
        && "$IP" addr add "$3.2/24" dev "$2" && "$IP" link set "$2" up \
        && "$NSENTER" -t "$_np" -n "$IP" link set lo up \
        && "$NSENTER" -t "$_np" -n "$IP" addr add "$3.1/24" dev "far-$2" \
        && "$NSENTER" -t "$_np" -n "$IP" link set "far-$2" up \
        && "$IP" route add default via "$3.1" dev "$2" table "$4" || fail "login, real kernel: setup: $1"
}
"$IP" link set lo up
net Wi-Fi wlan0 10.9.0 1031; wifi=$_np
net "mobile data" rmnet0 10.8.0 1032; cell=$_np
# As netd: the mark names the network; mobile data is the default.
"$IP" route flush table main
"$IP" rule add pref 16000 fwmark 100/0xffff table 1031
"$IP" rule add pref 16001 fwmark 101/0xffff table 1032
"$IP" rule add pref 31000 fwmark 0/0xffff table 1032
"$IP" rule del pref 32766
ON_WIFI="10.9.0.1 page.example mark=0x30064"; ON_CELL="10.8.0.1 page.example mark=0x30065"

# server NAME INTERFACE ANSWER [PID]: an Unbound (in PID's network).
server() {
    cat > "$TMP/$1.conf" <<X
server:
    interface: $2
    directory: "$TMP/w"
    chroot: ""
    username: ""
    pidfile: ""
    use-syslog: no
    do-daemonize: no
    log-queries: yes
    access-control: 0.0.0.0/0 allow
    local-data: "page.example. A $3"
X
    ${4:+"$NSENTER" -t "$4" -n} "$TMP/unbound" -c "$TMP/$1.conf" > "$TMP/$1.log" 2>&1 & pids="$pids $!"
}
WIFI=192.0.2.1; CELL=192.0.2.2; OURS=192.0.2.3
server wifi 10.9.0.1@53 $WIFI "$wifi"
server cell 10.8.0.1@53 $CELL "$cell"
server ours "127.0.0.1@$UB_PORT" $OURS; ub=$!

# ask UID HOW...: who answers.
ask() { python3 "$TESTS_DIR/stubs/dns_ask.py" "$@"; }
LOGIN=10099; LOGIN2=1010099; OTHER=10200
_n=0; until [ "$(ask 0 $ON_WIFI) $(ask 0 $ON_CELL)" = "$WIFI $CELL" ]; do _n=$((_n + 1)); [ "$_n" -lt 20 ] || break; sleep 0.25; done
[ "$_n" -lt 20 ] && pass || fail "login, real kernel: setup: both networks' servers answer"

# --- approute: the login rules beside the apps' ------------------------------------
rules0="$("$IP" rule show)"; local0="$("$IP" route show table local)"
for _b in "set login 999" "set login x" "list login 1" "set logins"; do
    # shellcheck disable=SC2086
    "$AR" $_b >/dev/null 2>&1; assert_eq "approute '$_b': refused" 126 $?
done
"$AR" set 4 10300; "$AR" set login $LOGIN $LOGIN2
assert_eq "approute: each kind lists its own" "10300 / $LOGIN $LOGIN2" "$("$AR" list 4) / $("$AR" list login | tr '\n' ' ' | sed 's/ $//')"
"$AR" set 4
assert_eq "approute: the apps' gone, the login app's left" "/$LOGIN $LOGIN2" "$("$AR" list 4)/$("$AR" list login | tr '\n' ' ' | sed 's/ $//')"
"$AR" set login
assert_eq "approute: none: no rule left" "$rules0" "$("$IP" rule show)"
assert_eq "approute: none: the address is gone" "$local0" "$("$IP" route show table local)"
assert_eq "approute: none: the table is empty" "" "$("$IP" route show table 533754 2>/dev/null)"

# --- no login app on the phone: nothing of it ---------------------------------------
redirect_apply && pass || fail "redirect up"
assert_eq "no login app: no rule" "$rules0" "$("$IP" rule show)"
assert_not_contains "no login app: no chain" UNBOUND_LOGIN "$("$IPT" -t mangle -S; "$IPT" -t nat -S)"
assert_eq "no login app: Unbound answers" $OURS "$(ask $LOGIN $ON_WIFI)"
redirect_remove
nat0="$("$IPT" -t nat -S)"; mangle0="$("$IPT" -t mangle -S)"

# --- the login app, on whichever network it asks -------------------------------------
P=com.google.android.captiveportallogin
mkdir -p "$TMP/userde/0/$P" "$TMP/userde/10/$P"; chown $LOGIN "$TMP/userde/0/$P"; chown $LOGIN2 "$TMP/userde/10/$P"
redirect_apply && pass || fail "redirect up, with the login app"
for how in "" tcp own "own tcp" unconnected; do
    # shellcheck disable=SC2086
    {
        assert_eq "${how:-udp}: the login app asks the Wi-Fi's server" $WIFI "$(ask $LOGIN $ON_WIFI $how)"
        assert_eq "${how:-udp}: and mobile data's on mobile data" $CELL "$(ask $LOGIN $ON_CELL $how)"
        assert_eq "${how:-udp}: another app is answered by Unbound on Wi-Fi" $OURS "$(ask $OTHER $ON_WIFI $how)"
        assert_eq "${how:-udp}: and on mobile data" $OURS "$(ask $OTHER $ON_CELL $how)"
    }
done
# Marked, a lookup is routed again. Our rule must not take that second look
# too, or it stays on the phone: it does not match what has the bit, whatever
# else of the socket (uid, port) a kernel puts into that look.
way() { "$IP" route get 10.9.0.1 ipproto udp dport 53 uid $LOGIN mark "$1" 2>&1 | head -n 1; }
assert_contains "a lookup of the login app is taken by our rule" "$LOGIN_SRC" "$(way 0x30064)"
assert_contains "once marked, it goes to the Wi-Fi" "dev wlan0" "$(way 0x230064)"
assert_eq "the second user's copy too" $WIFI "$(ask $LOGIN2 $ON_WIFI)"
assert_eq "Android's network check is left on Unbound" $OURS "$(ask 1073 $ON_WIFI)"
assert_contains "the Wi-Fi's server sees the phone's own address" "10.9.0.2 page.example. A IN" "$(cat "$TMP/wifi.log")"
assert_not_contains "and never ours" 203.0.113. "$(cat "$TMP"/*.log)"
assert_not_contains "no interface shows the address" 203.0.113. "$("$IP" addr show)"
# The last packets of a connection have no socket: they must get there too,
# or the server keeps it open. States: 0A listens, 06 has ended.
open_at_wifi() { "$NSENTER" -t "$wifi" -n cat /proc/net/tcp | awk 'NR > 1 && $4 != "0A" && $4 != "06"' | grep .; }
_n=0; while open_at_wifi >/dev/null && [ "$_n" -lt 8 ]; do _n=$((_n + 1)); sleep 0.25; done
assert_eq "tcp: no connection left open at the Wi-Fi's server" "" "$(open_at_wifi)"

# --- nobody else gets past Unbound this way --------------------------------------------
assert_eq "an app that takes the address: Unbound" $OURS "$(ask $OTHER $ON_WIFI own from=$LOGIN_SRC)"
assert_eq "the same over tcp" $OURS "$(ask $OTHER $ON_WIFI own tcp from=$LOGIN_SRC)"

# --- also chosen as an app without blocking: still past Unbound --------------------------
echo $P > "$APPS"; apps_sync
assert_eq "chosen for Apps without blocking too" $WIFI "$(ask $LOGIN $ON_WIFI)"
: > "$APPS"; apps_sync
assert_eq "and taken back" $WIFI "$(ask $LOGIN $ON_WIFI)"

# --- a part of it lost: Unbound answers, and login_sync puts it back ----------------------
lost() {
    assert_eq "$1: Unbound answers" $OURS "$(ask $LOGIN $ON_WIFI)"
    login_sync
    assert_eq "$1: put back" $WIFI "$(ask $LOGIN $ON_WIFI)"
}
"$IPT" -t mangle -F UNBOUND_LOGIN; lost "the marking rules emptied"
"$IPT" -t mangle -D OUTPUT -j UNBOUND_LOGIN; lost "their jump gone"
"$AR" set login; lost "the routing rules gone"
"$IPT" -t nat -F UNBOUND_LOGIN; login_sync
assert_eq "the address rules emptied: put back" $WIFI "$(ask $LOGIN $ON_WIFI)"
_c="$("$IPT" -t mangle -S; "$IPT" -t nat -S)"
login_sync; redirect_apply
assert_eq "applied again: the same rules, once each" "$(echo "$_c" | sort)" "$({ "$IPT" -t mangle -S; "$IPT" -t nat -S; } | sort)"

# --- Unbound down, the redirect kept (falling back off) ----------------------------------
kill "$ub"; wait "$ub" 2>/dev/null
assert_eq "Unbound down: the login app still asks the Wi-Fi's server" $WIFI "$(ask $LOGIN $ON_WIFI)"
assert_contains "Unbound down: another app gets nothing" ERR "$(ask $OTHER $ON_WIFI)"

# --- the redirect off: nothing of ours left ------------------------------------------------
redirect_remove
assert_eq "off: the routing rules" "$rules0" "$("$IP" rule show)"
assert_eq "off: the address" "$local0" "$("$IP" route show table local)"
assert_eq "off: the nat table" "$nat0" "$("$IPT" -t nat -S)"
assert_eq "off: the mangle table" "$mangle0" "$("$IPT" -t mangle -S)"
assert_eq "off: every app asks the network" "$WIFI $WIFI" "$(ask $LOGIN $ON_WIFI) $(ask $OTHER $ON_WIFI)"

done_testing
