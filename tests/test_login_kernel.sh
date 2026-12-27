#!/bin/sh
# Wi-Fi login pages on a real kernel: the module's own rules, the real
# iptables and approute, and a phone on two networks, a Wi-Fi to sign in to
# and mobile data, each with a DNS server of its own, chosen by the socket's
# mark as Android's netd does it. Three real Unbounds give the same name
# another address each, so an answer says who was asked. With IPv6 (not in every
# container; CI has it), each network has a server there too, as most Wi-Fis do
# that have IPv6 at all.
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
DATA="$TMP/data"
export UNBOUND_MODDIR="$TMP/module" UNBOUND_DATA="$DATA" UNBOUND_USERDE="$TMP/userde" \
    UNBOUND_APPDATA="$TMP/none" UNBOUND_USERDATA="$TMP/none"
cp -R "$REPO_DIR/module" "$TMP/module"; mkdir -p "$TMP/module/bin" "$DATA/run" "$DATA/lists" "$DATA/log" "$TMP/w"
APPROUTE="$TMP/module/bin/approute"
"$CC" -O2 -o "$APPROUTE" "$REPO_DIR/src/approute.c" || fail "login, real kernel: setup: approute builds"
for f in common settings apps login redirect hotspot; do
    # shellcheck disable=SC1090
    . "$LIB_DIR/$f.sh"
done

