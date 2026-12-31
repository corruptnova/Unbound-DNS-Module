#!/bin/sh
# ctl.sh against fake iptables / settings / unbound / curl (tests/stubs): set-up,
# lists, status, upstreams, and the supervisor's start, failures and health check.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"

# --- setup ---------------------------------------------------------------------
assert_ok "setup" ctl setup
for f in unbound.conf control.conf custom.conf runtime.conf blocklist.conf var/root.key lists/sources.list lists/allow.list; do
    [ -f "$DATA/$f" ] && pass || fail "setup created $f"
done
assert_contains "runtime has ::1" "interface: ::1@5335" "$(cat "$DATA/runtime.conf")"
# Hotspot devices' port, with the lists alone; the phone's own also has the
# zones for encrypted DNS servers (view "phone"). By port, as either may be
# asked from any address: no line that allows every address, which would win.
runtime="$(cat "$DATA/runtime.conf")"
for _l in "interface: 127.0.0.1@5339" "interface: ::1@5339" \
        "interface-action: 127.0.0.1@5335 allow" "interface-view: 127.0.0.1@5335 phone" \
        "interface-action: ::1@5335 allow" "interface-view: ::1@5335 phone" \
        "interface-action: 127.0.0.1@5339 allow" "interface-action: ::1@5339 allow" \
        "access-control: 127.0.0.0/8 allow" "access-control-view: 127.0.0.0/8 phone"; do
    grep -qxF "    $_l" "$DATA/runtime.conf" && pass || fail "runtime: $_l"
done
assert_not_contains "runtime: no view on the hotspot's port" "@5339 phone" "$runtime"
grep -Eq '^ *access-control: .*/0 ' "$DATA/runtime.conf" "$DATA/unbound.conf" && fail "config: no line for every address" || pass
grep -qxF '    name: "phone"' "$DATA/options.conf" && pass || fail "options: the phone's view"
for _a in 127.53.53.7/32 ::1/128; do
    for _l in "access-control: $_a allow" "access-control-view: $_a apps"; do
        grep -qxF "    $_l" "$DATA/runtime.conf" && pass || fail "runtime: $_l"
    done
done
: > "$TMP/if_inet6"
ctl setup
assert_not_contains "no ::1 without loopback v6" ": ::1@" "$(cat "$DATA/runtime.conf")"
printf '00000000000000000000000000000001 01 80 10 80       lo\n' > "$TMP/if_inet6"
# Unbound's config files are replaced whole, never rewritten in place: a
# start, or a list update's reload, never reads one half-written.
_i1="$(stat -c %i "$DATA/unbound.conf")"; _i2="$(stat -c %i "$DATA/runtime.conf")"
ctl setup
[ "$(stat -c %i "$DATA/unbound.conf")" != "$_i1" ] && pass || fail "unbound.conf replaced whole"
[ "$(stat -c %i "$DATA/runtime.conf")" != "$_i2" ] && pass || fail "runtime.conf replaced whole"
assert_eq "config files Unbound's to read" "640 3003 640 3003" \
    "$(stat -c '%a %g' "$DATA/unbound.conf" "$DATA/runtime.conf" | tr '\n' ' ' | sed 's/ $//')"
