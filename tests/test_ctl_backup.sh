#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): backup and restore.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
DOWNLOADS="$TMP/Download"; export UNBOUND_DOWNLOAD="$DOWNLOADS"
mkdir -p "$TMP/bin"
printf '#!/bin/sh\necho "content $*" >> "$STUB_STATE/calls.log"\n' > "$TMP/bin/content"; chmod +x "$TMP/bin/content"
export PATH="$TMP/bin:$PATH"
ctl_fixture

LISTS="$DATA/lists"
printf '*.ads.example.com\n' > "$STUB_STATE/www/one.txt"
printf '*.track.example.net\n' > "$STUB_STATE/www/two.txt"
name_of() { printf '%s' "$1" | sed -n 's/.*"name":"\([^"]*\)".*/\1/p'; }
# put NAME < text: a file in Download, as an app would leave it.
put() { cat > "$DOWNLOADS/$1"; }
# leftovers: what a save or a restore would leave in run/.
leftovers() { for _f in "$DATA/run"/backup* "$DATA/run"/restore.*; do [ ! -e "$_f" ] || echo "${_f##*/}"; done; }
# section NAME FILE: a section's lines.
section() { awk -v s="[$1]" '/^\[/ { on = ($0 == s); next } on' "$2"; }
F1='45.90.28.0@853#abc123.dns.nextdns.io'

# --- saving -------------------------------------------------------------------------
rm -rf "$DOWNLOADS"
assert_contains "save: no Download folder: says so" "Download folder" "$(ctl backup-save 2>&1)"
mkdir -p "$TMP/elsewhere"; ln -s "$TMP/elsewhere" "$DOWNLOADS"
assert_fails "save: Download is a link: refused" ctl backup-save
rm -f "$DOWNLOADS"; mkdir "$DOWNLOADS"