pids=""; wifi=""; cell=""
fail_context() {
    "$IP" rule show; "$IP" route show table 533754; "$IP" route show table local
    "$IPT" -t mangle -vnL; "$IPT" -t nat -vnL; tail -n 5 "$DATA/log/module.log" "$TMP"/*.log
}
# shellcheck disable=SC2086  # a pid per word
trap 'kill $pids 2>/dev/null; wait; rm -rf "$TMP"' EXIT

V6=0; [ -e /proc/net/if_inet6 ] && V6=1
if [ "$V6" = 0 ]; then
    [ "${CI:-}" != true ] || fail "login, real kernel: no IPv6 here"
    echo "note: test_login_kernel.sh: no IPv6 here; its IPv6 part is left out"
fi

# --- a phone on a Wi-Fi and on mobile data ---------------------------------------
# net NAME DEV PREFIX TABLE: a network of its own at the other end of DEV.
net() {
    "$UNSHARE" -n sleep 300 & net_pid=$!; pids="$pids $net_pid"
    tries=0; while [ "$(readlink "/proc/$net_pid/ns/net")" = "$(readlink /proc/self/ns/net)" ] && [ "$tries" -lt 50 ]; do
        tries=$((tries + 1)); sleep 0.1; done
    "$IP" link add "$2" type veth peer name "far-$2" && "$IP" link set "far-$2" netns "$net_pid" \
        && "$IP" addr add "$3.2/24" dev "$2" && "$IP" link set "$2" up \
        && "$NSENTER" -t "$net_pid" -n "$IP" link set lo up \
        && "$NSENTER" -t "$net_pid" -n "$IP" addr add "$3.1/24" dev "far-$2" \
        && "$NSENTER" -t "$net_pid" -n "$IP" link set "far-$2" up \
        && "$IP" route add default via "$3.1" dev "$2" table "$4" || fail "login, real kernel: setup: $1"
}
# net6 DEV PREFIX TABLE PID: IPv6 on it, too.
net6() {
    "$IP" -6 addr add "$2::2/64" dev "$1" nodad && "$NSENTER" -t "$4" -n "$IP" -6 addr add "$2::1/64" dev "far-$1" nodad \
        && "$IP" -6 route add default via "$2::1" dev "$1" table "$3" || fail "login, real kernel: setup: IPv6 on $1"
}
"$IP" link set lo up
net Wi-Fi wlan0 10.9.0 1031; wifi=$net_pid
net "mobile data" rmnet0 10.8.0 1032; cell=$net_pid
# As netd: the mark names the network; mobile data is the default.
"$IP" route flush table main
"$IP" rule add pref 16000 fwmark 100/0xffff table 1031
"$IP" rule add pref 16001 fwmark 101/0xffff table 1032
"$IP" rule add pref 31000 fwmark 0/0xffff table 1032
"$IP" rule del pref 32766
if [ "$V6" = 1 ]; then
    net6 wlan0 2001:db8:9 1031 "$wifi"; net6 rmnet0 2001:db8:8 1032 "$cell"
    "$IP" -6 rule add pref 16000 fwmark 100/0xffff table 1031
    "$IP" -6 rule add pref 16001 fwmark 101/0xffff table 1032
    "$IP" -6 rule add pref 31000 fwmark 0/0xffff table 1032
fi
ON_WIFI6="2001:db8:9::1 page.example mark=0x30064"; ON_CELL6="2001:db8:8::1 page.example mark=0x30065"
ON_WIFI="10.9.0.1 page.example mark=0x30064"; ON_CELL="10.8.0.1 page.example mark=0x30065"

# server NAME INTERFACE ANSWER [PID [INTERFACE6]]: an Unbound (in PID's network).
server() {
    cat > "$TMP/$1.conf" <<X
server:
    interface: $2
    ${5:+interface: $5}
    directory: "$TMP/w"
    chroot: ""
    username: ""
    pidfile: ""
    use-syslog: no
    do-daemonize: no
    log-queries: yes
    access-control: 0.0.0.0/0 allow
    access-control: ::/0 allow
    local-data: "page.example. A $3"
X
    ${4:+"$NSENTER" -t "$4" -n} "$TMP/unbound" -c "$TMP/$1.conf" > "$TMP/$1.log" 2>&1 & pids="$pids $!"
}
WIFI=192.0.2.1; CELL=192.0.2.2; OURS=192.0.2.3
if [ "$V6" = 1 ]; then w6=2001:db8:9::1@53; c6=2001:db8:8::1@53; o6="::1@$UB_PORT"; else w6=""; c6=""; o6=""; fi
server wifi 10.9.0.1@53 $WIFI "$wifi" $w6
server cell 10.8.0.1@53 $CELL "$cell" $c6
server ours "127.0.0.1@$UB_PORT" $OURS "" $o6; unbound_pid=$!

# ask UID HOW...: who answers.
ask() { python3 "$TESTS_DIR/stubs/dns_ask.py" "$@"; }
LOGIN=10099; LOGIN2=1010099; OTHER=10200
tries=0; until [ "$(ask 0 $ON_WIFI) $(ask 0 $ON_CELL)" = "$WIFI $CELL" ]; do tries=$((tries + 1)); [ "$tries" -lt 20 ] || break; sleep 0.25; done
[ "$tries" -lt 20 ] && pass || fail "login, real kernel: setup: both networks' servers answer"
[ "$V6" = 0 ] || assert_eq "login, real kernel: setup: over IPv6 too" "$WIFI $CELL" "$(ask 0 $ON_WIFI6) $(ask 0 $ON_CELL6)"
[ "$V6" = 0 ] || rules60="$("$IP" -6 rule show)"

# --- approute: the login rules beside the apps' ------------------------------------
rules0="$("$IP" rule show)"; local0="$("$IP" route show table local)"
for _b in "set login 999" "set login x" "list login 1" "set logins"; do
    # shellcheck disable=SC2086
    "$APPROUTE" $_b >/dev/null 2>&1; assert_eq "approute '$_b': refused" 126 $?
done
"$APPROUTE" set 4 10300; "$APPROUTE" set login $LOGIN $LOGIN2
assert_eq "approute: each kind lists its own" "10300 / $LOGIN $LOGIN2" "$("$APPROUTE" list 4) / $("$APPROUTE" list login | tr '\n' ' ' | sed 's/ $//')"
"$APPROUTE" set 4
assert_eq "approute: the apps' gone, the login app's left" "/$LOGIN $LOGIN2" "$("$APPROUTE" list 4)/$("$APPROUTE" list login | tr '\n' ' ' | sed 's/ $//')"
"$APPROUTE" set login
assert_eq "approute: none: no rule left" "$rules0" "$("$IP" rule show)"
assert_eq "approute: none: the address is gone" "$local0" "$("$IP" route show table local)"
assert_eq "approute: none: the table is empty" "" "$("$IP" route show table 533754 2>/dev/null)"

# Up to r7, the login app's IPv6 rule was for link-local servers only. A hot
# install over that one may find it: replaced, or taken away, like any of ours.
if [ "$V6" = 1 ]; then
    sed 's/\.to = "::", \.to_len = 0 }/.to = "fe80::", .to_len = 10 }/' "$REPO_DIR/src/approute.c" > "$TMP/r7.c"
    "$CC" -O2 -o "$TMP/r7" "$TMP/r7.c" || fail "login, real kernel: setup: r7's approute builds"
    ours6() { "$IP" -6 rule show | grep -c '^5336:'; }
    "$TMP/r7" set login6 $LOGIN
    assert_contains "approute: r7's rule is another one (the test works)" fe80::/10 "$("$IP" -6 rule show pref 5336)"
    "$APPROUTE" set login6 $LOGIN
    assert_eq "approute: r7's rule is replaced" "1 $LOGIN" "$(ours6) $("$APPROUTE" list login6)"
    assert_not_contains "approute: by one for every server" fe80 "$("$IP" -6 rule show pref 5336)"
    "$APPROUTE" set login6; "$TMP/r7" set login6 $LOGIN; "$APPROUTE" set login6
    assert_eq "approute: r7's rule goes with ours" "$rules60" "$("$IP" -6 rule show)"
fi

# --- no login app on the phone: nothing of it ---------------------------------------
redirect_apply && pass || fail "redirect up"
assert_eq "no login app: no rule" "$rules0" "$("$IP" rule show)"
assert_not_contains "no login app: no chain" UNBOUND_LOGIN "$("$IPT" -t mangle -S; "$IPT" -t nat -S)"
assert_eq "no login app: Unbound answers" $OURS "$(ask $LOGIN $ON_WIFI)"
redirect_remove
nat0="$("$IPT" -t nat -S)"; mangle0="$("$IPT" -t mangle -S)"

# --- the login app, on whichever network it asks -------------------------------------
LOGIN_APP=com.google.android.captiveportallogin
mkdir -p "$TMP/userde/0/$LOGIN_APP" "$TMP/userde/10/$LOGIN_APP"; chown $LOGIN "$TMP/userde/0/$LOGIN_APP"; chown $LOGIN2 "$TMP/userde/10/$LOGIN_APP"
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
# Its IPv6 lookups cannot be sent past Unbound that way. Android asks a Wi-Fi's
# IPv6 servers first, and the next one only where that fails: they have to, at
# once, or Unbound answers for the Wi-Fi.
if [ "$V6" = 1 ]; then
    for how in "" tcp own "own tcp" unconnected; do
        # shellcheck disable=SC2086
        {
            assert_contains "IPv6 ${how:-udp}: fails at once for the login app on Wi-Fi" unreachable "$(ask $LOGIN $ON_WIFI6 $how)"
            assert_contains "IPv6 ${how:-udp}: and on mobile data" unreachable "$(ask $LOGIN $ON_CELL6 $how)"
            assert_eq "IPv6 ${how:-udp}: another app is answered by Unbound" $OURS "$(ask $OTHER $ON_WIFI6 $how)"
        }
    done
    assert_contains "IPv6: the second user's copy too" unreachable "$(ask $LOGIN2 $ON_WIFI6)"
    assert_eq "IPv6: Android's network check is left on Unbound" $OURS "$(ask 1073 $ON_WIFI6)"
    assert_not_contains "IPv6: only its lookups fail" unreachable "$("$IP" -6 route get 2001:db8:9::1 ipproto tcp dport 443 uid $LOGIN mark 0x30064 2>&1)"
fi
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
tries=0; while open_at_wifi >/dev/null && [ "$tries" -lt 8 ]; do tries=$((tries + 1)); sleep 0.25; done
assert_eq "tcp: no connection left open at the Wi-Fi's server" "" "$(open_at_wifi)"

# --- nobody else gets past Unbound this way --------------------------------------------
assert_eq "an app that takes the address: Unbound" $OURS "$(ask $OTHER $ON_WIFI own from=$LOGIN_SRC)"
assert_eq "the same over tcp" $OURS "$(ask $OTHER $ON_WIFI own tcp from=$LOGIN_SRC)"

# --- also chosen as an app without blocking: still past Unbound --------------------------
echo $LOGIN_APP > "$APPS"; apps_sync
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
"$APPROUTE" set login; lost "the routing rules gone"
"$IPT" -t nat -F UNBOUND_LOGIN; login_sync
assert_eq "the address rules emptied: put back" $WIFI "$(ask $LOGIN $ON_WIFI)"
rules_before="$("$IPT" -t mangle -S; "$IPT" -t nat -S)"
login_sync; redirect_apply
assert_eq "applied again: the same rules, once each" "$(echo "$rules_before" | sort)" "$({ "$IPT" -t mangle -S; "$IPT" -t nat -S; } | sort)"

# --- Unbound down, the redirect kept (falling back off) ----------------------------------
kill "$unbound_pid"; wait "$unbound_pid" 2>/dev/null
assert_eq "Unbound down: the login app still asks the Wi-Fi's server" $WIFI "$(ask $LOGIN $ON_WIFI)"
assert_contains "Unbound down: another app gets nothing" ERR "$(ask $OTHER $ON_WIFI)"

# --- IPv6 DNS not redirected (no IPv6 NAT): the Wi-Fi's own server is reached --------------
if [ "$V6" = 1 ]; then
    _chains_del ip6tables; echo unsupported > "$RUN/redirect.v6"; login_sync
    assert_eq "no IPv6 NAT: the login app asks the Wi-Fi's IPv6 server" $WIFI "$(ask $LOGIN $ON_WIFI6)"
    redirect_apply
    assert_contains "IPv6 redirected again: fails at once again" unreachable "$(ask $LOGIN $ON_WIFI6)"
fi

# --- the redirect off: nothing of ours left ------------------------------------------------
redirect_remove
assert_eq "off: the routing rules" "$rules0" "$("$IP" rule show)"
assert_eq "off: the address" "$local0" "$("$IP" route show table local)"
assert_eq "off: the nat table" "$nat0" "$("$IPT" -t nat -S)"
assert_eq "off: the mangle table" "$mangle0" "$("$IPT" -t mangle -S)"
if [ "$V6" = 1 ]; then
    assert_eq "off: the IPv6 routing rules" "$rules60" "$("$IP" -6 rule show)"
    assert_eq "off: over IPv6 too" "$WIFI $WIFI" "$(ask $LOGIN $ON_WIFI6) $(ask $OTHER $ON_WIFI6)"
fi
assert_eq "off: every app asks the network" "$WIFI $WIFI" "$(ask $LOGIN $ON_WIFI) $(ask $OTHER $ON_WIFI)"

done_testing