ls "$DATA"/*.tmp.* >/dev/null 2>&1 && fail "config files: nothing left over" || pass
echo "# my settings" >> "$DATA/custom.conf"
ctl setup
assert_contains "custom.conf preserved" "# my settings" "$(cat "$DATA/custom.conf")"

# --- input validation ----------------------------------------------------------
before="$(cat "$DATA/lists/sources.list")"
for bad in "https://x.com/a'; rm -rf /" 'https://x.com/$(id)' 'https://x.com/`id`' \
           "http://plain.example.com/list.txt" "https://x.com/a b" "ftp://x.com/l" \
           "https://x.com/a
https://evil.com/" "" "javascript:alert(1)"; do
    assert_fails "reject url: $bad" ctl list-add "$bad"
done
assert_fails "reject name with quote" ctl list-add "https://x.com/l.txt" "bad'name"
assert_fails "reject name with \$()" ctl list-add "https://x.com/l.txt" 'a$(id)'
assert_eq "sources untouched" "$before" "$(cat "$DATA/lists/sources.list")"
for bad in "a.com;reboot" "a.com'" '$(id).com' "nodot" "a..com" "-a.com" "a.com
b.com"; do
    assert_fails "reject domain: $bad" ctl allow-add "$bad"
done
assert_eq "allowlist untouched" "" "$(cat "$DATA/lists/allow.list")"
assert_fails "reject bad id" ctl list-remove "../../etc"
assert_fails "reject refresh 0" ctl set refresh_hours 0
assert_fails "reject refresh 1000" ctl set refresh_hours 1000
assert_fails "reject refresh text" ctl set refresh_hours "1;id"
assert_ok "accept refresh 12" ctl set refresh_hours 12

# --- lists ---------------------------------------------------------------------
printf '0.0.0.0 ads.example.com\n0.0.0.0 track.example.com\n0.0.0.0 cdn.ok.example.org\n' > "$STUB_STATE/www/hosts.txt"
printf '||example.org^\n@@||safe.example.org^\n' > "$STUB_STATE/www/abp.txt"
id1="$(ctl list-add "https://lists.example/hosts.txt" "Test hosts")"
id2="$(ctl list-add "https://lists.example/abp.txt")"
assert_eq "id format" "1" "$(printf '%s' "$id1" | grep -Ec '^[0-9a-f]{12}$')"
assert_fails "duplicate list rejected" ctl list-add "https://lists.example/hosts.txt"
assert_contains "default name from host" "lists.example" "$(cat "$DATA/lists/sources.list")"

assert_ok "update-lists" ctl update-lists
assert_contains "curl runs unprivileged (nobody, inet group)" \
    "dropexec run 9999 9999 3003 $MOD/bin/curl -q " "$(grep "^dropexec run" "$STUB_STATE/calls.log")"
assert_contains "curl gets the CA bundle on fd 3" "--cacert /proc/self/fd/3" "$(grep "^dropexec run" "$STUB_STATE/calls.log")"
conf="$(cat "$DATA/blocklist.conf")"
assert_contains "blocks hosts entry" 'local-zone: "ads.example.com." always_nxdomain' "$conf"
assert_contains "blocks abp entry" 'local-zone: "example.org." always_nxdomain' "$conf"
assert_contains "list exception allowed" 'local-zone: "safe.example.org." transparent' "$conf"
assert_not_contains "covered subdomain pruned" "cdn.ok.example.org" "$conf"
assert_eq "blocked count" "3" "$(cat "$DATA/blocklist.count")"

json="$(ctl lists)"
assert_json "lists json" "$json"
assert_contains "lists json has name" '"name":"Test hosts"' "$json"
assert_contains "lists json has count" '"count":3' "$json"

# Updates started from the WebUI leave the manager app's cgroups, so Android
# stopping the app does not kill or freeze them.
assert_eq "update left the app's cgroups (v2)" "1" "$(grep -c . "$TMP/cg/v2/cgroup.procs")"
assert_eq "update left the app's cgroups (acct)" "1" "$(grep -c . "$TMP/cg/acct/cgroup.procs")"
# A lock left by a killed update, its pid now used by another program, is
# not an update in progress.
/bin/sleep 30 & _other=$!   # a path, so not BusyBox's applet inside this test_ctl.sh shell
wait_for 10 eval '! tr "\0" " " < "/proc/$_other/cmdline" | grep -q ctl.sh'    # it runs under its own name
mkdir -p "$DATA/run/update.lock"; echo "$_other" > "$DATA/run/update.lock/pid"
assert_contains "stale lock: not updating" '"updating":false' "$(ctl status)"
assert_ok "stale lock taken over" ctl update-lists
kill "$_other" 2>/dev/null; wait "$_other" 2>/dev/null
# A lock held by a live ctl.sh is respected.
sh -c 'mkdir -p "$1/run/update.lock"; echo $$ > "$1/run/update.lock/pid"; sleep 30; :' ctl.sh "$DATA" & _holder=$!
for _i in 1 2 3 4 5; do [ -f "$DATA/run/update.lock/pid" ] && break; sleep 1; done
assert_contains "live lock: updating" '"updating":true' "$(ctl status)"
kill "$_holder" 2>/dev/null; wait "$_holder" 2>/dev/null; rm -rf "$DATA/run/update.lock"

# A failing download keeps the last good copy and records the error.
touch "$STUB_STATE/curl.fail"
assert_fails "update with failing download" ctl update-lists --force
assert_eq "blocklist kept after failure" "$conf" "$(cat "$DATA/blocklist.conf")"
json="$(ctl lists)"
assert_contains "error recorded" '"status":"error"' "$json"
assert_contains "error message" "404" "$json"
assert_json "lists json with error" "$json"
rm -f "$STUB_STATE/curl.fail"
# curl's advice lines after a certificate failure are not the message: the
# line that says what failed is.
touch "$STUB_STATE/curl.tls"
assert_fails "update with a certificate failure" ctl update-lists --force
assert_contains "certificate failure: curl's own line" "curl: (60) SSL certificate problem" "$(ctl lists)"
rm -f "$STUB_STATE/curl.tls"
# An error without such a line is shown as it is, its last line.
touch "$STUB_STATE/curl.bare"
assert_fails "update with a bare error" ctl update-lists --force
assert_contains "bare error: its own text" "curl: option --bogus: is unknown" "$(ctl lists)"
rm -f "$STUB_STATE/curl.bare"
# A program stopped by a fixed limit says which.
echo 152 > "$STUB_STATE/curl.exit"
assert_fails "update stopped by the CPU limit" ctl update-lists --force
assert_contains "CPU limit: its words" "stopped: used too much CPU time" "$(ctl lists)"
echo 153 > "$STUB_STATE/curl.exit"
assert_fails "update stopped by the size limit" ctl update-lists --force
assert_contains "size limit: its words" "stopped: the download grew too big" "$(ctl lists)"
rm -f "$STUB_STATE/curl.exit"

# HaGeZi's lists: GitHub has suspended his account more than once. A file that
# it does not have comes from the mirrors he names, by the same path.
github=https://raw.githubusercontent.com/hagezi/dns-blocklists/main
mirror=https://hagezi-mirror.dnsbunker.org
gitlab=https://gitlab.com/hagezi/mirror/-/raw/main/dns-blocklists
asked() { tail -n "+$((mark + 1))" "$STUB_STATE/calls.log" | sed -n 's/^curl //p' | grep "${1:-hagezi}" | tr '\n' ' '; }
update_all() { mark="$(wc -l < "$STUB_STATE/calls.log")"; ctl update-lists --force; }
printf '*.on-github.example\n' > "$STUB_STATE/www/pro.txt"
idh="$(ctl list-add "$github/wildcard/pro.txt" "HaGeZi Pro")"
assert_ok "HaGeZi's list, on GitHub" update_all
assert_eq "asked for there alone" "$github/wildcard/pro.txt " "$(asked)"
assert_contains "no mirror mentioned" '"count":1,"from":""' "$(ctl lists)"
echo "https://raw.githubusercontent.com/hagezi/" > "$STUB_STATE/curl.gone"
printf '*.on-the-mirror.example\n' > "$STUB_STATE/www/pro.txt"
assert_ok "gone from GitHub: the update succeeds all the same" update_all
assert_eq "his build mirror is asked for the same file" "$github/wildcard/pro.txt $mirror/wildcard/pro.txt " "$(asked)"
assert_contains "and its copy is in use" '"on-the-mirror.example." always_nxdomain' "$(cat "$DATA/blocklist.conf")"
json="$(ctl lists)"
assert_contains "lists json: no error, and where it is from" '"status":"ok","message":"","count":1,"from":"hagezi-mirror.dnsbunker.org"' "$json"
assert_json "lists json with a mirror" "$json"
assert_contains "the log says so, and why" "lists: updated $github/wildcard/pro.txt (1 domains, from hagezi-mirror.dnsbunker.org: curl: (22) The requested URL returned error: 404)" \
    "$(tail -n 8 "$DATA/log/module.log")"
echo "$mirror/" >> "$STUB_STATE/curl.gone"
assert_ok "gone from there, too" update_all
assert_eq "GitLab is asked last" "$github/wildcard/pro.txt $mirror/wildcard/pro.txt $gitlab/wildcard/pro.txt " "$(asked)"
: > "$STUB_STATE/www/pro.txt"
assert_fails "a page without a list does not empty it" update_all
printf '*.on-gitlab.example\n' > "$STUB_STATE/www/pro.txt"
echo "https://gitlab.com/" >> "$STUB_STATE/curl.gone"
assert_fails "nobody has it" update_all
assert_contains "its own address's error is shown" "error: 404" "$(ctl lists | tr '{' '\n' | grep '"HaGeZi Pro"')"
assert_contains "the last copy stays in use" '"on-the-mirror.example." always_nxdomain' "$(cat "$DATA/blocklist.conf")"
rm -f "$STUB_STATE/curl.gone"
assert_ok "back on GitHub" update_all
assert_eq "asked for there alone again" "$github/wildcard/pro.txt " "$(asked)"
assert_contains "no mirror mentioned any more" '"count":1,"from":""' "$(ctl lists)"
# A download that a limit stopped would not be smaller from a mirror.
echo 153 > "$STUB_STATE/curl.exit"
assert_fails "too big" update_all
assert_eq "no mirror asked for it" "$github/wildcard/pro.txt " "$(asked)"
rm -f "$STUB_STATE/curl.exit"
ctl list-remove "$idh" >/dev/null; rm -f "$STUB_STATE/www/pro.txt"
# Which addresses are his.
addresses() { ( LIB_DIR="$MOD/lib"; . "$MOD/lib/common.sh"; . "$MOD/lib/lists.sh"; list_addresses "${2:-0123456789ab}" "$1" | tr '\n' ' ' ); }
for form in "$github" https://raw.githubusercontent.com/hagezi/dns-blocklists/refs/heads/main \
    https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@main; do
    assert_eq "his: $form" "$form/adblock/pro.plus.txt $mirror/adblock/pro.plus.txt $gitlab/adblock/pro.plus.txt " \
        "$(addresses "$form/adblock/pro.plus.txt")"
done
stevenblack=https://raw.githubusercontent.com/StevenBlack/hosts
assert_eq "StevenBlack's: on jsDelivr, too" "$stevenblack/master/alternates/fakenews/hosts https://cdn.jsdelivr.net/gh/StevenBlack/hosts@master/alternates/fakenews/hosts " \
    "$(addresses "$stevenblack/master/alternates/fakenews/hosts")"
for other in https://raw.githubusercontent.com/StevenBlack/other/master/hosts https://raw.githubusercontent.com/hagezi/nrd/main/x.txt \
    https://small.oisd.nl/ "$mirror/wildcard/pro.txt" "$github/" "$github/../../x/main/y.txt" "$github/wildcard/pro.txt?x=1"; do
    assert_eq "no mirror for $other" "$other " "$(addresses "$other")"
done

# Mirrors of the user's own: asked in turn when the list's own address fails,
# before the built-in ones.
list1() { ctl lists | tr '{' '\n' | grep '"name":"Test hosts"'; }
first=https://one.example/hosts.txt; second=https://two.example/copy/hosts.txt
assert_contains "no mirrors at first" '"mirrors":[],"built_in":[]' "$(list1)"
assert_ok "a mirror for a list" ctl list-mirror-add "$id1" "$first"
assert_ok "a second one" ctl list-mirror-add "$id1" "$second"
assert_contains "lists json: in the order they were added" "\"mirrors\":[\"$first\",\"$second\"],\"built_in\":[]" "$(list1)"
assert_json "lists json with mirrors of one's own" "$(ctl lists)"
assert_fails "none twice" ctl list-mirror-add "$id1" "$first"
assert_fails "not the list's own address" ctl list-mirror-add "$id1" https://lists.example/hosts.txt
assert_fails "not for a list that is not there" ctl list-mirror-add 0123456789ab "$first"
for bad in "http://one.example/x" 'https://x.example/$(id)' "https://x.example/a b" "one.example/x" ""; do
    assert_fails "refused as a mirror: $bad" ctl list-mirror-add "$id1" "$bad"
done
assert_ok "lists without a problem: the mirrors are not asked" update_all
assert_eq "its own address alone" "https://lists.example/hosts.txt " "$(asked /hosts.txt)"
echo "https://lists.example/hosts.txt" > "$STUB_STATE/curl.gone"
assert_ok "its own address fails" update_all
assert_eq "the first mirror is asked" "https://lists.example/hosts.txt $first " "$(asked /hosts.txt)"
assert_contains "and named" '"from":"one.example"' "$(list1)"
echo "$first" >> "$STUB_STATE/curl.gone"
assert_ok "the first mirror fails, too" update_all
assert_eq "the second is asked" "https://lists.example/hosts.txt $first $second " "$(asked /hosts.txt)"
assert_ok "a mirror removed" ctl list-mirror-remove "$id1" "$first"
assert_contains "the other stays" "\"mirrors\":[\"$second\"]" "$(list1)"
assert_fails "one that is not there" ctl list-mirror-remove "$id1" "$first"
for n in 3 4 5 6; do ctl list-mirror-add "$id1" "https://m$n.example/hosts.txt" >/dev/null; done
assert_contains "five at most: says so" "5 mirrors" "$(ctl list-mirror-add "$id1" https://m7.example/hosts.txt 2>&1)"
assert_eq "and no more are kept" 5 "$(grep -c "^$id1" "$DATA/lists/mirrors.list")"
# One of the user's own goes before the built-in ones, and one that is both is
# asked once.
printf '%s\t%s\n' aaaaaaaaaaaa https://mine.example/pro.txt aaaaaaaaaaaa "$gitlab/wildcard/pro.txt" >> "$DATA/lists/mirrors.list"
assert_eq "own mirrors first, none twice" "$github/wildcard/pro.txt https://mine.example/pro.txt $gitlab/wildcard/pro.txt $mirror/wildcard/pro.txt " \
    "$(UNBOUND_DATA="$DATA" addresses "$github/wildcard/pro.txt" aaaaaaaaaaaa)"
# A list that fails gets its update as soon as it has another address.
for n in 3 4 5 6; do ctl list-mirror-remove "$id1" "https://m$n.example/hosts.txt" >/dev/null; done
ctl list-mirror-remove "$id1" "$second" >/dev/null
assert_fails "no address left that works" update_all
assert_contains "it fails" '"status":"error"' "$(list1)"
assert_ok "another address for it" ctl list-mirror-add "$id1" "$second"
wait_for 15 eval 'list1 | grep -q "\"from\":\"two.example\""' && pass || fail "fetched from there at once: $(list1)"
rm -f "$STUB_STATE/curl.gone"
wait_for 10 eval '! [ -d "$DATA/run/update.lock" ]'
# A list that goes takes its mirrors along.
idg="$(ctl list-add https://gone.example/abp.txt)"; ctl list-mirror-add "$idg" https://one.example/abp.txt >/dev/null
ctl list-remove "$idg" >/dev/null
assert_eq "none left of a removed list" "" "$(grep "^$idg" "$DATA/lists/mirrors.list")"
assert_eq "and the other list's stay" "$second" "$(sed -n "s/^$id1	//p" "$DATA/lists/mirrors.list")"
rm -f "$DATA/lists/mirrors.list"

# Only what has changed is fetched, and only then is there a new blocklist.
# asked_with: the conditions sent, each with the server it went to.
asked_with() {
    tail -n "+$((mark + 1))" "$STUB_STATE/calls.log" \
        | awk '/^curl -H /{ sent = substr($0, 9) } /^curl https/ { if (sent != "") { split($2, part, "/"); printf "%s: %s|", part[3], sent }; sent = "" }'
}
reloads() { tail -n "+$((mark + 1))" "$STUB_STATE/calls.log" | grep -c '^unbound-control reload'; }
meta1() { sed -n "s/^$1=//p" "$DATA/lists/cache/$id1.meta"; }
echo '"v1"' > "$STUB_STATE/www/hosts.txt.etag"; echo 'Thu, 31 Dec 2026 08:09:35 GMT' > "$STUB_STATE/www/abp.txt.modified"
assert_ok "fetched whole at first" update_all
assert_eq "with no condition" "" "$(asked_with)"
assert_eq "compressed, each" 2 "$(tail -n "+$((mark + 1))" "$STUB_STATE/calls.log" | grep -c '^curl --compressed')"
made="$(stat -c '%i %Y' "$DATA/blocklist.conf")"
sed -i 's/^updated=.*/updated=1000/' "$DATA/lists/cache/$id1.meta"
assert_ok "again, nothing has changed" update_all
by_date='lists.example: If-Modified-Since: Thu, 31 Dec 2026 08:09:35 GMT|'
assert_eq "each asked for only if it has: by its ETag, or by its date" "lists.example: If-None-Match: \"v1\"|$by_date" "$(asked_with)"
assert_contains "the log says so" "lists: https://lists.example/hosts.txt has not changed" "$(tail -n 8 "$DATA/log/module.log")"
assert_contains "their copies stay" '"ads.example.com." always_nxdomain' "$(cat "$DATA/blocklist.conf")"
assert_eq "no new blocklist" "$made" "$(stat -c '%i %Y' "$DATA/blocklist.conf")"
assert_eq "and Unbound left alone" 0 "$(reloads)"
assert_eq "it counts as an update all the same" "ok 3" "$(meta1 status) $(meta1 count)"
[ "$(meta1 updated)" -gt 1000 ] && pass || fail "up to date as of now: $(meta1 updated)"
# One of them changes.
printf '0.0.0.0 ads.example.com\n0.0.0.0 newcomer.example.com\n' > "$STUB_STATE/www/hosts.txt"; echo '"v2"' > "$STUB_STATE/www/hosts.txt.etag"
assert_ok "one has changed" update_all
assert_contains "it is in the new blocklist" '"newcomer.example.com." always_nxdomain' "$(cat "$DATA/blocklist.conf")"
assert_eq "its new ETag is kept" '"v2"' "$(meta1 etag)"
# What makes the copy unfit: another parser, a week gone by, another address, no
# copy, a download that failed is none.
echo '# a new version' >> "$MOD/lib/blocklist.awk"
update_all >/dev/null; assert_eq "a new version of the parser: whole" "" "$(asked_with)"
update_all >/dev/null; assert_contains "and with it, by the ETag again" 'If-None-Match: "v2"' "$(asked_with)"
sed -i "s/^whole=.*/whole=$(( $(date +%s) - 604801 ))/" "$DATA/lists/cache/$id1.meta"
update_all >/dev/null; assert_not_contains "a week gone by: whole" 'If-None-Match' "$(asked_with)"
touch "$STUB_STATE/curl.fail"; update_all >/dev/null 2>&1; rm -f "$STUB_STATE/curl.fail"
update_all >/dev/null; assert_contains "after one that failed: still by the ETag" 'If-None-Match: "v2"' "$(asked_with)"
assert_eq "and it is not failing any more" "ok " "$(meta1 status) $(meta1 failing)"
rm -f "$DATA/lists/cache/$id1.parsed"
update_all >/dev/null; assert_not_contains "no copy: whole" 'If-None-Match' "$(asked_with)"
assert_contains "and it is in use" '"newcomer.example.com." always_nxdomain' "$(cat "$DATA/blocklist.conf")"
ctl list-mirror-add "$id1" "$first" >/dev/null; echo "https://lists.example/hosts.txt" > "$STUB_STATE/curl.gone"
update_all >/dev/null; assert_eq "from a mirror: its own address's ETag is not for that" "lists.example: If-None-Match: \"v2\"|$by_date" "$(asked_with)"
update_all >/dev/null; assert_eq "the mirror's own is" "one.example: If-None-Match: \"v2\"|$by_date" "$(asked_with)"
assert_contains "and it is still said to be from there" '"from":"one.example"' "$(list1)"
rm -f "$STUB_STATE/curl.gone"; ctl list-mirror-remove "$id1" "$first" >/dev/null
# What a server says is not taken for what it is not.
printf '"odd\001 \\n"\n' > "$STUB_STATE/www/hosts.txt.etag"
update_all >/dev/null; assert_eq "an odd ETag is not kept" "" "$(meta1 etag)"
awk 'BEGIN { for (i = 0; i < 300; i++) printf "x" }' > "$STUB_STATE/www/hosts.txt.etag"
update_all >/dev/null; assert_eq "nor a very long one" "" "$(meta1 etag)"
# Something else that goes into the blocklist has changed: a new one, though no
# list has.
echo '"v3"' > "$STUB_STATE/www/hosts.txt.etag"; update_all >/dev/null
mkdir -p "$DATA/lists/local"; echo by-hand.example > "$DATA/lists/local/by-hand"
assert_ok "a local list put there by hand" update_all
assert_contains "is in it after the next update" '"by-hand.example." always_nxdomain' "$(cat "$DATA/blocklist.conf")"
rm -f "$DATA/lists/local/by-hand"; update_all >/dev/null
assert_not_contains "and gone with it" 'by-hand.example' "$(cat "$DATA/blocklist.conf")"
printf 'server:\n' > "$DATA/blocklist.conf"
update_all >/dev/null; assert_contains "a blocklist.conf that is not the one made: made again" '"ads.example.com."' "$(cat "$DATA/blocklist.conf")"
mark="$(wc -l < "$STUB_STATE/calls.log")"; made="$(stat -c '%i' "$DATA/blocklist.conf")"
ctl rebuild >/dev/null; [ "$(stat -c '%i' "$DATA/blocklist.conf")" != "$made" ] && pass || fail "rebuild makes it anew whatever has changed"
# As it was, for what follows.
rm -f "$STUB_STATE"/www/*.etag "$STUB_STATE"/www/*.modified
printf '0.0.0.0 ads.example.com\n0.0.0.0 track.example.com\n0.0.0.0 cdn.ok.example.org\n' > "$STUB_STATE/www/hosts.txt"; update_all >/dev/null
# What follows starts from an update that failed, as before this.
touch "$STUB_STATE/curl.fail"; update_all >/dev/null 2>&1; rm -f "$STUB_STATE/curl.fail"

assert_ok "allow-add" ctl allow-add Track.Example.com
assert_not_contains "allowlisted name unblocked" '"track.example.com."' "$(cat "$DATA/blocklist.conf")"
assert_eq "allowlist stored normalised" "track.example.com" "$(cat "$DATA/lists/allow.list")"
assert_ok "allow-remove" ctl allow-remove track.example.com
assert_contains "block back after allow-remove" '"track.example.com."' "$(cat "$DATA/blocklist.conf")"

assert_ok "disable list" ctl list-enable "$id2" 0
assert_not_contains "disabled list not applied" '"example.org."' "$(cat "$DATA/blocklist.conf")"
assert_ok "enable list" ctl list-enable "$id2" 1
assert_ok "remove list" ctl list-remove "$id1"
assert_not_contains "removed list gone" "ads.example.com" "$(cat "$DATA/blocklist.conf")"

# Own blocklist: domain + subdomains, "*." accepted, patterns rejected.
assert_ok "block-add wildcard form" ctl block-add "*.Own-Block.Example.net"
assert_eq "own block stored normalised" "own-block.example.net" "$(cat "$DATA/lists/block.list")"
assert_contains "own block applied" 'local-zone: "own-block.example.net." always_nxdomain' "$(cat "$DATA/blocklist.conf")"
assert_contains "own block in lists json" '"block":["own-block.example.net"]' "$(ctl lists)"
for bad in "ads*.example.com" "*tracker*" "a.com;reboot" '$(id).com' "nodot" "*." "a.com
b.com"; do
    assert_fails "reject own block: $bad" ctl block-add "$bad"
done
assert_eq "own blocklist untouched by bad input" "own-block.example.net" "$(cat "$DATA/lists/block.list")"
# Allowlist on the same name wins; own block under an allowed parent wins.
ctl allow-add own-block.example.net >/dev/null
assert_not_contains "exact tie goes to the allowlist" '"own-block.example.net." always' "$(cat "$DATA/blocklist.conf")"
ctl allow-remove own-block.example.net >/dev/null
ctl allow-add example.org >/dev/null
ctl block-add ads.example.org >/dev/null
assert_contains "own block beats allowed parent" '"ads.example.org." always_nxdomain' "$(cat "$DATA/blocklist.conf")"
ctl allow-remove example.org >/dev/null
# A downloaded list's exception (@@||safe.example.org^) never undoes your
# own block of that name.
assert_contains "list exception applies" '"safe.example.org." transparent' "$(cat "$DATA/blocklist.conf")"
ctl block-add safe.example.org >/dev/null
assert_not_contains "own block beats a list exception" '"safe.example.org." transparent' "$(cat "$DATA/blocklist.conf")"
ctl block-remove safe.example.org >/dev/null
assert_contains "list exception back after block-remove" '"safe.example.org." transparent' "$(cat "$DATA/blocklist.conf")"
assert_ok "block-remove" ctl block-remove own-block.example.net
assert_eq "own block removed" "ads.example.org" "$(cat "$DATA/lists/block.list")"
ctl block-remove ads.example.org >/dev/null

mkdir -p "$DATA/lists/local"
printf 'local-block.example\n' > "$DATA/lists/local/mine.txt"
ctl rebuild
assert_contains "local file applied" '"local-block.example."' "$(cat "$DATA/blocklist.conf")"
assert_contains "local file in json" '"file":"mine.txt","count":1' "$(ctl lists)"

# --- status in the module list: writing module.prop --------------------------------
mstatus() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/daemon.sh"; module_status "$@" ); }
prop_rest() { grep -v '^description=' "$MOD/module.prop"; }
rest_before="$(prop_rest)"
mstatus "Running · 5 domains blocked"
assert_eq "status in front of the description" "[Running · 5 domains blocked] $BASE" "$(desc)"
mstatus "Stopped"
assert_eq "a new status replaces the old one" "[Stopped] $BASE" "$(desc)"
mstatus
assert_eq "no status: the description as installed" "$BASE" "$(desc)"
mstatus
assert_eq "still the description as installed" "$BASE" "$(desc)"
assert_eq "every other line kept, in order" "$rest_before" "$(prop_rest)"
assert_eq "description stays the third line" "3" "$(grep -n '^description=' "$MOD/module.prop" | cut -d: -f1)"
[ ! -e "$MOD/module.prop.new" ] && pass || fail "no temporary file left behind"
mkdir -p "$TMP/mp"
printf 'id=x\nname=X\ndescription=Last line, no newline' > "$TMP/mp/module.prop"
( UNBOUND_MODDIR="$TMP/mp"; . "$MOD/lib/common.sh"; . "$MOD/lib/daemon.sh"; module_status "S" )
assert_eq "last line without a newline kept" "$(printf 'id=x\nname=X\ndescription=[S] Last line, no newline')" \
    "$(cat "$TMP/mp/module.prop")"
printf 'id=x\nname=X\n' > "$TMP/mp/module.prop"
( UNBOUND_MODDIR="$TMP/mp"; . "$MOD/lib/common.sh"; . "$MOD/lib/daemon.sh"; module_status "S" )
assert_eq "no description: nothing added" "$(printf 'id=x\nname=X')" "$(cat "$TMP/mp/module.prop")"
rm -f "$TMP/mp/module.prop"
( UNBOUND_MODDIR="$TMP/mp"; . "$MOD/lib/common.sh"; . "$MOD/lib/daemon.sh"; module_status "S" )
[ ! -e "$TMP/mp/module.prop" ] && [ ! -e "$TMP/mp/module.prop.new" ] && pass || fail "no module.prop: nothing written"
# The new file cannot be written (here a folder has its name, which stops
# root too): module.prop stays as it was.
printf 'id=x\ndescription=D\n' > "$TMP/mp/module.prop"
mkdir "$TMP/mp/module.prop.new"
( UNBOUND_MODDIR="$TMP/mp"; . "$MOD/lib/common.sh"; . "$MOD/lib/daemon.sh"; module_status "S" ) 2>/dev/null
assert_eq "new file not writable: module.prop unchanged" "$(printf 'id=x\ndescription=D')" "$(cat "$TMP/mp/module.prop")"
rmdir "$TMP/mp/module.prop.new"
# shellcheck disable=SC2154  # with_commas is set by thousands (daemon.sh)
assert_eq "counts with thousands separators" "0 7 999 1,000 12,345 312,456 1,234,567" \
    "$( . "$MOD/lib/common.sh"; . "$MOD/lib/daemon.sh"
        for n in 0 7 999 1000 12345 312456 1234567; do thousands "$n"; printf '%s ' "$with_commas"; done | sed 's/ $//')"

# --- the network's DNS servers, read from dumpsys ----------------------------------
# The stub also lists a second network (192.0.2.99), which must never be read.
# shellcheck disable=SC2154  # _nd_* are set by netdns_read (fallback.sh)
nd() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/fallback.sh"; netdns_read; echo "rc=$? net=$net_id dns=$net_dns lan=$net_is_lan domains=$net_domains" ); }
printf ' /10.0.2.3,/10.0.2.4 ' > "$STUB_STATE/dns-servers"
assert_eq "network DNS: Android 14 format" "rc=0 net=100 dns=10.0.2.3 10.0.2.4 lan=1 domains=" "$(nd)"
printf '10.0.2.3' > "$STUB_STATE/dns-servers"
assert_eq "network DNS: without slashes" "rc=0 net=100 dns=10.0.2.3 lan=1 domains=" "$(nd)"
printf ' /10.0.0.1,/10.0.0.2,/10.0.0.3,/10.0.0.4,/10.0.0.5 ' > "$STUB_STATE/dns-servers"
assert_eq "network DNS: at most four" "rc=0 net=100 dns=10.0.0.1 10.0.0.2 10.0.0.3 10.0.0.4 lan=1 domains=" "$(nd)"
printf ' /fe80::1%%wlan0,/2001:db8::53,/10.0.2.3 ' > "$STUB_STATE/dns-servers"
assert_eq "network DNS: IPv6 kept, link-local left out" "rc=0 net=100 dns=2001:db8::53 10.0.2.3 lan=1 domains=" "$(nd)"
assert_eq "network DNS: IPv6 left out when IPv6 is off" "rc=0 net=100 dns=10.0.2.3 lan=1 domains=" "$(UNBOUND_IF_INET6=/nonexistent nd)"
printf ' /fe80::1%%wlan0 ' > "$STUB_STATE/dns-servers"
assert_eq "network DNS: only link-local: none" "rc=1 net=100 dns= lan=1 domains=" "$(nd)"
printf 'garbage' > "$STUB_STATE/dns-servers"
assert_eq "network DNS: unknown format: none" "rc=1 net=100 dns= lan=1 domains=" "$(nd)"
# The Wi-Fi's name is listed before its link: only the link's servers count.
printf ' /10.0.2.3 ' > "$STUB_STATE/dns-servers"; printf ' DnsAddresses: [ /6.6.6.6 ]' > "$STUB_STATE/ssid"
assert_eq "network DNS: a Wi-Fi name is not read as servers" "rc=0 net=100 dns=10.0.2.3 lan=1 domains=" "$(nd)"
rm -f "$STUB_STATE/ssid"
# The transports and the announced domains: the default network's own only.
printf ' /10.0.2.3 ' > "$STUB_STATE/dns-servers"
assert_eq "network: Wi-Fi is local" "rc=0 net=100 dns=10.0.2.3 lan=1 domains=" "$(nd)"
echo CELLULAR > "$STUB_STATE/transport"
assert_eq "network: cellular is not local" "rc=0 net=100 dns=10.0.2.3 lan=0 domains=" "$(nd)"
echo 'WIFI VPN' > "$STUB_STATE/transport"
assert_eq "network: Wi-Fi under a VPN is not local" "rc=0 net=100 dns=10.0.2.3 lan=0 domains=" "$(nd)"
echo ETHERNET > "$STUB_STATE/transport"
assert_eq "network: Ethernet is local" "rc=0 net=100 dns=10.0.2.3 lan=1 domains=" "$(nd)"
rm -f "$STUB_STATE/transport"
echo 'lan home.example' > "$STUB_STATE/domains"
assert_eq "network: announced domains" "rc=0 net=100 dns=10.0.2.3 lan=1 domains=lan home.example" "$(nd)"
echo 'lan,home.example' > "$STUB_STATE/domains"
assert_eq "network: domains split on commas too" "rc=0 net=100 dns=10.0.2.3 lan=1 domains=lan home.example" "$(nd)"
# Domains are data: never expanded as file names, never read as an option.
mkdir -p "$TMP/globcwd" && : > "$TMP/globcwd/evil_a" && : > "$TMP/globcwd/evil_b"
echo '*' > "$STUB_STATE/domains"
assert_eq "network: a * domain is not globbed" "rc=0 net=100 dns=10.0.2.3 lan=1 domains=*" "$(cd "$TMP/globcwd" && nd)"
echo '? [a-z]*' > "$STUB_STATE/domains"
assert_eq "network: ? and [] domains are not globbed" "rc=0 net=100 dns=10.0.2.3 lan=1 domains=? [a-z]*" "$(cd "$TMP/globcwd" && nd)"
printf '%s\n' -n > "$STUB_STATE/domains"
assert_eq "network: a -n domain is kept" "rc=0 net=100 dns=10.0.2.3 lan=1 domains=-n" "$(nd)"
rm -rf "$TMP/globcwd"
rm -f "$STUB_STATE/domains"
# Android's own form: transports joined with "|", then the capabilities.
echo 'WIFI|VPN' > "$STUB_STATE/transport"
assert_eq "network: WIFI|VPN is not local" "rc=0 net=100 dns=10.0.2.3 lan=0 domains=" "$(nd)"
echo 'ETHERNET|WIFI' > "$STUB_STATE/transport"
assert_eq "network: ETHERNET|WIFI is local" "rc=0 net=100 dns=10.0.2.3 lan=1 domains=" "$(nd)"
rm -f "$STUB_STATE/transport"
# A Wi-Fi name that looks like transports or domains is not read as them.
echo CELLULAR > "$STUB_STATE/transport"; printf ' Transports: WIFI ] Domains: evil.example' > "$STUB_STATE/ssid"
assert_eq "network: a Wi-Fi name is not read as transports or domains" "rc=0 net=100 dns=10.0.2.3 lan=0 domains=" "$(nd)"
rm -f "$STUB_STATE/transport" "$STUB_STATE/ssid"
# Nor are the domains a network announces (a VPN app sets its own), which
# Android lists inside the link, before the real transports.
echo VPN > "$STUB_STATE/transport"; echo 'corp.example nc{[ Transports: WIFI ]' > "$STUB_STATE/domains"
assert_eq "network: a VPN's domains are not read as transports" \
    "rc=0 net=100 dns=10.0.2.3 lan=0 domains=corp.example nc{[ Transports: WIFI ]" "$(nd)"
rm -f "$STUB_STATE/transport" "$STUB_STATE/domains"

# net_key: a fingerprint of the phone's addresses, from shell builtins only.
# shellcheck disable=SC2154  # address_key is set by net_key (localnames.sh)
nk() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/localnames.sh"; net_key; echo "$address_key" ); }
k1="$(nk)"; mark="$(wc -l < "$STUB_STATE/calls.log")"
assert_eq "net_key: same files, same key" "$k1" "$(nk)"
assert_eq "net_key: no dumpsys call" "" "$(tail -n "+$((mark + 1))" "$STUB_STATE/calls.log")"
[ -n "$k1" ] && pass || fail "net_key: not empty"
cp "$TMP/fib_trie" "$TMP/fib_trie.keep"
sed 's/192.168.1.23/192.168.1.24/' "$TMP/fib_trie.keep" > "$TMP/fib_trie"
[ "$(nk)" != "$k1" ] && pass || fail "net_key: a LOCAL address changed"
# Only host LOCAL addresses count, not broadcast or network ones.
sed 's/192.168.1.255/192.168.1.254/' "$TMP/fib_trie.keep" > "$TMP/fib_trie"
assert_eq "net_key: a broadcast line changed: same key" "$k1" "$(nk)"
cp "$TMP/fib_trie.keep" "$TMP/fib_trie"
cp "$TMP/if_inet6" "$TMP/if_inet6.keep"
printf '20010db8000000000000000000000001 02 40 00 80   wlan0\n' >> "$TMP/if_inet6"
[ "$(nk)" != "$k1" ] && pass || fail "net_key: an IPv6 address changed"
cp "$TMP/if_inet6.keep" "$TMP/if_inet6"
assert_eq "net_key: back to the same key" "$k1" "$(nk)"
rm -f "$TMP/fib_trie.keep" "$TMP/if_inet6.keep"

rm -f "$STUB_STATE/dns-servers"
assert_eq "network DNS: no DnsAddresses: none" "rc=1 net=100 dns= lan=1 domains=" "$(nd)"
echo none > "$STUB_STATE/default-network"
assert_eq "network DNS: no default network" "rc=1 net= dns= lan=0 domains=" "$(nd)"
rm -f "$STUB_STATE/default-network"

# --- switching Unbound's upstream while it runs --------------------------------------
# A stand-in for a running Unbound: the fake unbound-control only checks the pid.
up_net() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/fallback.sh"; "$@" ); }
sleep 300 & echo $! > "$STUB_STATE/unbound.pid"
up_net upstream_network 10.0.2.3 10.0.2.4 && pass || fail "upstream to the network: ok"
assert_eq "forwarded with DNSSEC off" "+i . 10.0.2.3 10.0.2.4" "$(cat "$STUB_STATE/ub.forward")"
up_net upstream_restore && pass || fail "restore (recursive): ok"
[ ! -e "$STUB_STATE/ub.forward" ] && pass || fail "recursive again"
assert_eq "restore (recursive): commands" \
    "unbound-control forward_remove +i .|unbound-control set_option val-permissive-mode: no|unbound-control flush_zone .|unbound-control flush_bogus|unbound-control flush_negative|" \
    "$(tail -n 5 "$STUB_STATE/calls.log" | tr '\n' '|')"
ctl settings-apply RESOLVER=quad9 >/dev/null
up_net upstream_network 10.0.2.3 && up_net upstream_restore
assert_contains "restore (DNS-over-TLS)" "unbound-control forward_add +t . 9.9.9.9@853#dns.quad9.net 149.112.112.112@853#dns.quad9.net 2620:fe::fe@853#dns.quad9.net 2620:fe::9@853#dns.quad9.net" "$(cat "$STUB_STATE/calls.log")"
assert_eq "DNSSEC on again (DNS-over-TLS)" "unbound-control insecure_remove ." "$(grep -A1 '^unbound-control forward_add +t' "$STUB_STATE/calls.log" | tail -n 1)"
ctl settings-apply RESOLVER=recursive >/dev/null
kill "$(cat "$STUB_STATE/unbound.pid")"; wait "$(cat "$STUB_STATE/unbound.pid")" 2>/dev/null
rm -f "$STUB_STATE/unbound.pid" "$STUB_STATE/ub.forward"
# Unbound not running: both fail.
up_net upstream_network 10.0.2.3 && fail "upstream without Unbound" || pass
up_net upstream_restore && fail "restore without Unbound" || pass

# What custom.conf sets for the root that the switch back would replace
# with the settings' (a forward or stub zone for ".", domain-insecure ".",
# val-permissive-mode): then the switch back is a reload instead.
# Comments, quoted text, other names and a refused custom.conf do not count.
cp "$DATA/custom.conf" "$TMP/custom.keep"
csr() { cat > "$DATA/custom.conf"; up_net custom_sets_root && echo yes || echo no; }
assert_eq "custom root: nothing for the root" no "$(csr <<'EOF'
server:
    private-address: 10.0.0.0/8
EOF
)"
assert_eq "custom root: forward zone for ." yes "$(csr <<'EOF'
forward-zone:
    name: "."
    forward-addr: 192.0.2.2
EOF
)"
assert_eq "custom root: unquoted, on one line, any case" yes "$(csr <<'EOF'
Forward-Zone: name: . forward-addr: 192.0.2.2
EOF
)"
assert_eq "custom root: stub zone for ." yes "$(csr <<'EOF'
stub-zone:
    name: '.'
    stub-addr: 192.0.2.2
EOF
)"
assert_eq "custom root: forward zone for another name" no "$(csr <<'EOF'
forward-zone:
    name: "lan"
    forward-addr: 192.168.1.1
EOF
)"
assert_eq "custom root: an auth zone for . is not a forward" no "$(csr <<'EOF'
auth-zone:
    name: "."
    for-upstream: yes
EOF
)"
assert_eq "custom root: domain-insecure ." yes "$(csr <<'EOF'
server:
    domain-insecure: "."
EOF
)"
assert_eq "custom root: domain-insecure for another name" no "$(csr <<'EOF'
server:
    domain-insecure: "lan"
EOF
)"
assert_eq "custom root: val-permissive-mode" yes "$(csr <<'EOF'
server:
    val-permissive-mode: yes
EOF
)"
assert_eq "custom root: in comments" no "$(csr <<'EOF'
# forward-zone:
#     name: "."
server:
    private-address: 10.0.0.0/8   # val-permissive-mode: yes
EOF
)"
assert_eq "custom root: in quoted text" no "$(csr <<'EOF'
server:
    local-data: "x.example. TXT 'domain-insecure: .'"
    local-data: 'y.example. TXT "val-permissive-mode: yes"'
EOF
)"
assert_eq "custom root: IPv6 addresses do not confuse it" yes "$(csr <<'EOF'
forward-zone:
    forward-addr: 2001:db8::53 name: "."
EOF
)"
assert_eq "custom root: a refused custom.conf is not used" no "$(csr <<'EOF'
server:
    username: ""
forward-zone:
    name: "."
    forward-addr: 192.0.2.2
EOF
)"
rm -f "$DATA/custom.conf"
assert_eq "custom root: no custom.conf" no "$(up_net custom_sets_root && echo yes || echo no)"
# The zones custom.conf sets up itself, which the local names leave alone:
# forward and stub zones by name, local-zone and domain-insecure; lowercase,
# with one final dot. Comments, quoted text inside other values, other
# clauses' names (auth-zone) and a refused custom.conf do not count.
cz() { cat > "$DATA/custom.conf"; up_net custom_zones; }
assert_eq "custom zones: each kind, any case, quoted or not" " lan. home.arpa. 10.in-addr.arpa. internal. corp.example." "$(cz <<'EOF'
forward-zone:
    name: "Lan."
    forward-addr: 192.168.1.1
Stub-Zone: name:home.arpa stub-addr: 192.168.1.1
server:
    local-zone: '10.in-addr.arpa.' transparent
    domain-insecure: internal
forward-zone:
    forward-addr: 2001:db8::53 name: "corp.example"
EOF
)"
assert_eq "custom zones: comments, quoted text, auth-zone and other values do not count" "" "$(cz <<'EOF'
# forward-zone:
#     name: "lan"
server:
    local-data: "x.example. TXT 'domain-insecure: home'"   # local-zone: "internal" static
    local-zone: "" static
    private-domain: "localdomain"
auth-zone:
    name: "home.arpa"
    zonefile: "home.zone"
EOF
)"
assert_eq "custom zones: a local-zone's type is not a zone" " 168.192.in-addr.arpa." "$(cz <<'EOF'
server:
    local-zone: "168.192.in-addr.arpa." static
EOF
)"
assert_eq "custom zones: a refused custom.conf is not used" "" "$(cz <<'EOF'
server:
    username: ""
forward-zone:
    name: "lan"
    forward-addr: 192.168.1.1
EOF
)"
rm -f "$DATA/custom.conf"
assert_eq "custom zones: no custom.conf" "" "$(up_net custom_zones)"
cp "$TMP/custom.keep" "$DATA/custom.conf"

# --- daemon: start, redirect, private DNS ----------------------------------------
sh "$MOD/ctl.sh" daemon >/dev/null 2>"$TMP/supervisor.err" &
wait_for 10 jump_present && pass || fail "redirect applied after start"
# The lists' tests above ended with a failed update.
wait_desc 5 "$RUNNING · $(blocked_now) · Last list update failed" "module list: running, the resolver, the blocked count, a failed update"
rules="$(nat iptables UNBOUND_DNS)"
assert_eq "first rule exempts unbound uid" "-m owner --uid-owner 3003 -j RETURN" "$(echo "$rules" | head -n 1)"
assert_contains "network stack exempt" "--uid-owner 1073 -j RETURN" "$rules"
assert_contains "captive portal app exempt" "--uid-owner $(stat -c %u "$TMP/appdata/com.android.captiveportallogin") -j RETURN" "$rules"
assert_contains "captive portal app exempt for a second user" "--uid-owner 1010099 -j RETURN" "$rules"
assert_contains "udp redirect" "-p udp --dport 53 -j REDIRECT --to-ports 5335" "$rules"
assert_contains "tcp redirect" "-p tcp --dport 53 -j REDIRECT --to-ports 5335" "$rules"
assert_contains "ipv6 redirect" "-p udp --dport 53 -j REDIRECT --to-ports 5335" "$(nat ip6tables UNBOUND_DNS)"
assert_contains "dot rejected" "-p tcp --dport 853 -j REJECT --reject-with tcp-reset" "$(cat "$STUB_STATE/iptables/filter/UNBOUND_DOT")"
for fam in iptables ip6tables; do
    assert_eq "$fam dot: packets without a socket let through, after the uids, before the reject" ok \
        "$(socketless_ok "$STUB_STATE/$fam/filter/UNBOUND_DOT")"
done
# NAT64 discovery (ipv4only.arpa) goes to the network's DNS64, ahead of the redirect.
# Only as the question name: right after the DNS header.
for fam in iptables ip6tables; do
    if [ "$fam" = iptables ]; then header_end=40; else header_end=60; fi
    nat64_rule="-p udp --dport 53 -m string --algo bm --icase --from $header_end --to $((header_end + 15)) --hex-string |08|ipv4only|04|arpa|00| -m string --algo bm --icase --from $((header_end + 1)) --to 65535 ! --hex-string |08|ipv4only|04|arpa|00| -j RETURN"
    chain="$(nat $fam UNBOUND_DNS)"
    assert_contains "$fam: NAT64 discovery bypass" "$nat64_rule" "$chain"
    first_redirect="$(echo "$chain" | grep -n REDIRECT | head -n 1 | cut -d: -f1)"
    bypass_line="$(echo "$chain" | grep -n ipv4only | cut -d: -f1)"
    [ -n "$bypass_line" ] && [ "$bypass_line" -lt "$first_redirect" ] && pass || fail "$fam: bypass must come before REDIRECT"
done
pd_off() { [ "$(cat "$STUB_STATE/settings/private_dns_mode")" = off ]; }
wait_for 5 pd_off && pass || fail "private dns turned off"
assert_eq "private dns saved" "hostname" "$(sed -n 's/^PRIVATE_DNS_SAVED=//p' "$DATA/settings.conf")"

json="$(ctl status)"
assert_json "status json" "$json"
assert_contains "status running" '"running":true' "$json"
assert_contains "status redirect" '"redirect_active":true' "$json"
assert_contains "status: falling back on by default" '"network_fallback":true' "$json"
assert_contains "status: not starting once Unbound answers" '"starting":false' "$json"
# Statistics keep counting across reloads (list updates) and restarts.
stub_counts 42 40
assert_contains "status queries" '"queries":42' "$(ctl status)"
ctl rebuild >/dev/null                      # reloads Unbound, which zeroes its counters
stub_counts 5 1
json="$(ctl status)"
assert_contains "queries survive a reload" '"queries":47' "$json"
assert_contains "cache hits survive a reload" '"cache_hits":41' "$json"
old_pid="$(cat "$STUB_STATE/unbound.pid")"
ctl restart >/dev/null
restarted() {
    [ -f "$STUB_STATE/unbound.pid" ] && [ "$(cat "$STUB_STATE/unbound.pid")" != "$old_pid" ] \
        && ctl status | grep -q '"running":true' && jump_present
}
wait_for 10 restarted && pass || fail "unbound restarted"
stub_counts 3 0
assert_contains "queries survive a restart" '"queries":50' "$(ctl status)"
assert_contains "counting since is reported" '"stats_since":' "$(ctl status)"
ctl stats-reset >/dev/null
assert_contains "stats reset" '"queries":0' "$(ctl status)"
assert_contains "cache hits reset" '"cache_hits":0' "$(ctl status)"
assert_contains "status version" '"version":"1.26.2"' "$json"
assert_contains "status nat64 bypass" '"nat64_bypass_v6":"ok"' "$json"

# The DNS cache: its size now (message + record caches) and its limit, as
# Unbound reports them; clearing empties it without losing the counters.
echo 100 > "$STUB_STATE/ub.cached"; stub_counts 7 2
json="$(ctl status)"
assert_contains "cache size now" "\"cache_bytes\":$(( 2 * (66104 + 100 * 512) ))," "$json"
assert_contains "cache limit" '"cache_max_bytes":25165824,' "$json"
assert_contains "cached answers" '"cache_answers":100,' "$json"
assert_contains "cache cleared" '"ok":true' "$(ctl cache-clear)"
json="$(ctl status)"
assert_contains "cache empty after clearing" '"cache_answers":0,' "$json"
assert_contains "cache size back to the empty size" "\"cache_bytes\":$(( 2 * 66104 ))," "$json"
assert_contains "queries kept across clearing" '"queries":7' "$json"
assert_contains "cleared with a plain reload" "unbound-control reload" "$(grep -x 'unbound-control reload' "$STUB_STATE/calls.log")"
assert_contains "clearing logged" "cache: cleared" "$(cat "$DATA/log/module.log")"
_g1="$(grep -c '^unbound-control get_option' "$STUB_STATE/calls.log")"
ctl status >/dev/null
assert_eq "cache limit not asked for again" "$_g1" "$(grep -c '^unbound-control get_option' "$STUB_STATE/calls.log")"

# Unbound dies -> redirect removed, Unbound restarted, redirect back.
log_mark="$(wc -l < "$DATA/log/module.log")"
kill "$(cat "$STUB_STATE/unbound.pid")"
wait_for 10 new_log_has "redirect: removed because Unbound is not running" \
    && pass || fail "redirect removed when unbound died"
wait_for 15 jump_present && pass || fail "redirect back after restart"

# A blocklist Unbound cannot load (too-big.example, as if the phone had no
# memory for it) is rolled back. "unbound-control reload" says "ok" first;
# Unbound then exits. The previous blocklist goes back and Unbound is
# started with it before the command returns.
wait_for 10 jump_present
good_conf="$(cat "$DATA/blocklist.conf")"; good_count="$(cat "$DATA/blocklist.count")"
old_pid="$(cat "$STUB_STATE/unbound.pid")"
log_mark="$(wc -l < "$DATA/log/module.log")"
out="$(ctl block-add too-big.example 2>&1)" && fail "unloadable blocklist reported as applied" || pass
assert_contains "error says the previous one is in use" "previous one" "$out"
assert_eq "previous blocklist back" "$good_conf" "$(cat "$DATA/blocklist.conf")"
assert_eq "previous count back" "$good_count" "$(cat "$DATA/blocklist.count")"
[ -f "$STUB_STATE/unbound.pid" ] && [ "$(cat "$STUB_STATE/unbound.pid")" != "$old_pid" ] \
    && ctl status | grep -q '"running":true' && jump_present \
    && pass || fail "Unbound and the redirect back with the previous blocklist"
json="$(ctl status)"
assert_json "status json after a rollback" "$json"
assert_contains "status reports the rollback" '"blocklist_error":"Unbound could not load the new blocklist' "$json"
wait_desc 5 "⚠ $RUNNING · $(blocked_now); the new blocklist did not load · Last list update failed" \
    "module list: the new blocklist did not load"
logged "lists: Unbound could not load the new blocklist" && pass || fail "rollback logged"
# A blocklist that loads ends the report.
assert_ok "blocklist that loads" ctl block-remove too-big.example
assert_contains "report gone once a blocklist loads" '"blocklist_error":""' "$(ctl status)"
wait_desc 5 "$RUNNING · $(blocked_now) · Last list update failed" "module list: report gone once a blocklist loads"
# Unbound restarted by someone else (a settings change, "restart") during
# the reload is no failed load: nothing is rolled back.
touch "$STUB_STATE/restart-on-reload"
assert_ok "restart during the reload" ctl block-add restarted.example
assert_contains "new blocklist kept across that restart" '"restarted.example."' "$(cat "$DATA/blocklist.conf")"
assert_contains "no report for that restart" '"blocklist_error":""' "$(ctl status)"
wait_for 10 jump_present && pass || fail "redirect back after that restart"
ctl block-remove restarted.example >/dev/null
# The same lists again: Unbound, which runs here, is left alone.
ctl rebuild >/dev/null; last_ok="$(sed -n 's/^LAST_UPDATE_OK=//p' "$DATA/settings.conf")"
assert_ok "an update that brings nothing new" update_all
assert_eq "no reload for it" 0 "$(reloads)"
sed -i "s/^LAST_UPDATE_OK=.*/LAST_UPDATE_OK=$last_ok/" "$DATA/settings.conf"      # as it was
# The same from a list update: the update fails, but its downloads were
# fine, so it is not tried again within the hour with the very blocklist
# Unbound could not load.
printf '0.0.0.0 too-big.example\n' > "$STUB_STATE/www/big.txt"
idb="$(ctl list-add "https://lists.example/big.txt" "Big")"
assert_fails "update whose blocklist cannot load" ctl update-lists
json="$(ctl status)"
assert_contains "its downloads count as fine" '"last_update_ok":true' "$json"
assert_contains "update rollback reported" '"blocklist_error":"Unbound could not load the new blocklist' "$json"
assert_not_contains "previous blocklist kept after the update" '"too-big.example."' "$(cat "$DATA/blocklist.conf")"
wait_for 10 jump_present && pass || fail "redirect back after the update's rollback"
ctl list-remove "$idb" >/dev/null
assert_contains "report gone after removing the list" '"blocklist_error":""' "$(ctl status)"
# An update with no lists added (your own blocklist only) reloads like any.
mv "$DATA/lists/sources.list" "$TMP/sources.keep"; : > "$DATA/lists/sources.list"
mark="$(wc -l < "$STUB_STATE/calls.log")"
assert_ok "update with no lists added" ctl update-lists
assert_eq "it reloads keeping the cache" "unbound-control reload_keep_cache" \
    "$(tail -n +"$((mark + 1))" "$STUB_STATE/calls.log" | grep '^unbound-control reload')"