ctl settings-apply RESOLVER=custom "FORWARDERS=$F1,9.9.9.11@853#dns11.quad9.net" CACHE_MIN_TTL=300 HIDE_SNI=1 HOTSPOT=0 REBIND_ALLOW=nas.example.com,plex.direct >/dev/null
ctl set refresh_hours 48
: > "$LISTS/sources.list"; rm -f "$LISTS/local"/*
_one="$(ctl list-add https://lists.example.org/one.txt "List one")"
ctl list-mirror-add "$_one" https://mirror.example.org/one.txt; ctl list-mirror-add "$_one" https://again.example.org/one.txt
_two="$(ctl list-add https://lists.example.org/two.txt "List (two)")"; ctl list-enable "$_two" 0
ctl update-lists >/dev/null 2>&1
ctl allow-add good.example.com >/dev/null; ctl block-add bad.example.com >/dev/null; ctl block-add worse.example.com >/dev/null
printf 'com.bank.app\ncom.game.fun\n' > "$LISTS/apps.list"
printf 'server:\n    # my own "option", 100%% mine \\n\n    num-queries-per-thread: 512\n' > "$DATA/custom.conf"
printf '0.0.0.0 local.example.org\n' > "$LISTS/local/my list.txt"
printf 'x\n' > "$LISTS/local/.hidden"; printf 'odd.example.org\n' > "$LISTS/local/odd;name"
cp -R "$LISTS/local" "$TMP/local.keep"; cp "$DATA/custom.conf" "$TMP/custom.keep"; cp "$LISTS/sources.list" "$TMP/sources.keep"; cp "$LISTS/mirrors.list" "$TMP/mirrors.keep"
ctl redirect off >/dev/null
: > "$STUB_STATE/device_config.fail"      # else the supervisor sees to LOGIN_TAB_OFF
printf 'PRIVATE_DNS_SAVED=hostname\nLOGIN_TAB_OFF=1\n' >> "$DATA/settings.conf"

mark="$(calls_mark)"
out="$(ctl backup-save)"
assert_json "save: json" "$out"
BACKUP_NAME="$(name_of "$out")"; BACKUP="$DOWNLOADS/$BACKUP_NAME"
printf '%s\n' "$BACKUP_NAME" | grep -qE '^unbound-dns-backup-[0-9]{8}-[0-9]{6}\.txt$' && pass || fail "save: the file's name: $out"
[ -f "$BACKUP" ] && pass || fail "save: the file is there"
assert_eq "save: owned by Android's media user" "1023:1023 660" "$(stat -c '%u:%g %a' "$BACKUP" 2>/dev/null)"
assert_contains "save: a local list with an odd name is named" '"skipped":["odd;name"]' "$out"
assert_eq "save: ends with [end]" "[end]" "$(tail -n 1 "$BACKUP" 2>/dev/null)"
assert_contains "save: which file this is, for a person" "Settings, Backup" "$(head -n 3 "$BACKUP" 2>/dev/null)"
settings="$(section settings "$BACKUP")"
for expected in RESOLVER=custom CACHE_MIN_TTL=300 HIDE_SNI=1 REFRESH_HOURS=48 DNSSEC=1 LOG_BLOCKED=0 HOTSPOT=0 REBIND_ALLOW=nas.example.com,plex.direct; do
    printf '%s\n' "$settings" | grep -qx "$expected" && pass || fail "save: settings: $expected"
done
grep -qE 'REDIRECT=|PRIVATE_DNS|LAST_UPDATE|LOGIN_TAB' "$BACKUP" && fail "save: no state of this phone" || pass
assert_eq "save: servers" "$F1
9.9.9.11@853#dns11.quad9.net" "$(section servers "$BACKUP")"
assert_eq "save: lists" "1${TAB:=$(printf '\t')}List one${TAB}https://lists.example.org/one.txt
0${TAB}List (two)${TAB}https://lists.example.org/two.txt" "$(section lists "$BACKUP")"
assert_eq "save: the lists' mirrors, by the lists' addresses" "https://lists.example.org/one.txt${TAB}https://mirror.example.org/one.txt
https://lists.example.org/one.txt${TAB}https://again.example.org/one.txt" "$(section mirrors "$BACKUP")"
assert_eq "save: allowlist" good.example.com "$(section allow "$BACKUP")"
assert_eq "save: own blocklist" "bad.example.com worse.example.com" "$(section block "$BACKUP" | tr '\n' ' ' | sed 's/ $//')"
assert_eq "save: apps" "com.bank.app com.game.fun" "$(section apps "$BACKUP" | tr '\n' ' ' | sed 's/ $//')"
assert_eq "save: custom.conf" "$(cat "$DATA/custom.conf")" "$(section custom.conf "$BACKUP" | base64 -d)"
assert_eq "save: a local list" "0.0.0.0 local.example.org" "$(section 'local-list my list.txt' "$BACKUP" | base64 -d)"
wait_for 5 eval 'calls_after "$mark" | grep -q "^content call .*scan_file.*Download/$BACKUP_NAME"' && pass || fail "save: Android told of the file"
assert_eq "save: nothing left in run/" "" "$(leftovers)"
# More local lists than a restore takes: the rest are named, not lost silently.
mkdir "$TMP/many"; mv "$LISTS/local"/* "$TMP/many"
number=100; while [ "$number" -lt 303 ]; do echo "n$number.example.org" > "$LISTS/local/l$number"; number=$((number + 1)); done
out="$(ctl backup-save)"
assert_contains "save: more than 200 local lists: the rest named" '"skipped":["l300","l301","l302"]' "$out"
assert_contains "save: 200 local lists can be restored" '"ok":true' "$(ctl backup-show "$(name_of "$out")" | cut -c1-80)"
rm -f "$DOWNLOADS/$(name_of "$out")" "$LISTS/local"/*; mv "$TMP/many"/* "$LISTS/local"

# Twice within a second: two files.
_n2="$(name_of "$(ctl backup-save)")"; _n3="$(name_of "$(ctl backup-save)")"
[ -n "$_n2" ] && [ -n "$_n3" ] && [ "$_n2" != "$_n3" ] && pass || fail "save: twice at once: two files ($_n2, $_n3)"
rm -f "$DOWNLOADS/$_n2" "$DOWNLOADS/$_n3"
# A name that is taken is not written over, nor followed if it is a link. Every
# name of the next 20 seconds is: a standalone BusyBox runs its own date, so
# the clock cannot be faked.
next_names() {
    number="$(date +%s)"; last=$((number + 20))
    while [ "$number" -le "$last" ]; do echo "unbound-dns-backup-$(date -d "@$number" +%Y%m%d-%H%M%S).txt"; number=$((number + 1)); done
}
next_names > "$TMP/taken"
while IFS= read -r _t; do echo mine > "$DOWNLOADS/$_t"; done < "$TMP/taken"
assert_fails "save: a taken name: fails" ctl backup-save
assert_eq "save: a taken name: not written over" "" "$(while IFS= read -r _t; do grep -qx mine "$DOWNLOADS/$_t" || echo "$_t"; done < "$TMP/taken")"
while IFS= read -r _t; do rm -f "$DOWNLOADS/$_t"; done < "$TMP/taken"
next_names > "$TMP/taken"
while IFS= read -r _t; do ln -s "$TMP/target" "$DOWNLOADS/$_t"; done < "$TMP/taken"
assert_fails "save: a link: fails" ctl backup-save
[ ! -e "$TMP/target" ] && pass || fail "save: a link: not followed"
while IFS= read -r _t; do rm -f "$DOWNLOADS/$_t"; done < "$TMP/taken"
ln -s "$BACKUP" "$DOWNLOADS/unbound-dns-backup-20260102-030405.txt"

# --- listed: plain files with a backup's name, the newest first -----------------------
mkdir "$DOWNLOADS/unbound-dns-backup-folder.txt"; mkfifo "$DOWNLOADS/unbound-dns-backup-pipe.txt"
echo x > "$DOWNLOADS/other.txt"; echo x > "$DOWNLOADS/unbound-dns-backup-bad\"name.txt"
cp "$BACKUP" "$DOWNLOADS/unbound-dns-backup-20200101-000000 (1).txt"
out="$(ctl backups)"
assert_json "listed: json" "$out"
assert_eq "listed: which" "$BACKUP_NAME|unbound-dns-backup-20200101-000000 (1).txt" \
    "$(printf '%s' "$out" | grep -o '"name":"[^"]*"' | sed 's/"name":"//; s/"$//' | tr '\n' '|' | sed 's/|$//')"
assert_contains "listed: size" "\"size\":$(wc -c < "$BACKUP")" "$out"
for _b in unbound-dns-backup-20260102-030405.txt unbound-dns-backup-folder.txt unbound-dns-backup-pipe.txt other.txt ../x "../unbound-dns-backup-a.txt" unbound-dns-backup-none.txt ''; do
    assert_fails "read: refused: '$_b'" timeout 20 sh "$MOD/ctl.sh" backup-show "$_b"
done

# --- shown ----------------------------------------------------------------------------
out="$(ctl backup-show "$BACKUP_NAME")"
assert_json "shown: json" "$out"
for expected in '"resolver_label":"Custom servers (encrypted)"' "\"servers\":[\"$F1\",\"9.9.9.11@853#dns11.quad9.net\"]" \
        '"lists":["List one","List (two)"]' '"allow":1' '"block":2' '"apps":2' '"custom":true' '"local":["my list.txt"]' \
        '"module":"v1.26.2-r1"' '"notes":[]'; do
    assert_contains "shown: $expected" "$expected" "$out"
done
backup_id="$(printf '%s' "$out" | sed -n 's/.*"id":"\([0-9a-f]*\)".*/\1/p')"
assert_eq "shown: its checksum" "$(sha256sum < "$BACKUP" | cut -d' ' -f1)" "$backup_id"

