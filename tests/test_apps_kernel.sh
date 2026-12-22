#!/bin/sh
# Apps without blocking on a real kernel: the module's own rules, the real
# iptables and approute, a real Unbound, and lookups sent the way Android sends
# them (tests/stubs/dns_ask.py), in a network of their own. The stubs of
# test_ctl_apps.sh cannot tell whether a rule matches an app's lookup.
. "${TESTS_DIR:-$(dirname "$0")}/lib.sh"

# By path: busybox in standalone mode puts its own ip and unshare first.
tool() { for _d in /usr/sbin /sbin /usr/bin /bin /usr/local/bin; do [ -x "$_d/$1" ] && { echo "$_d/$1"; return; }; done; }
IPT="$(tool iptables)"; IP="$(tool ip)"; UNSHARE="$(tool unshare)"; UNBOUND="$(tool unbound)"
CC="${CC:-$(command -v cc || command -v gcc || command -v clang)}"
if [ -z "$IPT" ] || [ -z "$IP" ] || [ -z "$UNSHARE" ] || [ -z "$UNBOUND" ] || [ "$(id -u)" != 0 ] \
        || [ -z "$CC" ] || ! command -v python3 >/dev/null 2>&1 || ! "$UNSHARE" -n true 2>/dev/null; then
    [ "${CI:-}" != true ] || fail "apps, real kernel: cannot run here (iptables '$IPT', ip '$IP', unshare '$UNSHARE', unbound '$UNBOUND', compiler '$CC')"
    echo "test_apps_kernel.sh: skipped (needs root, iptables, ip, unshare, unbound, python3, a C compiler)"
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
cp -R "$REPO_DIR/module" "$TMP/module"; mkdir -p "$TMP/module/bin"
AR="$TMP/module/bin/approute"
assert_ok "approute builds without warnings" "$CC" -O2 -Wall -Wextra -Werror -o "$AR" "$REPO_DIR/src/approute.c"
# As the NDK's compiler sees it, which warns where gcc does not.
if command -v clang >/dev/null 2>&1; then
    assert_ok "approute builds without warnings: clang" clang -Wall -Wextra -Werror -fsyntax-only "$REPO_DIR/src/approute.c"
fi
mkdir -p "$T/run" "$T/lists" "$T/log" "$TMP/w"
for f in common settings lists localnames apps login redirect daemon; do
    # shellcheck disable=SC1090
    . "$LIB_DIR/$f.sh"
done