assert_contains "no report for it" '"blocklist_error":""' "$(ctl status)"
mv -f "$TMP/sources.keep" "$DATA/lists/sources.list"
ctl rebuild >/dev/null      # the blocklist with those lists again, for what follows

# User turns the redirect off and on.
assert_eq "redirect off" "redirect: off" "$(ctl redirect off)"
jump_absent && pass || fail "rules gone after redirect off"
wait_desc 5 "Redirect off · Unbound runs, but apps use the network's DNS" "module list: redirect off"
assert_eq "redirect on" "redirect: on" "$(ctl redirect on)"
wait_desc 5 "$RUNNING · $(blocked_now)" "module list: running after redirect on"
# Turned off while a pass that began before it puts the redirect back
# (another app removed the jump): the answer waits for a pass that saw the
# change, so it is "off" and the rules are gone when it comes.
echo 3 > "$STUB_STATE/iptables.slowjump"
iptables -w -t nat -D OUTPUT -j UNBOUND_DNS
before_redirect_off="$(wc -l < "$STUB_STATE/calls.log")"
wake
wait_for 5 eval 'tail -n "+$((before_redirect_off + 1))" "$STUB_STATE/calls.log" | grep -qx "iptables -w -t nat -I OUTPUT -j UNBOUND_DNS"' \
    || fail "redirect off during a repair: the supervisor began putting the jump back"