# --- restored onto a phone with other choices --------------------------------------------
UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 eval 'ctl status | grep -q "\"running\":true"' || fail "restore: setup: running"
other_choices() {
    ctl settings-apply RESOLVER=quad9 "FORWARDERS=1.1.1.1#one.one.one.one" CACHE_MIN_TTL=0 HIDE_SNI=0 THREADS=2 BLOCK_ANSWER=null REBIND_ALLOW= >/dev/null
    ctl set refresh_hours 6
    printf 'aaaaaaaaaaaa\t1\tOld\thttps://old.example.org/old.txt\n' > "$LISTS/sources.list"
    printf 'aaaaaaaaaaaa\thttps://else.example.org/old.txt\n' > "$LISTS/mirrors.list"
    printf 'B old.example.org\n' > "$LISTS/cache/aaaaaaaaaaaa.parsed"; echo status=ok > "$LISTS/cache/aaaaaaaaaaaa.meta"
    rm -f "$LISTS/cache/$(printf %s https://lists.example.org/one.txt | md5sum | cut -c1-12)".*
    echo other.example.com > "$LISTS/allow.list"; echo mine.example.com > "$LISTS/block.list"; echo com.other.app > "$LISTS/apps.list"
    echo '# nothing' > "$DATA/custom.conf"
    rm -f "$LISTS/local"/* "$LISTS/local"/.hidden; echo 'keep.example.org' > "$LISTS/local/theirs"
    ctl rebuild >/dev/null
}
other_choices
# state: everything a restore changes, for comparing.
state() {
    grep -vE '^(LAST_|REDIRECT|PRIVATE|LOGIN_TAB)' "$DATA/settings.conf" | LC_ALL=C sort
    cat "$DATA/forwarders.list" "$LISTS/sources.list" "$LISTS/mirrors.list" "$LISTS/allow.list" "$LISTS/block.list" "$LISTS/apps.list" "$DATA/custom.conf"
    for _f in "$LISTS/local"/*; do echo "== ${_f##*/}"; cat "$_f"; done
    cat "$DATA/blocklist.conf"
}
state > "$TMP/before"
echo x > "$TMP/x"; cp "$BACKUP" "$TMP/b.keep"; sed 's/^good\./evil./' "$TMP/b.keep" > "$BACKUP"
assert_contains "restore: swapped after the preview: refused" "changed since" "$(ctl backup-restore "$BACKUP_NAME" "$backup_id" 2>&1)"
state | cmp -s - "$TMP/before" && pass || fail "restore: swapped: nothing changed"
cat "$TMP/b.keep" > "$BACKUP"
# The server of a list to download does not answer meanwhile: neither the
# command nor whoever reads its output (the WebUI) may wait for that.
touch "$STUB_STATE/curl.hold"; _t0="$(date +%s)"
assert_eq "restore: applied" '{"ok":true,"applied":true}' "$(ctl backup-restore "$BACKUP_NAME" "$backup_id")"
[ $(( $(date +%s) - _t0 )) -lt 30 ] && pass || fail "restore: done before the lists are downloaded ($(( $(date +%s) - _t0 )) s)"
rm -f "$STUB_STATE/curl.hold"
assert_eq "restore: settings, only what is not a default" "CACHE_MIN_TTL=300
HIDE_SNI=1
HOTSPOT=0
REBIND_ALLOW=nas.example.com,plex.direct
REFRESH_HOURS=48
RESOLVER=custom" "$(grep -vE '^(LAST_|REDIRECT|PRIVATE|LOGIN_TAB)' "$DATA/settings.conf" | LC_ALL=C sort)"
grep -qx REDIRECT=0 "$DATA/settings.conf" && grep -qx PRIVATE_DNS_SAVED=hostname "$DATA/settings.conf" && grep -qx LOGIN_TAB_OFF=1 "$DATA/settings.conf" && pass || fail "restore: this phone's state stays: $(cat "$DATA/settings.conf")"
assert_eq "restore: servers" "$F1
9.9.9.11@853#dns11.quad9.net" "$(cat "$DATA/forwarders.list")"
assert_contains "restore: options.conf follows" "abc123.dns.nextdns.io" "$(cat "$DATA/options.conf")"
cmp -s "$LISTS/sources.list" "$TMP/sources.keep" && pass || fail "restore: lists: $(cat "$LISTS/sources.list")"
cmp -s "$LISTS/mirrors.list" "$TMP/mirrors.keep" && pass || fail "restore: their mirrors: $(cat "$LISTS/mirrors.list")"
assert_eq "restore: allowlist" good.example.com "$(cat "$LISTS/allow.list")"
assert_eq "restore: own blocklist" "bad.example.com worse.example.com " "$(tr '\n' ' ' < "$LISTS/block.list")"
assert_eq "restore: apps" "com.bank.app com.game.fun " "$(tr '\n' ' ' < "$LISTS/apps.list")"
cmp -s "$DATA/custom.conf" "$TMP/custom.keep" && pass || fail "restore: custom.conf"
assert_eq "restore: custom.conf's rights" "0:3003 640" "$(stat -c '%u:%g %a' "$DATA/custom.conf")"
assert_eq "restore: local lists" "my list.txt" "$(ls "$LISTS/local")"
assert_contains "restore: local list blocks" '"local.example.org." always_nxdomain' "$(cat "$DATA/blocklist.conf")"
assert_contains "restore: own blocklist blocks" '"bad.example.com." always_nxdomain' "$(cat "$DATA/blocklist.conf")"
wait_for 20 grep -q '"ads.example.com."' "$DATA/blocklist.conf" && pass || fail "restore: a list the phone had no copy of is downloaded"
[ ! -e "$LISTS/cache/aaaaaaaaaaaa.parsed" ] && [ ! -e "$LISTS/cache/aaaaaaaaaaaa.meta" ] && pass || fail "restore: the old list's copy removed"
assert_eq "restore: nothing left in run/" "" "$(leftovers)"
wait_for 15 eval '! ctl status | grep -q "\"updating\":true"'

