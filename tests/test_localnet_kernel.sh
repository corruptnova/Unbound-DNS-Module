#!/bin/sh
# localnet (src/localnet.c) on real BPF tables like those of a Pixel 10 with
# Android 17. What Android's packet filter then does with them:
# tests/emulator/smoke.sh, on Android 17.
. "${TESTS_DIR:-$(dirname "$0")}/lib.sh"

# By path: busybox in standalone mode puts its own unshare, mount and ip first.
tool() { for _d in /usr/bin /bin /usr/sbin /sbin; do [ -x "$_d/$1" ] && { echo "$_d/$1"; return; }; done; }
UNSHARE="$(tool unshare)"; MOUNT="$(tool mount)"; UMOUNT="$(tool umount)"; IP="$(tool ip)"
CC="${CC:-$(command -v cc || command -v gcc || command -v clang)}"
TABLES="$TMP/bpf"; mkdir -p "$TABLES"
if [ -z "$UNSHARE" ] || [ -z "$MOUNT" ] || [ -z "$IP" ] || [ "$(id -u)" != 0 ] || [ -z "$CC" ] \
        || ! "$UNSHARE" -m -n "$MOUNT" -t bpf bpf "$TABLES" 2>/dev/null; then
    [ "${CI:-}" != true ] || fail "localnet: cannot run here (unshare '$UNSHARE', mount '$MOUNT', ip '$IP', compiler '$CC', or no BPF)"
    echo "test_localnet_kernel.sh: skipped (needs root, unshare, ip, a C compiler, BPF)"
    [ "$FAILS" = 0 ]; exit
fi
# A mount namespace for the tables, and a network of its own, with a Wi-Fi and
# a hotspot by name.
if [ -z "${IN_MNTNS:-}" ]; then
    export TESTS_DIR IN_MNTNS=1
    # shellcheck disable=SC2086
    "$UNSHARE" -m -n ${SHELL_CMD:-sh} "$0"; exit
fi
trap '"$UMOUNT" "$TABLES"; rm -rf "$TMP"' EXIT
"$MOUNT" -t bpf bpf "$TABLES"
"$IP" link add wlan0 type veth peer name ap0 || fail "no interfaces to test with"

LOCALNET="$TMP/localnet"; BPFTABLE="$TMP/bpftable"
assert_ok "localnet builds without warnings" "$CC" -O2 -Wall -Wextra -Werror -o "$LOCALNET" "$REPO_DIR/src/localnet.c"
if command -v clang >/dev/null 2>&1; then
    assert_ok "localnet builds without warnings: clang" clang -Wall -Wextra -Werror -fsyntax-only "$REPO_DIR/src/localnet.c"
fi
"$CC" -O2 -o "$BPFTABLE" "$REPO_DIR/tests/stubs/bpftable.c" || fail "bpftable does not build"

# at NAME: the tables of the Android with that name, from here on.
at() {
    D="$TABLES/$1"; mkdir -p "$D"
    NETS="$D/map_netd_local_net_access_map"; HOSTS="$D/map_netd_local_net_uid_host_allowlist_map"
    HOLDERS="$D/map_netd_uid_permission_chunk_map"
}
# run ARG...: localnet's output in $out, sorted and on one line, its status in
# $status.
run() { out="$("$LOCALNET" -d "$D" "$@" 2>&1)"; status=$?; out="$(printf '%s\n' "$out" | LC_ALL=C sort | tr '\n' ' ')"; out="${out% }"; }
# says STATUS OUTPUT WHAT: what the last run must have ended with.
says() { assert_eq "$3" "$1 $2" "$status $out"; }
# hosts: the exceptions there are, a line each.
hosts() { "$BPFTABLE" hosts "$HOSTS" | sort; }
# reaches yes|no UID INTERFACE ADDRESS WHAT: what Android's filter makes of them.
reaches() { assert_eq "$5" "$1" "$("$BPFTABLE" reaches "$NETS" "$HOSTS" "$2" "$3" "$4")"; }