said="$(ctl redirect off)"
# Taken out again by a pass after the repair, before the answer.
_gone=0
tail -n "+$((before_redirect_off + 1))" "$STUB_STATE/calls.log" | grep -qx "iptables -w -t nat -D OUTPUT -j UNBOUND_DNS" && jump_absent && _gone=1
rm -f "$STUB_STATE/iptables.slowjump"
assert_eq "redirect off during a repair: says off" "redirect: off" "$said"
assert_eq "redirect off during a repair: the repaired jump removed before it answers" 1 "$_gone"
wait_for 5 jump_absent && pass || fail "redirect off during a repair: rules gone"
assert_eq "redirect on after the repair" "redirect: on" "$(ctl redirect on)"

assert_eq "stop" "stopped" "$(ctl stop)"
jump_absent && pass || fail "rules gone after stop"
assert_eq "module list: stopped" "[Stopped · Apps use the network's DNS] $BASE" "$(desc)"
[ -f "$STUB_STATE/unbound.pid" ] && fail "unbound still running after stop" || pass
# Files it reads where they may be gone (a process that ended, a part not
# set up) put no shell error on its stderr.
not_opened="$(grep -E "can.t open|cannot open|open: No such" "$TMP/supervisor.err")"
[ -z "$not_opened" ] && pass || fail "supervisor: no shell errors on its stderr: $not_opened"

