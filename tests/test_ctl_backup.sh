#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): backup and restore.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
DL="$TMP/Download"; export UNBOUND_DOWNLOAD="$DL"
mkdir -p "$TMP/bin"
printf '#!/bin/sh\necho "content $*" >> "$STUB_STATE/calls.log"\n' > "$TMP/bin/content"; chmod +x "$TMP/bin/content"
export PATH="$TMP/bin:$PATH"
ctl_fixture

L="$D/lists"
printf '*.ads.example.com\n' > "$STUB_STATE/www/one.txt"
printf '*.track.example.net\n' > "$STUB_STATE/www/two.txt"
name_of() { printf '%s' "$1" | sed -n 's/.*"name":"\([^"]*\)".*/\1/p'; }
# put NAME < text: a file in Download, as an app would leave it.
put() { cat > "$DL/$1"; }
# leftovers: what a save or a restore would leave in run/.
leftovers() { for _f in "$D/run"/backup* "$D/run"/restore.*; do [ ! -e "$_f" ] || echo "${_f##*/}"; done; }
# section NAME FILE: a section's lines.
section() { awk -v s="[$1]" '/^\[/ { on = ($0 == s); next } on' "$2"; }
F1='45.90.28.0@853#abc123.dns.nextdns.io'

# --- saving -------------------------------------------------------------------------
rm -rf "$DL"
assert_contains "save: no Download folder: says so" "Download folder" "$(ctl backup-save 2>&1)"
mkdir -p "$TMP/elsewhere"; ln -s "$TMP/elsewhere" "$DL"
assert_fails "save: Download is a link: refused" ctl backup-save
rm -f "$DL"; mkdir "$DL"