# --- rolled back whole when Unbound refuses it ---------------------------------------------
other_choices; state > "$TMP/before"
{ sed '/^\[custom.conf\]/,$d' "$BACKUP"; echo '[custom.conf]'; echo BROKEN | base64; echo '[end]'; } > "$DOWNLOADS/unbound-dns-backup-broken.txt"
out="$(ctl backup-restore unbound-dns-backup-broken.txt 2>&1)"
assert_contains "restore: refused by Unbound: says so" '"ok":false' "$out"
state > "$TMP/after"; cmp -s "$TMP/before" "$TMP/after" && pass || fail "restore: refused by Unbound: everything back: $(diff "$TMP/before" "$TMP/after" | head -n 12)"
[ -e "$LISTS/cache/aaaaaaaaaaaa.parsed" ] && pass || fail "restore: refused by Unbound: the old list's copy kept"
wait_for 15 eval 'ctl status | grep -q "\"running\":true"' && pass || fail "restore: refused by Unbound: running again"

# --- a list update holds the lists: given up, nothing changed ----------------------------------
lock_holder update
assert_contains "restore: while a list update runs: says so" "update is running" "$(export UNBOUND_UPDATE_WAIT=2; ctl backup-restore "$BACKUP_NAME" 2>&1)"
release_holder update
state | cmp -s - "$TMP/before" && pass || fail "restore: while a list update runs: nothing changed"
ctl stop >/dev/null; wait_for 10 daemon_gone