# --- daemon: broken config never redirects ---------------------------------------
echo BROKEN >> "$DATA/custom.conf"
: > "$STUB_STATE/calls.log"
bl_before="$(cat "$DATA/blocklist.conf")"
log_mark="$(wc -l < "$DATA/log/module.log")"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 grep -q "unbound: failed to start" "$DATA/log/module.log" && pass || fail "start failure logged"
wait_desc 5 "⚠ Not running · Unbound does not start, so apps use the network's DNS" "module list: not running"
sleep 2; passes 1
jump_absent && pass || fail "no redirect while unbound cannot start"
assert_contains "status shows error" "syntax error" "$(ctl status)"
# The error must stay visible through the supervisor's retries, not vanish
# while a new attempt is starting up.
missing=0
for i in $(seq 1 25); do
    ctl status | grep -q '"error":"[^"]*syntax error' || missing=$((missing + 1))
    sleep 0.4
done
assert_eq "start error stays visible during retries" "0" "$missing"
# Without a blocklist is tried only once three starts in a row have failed
# (one may fail for a reason that passes). Unbound does not start without
# one either, so the blocklist is not why: it stays, and that is not tried
# again at every retry.
wait_for 30 new_log_has 'trying without one' || fail "tried without a blocklist"
assert_eq "tried without a blocklist after three failed starts" 3 \
    "$(sed -n "$((log_mark + 1)),\$p" "$DATA/log/module.log" | sed '/trying without one/q' | grep -c 'unbound: failed to start')"