# phone NAME: what Android has in its tables with a Wi-Fi (its DNS server open
# to all) and a hotspot on, and an app that the owner let onto one device.
phone() {
    at "$1"
    "$BPFTABLE" trie "$NETS"; "$BPFTABLE" trie "$HOSTS"
    for _i in wlan0 ap0; do
        for _a in 224.0.0.0/4 255.255.255.255/32 ff00::/8 fe80::/64; do "$BPFTABLE" net "$NETS" "$_i" "$_a" 0; done
    done
    for _a in 192.168.1.0/24 2001:db8:1::/64 fd00:1::/64; do "$BPFTABLE" net "$NETS" wlan0 "$_a" 0; done
    for _p in 17/53 6/53 6/853; do "$BPFTABLE" port "$NETS" wlan0 192.168.1.1 "${_p%/*}" "${_p#*/}" 1; done
    "$BPFTABLE" net "$NETS" ap0 192.168.43.0/24 0
    "$BPFTABLE" host "$HOSTS" 10123 wlan0 192.168.1.20 1
}
app="10123 wlan0 192.168.1.20 1"

# --- an older Android ---------------------------------------------------------
at none
run open 3003 192.168.1.10;     says 2 "" "older Android: nothing to do"
run list 3003;                  says 2 "" "older Android: list"
run clear 3003;                 says 2 "" "older Android: nothing to take away"
D=/sys/fs/bpf/netd_shared
out="$("$LOCALNET" open 3003 192.168.1.10 2>&1)"; status=$?
says 2 "" "Android's own place for them: not on this computer"

# --- one server at home -------------------------------------------------------
phone home
reaches no 3003 wlan0 192.168.1.10 "before: Android keeps Unbound's user from a server at home"
reaches yes 3003 wlan0 9.9.9.9 "before: and lets it onto the internet"
run open 3003 192.168.1.10;     says 0 "+192.168.1.10%wlan0" "a server at home: open now"
reaches yes 3003 wlan0 192.168.1.10 "a server at home: Unbound's user reaches it"
reaches no 3003 wlan0 192.168.1.11 "no other device there"
reaches no 9999 wlan0 192.168.1.10 "no other user"
reaches no 3003 ap0 192.168.43.7 "nor the hotspot's devices"
reaches no 0 wlan0 192.168.1.10 "nothing for root, who needs none: it is Unbound that connects"
assert_eq "one entry, beside the app's own" "$app
3003 wlan0 192.168.1.10 1" "$(hosts)"
run open 3003 192.168.1.10;     says 0 "192.168.1.10%wlan0" "asked again: there already"
run list 3003;                  says 0 "192.168.1.10%wlan0" "list"
run list 9999;                  says 0 "" "list: another user has none"

# Only where Android has it off limits.
run open 3003 9.9.9.9 10.1.1.1 2620:fe::fe; says 0 "" "servers on the internet or elsewhere: no entry"
assert_eq "and what is no longer asked for goes" "$app" "$(hosts)"
run open 3003 192.168.1.1;      says 0 "+192.168.1.1%wlan0" "the network's own DNS server: open to all on ports 53 and 853 only"
run open 3003 fd00:1::5 2001:db8:1::5 2001:db8:2::5; says 0 "+2001:db8:1::5%wlan0 +fd00:1::5%wlan0" "over IPv6"
reaches yes 3003 wlan0 2001:db8:1::5 "over IPv6: reached"
run open 3003 fe80::1%wlan0;    says 0 "+fe80::1%wlan0" "a link-local address: on its own interface"
run open 3003 fe80::1;          says 0 "+fe80::1%ap0 fe80::1%wlan0" "without one: wherever it is off limits"
run open 3003 192.168.1.10%ap0 192.168.1.10%nosuch; says 0 "" "an address on an interface that does not have it"

# A hotspot: Unbound answers whoever asks it there.
run open 3003 %ap0;             says 0 "+%ap0" "all of a hotspot"
reaches yes 3003 ap0 192.168.43.7 "all of a hotspot: any device"
reaches yes 3003 ap0 fe80::7 "all of a hotspot: over IPv6"
reaches no 3003 wlan0 192.168.1.10 "all of a hotspot: not the Wi-Fi"
reaches no 9999 ap0 192.168.43.7 "all of a hotspot: no other user"
# But root: a device's connection is root's, who opened the port, until Unbound
# accepts it, and the filter keeps what it found first for that connection.
reaches yes 0 ap0 192.168.43.7 "all of a hotspot: root has an exception there, too"
assert_eq "all of a hotspot: these two" "0 ap0 all 1
$app
3003 ap0 all 1" "$(hosts)"
run open 9999 192.168.1.30; run open 9999
assert_eq "all of a hotspot: what another user has or not is nothing to them" "0 ap0 all 1
$app
3003 ap0 all 1" "$(hosts)"
"$BPFTABLE" host "$HOSTS" 0 ap0 all 0
run open 3003 %ap0;             says 0 "%ap0" "all of a hotspot: there already"
reaches yes 0 ap0 192.168.43.7 "all of a hotspot: root's is put right again"
run open 3003 192.168.1.10 %ap0 192.168.1.10; says 0 "%ap0 +192.168.1.10%wlan0" "both; the same twice is one"
run list 3003;                  says 0 "%ap0 192.168.1.10%wlan0" "both: list"
run open 3003 %lo %nosuch;      says 0 "" "an interface Android does not guard, or that is not there"
assert_eq "nothing asked for is there: none left" "$app" "$(hosts)"