ctl settings-apply RESOLVER=custom "FORWARDERS=$F1,9.9.9.11@853#dns11.quad9.net" CACHE_MIN_TTL=300 HIDE_SNI=1 >/dev/null
ctl set refresh_hours 48
: > "$L/sources.list"; rm -f "$L/local"/*
ctl list-add https://lists.example.org/one.txt "List one" >/dev/null
_two="$(ctl list-add https://lists.example.org/two.txt "List (two)")"; ctl list-enable "$_two" 0
ctl update-lists >/dev/null 2>&1
ctl allow-add good.example.com >/dev/null; ctl block-add bad.example.com >/dev/null; ctl block-add worse.example.com >/dev/null
printf 'com.bank.app\ncom.game.fun\n' > "$L/apps.list"
printf 'server:\n    # my own "option", 100%% mine \\n\n    num-queries-per-thread: 512\n' > "$D/custom.conf"
printf '0.0.0.0 local.example.org\n' > "$L/local/my list.txt"
printf 'x\n' > "$L/local/.hidden"; printf 'odd.example.org\n' > "$L/local/odd;name"
cp -R "$L/local" "$TMP/local.keep"; cp "$D/custom.conf" "$TMP/custom.keep"; cp "$L/sources.list" "$TMP/sources.keep"
ctl redirect off >/dev/null
printf 'PRIVATE_DNS_SAVED=hostname\n' >> "$D/settings.conf"

_m="$(calls_mark)"
out="$(ctl backup-save)"
assert_json "save: json" "$out"
N1="$(name_of "$out")"; B="$DL/$N1"
printf '%s\n' "$N1" | grep -qE '^unbound-dns-backup-[0-9]{8}-[0-9]{6}\.txt$' && pass || fail "save: the file's name: $out"
[ -f "$B" ] && pass || fail "save: the file is there"
assert_eq "save: owned by Android's media user" "1023:1023 660" "$(stat -c '%u:%g %a' "$B" 2>/dev/null)"
assert_contains "save: a local list with an odd name is named" '"skipped":["odd;name"]' "$out"
assert_eq "save: ends with [end]" "[end]" "$(tail -n 1 "$B" 2>/dev/null)"
assert_contains "save: which file this is, for a person" "Settings, Backup" "$(head -n 3 "$B" 2>/dev/null)"
_s="$(section settings "$B")"
for _l in RESOLVER=custom CACHE_MIN_TTL=300 HIDE_SNI=1 REFRESH_HOURS=48 DNSSEC=1 LOG_BLOCKED=0; do
    printf '%s\n' "$_s" | grep -qx "$_l" && pass || fail "save: settings: $_l"
done
grep -qE 'REDIRECT=|PRIVATE_DNS|LAST_UPDATE' "$B" && fail "save: no state of this phone" || pass
assert_eq "save: servers" "$F1
9.9.9.11@853#dns11.quad9.net" "$(section servers "$B")"
assert_eq "save: lists" "1${TAB:=$(printf '\t')}List one${TAB}https://lists.example.org/one.txt
0${TAB}List (two)${TAB}https://lists.example.org/two.txt" "$(section lists "$B")"
assert_eq "save: allowlist" good.example.com "$(section allow "$B")"
assert_eq "save: own blocklist" "bad.example.com worse.example.com" "$(section block "$B" | tr '\n' ' ' | sed 's/ $//')"
assert_eq "save: apps" "com.bank.app com.game.fun" "$(section apps "$B" | tr '\n' ' ' | sed 's/ $//')"
assert_eq "save: custom.conf" "$(cat "$D/custom.conf")" "$(section custom.conf "$B" | base64 -d)"
assert_eq "save: a local list" "0.0.0.0 local.example.org" "$(section 'local-list my list.txt' "$B" | base64 -d)"
wait_for 5 eval 'calls_after "$_m" | grep -q "^content call .*scan_file.*Download/$N1"' && pass || fail "save: Android told of the file"
assert_eq "save: nothing left in run/" "" "$(leftovers)"
# More local lists than a restore takes: the rest are named, not lost silently.
mkdir "$TMP/many"; mv "$L/local"/* "$TMP/many"
_i=100; while [ "$_i" -lt 303 ]; do echo "n$_i.example.org" > "$L/local/l$_i"; _i=$((_i + 1)); done
out="$(ctl backup-save)"
assert_contains "save: more than 200 local lists: the rest named" '"skipped":["l300","l301","l302"]' "$out"
assert_contains "save: 200 local lists can be restored" '"ok":true' "$(ctl backup-show "$(name_of "$out")" | cut -c1-80)"
rm -f "$DL/$(name_of "$out")" "$L/local"/*; mv "$TMP/many"/* "$L/local"

# Twice within a second: two files.
_n2="$(name_of "$(ctl backup-save)")"; _n3="$(name_of "$(ctl backup-save)")"
[ -n "$_n2" ] && [ -n "$_n3" ] && [ "$_n2" != "$_n3" ] && pass || fail "save: twice at once: two files ($_n2, $_n3)"
rm -f "$DL/$_n2" "$DL/$_n3"
# A name that is taken is not written over, nor followed if it is a link.
mkdir -p "$TMP/fixdate"; printf '#!/bin/sh\ncase "$1" in +%%Y*-*) echo 20260102-030405 ;; *) exec /bin/date "$@" ;; esac\n' > "$TMP/fixdate/date"; chmod +x "$TMP/fixdate/date"
echo mine > "$DL/unbound-dns-backup-20260102-030405.txt"
( PATH="$TMP/fixdate:$PATH"; ctl backup-save >/dev/null 2>&1 ) && fail "save: a taken name: fails" || pass
assert_eq "save: a taken name: not written over" mine "$(cat "$DL/unbound-dns-backup-20260102-030405.txt")"
rm -f "$DL/unbound-dns-backup-20260102-030405.txt"; ln -s "$TMP/target" "$DL/unbound-dns-backup-20260102-030405.txt"
( PATH="$TMP/fixdate:$PATH"; ctl backup-save >/dev/null 2>&1 ); [ ! -e "$TMP/target" ] && pass || fail "save: a link: not followed"

# --- listed: plain files with a backup's name, the newest first -----------------------
mkdir "$DL/unbound-dns-backup-folder.txt"; mkfifo "$DL/unbound-dns-backup-pipe.txt"
echo x > "$DL/other.txt"; echo x > "$DL/unbound-dns-backup-bad\"name.txt"
cp "$B" "$DL/unbound-dns-backup-20200101-000000 (1).txt"
out="$(ctl backups)"
assert_json "listed: json" "$out"
assert_eq "listed: which" "$N1|unbound-dns-backup-20200101-000000 (1).txt" \
    "$(printf '%s' "$out" | grep -o '"name":"[^"]*"' | sed 's/"name":"//; s/"$//' | tr '\n' '|' | sed 's/|$//')"
assert_contains "listed: size" "\"size\":$(wc -c < "$B")" "$out"
for _b in unbound-dns-backup-20260102-030405.txt unbound-dns-backup-folder.txt unbound-dns-backup-pipe.txt other.txt ../x "../unbound-dns-backup-a.txt" unbound-dns-backup-none.txt ''; do
    assert_fails "read: refused: '$_b'" timeout 20 sh "$MOD/ctl.sh" backup-show "$_b"
done

# --- shown ----------------------------------------------------------------------------
out="$(ctl backup-show "$N1")"
assert_json "shown: json" "$out"
for _l in '"resolver_label":"Custom servers (encrypted)"' "\"servers\":[\"$F1\",\"9.9.9.11@853#dns11.quad9.net\"]" \
        '"lists":["List one","List (two)"]' '"allow":1' '"block":2' '"apps":2' '"custom":true' '"local":["my list.txt"]' \
        '"module":"v1.26.2-r1"' '"notes":[]'; do
    assert_contains "shown: $_l" "$_l" "$out"
done
ID="$(printf '%s' "$out" | sed -n 's/.*"id":"\([0-9a-f]*\)".*/\1/p')"
assert_eq "shown: its checksum" "$(sha256sum < "$B" | cut -d' ' -f1)" "$ID"