wait_for 30 eval '[ "$(new_log_count "unbound: failed to start")" -ge 5 ]' || fail "retries go on"
assert_eq "blocklist kept when it is not why" "$bl_before" "$(cat "$DATA/blocklist.conf")"
assert_eq "tried without a blocklist once" "1" "$(new_log_count 'trying without one')"
assert_contains "no blocklist report then" '"blocklist_error":""' "$(ctl status)"
# Fixing the config and asking for a restart retries at once, not after
# the back-off.
sleep 6
sed -i '/BROKEN/d' "$DATA/custom.conf"
ctl restart >/dev/null
wait_for 4 jump_present && pass || fail "restart retries immediately after a fix"
ctl stop >/dev/null

# --- daemon: a blocklist Unbound cannot start with --------------------------------
# One written while Unbound was not running: Unbound starts with the last
# blocklist it loaded instead.
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
good_conf="$(cat "$DATA/blocklist.conf")"; good_count="$(cat "$DATA/blocklist.count")"
ctl stop >/dev/null
# A start that fails for a reason that passes (memory short for a moment
# at boot, Unbound's port not free yet) is no reason to drop the blocklist
# until the next list update: it is tried again.
log_mark="$(wc -l < "$DATA/log/module.log")"
echo 1 > "$STUB_STATE/start-fails"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 15 jump_present && pass || fail "up after a start that failed once"
assert_eq "a start that failed once: blocklist kept" "$good_conf" "$(cat "$DATA/blocklist.conf")"
assert_eq "a start that failed once: its count kept" "$good_count" "$(cat "$DATA/blocklist.count")"
assert_eq "a start that failed once: not tried without one" 0 "$(new_log_count 'trying without one')"
assert_contains "a start that failed once: no blocklist report" '"blocklist_error":""' "$(ctl status)"
ctl stop >/dev/null
# Nor for a new blocklist, written while Unbound was not running, after two.
ctl block-add newer.example >/dev/null
new_conf="$(cat "$DATA/blocklist.conf")"
log_mark="$(wc -l < "$DATA/log/module.log")"
echo 2 > "$STUB_STATE/start-fails"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 25 jump_present && pass || fail "up after two failed starts"
assert_eq "two failed starts: the new blocklist kept" "$new_conf" "$(cat "$DATA/blocklist.conf")"
assert_eq "two failed starts: not tried with the last one loaded" 0 "$(new_log_count 'trying the last one it loaded')"
assert_contains "two failed starts: no blocklist report" '"blocklist_error":""' "$(ctl status)"
rm -f "$STUB_STATE/start-fails"
ctl block-remove newer.example >/dev/null
assert_eq "blocklist as before" "$good_conf" "$(cat "$DATA/blocklist.conf")"
ctl stop >/dev/null
ctl block-add too-big.example >/dev/null        # Unbound is stopped: not loaded
assert_contains "blocklist written while stopped" '"too-big.example."' "$(cat "$DATA/blocklist.conf")"
log_mark="$(wc -l < "$DATA/log/module.log")"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 30 jump_present && pass || fail "Unbound and the redirect up with the last blocklist it loaded"
assert_eq "the last one loaded tried after three failed starts" 3 \
    "$(sed -n "$((log_mark + 1)),\$p" "$DATA/log/module.log" | sed '/trying the last one it loaded/q' | grep -c 'unbound: failed to start')"