# The network ends: Android takes away what is there for it. It comes back.
run open 3003 192.168.1.10 %ap0
"$BPFTABLE" gone "$HOSTS" wlan0
assert_eq "Android clears an interface: ours go with the app's" "0 ap0 all 1
3003 ap0 all 1" "$(hosts)"
run open 3003 192.168.1.10 %ap0; says 0 "%ap0 +192.168.1.10%wlan0" "and it is put back"
"$BPFTABLE" host "$HOSTS" 3003 wlan0 192.168.1.10 0
run list 3003;                  says 0 "%ap0" "one switched off by something else: not listed"
run open 3003 192.168.1.10 %ap0; says 0 "%ap0 +192.168.1.10%wlan0" "and on again"

# Two of the phone's users side by side; taking away is by user.
"$BPFTABLE" host "$HOSTS" 10123 wlan0 192.168.1.20 1
run open 9999 192.168.1.30;     says 0 "+192.168.1.30%wlan0" "downloads' own user"
run open 3003;                  says 0 "" "nothing wanted: all of a user's go"
assert_eq "the others' stay" "$app
9999 wlan0 192.168.1.30 1" "$(hosts)"
run open 3003 192.168.1.10 %ap0
run clear 3003;                 says 0 "" "clear"
run clear 9999;                 says 0 "" "clear: downloads' own user"
assert_eq "clear: only the app's is left" "$app" "$(hosts)"

# Android's table is full, or is another one.
at full; "$BPFTABLE" trie "$NETS"; "$BPFTABLE" trie "$HOSTS" 2
"$BPFTABLE" net "$NETS" wlan0 192.168.1.0/24 0
run open 3003 192.168.1.10 192.168.1.11 192.168.1.12
assert_eq "a full table: says so" 1 "$status"
case "$out" in *"localnet: "*"No space left"*) pass ;; *) fail "a full table: no reason given: '$out'" ;; esac
for _odd in local_net_uid_host_allowlist local_net_access; do
    phone "odd_$_odd"; rm -f "$D/map_netd_${_odd}_map"; "$BPFTABLE" make "$D/map_netd_${_odd}_map" 1
    run open 3003 192.168.1.10; assert_eq "another form of table ($_odd): left alone" 3 "$status"
    case "$out" in "localnet: "*"$_odd"*"another form"*) pass ;; *) fail "another form of table ($_odd): no reason given: '$out'" ;; esac
done
assert_eq "another form of table: untouched" "$app" "$(hosts)"
phone half; rm -f "$HOSTS"
for _command in "open 3003 192.168.1.10" "clear 3003" "list 3003"; do
    # shellcheck disable=SC2086  # a command and its arguments
    run $_command;  says 3 "localnet: this Android has local networks off limits, but no table of exceptions" "no table of exceptions: $_command"
done
phone other_half; rm -f "$NETS"
run open 3003 192.168.1.10;     says 2 "" "exceptions, but nothing that is off limits"

# --- what r7 left in the table of permissions ---------------------------------
# fill NAME: a table with what the phone's Android gave its own users: root,
# system, radio, bluetooth, wifi, media, clat, dns, dns_tether,
# network_stack, thread_network and shell may reach local networks, some
# others hold other permissions.
fill() {
    phone "$1"
    "$BPFTABLE" make "$HOLDERS" 128
    while read -r _k _w _v; do "$BPFTABLE" put "$HOLDERS" "$_k" "$_w" "$_v"; done <<'T'
0 0 123
0 111 142146944
0 112 2302102487040
0 114 2109696
0 115 448600744132608
0 116 72620544205258752
0 118 442141113319424
0 119 1228800
0 120 268435456
0 121 26843545600
1 94 1622016
T
}
holders() { "$BPFTABLE" list "$HOLDERS"; }
fill r7; before="$(holders)"
run clear 3003;                 says 0 "" "r7: no entry of its own: nothing to take back"
assert_eq "r7: no entry: the table is untouched" "$before" "$(holders)"