# --- restored onto a phone with other choices --------------------------------------------
UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 eval 'ctl status | grep -q "\"running\":true"' || fail "restore: setup: running"
other_choices() {
    ctl settings-apply RESOLVER=quad9 "FORWARDERS=1.1.1.1#one.one.one.one" CACHE_MIN_TTL=0 HIDE_SNI=0 THREADS=2 BLOCK_ANSWER=null >/dev/null
    ctl set refresh_hours 6
    printf 'aaaaaaaaaaaa\t1\tOld\thttps://old.example.org/old.txt\n' > "$L/sources.list"
    printf 'B old.example.org\n' > "$L/cache/aaaaaaaaaaaa.parsed"; echo status=ok > "$L/cache/aaaaaaaaaaaa.meta"
    rm -f "$L/cache/$(printf %s https://lists.example.org/one.txt | md5sum | cut -c1-12)".*
    echo other.example.com > "$L/allow.list"; echo mine.example.com > "$L/block.list"; echo com.other.app > "$L/apps.list"
    echo '# nothing' > "$D/custom.conf"
    rm -f "$L/local"/* "$L/local"/.hidden; echo 'keep.example.org' > "$L/local/theirs"
    ctl rebuild >/dev/null
}
other_choices
# state: everything a restore changes, for comparing.
state() {
    grep -vE '^(LAST_|REDIRECT|PRIVATE)' "$D/settings.conf" | LC_ALL=C sort
    cat "$D/forwarders.list" "$L/sources.list" "$L/allow.list" "$L/block.list" "$L/apps.list" "$D/custom.conf"
    for _f in "$L/local"/*; do echo "== ${_f##*/}"; cat "$_f"; done
    cat "$D/blocklist.conf"
}
state > "$TMP/before"
echo x > "$TMP/x"; cp "$B" "$TMP/b.keep"; sed 's/^good\./evil./' "$TMP/b.keep" > "$B"
assert_contains "restore: swapped after the preview: refused" "changed since" "$(ctl backup-restore "$N1" "$ID" 2>&1)"
state | cmp -s - "$TMP/before" && pass || fail "restore: swapped: nothing changed"
cat "$TMP/b.keep" > "$B"
# The server of a list to download does not answer meanwhile: neither the
# command nor whoever reads its output (the WebUI) may wait for that.
touch "$STUB_STATE/curl.hold"; _t0="$(date +%s)"
assert_eq "restore: applied" '{"ok":true,"applied":true}' "$(ctl backup-restore "$N1" "$ID")"
[ $(( $(date +%s) - _t0 )) -lt 30 ] && pass || fail "restore: done before the lists are downloaded ($(( $(date +%s) - _t0 )) s)"
rm -f "$STUB_STATE/curl.hold"
assert_eq "restore: settings, only what is not a default" "CACHE_MIN_TTL=300
HIDE_SNI=1
REFRESH_HOURS=48
RESOLVER=custom" "$(grep -vE '^(LAST_|REDIRECT|PRIVATE)' "$D/settings.conf" | LC_ALL=C sort)"
grep -qx REDIRECT=0 "$D/settings.conf" && grep -qx PRIVATE_DNS_SAVED=hostname "$D/settings.conf" && pass || fail "restore: this phone's state stays: $(cat "$D/settings.conf")"
assert_eq "restore: servers" "$F1
9.9.9.11@853#dns11.quad9.net" "$(cat "$D/forwarders.list")"
assert_contains "restore: options.conf follows" "abc123.dns.nextdns.io" "$(cat "$D/options.conf")"
cmp -s "$L/sources.list" "$TMP/sources.keep" && pass || fail "restore: lists: $(cat "$L/sources.list")"
assert_eq "restore: allowlist" good.example.com "$(cat "$L/allow.list")"
assert_eq "restore: own blocklist" "bad.example.com worse.example.com " "$(tr '\n' ' ' < "$L/block.list")"
assert_eq "restore: apps" "com.bank.app com.game.fun " "$(tr '\n' ' ' < "$L/apps.list")"
cmp -s "$D/custom.conf" "$TMP/custom.keep" && pass || fail "restore: custom.conf"
assert_eq "restore: custom.conf's rights" "0:3003 640" "$(stat -c '%u:%g %a' "$D/custom.conf")"
assert_eq "restore: local lists" "my list.txt" "$(ls "$L/local")"
assert_contains "restore: local list blocks" '"local.example.org." always_nxdomain' "$(cat "$D/blocklist.conf")"
assert_contains "restore: own blocklist blocks" '"bad.example.com." always_nxdomain' "$(cat "$D/blocklist.conf")"
wait_for 20 grep -q '"ads.example.com."' "$D/blocklist.conf" && pass || fail "restore: a list the phone had no copy of is downloaded"
[ ! -e "$L/cache/aaaaaaaaaaaa.parsed" ] && [ ! -e "$L/cache/aaaaaaaaaaaa.meta" ] && pass || fail "restore: the old list's copy removed"
assert_eq "restore: nothing left in run/" "" "$(leftovers)"
wait_for 15 eval '! ctl status | grep -q "\"updating\":true"'