assert_eq "last loaded blocklist in use" "$good_conf" "$(cat "$DATA/blocklist.conf")"
assert_eq "last loaded count in use" "$good_count" "$(cat "$DATA/blocklist.count")"
assert_contains "start fallback reported" '"blocklist_error":"Unbound could not load the new blocklist' "$(ctl status)"
wait_desc 5 "⚠ $RUNNING · $(blocked_now); the new blocklist did not load" "module list: started with the last blocklist it loaded"
assert_ok "edit that loads" ctl block-remove too-big.example
assert_contains "report gone once one loads" '"blocklist_error":""' "$(ctl status)"
# The blocklist Unbound last loaded no longer fits (as if less memory were
# free now): Unbound runs without one, until one loads again.
ctl stop >/dev/null
[ "$good_count" -ge 2 ] && pass || fail "test needs a blocklist of 2 or more"
echo $((good_count - 1)) > "$STUB_STATE/max-zones"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 30 jump_present && pass || fail "Unbound and the redirect up without a blocklist"
assert_eq "runs without a blocklist" "0" "$(cat "$DATA/blocklist.count")"
assert_eq "empty blocklist" "server:" "$(cat "$DATA/blocklist.conf")"
assert_contains "running without one reported" '"blocklist_error":"Unbound could not start with the blocklist' "$(ctl status)"
wait_desc 5 "⚠ $RUNNING · Not blocking: the blocklist did not load" "module list: running without a blocklist"
rm -f "$STUB_STATE/max-zones"
assert_ok "rebuild once it fits" ctl rebuild
assert_eq "blocklist back" "$good_conf" "$(cat "$DATA/blocklist.conf")"
assert_contains "report gone after the rebuild" '"blocklist_error":""' "$(ctl status)"
# A list edit while Unbound is still starting waits for it: no rollback.
echo 3 > "$STUB_STATE/start-delay"
ctl restart >/dev/null
starting() { [ -f "$DATA/run/unbound.pid" ] && [ ! -f "$STUB_STATE/unbound.pid" ]; }
wait_for 5 starting && pass || fail "Unbound starting"
assert_ok "edit while Unbound starts" ctl block-add starting.example
assert_contains "edit kept" '"starting.example."' "$(cat "$DATA/blocklist.conf")"
assert_contains "no report for a start in progress" '"blocklist_error":""' "$(ctl status)"
rm -f "$STUB_STATE/start-delay"
ctl block-remove starting.example >/dev/null
ctl stop >/dev/null
# A fallback cut short (the phone shut down meanwhile) left the blocklist
# it held aside: the next start puts it back first.
full_conf="$(cat "$DATA/blocklist.conf")"
ln -f "$DATA/blocklist.conf" "$DATA/run/blocklist.held"; cp "$DATA/blocklist.count" "$DATA/run/blocklist.held.count"
printf 'server:\n' > "$DATA/blocklist.conf.x"; mv -f "$DATA/blocklist.conf.x" "$DATA/blocklist.conf"; echo 0 > "$DATA/blocklist.count"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
assert_eq "held blocklist back after a fallback cut short" "$full_conf" "$(cat "$DATA/blocklist.conf")"
assert_eq "its count back too" "$good_count" "$(cat "$DATA/blocklist.count")"
[ ! -e "$DATA/run/blocklist.held" ] && pass || fail "held name removed after putting it back"
ctl stop >/dev/null
# Cut short before the count was kept: blocklist.conf was not changed yet.
printf 'server:\n' > "$DATA/run/blocklist.held"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
assert_eq "held blocklist without its count not put back" "$full_conf" "$(cat "$DATA/blocklist.conf")"
[ ! -e "$DATA/run/blocklist.held" ] && pass || fail "held name without a count removed"
ctl stop >/dev/null
# A list update since writes a newer blocklist: the held one is dropped.
printf 'server:\n' > "$DATA/run/blocklist.held"; echo 0 > "$DATA/run/blocklist.held.count"
ctl rebuild >/dev/null 2>&1
[ ! -e "$DATA/run/blocklist.held" ] && [ ! -e "$DATA/run/blocklist.held.count" ] && pass \
    || fail "a rebuild drops a held blocklist"
assert_eq "rebuilt blocklist kept" "$full_conf" "$(cat "$DATA/blocklist.conf")"

# --- the test Unbound: does normal resolving work on this network? -----------------
# A second Unbound on port 5336, without control or blocklist, stopped after
# each check. The fake one answers the probe only while it runs.
tu() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/fallback.sh"; "$@" ); }
tu write_test_conf
grep -q 'control\.conf\|blocklist\.conf' "$DATA/test.conf" && fail "test config: no control or blocklist" || pass
grep -q 'include: ".*/test-runtime\.conf"' "$DATA/test.conf" && pass || fail "test config: its own interface"
grep -q 'trust-anchor-file: ".*/test-root\.key"' "$DATA/test.conf" && ! grep -q 'auto-trust-anchor-file' "$DATA/test.conf" && pass || fail "test config: read-only anchor"
grep -q '^    interface: 127\.0\.0\.1@5336$' "$DATA/test-runtime.conf" && pass || fail "test config: port 5336"
grep -q '^    interface: ::1@5336$' "$DATA/test-runtime.conf" && pass || fail "test config: ::1 like the main one"
grep -q 'access-control\|^view:\|interface-\|5339' "$DATA/test-runtime.conf" && fail "test config: no view, no port for hotspot devices" || pass
assert_eq "test config: the main one's do-ip6" "$(grep 'do-ip6\|outgoing-interface' "$DATA/runtime.conf")" "$(grep 'do-ip6\|outgoing-interface' "$DATA/test-runtime.conf")"
assert_eq "test config: anchor copied" "$(cat "$DATA/var/root.key")" "$(cat "$DATA/test-root.key")"
assert_eq "test config: modes" "640 640 640" "$(stat -c %a "$DATA/test.conf" "$DATA/test-runtime.conf" "$DATA/test-root.key" | tr '\n' ' ' | sed 's/ $//')"
grep -q 'custom\.conf' "$DATA/test.conf" && pass || fail "test config: custom.conf used, like the main one"
echo 3 > "$STUB_STATE/probe"
mark="$(wc -l < "$STUB_STATE/calls.log")"
tu test_unbound_check && pass || fail "test Unbound answers"
tail -n "+$((mark + 1))" "$STUB_STATE/calls.log" | grep -q '^dropexec probe .* 5336 ' && pass || fail "asked on port 5336"
tail -n "+$((mark + 1))" "$STUB_STATE/calls.log" | grep -q '^unbound-control flush_' && fail "nothing flushed for a fresh test Unbound" || pass
[ ! -e "$DATA/run/test-unbound.pid" ] && ! test_ub && pass || fail "test Unbound stopped after the check"
echo none > "$STUB_STATE/probe"
tu test_unbound_check && fail "test Unbound cannot resolve" || pass
! test_ub && pass || fail "test Unbound that cannot resolve stopped"
echo 3 > "$STUB_STATE/probe"; echo 30 > "$STUB_STATE/test-start-delay"
start=$(date +%s); UNBOUND_TEST_START_TIMEOUT=2 tu test_unbound_check && fail "slow start counts as not resolving" || pass
[ $(( $(date +%s) - start )) -le 6 ] && pass || fail "slow start given up after the timeout"
! test_ub && pass || fail "slow test Unbound stopped"
# Something else on 127.0.0.1:5336, an app (its own uid), is not taken for
# the test Unbound, which is root's or Unbound's.
echo "   7: 0100007F:14D8 00000000:0000 07 00000000:00000000 00:00000000 00000000 10123        0 999 2 0000000000000000 0" \
    >> "$STUB_STATE/proc_net_udp"