# 3003 is in block 2 (of 1152 uids each), word 77 (of 9 each), bits 42 to 48.
# Android has no such block, and its system process dies of one that it did
# not make itself. After an update without a reboot r7's can still be there:
# it goes, all of it.
bit=4398046511104
"$BPFTABLE" put "$HOLDERS" 2 77 "$bit"
run open 3003 192.168.1.10;     says 0 "+192.168.1.10%wlan0" "r7's entry: open does not look there"
assert_eq "r7's entry: nor touch it" "$before
2 77 $bit" "$(holders)"
run clear 3003;                 says 0 "" "r7's entry: taken back"
assert_eq "r7's entry: gone, the table is as Android made it" "$before" "$(holders)"
assert_eq "r7's entry: gone with the exceptions" "$app" "$(hosts)"

# Where Android has the block itself: others in the same word, and other
# permissions of its own, stay.
"$BPFTABLE" put "$HOLDERS" 2 77 $((bit * 3 + 127)); "$BPFTABLE" put "$HOLDERS" 2 5 9
run clear 3003;                 says 0 "" "r7's entry beside others: taken back"
assert_eq "r7's entry beside others: theirs stay" "$before
2 5 9
2 77 $((bit * 2 + 127))" "$(holders)"

# Android takes its block away while localnet writes to it: it stays away.
fill race
( rounds=0; while [ "$rounds" -lt 400 ]; do "$BPFTABLE" put "$HOLDERS" 2 77 $((bit * 3)); "$BPFTABLE" drop "$HOLDERS" 2; rounds=$((rounds + 1)); done ) &
android=$!; cleared=0
while kill -0 "$android" 2>/dev/null; do
    run clear 3003; [ "$status" != 0 ] || cleared=$((cleared + 1))
done
wait "$android"
[ "$cleared" -gt 0 ] && pass || fail "a block that comes and goes: never cleared (the test does not work)"
assert_eq "a block that comes and goes: none left behind" "$before" "$(holders)"

# A table that is not as we know it: hands off.
unlike() {
    _table_before="$(holders)"
    run clear 3003;             assert_eq "$1: refused" 3 "$status"
    case "$out" in "localnet: "*) pass ;; *) fail "$1: no reason given: '$out'" ;; esac
    assert_eq "$1: untouched" "$_table_before" "$(holders)"
}
phone wide; "$BPFTABLE" make "$HOLDERS" 144; "$BPFTABLE" put "$HOLDERS" 0 0 123; "$BPFTABLE" put "$HOLDERS" 2 77 "$bit"
unlike "blocks of another size"
phone moved; "$BPFTABLE" make "$HOLDERS" 128
for _b in "0 0 123" "1 3 257" "2 77 $bit"; do "$BPFTABLE" put "$HOLDERS" $_b; done
unlike "root's entry alone where it should be"
fill all; "$BPFTABLE" put "$HOLDERS" 2 77 "$bit"
for w in 0 1 2 3; do "$BPFTABLE" put "$HOLDERS" 8 $((86 + w)) 0x7fffffffffffffff; done
unlike "nobody holds it too"
phone new; "$BPFTABLE" make "$HOLDERS" 128
run clear 3003;                 says 0 "" "Android has not filled it yet: nothing to take back"

# --- bad use --------------------------------------------------------------------
# Only the phone's own users: never an app, never root or everybody.
phone bad; before="$(hosts)"
for u in 0 10123 4294967295 3003x -1 "" " 3003"; do
    for _c in open list clear; do run "$_c" "$u"; assert_eq "$_c: uid '$u': refused" 126 "$status"; done
done
for _w in "" x 1.2.3 1.2.3.4.5 192.168.1.10/24 192.168.1.10@53 "1.2.3.4 5.6.7.8" % 1.2.3.4% %a-name-that-is-too-long fe80::1%a%b; do
    run open 3003 192.168.1.10 "$_w"; assert_eq "open: '$_w': refused" 126 "$status"
done
assert_eq "bad use: nothing changed" "$before" "$(hosts)"
run;                            assert_eq "no words: usage" 126 "$status"
run open;                       assert_eq "no uid: usage" 126 "$status"
run allow 3003;                 assert_eq "r7's own word: usage" 126 "$status"
run list 3003 192.168.1.10;     assert_eq "list takes no address: usage" 126 "$status"
"$LOCALNET" -d >/dev/null 2>&1; assert_eq "-d alone: usage" 126 "$?"

done_testing
