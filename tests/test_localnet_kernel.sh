#!/bin/sh
# localnet (src/localnet.c) on a real BPF table with what a Pixel 10 with
# Android 17 has in its own. What Android's packet filter then does with it:
# tests/emulator/smoke.sh, on Android 17.
. "${TESTS_DIR:-$(dirname "$0")}/lib.sh"

# By path: busybox in standalone mode puts its own unshare and mount first.
tool() { for _d in /usr/bin /bin /usr/sbin /sbin; do [ -x "$_d/$1" ] && { echo "$_d/$1"; return; }; done; }
UNSHARE="$(tool unshare)"; MOUNT="$(tool mount)"; UMOUNT="$(tool umount)"
CC="${CC:-$(command -v cc || command -v gcc || command -v clang)}"
B="$TMP/bpf"; mkdir -p "$B"
if [ -z "$UNSHARE" ] || [ -z "$MOUNT" ] || [ "$(id -u)" != 0 ] || [ -z "$CC" ] \
        || ! "$UNSHARE" -m "$MOUNT" -t bpf bpf "$B" 2>/dev/null; then
    [ "${CI:-}" != true ] || fail "localnet: cannot run here (unshare '$UNSHARE', mount '$MOUNT', compiler '$CC', or no BPF)"
    echo "test_localnet_kernel.sh: skipped (needs root, unshare, a C compiler, BPF)"
    [ "$FAILS" = 0 ]; exit
fi
if [ -z "${IN_MNTNS:-}" ]; then
    export TESTS_DIR IN_MNTNS=1
    # shellcheck disable=SC2086
    "$UNSHARE" -m ${SHELL_CMD:-sh} "$0"; exit
fi
trap '"$UMOUNT" "$B"; rm -rf "$TMP"' EXIT
"$MOUNT" -t bpf bpf "$B"

LN="$TMP/localnet"; BT="$TMP/bpftable"
assert_ok "localnet builds without warnings" "$CC" -O2 -Wall -Wextra -Werror -o "$LN" "$REPO_DIR/src/localnet.c"
if command -v clang >/dev/null 2>&1; then
    assert_ok "localnet builds without warnings: clang" clang -Wall -Wextra -Werror -fsyntax-only "$REPO_DIR/src/localnet.c"
fi
"$CC" -O2 -o "$BT" "$REPO_DIR/tests/stubs/bpftable.c" || fail "bpftable does not build"

# run ARG...: localnet's output in $out ("" is silence), its status in $rc.
run() { out="$("$LN" "$@" 2>&1)"; rc=$?; }
# says STATUS OUTPUT WHAT: what the last run must have ended with.
says() { assert_eq "$3" "$1 $2" "$rc $out"; }
# fill NAME: a table with what the phone's Android gave its own users: root,
# system, radio, bluetooth, wifi, media, clat, dns, dns_tether,
# network_stack, thread_network and shell may reach local networks, some
# others hold other permissions.
fill() {
    "$BT" make "$B/$1" 128
    while read -r _k _w _v; do "$BT" put "$B/$1" "$_k" "$_w" "$_v"; done <<'EOF'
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
EOF
}

run allow 3003 "$B/none";      says 2 "" "no such table (older Android): nothing to do"
run check 3003 "$B/none";      says 2 "" "no such table: check"
run remove 3003 "$B/none";     says 2 "" "no such table: remove"
run allow 3003;                says 2 "" "Android's own place for it: not on this computer"

# Before Android has filled it, at boot.
"$BT" make "$B/new" 128
run allow 3003 "$B/new";       says 4 "" "still empty: not yet"
assert_eq "still empty: and it stays so" "" "$("$BT" list "$B/new")"

fill phone; before="$("$BT" list "$B/phone")"
for u in 1000 1001 1002 1010 1013 1029 1051 1052 1073 1084 2000; do
    run check "$u" "$B/phone"; says 0 "" "the phone's table: uid $u holds the permission"
done
for u in 1027 1041 1047 1053 1067 3003 9999; do
    run check "$u" "$B/phone"; says 1 "" "the phone's table: uid $u does not"
done
assert_eq "looking changed nothing" "$before" "$("$BT" list "$B/phone")"

# 3003 is in block 2 (of 1152 uids each), word 77 (of 9 each), bits 42 to 48.
bit=4398046511104
run allow 3003 "$B/phone";     says 0 "given" "given"
assert_eq "given: that bit, and nothing else" "$before
2 77 $bit" "$("$BT" list "$B/phone")"
run check 3003 "$B/phone";     says 0 "" "given: check says so"
run allow 3003 "$B/phone";     says 0 "" "given already: silence"
run remove 3003 "$B/phone";    says 0 "" "taken back"
assert_eq "taken back: the table as Android made it" "$before" "$("$BT" list "$B/phone")"
run remove 3003 "$B/phone";    says 0 "" "taken back already"

# Others in the same word, and other permissions of its own, stay.
"$BT" put "$B/phone" 2 77 $((bit * 2 + 127)); "$BT" put "$B/phone" 2 5 9
run allow 3003 "$B/phone";     says 0 "given" "beside others: given"
assert_eq "beside others: theirs stay" "$before
2 5 9
2 77 $((bit * 3 + 127))" "$("$BT" list "$B/phone")"
run remove 3003 "$B/phone";    says 0 "" "beside others: taken back"
assert_eq "beside others: theirs still there" "$before
2 5 9
2 77 $((bit * 2 + 127))" "$("$BT" list "$B/phone")"

# A table that is not as we know it: hands off.
unlike() {
    _u="$("$BT" list "$B/$1")"
    run allow 3003 "$B/$1";    assert_eq "$2: refused" 3 "$rc"
    case "$out" in "localnet: "*) pass ;; *) fail "$2: no reason given: '$out'" ;; esac
    run remove 3003 "$B/$1";   assert_eq "$2: remove refused" 3 "$rc"
    assert_eq "$2: untouched" "$_u" "$("$BT" list "$B/$1")"
}
"$BT" make "$B/wide" 144; "$BT" put "$B/wide" 0 0 123
unlike wide "blocks of another size"
"$BT" make "$B/moved" 128; "$BT" put "$B/moved" 0 0 123; "$BT" put "$B/moved" 1 3 257
unlike moved "root's entry alone where it should be"
fill all; for w in 0 1 2 3; do "$BT" put "$B/all" 8 $((86 + w)) 0x7fffffffffffffff; done
unlike all "nobody holds it too"

# Only the phone's own users: never an app, never root or everybody.
for u in 0 10123 4294967295 3003x -1 "" " 3003"; do
    run allow "$u" "$B/phone"; assert_eq "uid '$u': refused" 126 "$rc"
done
run;                           assert_eq "no words: usage" 126 "$rc"
run allow;                     assert_eq "no uid: usage" 126 "$rc"
run give 3003;                 assert_eq "unknown word: usage" 126 "$rc"

done_testing