echo 2 > "$STUB_STATE/test-start-delay"
tu test_unbound_check && pass || fail "test Unbound: an app on its port is not taken for it"
sed -i '/ 10123 /d' "$STUB_STATE/proc_net_udp"
rm -f "$STUB_STATE/test-start-delay"
# A test Unbound left by a crash is stopped when the supervisor starts.
sh "$MOD/bin/unbound" -d -c "$DATA/test.conf" & echo $! > "$DATA/run/test-unbound.pid"
wait_for 5 test -f "$STUB_STATE/unbound-test.pid"
ctl start >/dev/null; wait_for 10 jump_present
wait_for 5 eval '! test_ub' && pass || fail "leftover test Unbound stopped at start"
[ ! -e "$DATA/run/test-unbound.pid" ] && pass || fail "leftover's pid file removed"
ctl stop >/dev/null
# A process with that pid that is not a test Unbound is left alone.
sleep 300 & echo $! > "$DATA/run/test-unbound.pid"; other=$!
tu test_unbound_stop
kill -0 "$other" 2>/dev/null && pass || fail "a pid that is not a test Unbound is not killed"
kill "$other"; wait "$other" 2>/dev/null

# --- daemon: Unbound running but unable to resolve ---------------------------------
# Counters are read every second here (counts, probes: ctl_lib.sh).
export UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=1
health_daemon
p0="$(probes)"
counts 100 6; sleep 2; passes 1                           # 6 failures in 100 lookups
assert_eq "a few failures among many lookups: not asked" "$p0" "$(probes)"
counts 110 16                                   # 10 lookups, 10 failures
wait_for 5 sh -c "[ \$(grep -c '^dropexec probe ' '$STUB_STATE/calls.log') -gt $p0 ]" && pass \
    || fail "most lookups failing: Unbound is asked"
assert_contains "asks the local Unbound for a name in .com, as the download user" \
    "dropexec probe 9999 9999 3003 5335 " "$(grep '^dropexec probe ' "$STUB_STATE/calls.log" | tail -n 1)"
grep '^dropexec probe ' "$STUB_STATE/calls.log" | tail -n 1 | grep -Eq ' [0-9a-f]{12}\.com [0-9]+$' && pass \
    || fail "probe name is random under .com: $(grep '^dropexec probe ' "$STUB_STATE/calls.log" | tail -n 1)"
grep -q '^unbound-control flush_infra all$' "$STUB_STATE/calls.log" && pass || fail "servers that stopped answering forgotten before asking"
sleep 2; passes 1
jump_present && not_bypassed && pass || fail "Unbound answers the probe: nothing changes"
# They go on failing (a few names whose servers are gone, say): asked again, but
# Unbound does not lose what it knows of its servers each time.
p1="$(probes)"; forgotten="$(grep -c '^unbound-control flush_infra all$' "$STUB_STATE/calls.log")"; counts 130 34
wait_for 5 eval '[ "$(probes)" -gt "$p1" ]' && pass || fail "still failing: asked again"
assert_eq "still failing: its servers forgotten again only after a while" "$forgotten" "$(grep -c '^unbound-control flush_infra all$' "$STUB_STATE/calls.log")"

health_daemon
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 bypassed && pass || fail "Unbound cannot resolve: redirect held off"
wait_desc 5 "⚠ Not blocking · Unbound cannot resolve on this network, so apps use the network's DNS" "module list: held off"
jump_absent && pass || fail "no redirect while Unbound cannot resolve"
status="$(ctl status)"
assert_json "status while held off" "$status"
assert_contains "status says why" "Unbound cannot resolve names on this network" "$status"
assert_contains "status says apps use the network's DNS" "apps use the network's DNS, without blocking" "$status"
logged "health: Unbound cannot resolve names" && pass || fail "logged"
logged "redirect: held off while Unbound cannot resolve" && pass || fail "redirect hold logged"
echo 3 > "$STUB_STATE/probe"
wait_for 5 jump_present && pass || fail "redirect back once Unbound resolves again"
wait_for 5 not_bypassed && pass || fail "nothing reported once it resolves again"
wait_desc 5 "$RUNNING · $(blocked_now)" "module list: running once it resolves again"
logged "health: Unbound resolves again" && pass || fail "recovery logged"
p1="$(probes)"; sleep 2
assert_eq "failures from before do not count again" "$p1" "$(probes)"

echo none > "$STUB_STATE/probe"; counts 20 20
wait_for 10 bypassed && pass || fail "held off again"
assert_eq "redirect on: held off while it still cannot resolve" "redirect: held off" "$(ctl redirect on)"
[ ! -e "$DATA/run/recheck" ] && pass || fail "the request to ask again was answered"
out="$(ctl settings-apply PREFETCH=0)"
assert_contains "a setting applies while the redirect is held off" '"applied":true' "$out"
assert_contains "setting kept" '"PREFETCH":"0"' "$(ctl settings | grep -o '"settings":{[^}]*}')"
bypassed && pass || fail "still held off with the new Unbound"
# Why it cannot resolve depends on the upstream: recursive needs DNS to any
# server, DNS-over-TLS can be blocked on its own (by port or server name).
status="$(ctl status)"
assert_contains "recursive: the network may allow only its own DNS servers" "only to its own servers" "$status"
assert_not_contains "recursive: encrypted DNS not blamed" "encrypted DNS" "$status"
ctl settings-apply RESOLVER=quad9 >/dev/null
wait_for 10 sh -c "sh '$MOD/ctl.sh' status | grep -q 'the network may block encrypted DNS'" && pass \
    || fail "encrypted: the network may block encrypted DNS: $(ctl status)"
assert_contains "encrypted: Recursive suggested" "choosing Recursive" "$(ctl status)"
assert_not_contains "encrypted: hiding the server name not suggested: the module tries it itself" "Hide server name" "$(ctl status)"
wait_for 20 grep -q "network check: " "$DATA/log/module.log" && pass \
    || fail "encrypted and cannot resolve: the network is checked"
ctl settings-apply HIDE_SNI=1 >/dev/null
wait_for 10 sh -c "sh '$MOD/ctl.sh' status | grep -q 'choosing Recursive'" && pass \
    || fail "server name hidden: Recursive suggested: $(ctl status)"
ctl settings-apply RESOLVER=recursive HIDE_SNI=0 >/dev/null
bypassed && pass || fail "still held off after the resolver changes"
# Falling back off: the redirect comes back, and the failure is reported.
out="$(ctl settings-apply NETWORK_FALLBACK=0)"
assert_contains "falling back can be turned off" '"applied":true' "$out"
wait_for 10 jump_present && pass || fail "redirect back with falling back off"
status="$(ctl status)"
assert_contains "not held off with falling back off" '"bypassed":false' "$status"
assert_contains "still reported" "DNS fails until it can again, as falling back to the network's DNS is off" "$status"
wait_desc 5 "⚠ Cannot resolve on this network · DNS lookups fail until Unbound can resolve" "module list: cannot resolve, falling back off"
echo 3 > "$STUB_STATE/probe"
# After this many failed probes the next one can be over 10 s away (each
# wait doubles); "redirect on" asks at once.
assert_eq "redirect on with falling back off" "redirect: on" "$(ctl redirect on)"
wait_for 10 not_bypassed && pass || fail "report cleared once it resolves"
wait_desc 5 "$RUNNING · $(blocked_now)" "module list: running once it resolves, falling back off"
ctl settings-apply NETWORK_FALLBACK=1 PREFETCH=1 >/dev/null

# "redirect on" asks again at once; the next scheduled probe is 30 s away.
export UNBOUND_HEALTH_RETRY=30
health_daemon
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 bypassed_and_said || fail "held off (slow retries)"
echo 3 > "$STUB_STATE/probe"
assert_eq "redirect on asks again at once" "redirect: on" "$(ctl redirect on)"
not_bypassed && pass || fail "report cleared at once"
# So does a settings change: the new settings may be what lets it resolve.
echo none > "$STUB_STATE/probe"; counts 30 30
wait_for 10 bypassed_and_said || fail "held off again (slow retries)"
sleep 2; probes_before="$(probes)"
assert_contains "held off: a setting applies" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
wait_for 4 eval '[ "$(probes)" -gt "$probes_before" ]' && pass || fail "settings reload: asked again at once"
echo 3 > "$STUB_STATE/probe"; ctl redirect on >/dev/null; ctl settings-apply PREFETCH=1 >/dev/null
export UNBOUND_HEALTH_RETRY=1

# Turning the redirect off ends it; no network at all: no fallback.
echo none > "$STUB_STATE/probe"; counts 40 40
wait_for 10 bypassed
assert_eq "redirect off while held off" "redirect: off" "$(ctl redirect off)"
wait_for 5 not_bypassed && pass || fail "turning the redirect off clears the report"
echo 3 > "$STUB_STATE/probe"; ctl redirect on >/dev/null
health_daemon
echo none > "$STUB_STATE/probe"; echo none > "$STUB_STATE/default-network"
p1="$(probes)"; counts 10 10
wait_for 5 sh -c "[ \$(grep -c '^dropexec probe ' '$STUB_STATE/calls.log') -ge $((p1 + 2)) ]"
sleep 1; passes 1
jump_present && not_bypassed && pass || fail "without a network, the redirect stays"
rm -f "$STUB_STATE/default-network"; echo 3 > "$STUB_STATE/probe"
ctl stop >/dev/null
unset UNBOUND_HEALTH UNBOUND_HEALTH_RETRY

done_testing