# --- what is not valid is left out, and said ---------------------------------------------------
{
    printf '\357\273\277# edited by hand on a PC\r\n\r\n'
    printf 'unbound-dns-backup 1\r\nsaved=1798040000\r\nmodule=v9"x\r\n'
    printf '[settings]\r\nRESOLVER=quad9\r\nCACHE_SIZE=huge\r\nNEW_THING=1\r\nREDIRECT=0\r\nLAST_UPDATE=5\r\nTHREADS=2\r\nREFRESH_HOURS=999\r\nCACHE_MIN_TTL=3000\r\nCACHE_MAX_TTL=600\r\nREBIND_ALLOW=a".example.com\r\n$(reboot)\r\n'
    printf '[servers]\r\n9.9.9.9#dns.quad9.net\r\nnot a server\r\n1.1.1.1"\\n#x\r\n'
    printf '[lists]\r\n1\tFine\thttps://lists.example.org/one.txt\r\n1\tFine again\thttps://lists.example.org/one.txt\r\n1\tPlain\thttp://lists.example.org/x.txt\r\n5\tBad\thttps://lists.example.org/y.txt\r\n1\tQuo"te\thttps://lists.example.org/z.txt\r\n'
    printf '[mirrors]\r\nhttps://lists.example.org/one.txt\thttps://m.example.org/one.txt\r\nhttps://lists.example.org/one.txt\thttps://m.example.org/one.txt\r\n'
    printf 'https://lists.example.org/one.txt\thttp://m.example.org/one.txt\r\nhttps://no.example.org/x.txt\thttps://m.example.org/x.txt\r\nodd\r\n'
    printf '[allow]\r\nGood.Example.com\r\n*.sub.example.org\r\nno good\r\n||abp.example.com^\r\n[block]\r\n"; reboot\r\nbad.example.com\r\nbad.example.com\r\n'
    printf '[apps]\r\ncom.bank.app\r\n../../etc\r\n[from the future]\r\nx\r\n'
    printf '[custom.conf]\r\n%s\r\n' "$(printf 'server:\n  chroot: ""\n' | base64)"
    printf '[local-list ../evil]\r\n%s\r\n[local-list fine]\r\n%s\r\n[local-list torn]\r\n%s\r\n[end]\r\n\r\n' "$(echo a.example.org | base64)" "$(echo b.example.org | base64)" 'a%%%'
} | put unbound-dns-backup-edited.txt
out="$(ctl backup-show unbound-dns-backup-edited.txt)"
assert_json "edited: json" "$out"
for expected in '"resolver_label":"Quad9 (encrypted)"' '"servers":["9.9.9.9#dns.quad9.net"]' '"lists":["Fine"]' '"allow":2' '"block":1' '"apps":1' \
        '"custom":false' '"local":["fine"]' '"saved":1798040000' '"module":""' \
        'CACHE_SIZE' 'NEW_THING' 'REFRESH_HOURS' '2 servers' '3 lists' '3 mirrors of lists' '2 entries of the allowlist' '1 entry of your blocklist' '1 app' \
        'chroot' 'local list' 'from the future' 'CACHE_MIN_TTL' 'REBIND_ALLOW'; do
    assert_contains "edited: $expected" "$expected" "$out"