# --- rolled back whole when Unbound refuses it ---------------------------------------------
other_choices; state > "$TMP/before"
{ sed '/^\[custom.conf\]/,$d' "$B"; echo '[custom.conf]'; echo BROKEN | base64; echo '[end]'; } > "$DL/unbound-dns-backup-broken.txt"
out="$(ctl backup-restore unbound-dns-backup-broken.txt 2>&1)"
assert_contains "restore: refused by Unbound: says so" '"ok":false' "$out"
state > "$TMP/after"; cmp -s "$TMP/before" "$TMP/after" && pass || fail "restore: refused by Unbound: everything back: $(diff "$TMP/before" "$TMP/after" | head -n 12)"
[ -e "$L/cache/aaaaaaaaaaaa.parsed" ] && pass || fail "restore: refused by Unbound: the old list's copy kept"
wait_for 15 eval 'ctl status | grep -q "\"running\":true"' && pass || fail "restore: refused by Unbound: running again"

# --- a list update holds the lists: given up, nothing changed ----------------------------------
lock_holder update
assert_contains "restore: while a list update runs: says so" "update is running" "$(export UNBOUND_UPDATE_WAIT=2; ctl backup-restore "$N1" 2>&1)"
release_holder update
state | cmp -s - "$TMP/before" && pass || fail "restore: while a list update runs: nothing changed"
ctl stop >/dev/null; wait_for 10 daemon_gone