fail_context() {
    "$IP" rule show; "$IP" -6 rule show; "$IP" route show table 533753
    "$IPT" -t nat -S UNBOUND_DNS; tail -n 5 "$T/log/module.log" "$TMP"/*.out
}
far=""; ub=""
trap 'kill $far $ub 2>/dev/null; wait; rm -rf "$TMP"' EXIT

# --- a phone's network ----------------------------------------------------------
V6=0; [ -e /proc/net/if_inet6 ] && V6=1
if [ "$V6" = 0 ]; then
    [ "${CI:-}" != true ] || fail "apps, real kernel: no IPv6 here"
    echo "note: test_apps_kernel.sh: no IPv6 here; its IPv6 part is left out"
fi
{
    "$IP" link set lo up
    "$IP" link add net0 type veth peer name far0
    "$IP" link set far0 up; "$IP" link set net0 up
    "$IP" addr add 10.0.0.2/24 dev net0; "$IP" route add default via 10.0.0.1
    if [ "$V6" = 1 ]; then
        "$IP" -6 addr add 2001:db8::2/64 dev net0 nodad
        "$IP" -6 route add default via 2001:db8::1
    fi
} || fail "apps, real kernel: setup: the network"
S4=8.8.8.8; S6=2001:4860:4860::8888
[ "$V6" = 1 ] && servers="$S4 $S6" || servers="$S4"

# --- the internet: one Unbound that knows every name -------------------------------
cat > "$TMP/far.conf" <<X
server:
    interface: 127.0.0.1@5399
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
"$TMP/unbound" -c "$TMP/far.conf" > "$TMP/far.out" 2>&1 & far=$!

# --- the module's Unbound: its own unbound.conf and runtime.conf --------------------
sed -e "s|/data/adb/unbound|$T|g" -e 's|^\( *username:\).*|\1 ""|' -e 's|^\( *chroot:\).*|\1 ""|' \
    "$REPO_DIR/module/conf/unbound.conf" > "$T/unbound.conf"
sed "s|/data/adb/unbound|$T|g" "$REPO_DIR/module/conf/control.conf" > "$T/control.conf"
: > "$T/custom.conf"
cat > "$T/options.conf" <<'X'
server:
    module-config: "iterator"
    do-not-query-localhost: no
    local-zone: "dns.google." always_nxdomain
forward-zone:
    name: "."
    forward-addr: 127.0.0.1@5399
X
printf 'server:\n    local-zone: "ads.example.com." always_nxdomain\n' > "$T/blocklist.conf"
write_runtime_conf
# Started as the version before this one had it, then reloaded with these
# files: what an update that waits for a reboot does at the next list change.
cp "$T/runtime.conf" "$TMP/runtime.new"
awk '/^view:/ { exit } !/apps$|127\.53\.|access-control/' "$TMP/runtime.new" > "$T/runtime.conf"
"$TMP/unbound" -dd -c "$T/unbound.conf" > "$TMP/unbound.out" 2>&1 & ub=$!

ask() { python3 "$TESTS_DIR/stubs/dns_ask.py" "$@"; }
answers() { [ "$(ask 0 127.0.0.1 ok.example.com)" = 192.0.2.7 ]; }
"$IPT" -t nat -A OUTPUT -d 127.0.0.1 -p udp --dport 53 -j REDIRECT --to-ports 5335    # for answers
_n=0; until answers; do _n=$((_n + 1)); [ "$_n" -lt 40 ] || break; sleep 0.25; done
[ "$_n" -lt 40 ] && pass || fail "apps, real kernel: setup: Unbound answers"
cp "$TMP/runtime.new" "$T/runtime.conf"
kill -HUP "$ub"; sleep 1
kill -0 "$ub" 2>/dev/null && answers && pass || fail "an Unbound of the version before reloads with these files"
"$IPT" -t nat -F OUTPUT

# --- no app chosen: everyone blocked -------------------------------------------------
BANK=10123; BANK2=1010123; OTHER=10124; BLOCKED=shop.ads.example.com
mkdir -p "$TMP/userde/0/com.bank.app" "$TMP/userde/10/com.bank.app" "$TMP/userde/0/com.other.app"
chown $BANK "$TMP/userde/0/com.bank.app"; chown $BANK2 "$TMP/userde/10/com.bank.app"; chown $OTHER "$TMP/userde/0/com.other.app"
"$IP" rule add pref 5337 from 192.0.2.77 lookup main                  # someone else's, same number
rules0="$("$IP" rule show)"; [ "$V6" = 1 ] && rules60="$("$IP" -6 rule show)"
redirect_apply && pass || fail "redirect up"
assert_eq "none chosen: blocked" NXDOMAIN "$(ask $BANK $S4 $BLOCKED)"
assert_eq "none chosen: other names resolve" 192.0.2.7 "$(ask $BANK $S4 ok.example.com)"
assert_eq "none chosen: no rule of ours" "$rules0" "$("$IP" rule show)"

# --- approute itself ---------------------------------------------------------------
assert_ok "check: this kernel can" "$AR" check
# A kernel before 4.17 does not know the port and takes the rule without it.
# So does this one, asked for something it does not know.
sed 's/FRA_DPORT_RANGE, &port/200, \&port/' "$REPO_DIR/src/approute.c" > "$TMP/old.c"
"$CC" -o "$TMP/old" "$TMP/old.c"; "$TMP/old" check; assert_eq "check: a kernel that ignores the port: no" 1 $?
# Several at once (the supervisor, and the page): each gets the right answer.
# Many times, as it seldom went wrong; for 5 s at most on a slow machine.
_end=$(($(date +%s) + 5))
for _i in 1 2 3 4; do
    ( _j=0; while [ "$_j" -lt 300 ] && [ "$(date +%s)" -lt "$_end" ]; do "$AR" check || echo no; "$TMP/old" set 4; _j=$((_j + 1)); done ) >> "$TMP/checks" 2>&1 &
    _cp="${_cp:-} $!"
done
# shellcheck disable=SC2086
wait $_cp
assert_eq "check: several at once: always yes" "" "$(sort "$TMP/checks" | uniq -c)"
assert_eq "check: leaves nothing" "$rules0" "$("$IP" rule show)"
assert_ok "set: none for IPv6, whether or not this kernel has it" "$AR" set 6
for _b in "" set "set 5" "set 4 999" "set 4 x" "set 4 -1" "set 4 4294967295" "list" "list 4 1" "bogus 4"; do
    # shellcheck disable=SC2086
    "$AR" $_b >/dev/null 2>&1; assert_eq "approute '$_b': refused" 126 $?
done
"$AR" set 4 10300 10301 10302; "$AR" set 4 10302 10400
assert_eq "set: exactly those" "10302 10400" "$("$AR" list 4 | sort | tr '\n' ' ' | sed 's/ $//')"
"$AR" set 4
assert_eq "set: none" "$rules0" "$("$IP" rule show)"

# --- one chosen ---------------------------------------------------------------------
echo com.bank.app > "$T/lists/apps.list"
redirect_apply
for s in $servers; do
    for how in "" tcp own unconnected; do
        # shellcheck disable=SC2086
        {
            assert_eq "$s ${how:-udp}: the chosen app reaches a blocked name" 192.0.2.9 "$(ask $BANK $s $BLOCKED $how)"
            assert_eq "$s ${how:-udp}: another app does not" NXDOMAIN "$(ask $OTHER $s $BLOCKED $how)"
        }
    done
    assert_eq "$s: the second user's copy too" 192.0.2.9 "$(ask $BANK2 $s $BLOCKED)"
    assert_eq "$s: a DNS-over-HTTPS server's name" 192.0.2.10 "$(ask $BANK $s dns.google)"
    assert_eq "$s: not for root" NXDOMAIN "$(ask 0 $s $BLOCKED)"
    assert_eq "$s: localhost still answered here" 127.0.0.1 "$(ask $BANK $s localhost)"
    # NAT64 discovery goes past Unbound, to the network's server: from here
    # it could not get there.
    assert_not_contains "$s: ipv4only.arpa: answered" ERR "$(ask $BANK $s ipv4only.arpa)"
done

# --- taken back, and the redirect off --------------------------------------------------
: > "$T/lists/apps.list"
redirect_apply
assert_eq "taken back: blocked again" NXDOMAIN "$(ask $BANK $S4 $BLOCKED)"
assert_ok "taken back: in place" apps_in_place
assert_eq "taken back: only our rules gone" "$rules0" "$("$IP" rule show)"
echo com.bank.app > "$T/lists/apps.list"; redirect_apply
assert_ok "chosen again: in place" apps_in_place
assert_eq "chosen again" 192.0.2.9 "$(ask $BANK $S4 $BLOCKED)"
redirect_remove
assert_eq "redirect off: only our rules gone" "$rules0" "$("$IP" rule show)"
# approute gone (an older version installed over this one): Android's own ip
# removes the rules, or the app would be left without any DNS.
redirect_apply; mv "$AR" "$AR.away"; UNBOUND_IP="$IP" redirect_remove
assert_eq "approute gone, redirect off: only our rules gone" "$rules0" "$("$IP" rule show)"
[ "$V6" = 0 ] || assert_eq "approute gone, redirect off: the same for IPv6" "$rules60" "$("$IP" -6 rule show)"
mv "$AR.away" "$AR"; "$AR" set 4; "$AR" set 6
assert_eq "redirect off: and our routes" "" "$("$IP" route show table 533753 2>/dev/null)"
[ "$V6" = 0 ] || assert_eq "redirect off: the same for IPv6" "$rules60" "$("$IP" -6 rule show)"

done_testing