done
assert_eq "edited: restored; used at the next start" '{"ok":true,"applied":false}' "$(ctl backup-restore unbound-dns-backup-edited.txt)"
assert_eq "edited: settings" "RESOLVER=quad9
THREADS=2" "$(grep -vE '^(LAST_|REDIRECT|PRIVATE|LOGIN_TAB)' "$DATA/settings.conf" | LC_ALL=C sort)"
grep -qx LAST_UPDATE=5 "$DATA/settings.conf" && fail "edited: LAST_UPDATE from the file" || pass
assert_eq "edited: mirrors: once, and only of a list that is there" "$(printf %s https://lists.example.org/one.txt | md5sum | cut -c1-12)${TAB}https://m.example.org/one.txt" \
    "$(cat "$LISTS/mirrors.list")"
assert_eq "edited: allowlist" "good.example.com sub.example.org " "$(tr '\n' ' ' < "$LISTS/allow.list")"
assert_eq "edited: apps" com.bank.app "$(cat "$LISTS/apps.list")"
assert_eq "edited: local lists" fine "$(ls -A "$LISTS/local")"
[ ! -e "$LISTS/evil" ] && [ ! -e "$DATA/run/evil" ] && pass || fail "edited: nothing outside lists/local"
cmp -s "$DATA/custom.conf" "$MOD/conf/custom.conf" && pass || fail "edited: custom.conf left out: the module's own"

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
{ printf 'unbound-dns-backup 1\n[allow]\n'; head -c 9000 /dev/zero | tr '\0' a; printf '\n[end]\n'; } | refused "a line no backup has (awk would take it whole into memory)" "not a backup"
dd if=/dev/zero of="$DOWNLOADS/unbound-dns-backup-no.txt" bs=1048576 seek=64 count=1 2>/dev/null
assert_contains "refused: too big" "could not be read" "$(ctl backup-show unbound-dns-backup-no.txt 2>&1)"
assert_eq "refused: nothing left in run/" "" "$(leftovers)"