# --- what is not valid is left out, and said ---------------------------------------------------
{
    printf '\357\273\277# edited by hand on a PC\r\n\r\n'
    printf 'unbound-dns-backup 1\r\nsaved=1798040000\r\nmodule=v9"x\r\n'
    printf '[settings]\r\nRESOLVER=quad9\r\nCACHE_SIZE=huge\r\nNEW_THING=1\r\nREDIRECT=0\r\nLAST_UPDATE=5\r\nTHREADS=2\r\nREFRESH_HOURS=999\r\nCACHE_MIN_TTL=3000\r\nCACHE_MAX_TTL=600\r\n$(reboot)\r\n'
    printf '[servers]\r\n9.9.9.9#dns.quad9.net\r\nnot a server\r\n1.1.1.1"\\n#x\r\n'
    printf '[lists]\r\n1\tFine\thttps://lists.example.org/one.txt\r\n1\tFine again\thttps://lists.example.org/one.txt\r\n1\tPlain\thttp://lists.example.org/x.txt\r\n5\tBad\thttps://lists.example.org/y.txt\r\n1\tQuo"te\thttps://lists.example.org/z.txt\r\n'
    printf '[allow]\r\nGood.Example.com\r\n*.sub.example.org\r\nno good\r\n||abp.example.com^\r\n[block]\r\n"; reboot\r\nbad.example.com\r\nbad.example.com\r\n'
    printf '[apps]\r\ncom.bank.app\r\n../../etc\r\n[from the future]\r\nx\r\n'
    printf '[custom.conf]\r\n%s\r\n' "$(printf 'server:\n  chroot: ""\n' | base64)"
    printf '[local-list ../evil]\r\n%s\r\n[local-list fine]\r\n%s\r\n[local-list torn]\r\n%s\r\n[end]\r\n\r\n' "$(echo a.example.org | base64)" "$(echo b.example.org | base64)" 'a%%%'
} | put unbound-dns-backup-edited.txt
out="$(ctl backup-show unbound-dns-backup-edited.txt)"
assert_json "edited: json" "$out"
for _l in '"resolver_label":"Quad9 (encrypted)"' '"servers":["9.9.9.9#dns.quad9.net"]' '"lists":["Fine"]' '"allow":2' '"block":1' '"apps":1' \
        '"custom":false' '"local":["fine"]' '"saved":1798040000' '"module":""' \
        'CACHE_SIZE' 'NEW_THING' 'REFRESH_HOURS' '2 servers' '3 lists' '2 entries of the allowlist' '1 entry of your blocklist' '1 app' \
        'chroot' 'local list' 'from the future' 'CACHE_MIN_TTL'; do
    assert_contains "edited: $_l" "$_l" "$out"
done
assert_eq "edited: restored; used at the next start" '{"ok":true,"applied":false}' "$(ctl backup-restore unbound-dns-backup-edited.txt)"
assert_eq "edited: settings" "RESOLVER=quad9
THREADS=2" "$(grep -vE '^(LAST_|REDIRECT|PRIVATE)' "$D/settings.conf" | LC_ALL=C sort)"
grep -qx LAST_UPDATE=5 "$D/settings.conf" && fail "edited: LAST_UPDATE from the file" || pass
assert_eq "edited: allowlist" "good.example.com sub.example.org " "$(tr '\n' ' ' < "$L/allow.list")"
assert_eq "edited: apps" com.bank.app "$(cat "$L/apps.list")"
assert_eq "edited: local lists" fine "$(ls -A "$L/local")"
[ ! -e "$L/evil" ] && [ ! -e "$D/run/evil" ] && pass || fail "edited: nothing outside lists/local"
cmp -s "$D/custom.conf" "$MOD/conf/custom.conf" && pass || fail "edited: custom.conf left out: the module's own"

# --- refused whole ------------------------------------------------------------------------------
# refused WHAT WORDS < file
refused() {
    put unbound-dns-backup-no.txt
    assert_contains "refused: $1" "$2" "$(ctl backup-show unbound-dns-backup-no.txt 2>&1)"
}
sed '$d' "$TMP/b.keep" | refused "cut short" "cut short"
echo hello | refused "not a backup" "not a backup"
: | refused "empty" "not a backup"
sed 's/^unbound-dns-backup 1$/unbound-dns-backup 2/' "$TMP/b.keep" | refused "a newer kind" "newer version"
printf 'unbound-dns-backup 1\n[settings]\nRESOLVER=custom\n[servers]\nnope\n[end]\n' | refused "custom servers without one" "server"
dd if=/dev/zero of="$DL/unbound-dns-backup-no.txt" bs=1048576 seek=64 count=1 2>/dev/null
assert_contains "refused: too big" "could not be read" "$(ctl backup-show unbound-dns-backup-no.txt 2>&1)"
assert_eq "refused: nothing left in run/" "" "$(leftovers)"

done_testing