# --- numbers written so that a shell reads them in base 8 ------------------------------------------
printf 'unbound-dns-backup 1\nsaved=0179\n[settings]\nREFRESH_HOURS=08\nCACHE_MIN_TTL=0100\nTHREADS=02\n[end]\n' | put unbound-dns-backup-oct.txt
out="$(ctl backup-show unbound-dns-backup-oct.txt)"
assert_json "leading zeros: json" "$out"
for expected in REFRESH_HOURS CACHE_MIN_TTL THREADS; do assert_contains "leading zeros: $expected left out" "$expected: its value is not valid" "$out"; done
assert_fails "leading zeros: refresh_hours" ctl set refresh_hours 08
_keep="$(cat "$DATA/settings.conf")"
printf 'REFRESH_HOURS=08\n' >> "$DATA/settings.conf"      # as an earlier version took it
assert_json "leading zeros: status all the same" "$(ctl status)"
ctl start >/dev/null 2>&1; wait_for 10 eval 'ctl status | grep -q "\"running\":true"'; sleep 3
assert_eq "leading zeros: the supervisor lives" 1 "$(supervisors)"
ctl stop >/dev/null; wait_for 10 daemon_gone
printf '%s\n' "$_keep" > "$DATA/settings.conf"

# --- what else is shown and saved ---------------------------------------------------------------
{ printf 'unbound-dns-backup 1\n[custom.conf]\n'; printf 'server:\n  # mine\n  num-threads: 2\n\n  identity: "<b>"\n' | base64; echo '[end]'; } | put unbound-dns-backup-cust.txt
assert_contains "shown: custom.conf's own lines" '"custom_lines":["server:","num-threads: 2","identity: \"<b>\""]' "$(ctl backup-show unbound-dns-backup-cust.txt)"
# Lists edited by hand: no newline at the end, a line like a section's name.
cp "$LISTS/allow.list" "$TMP/allow.keep"; cp "$LISTS/block.list" "$TMP/block.keep"
printf 'one.example.com\n[end]\ntwo.example.com' > "$LISTS/allow.list"; printf 'bad.example.com' > "$LISTS/block.list"
N3="$(name_of "$(ctl backup-save)")"
out="$(ctl backup-show "$N3")"
assert_contains "saved: no newline at the end: allowlist" '"allow":2' "$out"
assert_contains "saved: no newline at the end: blocklist" '"block":1' "$out"
cp "$TMP/allow.keep" "$LISTS/allow.list"; cp "$TMP/block.keep" "$LISTS/block.list"
: > "$TMP/cg/v2/cgroup.procs"; ctl backup-restore "$N3" >/dev/null
[ -s "$TMP/cg/v2/cgroup.procs" ] && pass || fail "restore: out of the manager app's cgroups, which Android freezes with it"

# --- hardly any room left ---------------------------------------------------------------------
# On a small filesystem of its own, with less and less room: a restore is
# whole, or it says no and nothing has changed. The same for a save.
SMALL="$TMP/small"; mkdir "$SMALL"
if mount -t tmpfs -o size=8m none "$SMALL" 2>/dev/null; then
    awk 'BEGIN { for (i = 0; i < 20000; i++) print "allowed" i ".example.org" > "'"$TMP"'/a1"; for (i = 0; i < 20000; i++) print "blocked" i ".example.org" > "'"$TMP"'/b1" }'
    LC_ALL=C sort "$TMP/a1" > "$LISTS/allow.list"; LC_ALL=C sort "$TMP/b1" > "$LISTS/block.list"
    printf 'com.bank.app\n' > "$LISTS/apps.list"
    { printf 'unbound-dns-backup 1\n[settings]\nTHREADS=3\n[allow]\n'; sed 's/^allowed/other/' "$TMP/a1"; echo '[block]'; sed 's/^blocked/different/' "$TMP/b1"; printf '[apps]\ncom.game.fun\n[end]\n'; } | put unbound-dns-backup-big.txt
    held() { ( cd "$1" && cat lists/allow.list lists/block.list lists/apps.list settings.conf custom.conf 2>/dev/null; ls lists/local ) | sha256sum; }
    refused=0; _yes=0; wrong=""
    for free in 64 300 600 900 1200 1500 1800 2100 2400 2700 3000 3300 4000 5000; do
        rm -rf "${SMALL:?}"/* ; cp -a "$DATA/." "$SMALL/"; held_before="$(held "$SMALL")"
        available="$(df -k "$SMALL" | awk 'END { print $(NF - 2) }')"
        [ "$available" -gt "$free" ] && dd if=/dev/zero of="$SMALL/filler" bs=1024 count=$((available - free)) 2>/dev/null
        said="$(UNBOUND_DATA="$SMALL" sh "$MOD/ctl.sh" backup-restore unbound-dns-backup-big.txt 2>&1)"
        case "$said" in
            *'"ok":true'*) _yes=$((_yes + 1))
                [ "$(grep -c '^other' "$SMALL/lists/allow.list") $(grep -c '^different' "$SMALL/lists/block.list") $(cat "$SMALL/lists/apps.list")" = "20000 20000 com.game.fun" ] \
                    || wrong="$wrong; $free KB: ok, but not whole" ;;
            *) refused=$((refused + 1)); [ "$(held "$SMALL")" = "$held_before" ] || wrong="$wrong; $free KB: refused, but changed: $said" ;;
        esac
        ls -d "$SMALL"/run/restore.* "$SMALL"/run/backup >/dev/null 2>&1 && wrong="$wrong; $free KB: left in run/"
    done
    assert_eq "hardly any room: a restore is whole or changes nothing" "" "$wrong"
    [ "$refused" -gt 0 ] && [ "$_yes" -gt 0 ] && pass || fail "hardly any room: both seen (refused $refused, restored $_yes)"
    # A plain change of settings too: what it would go back to is kept first.
    rm -rf "${SMALL:?}"/*; cp -a "$DATA/." "$SMALL/"; held_before="$(held "$SMALL")"; dd if=/dev/zero of="$SMALL/filler" bs=1024 count=9000 2>/dev/null
    truncate -s "$(($(wc -c < "$SMALL/filler") - 8192))" "$SMALL/filler"      # room for the lock
    out="$(UNBOUND_DATA="$SMALL" sh "$MOD/ctl.sh" settings-apply THREADS=4 2>&1)"
    assert_contains "no room: a setting is refused" "storage is full" "$out"
    assert_eq "no room: and nothing has changed" "$held_before" "$(held "$SMALL")"
    # A full Download folder: nothing left behind.
    rm -rf "${SMALL:?}"/*; dd if=/dev/zero of="$SMALL/filler" bs=1024 count=9000 2>/dev/null
    assert_contains "save: Download is full: says so" "storage full" "$(UNBOUND_DOWNLOAD="$SMALL" ctl backup-save 2>&1)"
    assert_eq "save: Download is full: nothing left behind" filler "$(ls -A "$SMALL")"
    umount "$SMALL"
elif [ "${CI:-}" = true ]; then
    fail "hardly any room: could not mount a small filesystem"
else
    echo "test_ctl_backup.sh: hardly any room: not checked (no right to mount)"
fi
assert_eq "at the end: nothing left in run/" "" "$(leftovers)"

done_testing
