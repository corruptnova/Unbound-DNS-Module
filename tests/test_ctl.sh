#!/bin/sh
# ctl.sh against fake iptables / settings / unbound / curl (tests/stubs).
. "${TESTS_DIR:-$(dirname "$0")}/lib.sh"

MOD="$TMP/module"
cp -R "$REPO_DIR/module" "$MOD"
mkdir -p "$MOD/bin"
cp "$TESTS_DIR"/stubs/bin/* "$MOD/bin/"
printf 'abi=x86_64\nunbound=1.26.2 openssl=3.5.9\n' > "$MOD/bin/BUILDINFO"
BASE="Private resolver. Open the WebUI."
printf 'id=unbound-dns\nversion=v1.26.2-r1\ndescription=%s\nupdateJson=https://example.org/u.json\n' \
    "$BASE" > "$MOD/module.prop"

export STUB_STATE="$TMP/state"
export UNBOUND_MODDIR="$MOD" UNBOUND_DATA="$TMP/data" UNBOUND_APPDATA="$TMP/appdata" UNBOUND_USERDATA="$TMP/userdata"
export UNBOUND_NO_BUSYBOX_REEXEC=1 UNBOUND_POLL=1 UNBOUND_START_TIMEOUT=5 UNBOUND_APPLY_TIMEOUT=10
export UNBOUND_IF_INET6="$TMP/if_inet6" UNBOUND_CA_BUNDLE="$TMP/ca.pem"
export UNBOUND_FIB_TRIE="$TMP/fib_trie"
export UNBOUND_PROC_NET_UDP="$STUB_STATE/proc_net_udp"
mkdir -p "$TMP/cg/v2" "$TMP/cg/acct"; : > "$TMP/cg/v2/cgroup.procs"; : > "$TMP/cg/acct/cgroup.procs"
export UNBOUND_CGROUPS="$TMP/cg/v2 $TMP/cg/acct $TMP/cg/missing"
export PATH="$TESTS_DIR/stubs:$PATH"
mkdir -p "$STUB_STATE/www" "$STUB_STATE/settings" "$TMP/appdata/com.android.captiveportallogin"
# The same app for a second user on the phone (its own uid).
mkdir -p "$TMP/userdata/10/com.android.captiveportallogin"; chown 1010099 "$TMP/userdata/10/com.android.captiveportallogin"
echo hostname > "$STUB_STATE/settings/private_dns_mode"
echo dns.example.net > "$STUB_STATE/settings/private_dns_specifier"
echo "fake" > "$TMP/ca.pem"
printf '00000000000000000000000000000001 01 80 10 80       lo\n' > "$TMP/if_inet6"
cat > "$TMP/fib_trie" <<'EOF'
Main:
  +-- 0.0.0.0/0 3 0 5
     +-- 192.168.1.0/24 2 0 2
        |-- 192.168.1.0
           /32 link BROADCAST
           /24 link UNICAST
        |-- 192.168.1.23
           /32 host LOCAL
        |-- 192.168.1.255
           /32 link BROADCAST
EOF

ctl() { sh "$MOD/ctl.sh" "$@"; }
# wake: what ctl.sh does after a change: the supervisor looks at once.
wake() { ( . "$MOD/lib/common.sh"; wake_daemon ); }
# supervisors: how many supervisors (ctl.sh daemon) of this test run. Their
# forks (Unbound's keeper; with busybox, a sleep) keep their command line:
# one whose parent is a supervisor is not counted, nor one gone meanwhile.
supervisors() {
    _sp=" "
    for _c in /proc/[0-9]*/cmdline; do
        case "$(tr '\0' ' ' 2>/dev/null < "$_c")" in
            *"$MOD/ctl.sh daemon "*) _c="${_c#/proc/}"; _sp="$_sp${_c%/cmdline} " ;;
        esac
    done
    _sn=0
    for _c in $_sp; do
        _pp="$(awk '{ sub(/.*\) /, ""); print $2 }' "/proc/$_c/stat" 2>/dev/null)"
        [ -n "$_pp" ] || continue                   # ended meanwhile
        case "$_sp" in *" $_pp "*) ;; *) _sn=$((_sn + 1)) ;; esac
    done
    echo "$_sn"
}
D="$UNBOUND_DATA"
nat() { cat "$STUB_STATE/$1/nat/$2" 2>/dev/null; }

# wait_for SECONDS CMD...: poll until CMD succeeds.
wait_for() {
    _s="$1"; shift; _i=0
    while [ "$_i" -lt "$((_s * 5))" ]; do "$@" && return 0; sleep 0.2; _i=$((_i + 1)); done
    return 1
}
jump_present() { grep -qx -- '-j UNBOUND_DNS' "$STUB_STATE/iptables/nat/OUTPUT" 2>/dev/null; }
jump_absent() { ! jump_present; }
# lock_holder NAME: a live holder of run/NAME.lock until release_holder (at
# most 120 s): a test releases it when it has seen what it waits for, never
# on a timer. It takes the lock as the module does (mkdir, never -p: the
# daemon may hold it for a moment, and must not lose it; then the pid file
# with noclobber, as some mkdirs say they made a folder another just made),
# and is the holder once its pid is in the lock.
lock_holder() {
    rm -f "$D/run/$1.release"
    sh -c 'l="$1/run/$2.lock"; i=0
           until mkdir "$l" 2>/dev/null && ( set -C; echo $$ > "$l/pid" ) 2>/dev/null; do
               p="$(cat "$l/pid" 2>/dev/null)"; [ -z "$p" ] || [ -d "/proc/$p" ] || rm -rf "$l"
               sleep 0.1; i=$((i+1)); [ $i -lt 300 ] || exit 1
           done
           i=0
           while [ ! -f "$1/run/$2.release" ] && [ $i -lt 600 ]; do sleep 0.2; i=$((i+1)); done
           rm -rf "$l" "$1/run/$2.release"' ctl.sh "$D" "$1" & _holder=$!
    wait_for 35 holds_lock "$1"
}
holds_lock() { [ "$(cat "$D/run/$1.lock/pid" 2>/dev/null)" = "$_holder" ]; }
release_holder() { touch "$D/run/$1.release"; wait "$_holder"; }
# fail_context: printed after each of the first failures (lib.sh's fail):
# the module log's last lines and the last calls the stubs saw.
fail_context() {
    [ -s "$D/log/module.log" ] && tail -n 12 "$D/log/module.log" | sed 's/^/    log  | /'
    [ -s "$STUB_STATE/calls.log" ] && tail -n 8 "$STUB_STATE/calls.log" | sed 's/^/    call | /'
    return 0
}
# What the root manager's module list shows: module.prop's description.
desc() { sed -n 's/^description=//p' "$MOD/module.prop"; }
desc_is() { [ "$(desc)" = "$1" ]; }
# wait_desc SECONDS TEXT DESCRIPTION: the status in front of the description.
wait_desc() {
    wait_for "$1" desc_is "[$2] $BASE" && pass || fail "$3 (module list shows: $(desc))"
}
# blocked_now: what the status says about the blocklist (small counts).
blocked_now() {
    case "$(cat "$D/blocklist.count")" in
        0) echo "No blocklist" ;; 1) echo "1 domain blocked" ;; *) echo "$(cat "$D/blocklist.count") domains blocked" ;;
    esac
}
RUNNING="Running · Recursive (on this phone)"

# --- setup ---------------------------------------------------------------------
assert_ok "setup" ctl setup
for f in unbound.conf control.conf custom.conf runtime.conf blocklist.conf var/root.key lists/sources.list lists/allow.list; do
    [ -f "$D/$f" ] && pass || fail "setup created $f"
done
assert_contains "runtime has ::1" "interface: ::1@5335" "$(cat "$D/runtime.conf")"
: > "$TMP/if_inet6"
ctl setup
assert_not_contains "no ::1 without loopback v6" "::1" "$(cat "$D/runtime.conf")"
printf '00000000000000000000000000000001 01 80 10 80       lo\n' > "$TMP/if_inet6"
# Unbound's config files are replaced whole, never rewritten in place: a
# start, or a list update's reload, never reads one half-written.
_i1="$(stat -c %i "$D/unbound.conf")"; _i2="$(stat -c %i "$D/runtime.conf")"
ctl setup
[ "$(stat -c %i "$D/unbound.conf")" != "$_i1" ] && pass || fail "unbound.conf replaced whole"
[ "$(stat -c %i "$D/runtime.conf")" != "$_i2" ] && pass || fail "runtime.conf replaced whole"
assert_eq "config files Unbound's to read" "640 3003 640 3003" \
    "$(stat -c '%a %g' "$D/unbound.conf" "$D/runtime.conf" | tr '\n' ' ' | sed 's/ $//')"
ls "$D"/*.tmp.* >/dev/null 2>&1 && fail "config files: nothing left over" || pass
echo "# my settings" >> "$D/custom.conf"
ctl setup
assert_contains "custom.conf preserved" "# my settings" "$(cat "$D/custom.conf")"

# --- input validation ----------------------------------------------------------
before="$(cat "$D/lists/sources.list")"
for bad in "https://x.com/a'; rm -rf /" 'https://x.com/$(id)' 'https://x.com/`id`' \
           "http://plain.example.com/list.txt" "https://x.com/a b" "ftp://x.com/l" \
           "https://x.com/a
https://evil.com/" "" "javascript:alert(1)"; do
    assert_fails "reject url: $bad" ctl list-add "$bad"
done
assert_fails "reject name with quote" ctl list-add "https://x.com/l.txt" "bad'name"
assert_fails "reject name with \$()" ctl list-add "https://x.com/l.txt" 'a$(id)'
assert_eq "sources untouched" "$before" "$(cat "$D/lists/sources.list")"
for bad in "a.com;reboot" "a.com'" '$(id).com' "nodot" "a..com" "-a.com" "a.com
b.com"; do
    assert_fails "reject domain: $bad" ctl allow-add "$bad"
done
assert_eq "allowlist untouched" "" "$(cat "$D/lists/allow.list")"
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
assert_contains "default name from host" "lists.example" "$(cat "$D/lists/sources.list")"

assert_ok "update-lists" ctl update-lists
assert_contains "curl runs unprivileged (nobody, inet group)" \
    "dropexec run 9999 9999 3003 $MOD/bin/curl -q " "$(grep "^dropexec run" "$STUB_STATE/calls.log")"
assert_contains "curl gets the CA bundle on fd 3" "--cacert /proc/self/fd/3" "$(grep "^dropexec run" "$STUB_STATE/calls.log")"
conf="$(cat "$D/blocklist.conf")"
assert_contains "blocks hosts entry" 'local-zone: "ads.example.com." always_nxdomain' "$conf"
assert_contains "blocks abp entry" 'local-zone: "example.org." always_nxdomain' "$conf"
assert_contains "list exception allowed" 'local-zone: "safe.example.org." transparent' "$conf"
assert_not_contains "covered subdomain pruned" "cdn.ok.example.org" "$conf"
assert_eq "blocked count" "3" "$(cat "$D/blocklist.count")"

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
mkdir -p "$D/run/update.lock"; echo "$_other" > "$D/run/update.lock/pid"
assert_contains "stale lock: not updating" '"updating":false' "$(ctl status)"
assert_ok "stale lock taken over" ctl update-lists
kill "$_other" 2>/dev/null; wait "$_other" 2>/dev/null
# A lock held by a live ctl.sh is respected.
sh -c 'mkdir -p "$1/run/update.lock"; echo $$ > "$1/run/update.lock/pid"; sleep 30; :' ctl.sh "$D" & _holder=$!
for _i in 1 2 3 4 5; do [ -f "$D/run/update.lock/pid" ] && break; sleep 1; done
assert_contains "live lock: updating" '"updating":true' "$(ctl status)"
kill "$_holder" 2>/dev/null; wait "$_holder" 2>/dev/null; rm -rf "$D/run/update.lock"

# A failing download keeps the last good copy and records the error.
touch "$STUB_STATE/curl.fail"
assert_fails "update with failing download" ctl update-lists --force
assert_eq "blocklist kept after failure" "$conf" "$(cat "$D/blocklist.conf")"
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

assert_ok "allow-add" ctl allow-add Track.Example.com
assert_not_contains "allowlisted name unblocked" '"track.example.com."' "$(cat "$D/blocklist.conf")"
assert_eq "allowlist stored normalised" "track.example.com" "$(cat "$D/lists/allow.list")"
assert_ok "allow-remove" ctl allow-remove track.example.com
assert_contains "block back after allow-remove" '"track.example.com."' "$(cat "$D/blocklist.conf")"

assert_ok "disable list" ctl list-enable "$id2" 0
assert_not_contains "disabled list not applied" '"example.org."' "$(cat "$D/blocklist.conf")"
assert_ok "enable list" ctl list-enable "$id2" 1
assert_ok "remove list" ctl list-remove "$id1"
assert_not_contains "removed list gone" "ads.example.com" "$(cat "$D/blocklist.conf")"

# Own blocklist: domain + subdomains, "*." accepted, patterns rejected.
assert_ok "block-add wildcard form" ctl block-add "*.Own-Block.Example.net"
assert_eq "own block stored normalised" "own-block.example.net" "$(cat "$D/lists/block.list")"
assert_contains "own block applied" 'local-zone: "own-block.example.net." always_nxdomain' "$(cat "$D/blocklist.conf")"
assert_contains "own block in lists json" '"block":["own-block.example.net"]' "$(ctl lists)"
for bad in "ads*.example.com" "*tracker*" "a.com;reboot" '$(id).com' "nodot" "*." "a.com
b.com"; do
    assert_fails "reject own block: $bad" ctl block-add "$bad"
done
assert_eq "own blocklist untouched by bad input" "own-block.example.net" "$(cat "$D/lists/block.list")"
# Allowlist on the same name wins; own block under an allowed parent wins.
ctl allow-add own-block.example.net >/dev/null
assert_not_contains "exact tie goes to the allowlist" '"own-block.example.net." always' "$(cat "$D/blocklist.conf")"
ctl allow-remove own-block.example.net >/dev/null
ctl allow-add example.org >/dev/null
ctl block-add ads.example.org >/dev/null
assert_contains "own block beats allowed parent" '"ads.example.org." always_nxdomain' "$(cat "$D/blocklist.conf")"
ctl allow-remove example.org >/dev/null
# A downloaded list's exception (@@||safe.example.org^) never undoes your
# own block of that name.
assert_contains "list exception applies" '"safe.example.org." transparent' "$(cat "$D/blocklist.conf")"
ctl block-add safe.example.org >/dev/null
assert_not_contains "own block beats a list exception" '"safe.example.org." transparent' "$(cat "$D/blocklist.conf")"
ctl block-remove safe.example.org >/dev/null
assert_contains "list exception back after block-remove" '"safe.example.org." transparent' "$(cat "$D/blocklist.conf")"
assert_ok "block-remove" ctl block-remove own-block.example.net
assert_eq "own block removed" "ads.example.org" "$(cat "$D/lists/block.list")"
ctl block-remove ads.example.org >/dev/null

mkdir -p "$D/lists/local"
printf 'local-block.example\n' > "$D/lists/local/mine.txt"
ctl rebuild
assert_contains "local file applied" '"local-block.example."' "$(cat "$D/blocklist.conf")"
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
# shellcheck disable=SC2154  # _tg is set by thousands (daemon.sh)
assert_eq "counts with thousands separators" "0 7 999 1,000 12,345 312,456 1,234,567" \
    "$( . "$MOD/lib/common.sh"; . "$MOD/lib/daemon.sh"
        for n in 0 7 999 1000 12345 312456 1234567; do thousands "$n"; printf '%s ' "$_tg"; done | sed 's/ $//')"

# --- the network's DNS servers, read from dumpsys ----------------------------------
# The stub also lists a second network (192.0.2.99), which must never be read.
# shellcheck disable=SC2154  # _nd_* are set by netdns_read (fallback.sh)
nd() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/fallback.sh"; netdns_read; echo "rc=$? net=$_nd_net dns=$_nd_dns lan=$_nd_lan domains=$_nd_domains" ); }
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
# shellcheck disable=SC2154  # _nk is set by net_key (localnames.sh)
nk() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/localnames.sh"; net_key; echo "$_nk" ); }
k1="$(nk)"; m="$(wc -l < "$STUB_STATE/calls.log")"
assert_eq "net_key: same files, same key" "$k1" "$(nk)"
assert_eq "net_key: no dumpsys call" "" "$(tail -n "+$((m + 1))" "$STUB_STATE/calls.log")"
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
cp "$D/custom.conf" "$TMP/custom.keep"
csr() { cat > "$D/custom.conf"; up_net custom_sets_root && echo yes || echo no; }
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
rm -f "$D/custom.conf"
assert_eq "custom root: no custom.conf" no "$(up_net custom_sets_root && echo yes || echo no)"
# The zones custom.conf sets up itself, which the local names leave alone:
# forward and stub zones by name, local-zone and domain-insecure; lowercase,
# with one final dot. Comments, quoted text inside other values, other
# clauses' names (auth-zone) and a refused custom.conf do not count.
cz() { cat > "$D/custom.conf"; up_net custom_zones; }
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
rm -f "$D/custom.conf"
assert_eq "custom zones: no custom.conf" "" "$(up_net custom_zones)"
cp "$TMP/custom.keep" "$D/custom.conf"

# --- daemon: start, redirect, private DNS ----------------------------------------
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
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
# socketless_ok FILE: in our chain FILE, packets without a socket (the
# kernel's last ACK or reset of a connection already closed: no uid to
# match) are let through after the exempt uids and before any reject. Else
# the server never hears them, sends again for minutes, and each one can
# wake the phone (seen: Unbound's closed DNS-over-TLS connections).
socketless_ok() {
    awk '/--uid-owner/ { u = NR } $0 == "-m owner ! --socket-exists -j RETURN" { s = NR } /REJECT/ && !j { j = NR }
        END { if (u && s > u && s < j) print "ok"; else print "uids to " u ", socketless at " s ", rejects from " j }' "$1"
}
for fam in iptables ip6tables; do
    assert_eq "$fam dot: packets without a socket let through, after the uids, before the reject" ok \
        "$(socketless_ok "$STUB_STATE/$fam/filter/UNBOUND_DOT")"
done
# NAT64 discovery (ipv4only.arpa) goes to the network's DNS64, ahead of the redirect.
# Only as the question name: right after the DNS header.
for fam in iptables ip6tables; do
    if [ "$fam" = iptables ]; then at=40; else at=60; fi
    nat64_rule="-p udp --dport 53 -m string --algo bm --icase --from $at --to $((at + 15)) --hex-string |08|ipv4only|04|arpa|00| -m string --algo bm --icase --from $((at + 1)) --to 65535 ! --hex-string |08|ipv4only|04|arpa|00| -j RETURN"
    r="$(nat $fam UNBOUND_DNS)"
    assert_contains "$fam: NAT64 discovery bypass" "$nat64_rule" "$r"
    first_redirect="$(echo "$r" | grep -n REDIRECT | head -n 1 | cut -d: -f1)"
    bypass_line="$(echo "$r" | grep -n ipv4only | cut -d: -f1)"
    [ -n "$bypass_line" ] && [ "$bypass_line" -lt "$first_redirect" ] && pass || fail "$fam: bypass must come before REDIRECT"
done
pd_off() { [ "$(cat "$STUB_STATE/settings/private_dns_mode")" = off ]; }
wait_for 5 pd_off && pass || fail "private dns turned off"
assert_eq "private dns saved" "hostname" "$(sed -n 's/^PRIVATE_DNS_SAVED=//p' "$D/settings.conf")"

json="$(ctl status)"
assert_json "status json" "$json"
assert_contains "status running" '"running":true' "$json"
assert_contains "status redirect" '"redirect_active":true' "$json"
assert_contains "status: falling back on by default" '"network_fallback":true' "$json"
# Statistics keep counting across reloads (list updates) and restarts.
stub_counts() { echo "$1" > "$STUB_STATE/ub.queries"; echo "$2" > "$STUB_STATE/ub.hits"; }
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
assert_contains "clearing logged" "cache: cleared" "$(cat "$D/log/module.log")"
_g1="$(grep -c '^unbound-control get_option' "$STUB_STATE/calls.log")"
ctl status >/dev/null
assert_eq "cache limit not asked for again" "$_g1" "$(grep -c '^unbound-control get_option' "$STUB_STATE/calls.log")"

# Unbound dies -> redirect removed, Unbound restarted, redirect back.
log_mark="$(wc -l < "$D/log/module.log")"
new_log_has() { tail -n +"$((log_mark + 1))" "$D/log/module.log" | grep -q "$1"; }
new_log_count() { tail -n +"$((log_mark + 1))" "$D/log/module.log" | grep -c "$1"; }
kill "$(cat "$STUB_STATE/unbound.pid")"
wait_for 10 new_log_has "redirect: removed because Unbound is not running" \
    && pass || fail "redirect removed when unbound died"
wait_for 15 jump_present && pass || fail "redirect back after restart"

# A blocklist Unbound cannot load (too-big.example, as if the phone had no
# memory for it) is rolled back. "unbound-control reload" says "ok" first;
# Unbound then exits. The previous blocklist goes back and Unbound is
# started with it before the command returns.
wait_for 10 jump_present
good_conf="$(cat "$D/blocklist.conf")"; good_count="$(cat "$D/blocklist.count")"
old_pid="$(cat "$STUB_STATE/unbound.pid")"
log_mark="$(wc -l < "$D/log/module.log")"
out="$(ctl block-add too-big.example 2>&1)" && fail "unloadable blocklist reported as applied" || pass
assert_contains "error says the previous one is in use" "previous one" "$out"
assert_eq "previous blocklist back" "$good_conf" "$(cat "$D/blocklist.conf")"
assert_eq "previous count back" "$good_count" "$(cat "$D/blocklist.count")"
[ -f "$STUB_STATE/unbound.pid" ] && [ "$(cat "$STUB_STATE/unbound.pid")" != "$old_pid" ] \
    && ctl status | grep -q '"running":true' && jump_present \
    && pass || fail "Unbound and the redirect back with the previous blocklist"
json="$(ctl status)"
assert_json "status json after a rollback" "$json"
assert_contains "status reports the rollback" '"blocklist_error":"Unbound could not load the new blocklist' "$json"
wait_desc 5 "⚠ $RUNNING · $(blocked_now); the new blocklist did not load · Last list update failed" \
    "module list: the new blocklist did not load"
new_log_has "lists: Unbound could not load the new blocklist" && pass || fail "rollback logged"
# A blocklist that loads ends the report.
assert_ok "blocklist that loads" ctl block-remove too-big.example
assert_contains "report gone once a blocklist loads" '"blocklist_error":""' "$(ctl status)"
wait_desc 5 "$RUNNING · $(blocked_now) · Last list update failed" "module list: report gone once a blocklist loads"
# Unbound restarted by someone else (a settings change, "restart") during
# the reload is no failed load: nothing is rolled back.
touch "$STUB_STATE/restart-on-reload"
assert_ok "restart during the reload" ctl block-add restarted.example
assert_contains "new blocklist kept across that restart" '"restarted.example."' "$(cat "$D/blocklist.conf")"
assert_contains "no report for that restart" '"blocklist_error":""' "$(ctl status)"
wait_for 10 jump_present && pass || fail "redirect back after that restart"
ctl block-remove restarted.example >/dev/null
# The same from a list update: the update fails, but its downloads were
# fine, so it is not tried again within the hour with the very blocklist
# Unbound could not load.
printf '0.0.0.0 too-big.example\n' > "$STUB_STATE/www/big.txt"
idb="$(ctl list-add "https://lists.example/big.txt" "Big")"
assert_fails "update whose blocklist cannot load" ctl update-lists
json="$(ctl status)"
assert_contains "its downloads count as fine" '"last_update_ok":true' "$json"
assert_contains "update rollback reported" '"blocklist_error":"Unbound could not load the new blocklist' "$json"
assert_not_contains "previous blocklist kept after the update" '"too-big.example."' "$(cat "$D/blocklist.conf")"
wait_for 10 jump_present && pass || fail "redirect back after the update's rollback"
ctl list-remove "$idb" >/dev/null
assert_contains "report gone after removing the list" '"blocklist_error":""' "$(ctl status)"
# An update with no lists added (your own blocklist only) reloads like any.
mv "$D/lists/sources.list" "$TMP/sources.keep"; : > "$D/lists/sources.list"
_m="$(wc -l < "$STUB_STATE/calls.log")"
assert_ok "update with no lists added" ctl update-lists
assert_eq "it reloads keeping the cache" "unbound-control reload_keep_cache" \
    "$(tail -n +"$((_m + 1))" "$STUB_STATE/calls.log" | grep '^unbound-control reload')"
assert_contains "no report for it" '"blocklist_error":""' "$(ctl status)"
mv -f "$TMP/sources.keep" "$D/lists/sources.list"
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
_mk="$(wc -l < "$STUB_STATE/calls.log")"
wake
wait_for 5 eval 'tail -n "+$((_mk + 1))" "$STUB_STATE/calls.log" | grep -qx "iptables -w -t nat -I OUTPUT -j UNBOUND_DNS"' \
    || fail "redirect off during a repair: the supervisor began putting the jump back"
_r="$(ctl redirect off)"
# Taken out again by a pass after the repair, before the answer.
_gone=0
tail -n "+$((_mk + 1))" "$STUB_STATE/calls.log" | grep -qx "iptables -w -t nat -D OUTPUT -j UNBOUND_DNS" && jump_absent && _gone=1
rm -f "$STUB_STATE/iptables.slowjump"
assert_eq "redirect off during a repair: says off" "redirect: off" "$_r"
assert_eq "redirect off during a repair: the repaired jump removed before it answers" 1 "$_gone"
wait_for 5 jump_absent && pass || fail "redirect off during a repair: rules gone"
assert_eq "redirect on after the repair" "redirect: on" "$(ctl redirect on)"

assert_eq "stop" "stopped" "$(ctl stop)"
jump_absent && pass || fail "rules gone after stop"
assert_eq "module list: stopped" "[Stopped · Apps use the network's DNS] $BASE" "$(desc)"
[ -f "$STUB_STATE/unbound.pid" ] && fail "unbound still running after stop" || pass

# --- daemon: broken config never redirects ---------------------------------------
echo BROKEN >> "$D/custom.conf"
: > "$STUB_STATE/calls.log"
bl_before="$(cat "$D/blocklist.conf")"
log_mark="$(wc -l < "$D/log/module.log")"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 grep -q "unbound: failed to start" "$D/log/module.log" && pass || fail "start failure logged"
wait_desc 5 "⚠ Not running · Unbound does not start, so apps use the network's DNS" "module list: not running"
sleep 2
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
    "$(sed -n "$((log_mark + 1)),\$p" "$D/log/module.log" | sed '/trying without one/q' | grep -c 'unbound: failed to start')"
wait_for 30 eval '[ "$(new_log_count "unbound: failed to start")" -ge 5 ]' || fail "retries go on"
assert_eq "blocklist kept when it is not why" "$bl_before" "$(cat "$D/blocklist.conf")"
assert_eq "tried without a blocklist once" "1" "$(new_log_count 'trying without one')"
assert_contains "no blocklist report then" '"blocklist_error":""' "$(ctl status)"
# Fixing the config and asking for a restart retries at once, not after
# the back-off.
sleep 6
sed -i '/BROKEN/d' "$D/custom.conf"
ctl restart >/dev/null
wait_for 4 jump_present && pass || fail "restart retries immediately after a fix"
ctl stop >/dev/null

# --- daemon: a blocklist Unbound cannot start with --------------------------------
# One written while Unbound was not running: Unbound starts with the last
# blocklist it loaded instead.
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
good_conf="$(cat "$D/blocklist.conf")"; good_count="$(cat "$D/blocklist.count")"
ctl stop >/dev/null
# A start that fails for a reason that passes (memory short for a moment
# at boot, Unbound's port not free yet) is no reason to drop the blocklist
# until the next list update: it is tried again.
log_mark="$(wc -l < "$D/log/module.log")"
echo 1 > "$STUB_STATE/start-fails"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 15 jump_present && pass || fail "up after a start that failed once"
assert_eq "a start that failed once: blocklist kept" "$good_conf" "$(cat "$D/blocklist.conf")"
assert_eq "a start that failed once: its count kept" "$good_count" "$(cat "$D/blocklist.count")"
assert_eq "a start that failed once: not tried without one" 0 "$(new_log_count 'trying without one')"
assert_contains "a start that failed once: no blocklist report" '"blocklist_error":""' "$(ctl status)"
ctl stop >/dev/null
# Nor for a new blocklist, written while Unbound was not running, after two.
ctl block-add newer.example >/dev/null
new_conf="$(cat "$D/blocklist.conf")"
log_mark="$(wc -l < "$D/log/module.log")"
echo 2 > "$STUB_STATE/start-fails"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 25 jump_present && pass || fail "up after two failed starts"
assert_eq "two failed starts: the new blocklist kept" "$new_conf" "$(cat "$D/blocklist.conf")"
assert_eq "two failed starts: not tried with the last one loaded" 0 "$(new_log_count 'trying the last one it loaded')"
assert_contains "two failed starts: no blocklist report" '"blocklist_error":""' "$(ctl status)"
rm -f "$STUB_STATE/start-fails"
ctl block-remove newer.example >/dev/null
assert_eq "blocklist as before" "$good_conf" "$(cat "$D/blocklist.conf")"
ctl stop >/dev/null
ctl block-add too-big.example >/dev/null        # Unbound is stopped: not loaded
assert_contains "blocklist written while stopped" '"too-big.example."' "$(cat "$D/blocklist.conf")"
log_mark="$(wc -l < "$D/log/module.log")"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 30 jump_present && pass || fail "Unbound and the redirect up with the last blocklist it loaded"
assert_eq "the last one loaded tried after three failed starts" 3 \
    "$(sed -n "$((log_mark + 1)),\$p" "$D/log/module.log" | sed '/trying the last one it loaded/q' | grep -c 'unbound: failed to start')"
assert_eq "last loaded blocklist in use" "$good_conf" "$(cat "$D/blocklist.conf")"
assert_eq "last loaded count in use" "$good_count" "$(cat "$D/blocklist.count")"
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
assert_eq "runs without a blocklist" "0" "$(cat "$D/blocklist.count")"
assert_eq "empty blocklist" "server:" "$(cat "$D/blocklist.conf")"
assert_contains "running without one reported" '"blocklist_error":"Unbound could not start with the blocklist' "$(ctl status)"
wait_desc 5 "⚠ $RUNNING · Not blocking: the blocklist did not load" "module list: running without a blocklist"
rm -f "$STUB_STATE/max-zones"
assert_ok "rebuild once it fits" ctl rebuild
assert_eq "blocklist back" "$good_conf" "$(cat "$D/blocklist.conf")"
assert_contains "report gone after the rebuild" '"blocklist_error":""' "$(ctl status)"
# A list edit while Unbound is still starting waits for it: no rollback.
echo 3 > "$STUB_STATE/start-delay"
ctl restart >/dev/null
starting() { [ -f "$D/run/unbound.pid" ] && [ ! -f "$STUB_STATE/unbound.pid" ]; }
wait_for 5 starting && pass || fail "Unbound starting"
assert_ok "edit while Unbound starts" ctl block-add starting.example
assert_contains "edit kept" '"starting.example."' "$(cat "$D/blocklist.conf")"
assert_contains "no report for a start in progress" '"blocklist_error":""' "$(ctl status)"
rm -f "$STUB_STATE/start-delay"
ctl block-remove starting.example >/dev/null
ctl stop >/dev/null
# A fallback cut short (the phone shut down meanwhile) left the blocklist
# it held aside: the next start puts it back first.
full_conf="$(cat "$D/blocklist.conf")"
ln -f "$D/blocklist.conf" "$D/run/blocklist.held"; cp "$D/blocklist.count" "$D/run/blocklist.held.count"
printf 'server:\n' > "$D/blocklist.conf.x"; mv -f "$D/blocklist.conf.x" "$D/blocklist.conf"; echo 0 > "$D/blocklist.count"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
assert_eq "held blocklist back after a fallback cut short" "$full_conf" "$(cat "$D/blocklist.conf")"
assert_eq "its count back too" "$good_count" "$(cat "$D/blocklist.count")"
[ ! -e "$D/run/blocklist.held" ] && pass || fail "held name removed after putting it back"
ctl stop >/dev/null
# Cut short before the count was kept: blocklist.conf was not changed yet.
printf 'server:\n' > "$D/run/blocklist.held"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
assert_eq "held blocklist without its count not put back" "$full_conf" "$(cat "$D/blocklist.conf")"
[ ! -e "$D/run/blocklist.held" ] && pass || fail "held name without a count removed"
ctl stop >/dev/null
# A list update since writes a newer blocklist: the held one is dropped.
printf 'server:\n' > "$D/run/blocklist.held"; echo 0 > "$D/run/blocklist.held.count"
ctl rebuild >/dev/null 2>&1
[ ! -e "$D/run/blocklist.held" ] && [ ! -e "$D/run/blocklist.held.count" ] && pass \
    || fail "a rebuild drops a held blocklist"
assert_eq "rebuilt blocklist kept" "$full_conf" "$(cat "$D/blocklist.conf")"

# --- the test Unbound: does normal resolving work on this network? -----------------
# A second Unbound on port 5336, without control or blocklist, stopped after
# each check. The fake one answers the probe only while it runs.
tu() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/fallback.sh"; "$@" ); }
test_ub() { pgrep -f "unbound -d -c $D/test\\.conf" >/dev/null; }
tu write_test_conf
grep -q 'control\.conf\|blocklist\.conf' "$D/test.conf" && fail "test config: no control or blocklist" || pass
grep -q 'include: ".*/test-runtime\.conf"' "$D/test.conf" && pass || fail "test config: its own interface"
grep -q 'trust-anchor-file: ".*/test-root\.key"' "$D/test.conf" && ! grep -q 'auto-trust-anchor-file' "$D/test.conf" && pass || fail "test config: read-only anchor"
grep -q '^    interface: 127\.0\.0\.1@5336$' "$D/test-runtime.conf" && pass || fail "test config: port 5336"
grep -q '^    interface: ::1@5336$' "$D/test-runtime.conf" && pass || fail "test config: ::1 like the main one"
assert_eq "test config: the main one's do-ip6" "$(grep 'do-ip6\|outgoing-interface' "$D/runtime.conf")" "$(grep 'do-ip6\|outgoing-interface' "$D/test-runtime.conf")"
assert_eq "test config: anchor copied" "$(cat "$D/var/root.key")" "$(cat "$D/test-root.key")"
assert_eq "test config: modes" "640 640 640" "$(stat -c %a "$D/test.conf" "$D/test-runtime.conf" "$D/test-root.key" | tr '\n' ' ' | sed 's/ $//')"
grep -q 'custom\.conf' "$D/test.conf" && pass || fail "test config: custom.conf used, like the main one"
echo 3 > "$STUB_STATE/probe"
_m="$(wc -l < "$STUB_STATE/calls.log")"
tu test_unbound_check && pass || fail "test Unbound answers"
tail -n "+$((_m + 1))" "$STUB_STATE/calls.log" | grep -q '^dropexec probe .* 5336 ' && pass || fail "asked on port 5336"
tail -n "+$((_m + 1))" "$STUB_STATE/calls.log" | grep -q '^unbound-control flush_' && fail "nothing flushed for a fresh test Unbound" || pass
[ ! -e "$D/run/test-unbound.pid" ] && ! test_ub && pass || fail "test Unbound stopped after the check"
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
sh "$MOD/bin/unbound" -d -c "$D/test.conf" & echo $! > "$D/run/test-unbound.pid"
wait_for 5 test -f "$STUB_STATE/unbound-test.pid"
ctl start >/dev/null; wait_for 10 jump_present
wait_for 5 eval '! test_ub' && pass || fail "leftover test Unbound stopped at start"
[ ! -e "$D/run/test-unbound.pid" ] && pass || fail "leftover's pid file removed"
ctl stop >/dev/null
# A process with that pid that is not a test Unbound is left alone.
sleep 300 & echo $! > "$D/run/test-unbound.pid"; other=$!
tu test_unbound_stop
kill -0 "$other" 2>/dev/null && pass || fail "a pid that is not a test Unbound is not killed"
kill "$other"; wait "$other" 2>/dev/null

# --- daemon: Unbound running but unable to resolve ---------------------------------
# Counters are read every second here. counts MISS SERVFAIL sets Unbound's
# (cumulative) counts of lookups that needed the network and of SERVFAIL
# answers, both at once; the probe's answer is in $STUB_STATE/probe
# ("none": no answer).
export UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=1
counts() {
    printf '%s %s\n' "$1" "$2" > "$STUB_STATE/ub.health.new"
    mv -f "$STUB_STATE/ub.health.new" "$STUB_STATE/ub.health"
}
probes() { grep -c '^dropexec probe ' "$STUB_STATE/calls.log"; }
bypassed() { ctl status | grep -q '"bypassed":true'; }
not_bypassed() { ctl status | grep -q '"bypassed":false,"health_error":""'; }
snapshots() { grep -c '^unbound-control stats$' "$STUB_STATE/calls.log"; }
health_daemon() {
    ctl stop >/dev/null
    log_mark="$(wc -l < "$D/log/module.log")"
    _sn="$(snapshots)"
    sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
    wait_for 10 jump_present || fail "redirect after starting the supervisor"
    # Its first statistics snapshot zeroes the counters: set them after it.
    wait_for 10 sh -c "[ \$(grep -c '^unbound-control stats\$' '$STUB_STATE/calls.log') -gt $_sn ]" \
        || fail "first statistics snapshot"
}
health_daemon
p0="$(probes)"
counts 100 6; sleep 2                           # 6 failures in 100 lookups
assert_eq "a few failures among many lookups: not asked" "$p0" "$(probes)"
counts 110 16                                   # 10 lookups, 10 failures
wait_for 5 sh -c "[ \$(grep -c '^dropexec probe ' '$STUB_STATE/calls.log') -gt $p0 ]" && pass \
    || fail "most lookups failing: Unbound is asked"
assert_contains "asks the local Unbound for a name in .com, as the download user" \
    "dropexec probe 9999 9999 3003 5335 " "$(grep '^dropexec probe ' "$STUB_STATE/calls.log" | tail -n 1)"
grep '^dropexec probe ' "$STUB_STATE/calls.log" | tail -n 1 | grep -Eq ' [0-9a-f]{12}\.com [0-9]+$' && pass \
    || fail "probe name is random under .com: $(grep '^dropexec probe ' "$STUB_STATE/calls.log" | tail -n 1)"
grep -q '^unbound-control flush_infra all$' "$STUB_STATE/calls.log" && pass || fail "servers that stopped answering forgotten before asking"
sleep 2
jump_present && not_bypassed && pass || fail "Unbound answers the probe: nothing changes"
p1="$(probes)"; counts 130 34; sleep 2
assert_eq "asked again only after a while when it answered" "$p1" "$(probes)"

health_daemon
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 bypassed && pass || fail "Unbound cannot resolve: redirect held off"
wait_desc 5 "⚠ Not blocking · Unbound cannot resolve on this network, so apps use the network's DNS" "module list: held off"
jump_absent && pass || fail "no redirect while Unbound cannot resolve"
st="$(ctl status)"
assert_json "status while held off" "$st"
assert_contains "status says why" "Unbound cannot resolve names on this network" "$st"
assert_contains "status says apps use the network's DNS" "apps use the network's DNS, without blocking" "$st"
new_log_has "health: Unbound cannot resolve names" && pass || fail "logged"
new_log_has "redirect: held off while Unbound cannot resolve" && pass || fail "redirect hold logged"
echo 3 > "$STUB_STATE/probe"
wait_for 5 jump_present && pass || fail "redirect back once Unbound resolves again"
wait_for 5 not_bypassed && pass || fail "nothing reported once it resolves again"
wait_desc 5 "$RUNNING · $(blocked_now)" "module list: running once it resolves again"
new_log_has "health: Unbound resolves again" && pass || fail "recovery logged"
p1="$(probes)"; sleep 2
assert_eq "failures from before do not count again" "$p1" "$(probes)"

echo none > "$STUB_STATE/probe"; counts 20 20
wait_for 10 bypassed && pass || fail "held off again"
assert_eq "redirect on: held off while it still cannot resolve" "redirect: held off" "$(ctl redirect on)"
[ ! -e "$D/run/recheck" ] && pass || fail "the request to ask again was answered"
out="$(ctl settings-apply PREFETCH=0)"
assert_contains "a setting applies while the redirect is held off" '"applied":true' "$out"
assert_contains "setting kept" '"PREFETCH":"0"' "$(ctl settings | grep -o '"settings":{[^}]*}')"
bypassed && pass || fail "still held off with the new Unbound"
# Why it cannot resolve depends on the upstream: recursive needs DNS to any
# server, DNS-over-TLS can be blocked on its own (by port or server name).
st="$(ctl status)"
assert_contains "recursive: the network may allow only its own DNS servers" "only to its own servers" "$st"
assert_not_contains "recursive: encrypted DNS not blamed" "encrypted DNS" "$st"
ctl settings-apply RESOLVER=quad9 >/dev/null
wait_for 10 sh -c "sh '$MOD/ctl.sh' status | grep -q 'the network may block encrypted DNS'" && pass \
    || fail "encrypted: the network may block encrypted DNS: $(ctl status)"
assert_contains "encrypted: hiding the server name suggested" "Hide server name" "$(ctl status)"
wait_for 20 grep -q "network check: " "$D/log/module.log" && pass \
    || fail "encrypted and cannot resolve: the network is checked"
ctl settings-apply HIDE_SNI=1 >/dev/null
wait_for 10 sh -c "! sh '$MOD/ctl.sh' status | grep -q 'Hide server name'" && pass \
    || fail "server name hidden: not suggested again: $(ctl status)"
assert_contains "server name hidden: recursive suggested" "choosing Recursive" "$(ctl status)"
ctl settings-apply RESOLVER=recursive HIDE_SNI=0 >/dev/null
bypassed && pass || fail "still held off after the resolver changes"
# Falling back off: the redirect comes back, and the failure is reported.
out="$(ctl settings-apply NETWORK_FALLBACK=0)"
assert_contains "falling back can be turned off" '"applied":true' "$out"
wait_for 10 jump_present && pass || fail "redirect back with falling back off"
st="$(ctl status)"
assert_contains "not held off with falling back off" '"bypassed":false' "$st"
assert_contains "still reported" "DNS fails until it can again, as falling back to the network's DNS is off" "$st"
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
wait_for 10 bypassed || fail "held off (slow retries)"
echo 3 > "$STUB_STATE/probe"
assert_eq "redirect on asks again at once" "redirect: on" "$(ctl redirect on)"
not_bypassed && pass || fail "report cleared at once"
# So does a settings change: the new settings may be what lets it resolve.
echo none > "$STUB_STATE/probe"; counts 30 30
wait_for 10 bypassed || fail "held off again (slow retries)"
sleep 2; _p="$(probes)"
assert_contains "held off: a setting applies" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
wait_for 4 eval '[ "$(probes)" -gt "$_p" ]' && pass || fail "settings reload: asked again at once"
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
sleep 1
jump_present && not_bypassed && pass || fail "without a network, the redirect stays"
rm -f "$STUB_STATE/default-network"; echo 3 > "$STUB_STATE/probe"
ctl stop >/dev/null
unset UNBOUND_HEALTH UNBOUND_HEALTH_RETRY

# --- daemon: network DNS fallback ---------------------------------------------------
# Unbound cannot resolve, but the network's DNS servers answer: Unbound
# forwards to them, so blocking goes on, and a test Unbound checks when it
# could resolve on its own again. Each check waits twice as long as the one
# before, so "redirect on" is used to ask at once.
export UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=1
netdns() { ctl status | sed -n 's/.*"network_dns":"\([^"]*\)".*/\1/p'; }
fwd() { grep -c "^unbound-control forward_add +i \. $1\$" "$STUB_STATE/calls.log"; }
# In it once Unbound answered through the network's servers (run/netdns is
# written just before the switch).
in_fallback() { ctl status | grep -q '"health_error":"[^"]*so the network.s DNS servers answer[^"]*","network_dns":"[^"]'; }
calls_mark() { wc -l < "$STUB_STATE/calls.log"; }
calls_after() { tail -n "+$(( $1 + 1 ))" "$STUB_STATE/calls.log"; }
in_net() { [ "$(cat "$STUB_STATE/ub.forward" 2>/dev/null)" = "+i . 10.0.2.3 10.0.2.4" ]; }
# into_fallback: a new supervisor; Unbound fails, the network's servers answer.
into_fallback() {
    printf ' /10.0.2.3,/10.0.2.4 ' > "$STUB_STATE/dns-servers"
    health_daemon
    echo none > "$STUB_STATE/probe"; counts 10 10
    wait_for 10 in_fallback || fail "into the fallback (log: $(tail -n 3 "$D/log/module.log"))"
}
printf ' /10.0.2.3,/10.0.2.4 ' > "$STUB_STATE/dns-servers"
health_daemon
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 eval '[ "$(netdns)" = "10.0.2.3 10.0.2.4" ]' && pass || fail "fallback: switched to the network's DNS servers"
assert_eq "fallback: forwarded once, DNSSEC off" 1 "$(fwd '10.0.2.3 10.0.2.4')"
grep -q '^unbound-control set_option val-permissive-mode: yes$' "$STUB_STATE/calls.log" && pass \
    || fail "fallback: DNSSEC failures let through"
jump_present && pass || fail "fallback: the redirect stays"
assert_contains "fallback: not held off" '"bypassed":false' "$(ctl status)"
assert_contains "fallback: says why" "so the network's DNS servers answer. Blocking still works, but DNSSEC is off" "$(ctl status)"
new_log_has "health: switched to the network's DNS servers (10.0.2.3 10.0.2.4)" && pass || fail "fallback: logged"
wait_desc 5 "⚠ Network DNS fallback · Unbound cannot resolve here · $(blocked_now | sed 's/ blocked$/ still blocked/')" "module list: network DNS fallback"
sleep 3
grep -q '^dropexec probe .* 5336 ' "$STUB_STATE/calls.log" && pass || fail "fallback: checks ask the test Unbound"
assert_eq "fallback: switched once across checks" 1 "$(grep -c "health: switched to the network's DNS servers" "$D/log/module.log")"
assert_eq "fallback: redirect on says so" "redirect: on, network DNS fallback (Unbound cannot resolve here)" "$(ctl redirect on)"
# The network's DNS fails too: held off, Unbound back to its own upstream.
echo none > "$STUB_STATE/probe-network"; ctl redirect on >/dev/null
wait_for 10 bypassed && pass || fail "fallback: held off when the network's DNS fails too"
grep -q '^unbound-control forward_remove +i \.$' "$STUB_STATE/calls.log" && pass || fail "fallback: switched back before holding off"
assert_eq "fallback: no servers in use while held off" "" "$(netdns)"
new_log_has "health: the network's DNS servers do not answer either; redirect held off" && pass || fail "held off logged"
echo 3 > "$STUB_STATE/probe-network"; ctl redirect on >/dev/null
wait_for 10 in_fallback && pass || fail "fallback: back to the network's DNS once it answers"
jump_present && pass || fail "fallback: redirect back on with the network's DNS"
# Normal resolving back: restored, cache flushed.
echo 3 > "$STUB_STATE/probe"; _m="$(calls_mark)"; ctl redirect on >/dev/null
wait_for 10 eval 'not_bypassed && [ -z "$(netdns)" ]' && pass || fail "fallback: over once Unbound resolves"
calls_after "$_m" | grep -q '^unbound-control forward_remove +i \.$' && pass || fail "fallback: recursive again"
calls_after "$_m" | grep -q '^unbound-control set_option val-permissive-mode: no$' && pass || fail "fallback: DNSSEC enforced again"
calls_after "$_m" | grep -q '^unbound-control flush_zone \.$' && pass || fail "fallback: cache flushed on the way back"
jump_present && pass || fail "fallback: redirect still on afterwards"
new_log_has "health: Unbound resolves again; all DNS goes to it" && pass || fail "fallback: end logged"
# A recheck asked for just as Unbound resolved again is not waited for.
touch "$D/run/recheck"; _s="$(date +%s)"
assert_eq "redirect on: a stale recheck" "redirect: on" "$(ctl redirect on)"
[ $(( $(date +%s) - _s )) -le 5 ] && pass || fail "redirect on: a stale recheck is not waited for"

# A look in the fallback can take long: the test Unbound's start, two
# probes of it, then two of the network's servers. "redirect" waits for it
# and says how it ended. The supervisor sleeps UNBOUND_POLL seconds (30
# here) between passes; a wake during a long look is not lost.
export UNBOUND_POLL=30 UNBOUND_HEALTH_RETRY=30
health_daemon
echo none > "$STUB_STATE/probe"; counts 10 10
sleep 2; ctl redirect on >/dev/null     # wakes it: it finds Unbound cannot resolve
wait_for 10 in_fallback || fail "slow look: into the fallback"
echo 5 > "$STUB_STATE/test-start-delay"; echo 3 > "$STUB_STATE/probe-delay"
echo none > "$STUB_STATE/probe-network"; export UNBOUND_PROBE_TIMEOUT=3
assert_eq "slow look: redirect on waits for it" "redirect: held off" "$(ctl redirect on)"
rm -f "$STUB_STATE/test-start-delay" "$STUB_STATE/probe-delay"; echo 3 > "$STUB_STATE/probe-network"
assert_eq "slow look: back in the fallback" "redirect: on, network DNS fallback (Unbound cannot resolve here)" "$(ctl redirect on)"
# Turned off during a look that keeps the fallback: off once the look is over.
echo 5 > "$STUB_STATE/test-start-delay"; echo 3 > "$STUB_STATE/probe-delay"
touch "$D/run/recheck"; wake
sleep 2
assert_eq "slow look: redirect off waits for it" "redirect: off" "$(ctl redirect off)"
jump_absent && pass || fail "slow look: the redirect is off"
rm -f "$STUB_STATE/test-start-delay" "$STUB_STATE/probe-delay"; unset UNBOUND_PROBE_TIMEOUT
echo 3 > "$STUB_STATE/probe"; ctl redirect on >/dev/null
export UNBOUND_POLL=1 UNBOUND_HEALTH_RETRY=1

# No DNS servers listed for the network: held off, as before.
rm -f "$STUB_STATE/dns-servers"
health_daemon
_m="$(calls_mark)"
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 bypassed && pass || fail "fallback: no DNS servers found: held off"
assert_eq "fallback: no DNS servers found: none in use" "" "$(netdns)"
calls_after "$_m" | grep -q '^unbound-control forward_add' && fail "fallback: no DNS servers found: not switched" || pass
new_log_has "health: no DNS servers found for this network; redirect held off" && pass || fail "fallback: no DNS servers found: logged"

# A new network (or new servers) is looked at within a pass, not at the
# next check (30 s away here).
export UNBOUND_HEALTH_RETRY=30
into_fallback
printf ' /192.168.1.1 ' > "$STUB_STATE/dns-servers"
wait_for 3 eval '[ "$(fwd 192.168.1.1)" = 1 ] && [ "$(netdns)" = 192.168.1.1 ]' && pass || fail "fallback: new network's servers used"
into_fallback
echo 3 > "$STUB_STATE/probe"; printf ' /192.168.5.1 ' > "$STUB_STATE/dns-servers"
wait_for 3 eval '[ -z "$(netdns)" ] && not_bypassed' && pass || fail "fallback: a working network ends it within a pass"

# A reload (a blocklist change, a cache clear) drops the switch to the
# network's servers: made again within a pass, not at the next check.
printf ' /10.0.2.3,/10.0.2.4 ' > "$STUB_STATE/dns-servers"; echo none > "$STUB_STATE/probe"
into_fallback
_m="$(calls_mark)"
ctl block-add reload-test.example >/dev/null
wait_for 5 eval 'in_net && calls_after "$_m" | grep -q "^unbound-control set_option val-permissive-mode: yes$"' && pass \
    || fail "fallback: switched again after a blocklist change"
ctl cache-clear >/dev/null
wait_for 5 in_net && pass || fail "fallback: switched again after a cache clear"
in_fallback && ! bypassed && jump_present && pass || fail "fallback: still in the fallback after reloads"
ctl block-remove reload-test.example >/dev/null
wait_for 5 in_net || fail "fallback: switched again after the block is removed"

# No network for a moment (between two networks): the fallback goes on.
echo none > "$STUB_STATE/default-network"; ctl redirect on >/dev/null
sleep 2
in_fallback && in_net && ! bypassed && pass || fail "fallback: kept while there is no network"
rm -f "$STUB_STATE/default-network"
export UNBOUND_HEALTH_RETRY=1

# Lost some other way: made again at the next check, never held off.
into_fallback
log_mark="$(wc -l < "$D/log/module.log")"
rm -f "$STUB_STATE/ub.forward"; ctl redirect on >/dev/null
wait_for 10 eval 'in_net && in_fallback && ! bypassed' && ! new_log_has "redirect held off" && pass \
    || fail "fallback: a lost switch made again at the next check"

# Settings applied meanwhile reload Unbound, which drops the switch: the
# same Unbound is switched again, with the redirect on all along.
into_fallback
_ub="$(cat "$STUB_STATE/unbound.pid")"; _m="$(calls_mark)"; log_mark="$(wc -l < "$D/log/module.log")"
assert_contains "fallback: settings applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
wait_for 10 eval 'in_net && in_fallback && jump_present && [ "$(cat "$STUB_STATE/unbound.pid")" = "$_ub" ]' && pass \
    || fail "fallback: switched again after a settings reload"
assert_contains "fallback: resolver changed" '"applied":true' "$(ctl settings-apply RESOLVER=quad9)"
wait_for 10 eval 'in_net && in_fallback && jump_present && [ "$(cat "$STUB_STATE/unbound.pid")" = "$_ub" ]' \
    || fail "fallback: switched after the resolver change"
assert_eq "fallback: the redirect never removed during the settings reloads" "" \
    "$(calls_after "$_m" | grep -- '-t nat -D OUTPUT -j UNBOUND_DNS')"
new_log_has 'redirect: held off\|redirect: removed' && fail "fallback: the redirect held off during the settings reloads" || pass
echo 3 > "$STUB_STATE/probe"; _m="$(calls_mark)"; ctl redirect on >/dev/null
wait_for 10 eval '[ -z "$(netdns)" ]'
assert_contains "fallback: a resolver changed meanwhile is restored" \
    "unbound-control forward_add +t . 9.9.9.9@853#dns.quad9.net 149.112.112.112@853#dns.quad9.net 2620:fe::fe@853#dns.quad9.net 2620:fe::9@853#dns.quad9.net" \
    "$(calls_after "$_m")"
assert_eq "fallback: DNSSEC on again for DNS-over-TLS" "unbound-control insecure_remove ." \
    "$(calls_after "$_m" | grep '^unbound-control \(forward_add\|insecure_remove\) ' | grep -A1 '^unbound-control forward_add +t' | tail -n 1)"
ctl settings-apply RESOLVER=recursive PREFETCH=1 >/dev/null

# Turning the redirect off, or falling back off, ends it.
into_fallback
_m="$(calls_mark)"
assert_eq "fallback: redirect off" "redirect: off" "$(ctl redirect off)"
wait_for 5 eval '[ -z "$(netdns)" ]' && calls_after "$_m" | grep -q '^unbound-control forward_remove +i \.$' && pass \
    || fail "fallback: redirect off restores Unbound"
ctl redirect on >/dev/null; counts 20 20
wait_for 10 in_fallback && pass || fail "fallback: entered again once the redirect is back on"
_r="$(ctl settings-apply NETWORK_FALLBACK=0)"
wait_for 10 eval 'jump_present && [ -z "$(netdns)" ] && ! bypassed && ctl status | grep -q "DNS fails until it can again"' && pass \
    || fail "fallback: falling back off restores Unbound (apply: $_r; status: $(ctl status | grep -o '"bypassed.*network_dns":"[^"]*"'); log: $(tail -n 4 "$D/log/module.log"))"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null

# Unbound does not take its own upstream back: it is restarted, so it never
# stays on the network's servers unnoticed.
into_fallback
old_ub="$(cat "$STUB_STATE/unbound.pid")"
touch "$STUB_STATE/forward-remove-fails"
echo 3 > "$STUB_STATE/probe"; ctl redirect on >/dev/null
wait_for 10 eval '[ -f "$STUB_STATE/unbound.pid" ] && [ "$(cat "$STUB_STATE/unbound.pid")" != "$old_ub" ] && jump_present' && pass \
    || fail "fallback: Unbound restarted when it does not switch back"
new_log_has "health: Unbound did not switch back from the network's DNS servers; restarting it" && pass \
    || fail "fallback: restart logged"
rm -f "$STUB_STATE/forward-remove-fails"

# Stopped mid-check: the test Unbound goes with the supervisor.
into_fallback
echo 30 > "$STUB_STATE/test-start-delay"
wait_for 5 test_ub || fail "fallback: a check under way"
ctl stop >/dev/null
wait_for 10 eval '! test_ub' && pass || fail "fallback: no test Unbound left after a stop"

# Entering it reads dumpsys once, not twice in a row.
health_daemon
_m="$(calls_mark)"
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 in_fallback || fail "into the fallback (dumpsys)"
assert_eq "fallback: dumpsys read once on entry" 1 \
    "$(calls_after "$_m" | awk '/^unbound-control forward_add/ { exit } /^dropexec probe/ { n = 0; next } /^dumpsys connectivity/ { n++ } END { print n + 0 }')"
# Diagnostics show what the test Unbound wrote at the last check. The
# supervisor is stopped first: its next check starts a test Unbound, which
# empties that log.
ctl stop >/dev/null
echo "test-unbound-diag-line" > "$D/run/test-unbound.log"
assert_contains "diagnostics: the test Unbound's output" "test-unbound-diag-line" "$(ctl diag)"

# The test Unbound cannot start (something else on port 5336): Unbound itself
# is asked, on its own upstream, so the fallback still ends.
into_fallback
touch "$STUB_STATE/test-start-fails"
log_mark="$(wc -l < "$D/log/module.log")"; _m="$(calls_mark)"
ctl redirect on >/dev/null
calls_after "$_m" | grep -q '^unbound-control forward_remove +i \.$' && pass \
    || fail "fallback: Unbound itself asked when the test Unbound cannot start"
wait_for 10 eval 'in_net && in_fallback && ! bypassed' && pass || fail "fallback: back to the network's DNS when Unbound still cannot resolve"
new_log_has "health: the test Unbound did not start (error: can't bind socket" && pass || fail "fallback: a test Unbound that does not start is logged"
ctl redirect on >/dev/null
assert_eq "fallback: logged once" 1 "$(tail -n +"$((log_mark + 1))" "$D/log/module.log" | grep -c 'the test Unbound did not start')"
echo 3 > "$STUB_STATE/probe"; ctl redirect on >/dev/null
wait_for 10 eval '[ -z "$(netdns)" ] && not_bypassed' && pass || fail "fallback: ends when the test Unbound cannot start"
rm -f "$STUB_STATE/test-start-fails"

# Settings applied while held off: the new Unbound is asked, then the
# network's servers, twice, before the redirect is settled. Slower than a
# plain restart, and not a failure.
health_daemon
echo none > "$STUB_STATE/probe"; echo none > "$STUB_STATE/probe-network"; counts 10 10
wait_for 10 bypassed || fail "held off (slow checks)"
echo 4 > "$STUB_STATE/probe-delay"; export UNBOUND_PROBE_TIMEOUT=4
assert_contains "held off: settings applied though the checks are slow" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
ctl settings-apply PREFETCH=1 >/dev/null
# The same through a restart (where Unbound sends from, which only a start
# takes): its wait has three probes more than UNBOUND_APPLY_TIMEOUT
# (apply_timeout), and needs them here.
_ub="$(cat "$STUB_STATE/unbound.pid")"; _m="$(calls_mark)"; _s="$(date +%s)"
assert_contains "held off: a restart's settings applied though the checks are slow" '"applied":true' \
    "$(ctl settings-apply UPSTREAM_IPV6=0)"
_e=$(( $(date +%s) - _s ))
calls_after "$_m" | grep -q '^unbound-control reload' && fail "held off, slow checks: a restart, not a reload" || pass
[ "$(cat "$STUB_STATE/unbound.pid")" != "$_ub" ] && pass || fail "held off, slow checks: Unbound restarted"
[ "$_e" -gt "$UNBOUND_APPLY_TIMEOUT" ] && pass \
    || fail "held off, slow checks: the restart took ${_e} s, not the more than UNBOUND_APPLY_TIMEOUT it needs here"
bypassed && pass || fail "held off, slow checks: held off with the new Unbound"
rm -f "$STUB_STATE/probe-delay"; unset UNBOUND_PROBE_TIMEOUT
echo 3 > "$STUB_STATE/probe"; echo 3 > "$STUB_STATE/probe-network"; ctl redirect on >/dev/null
wait_for 10 not_bypassed || fail "resolves again (slow checks)"
ctl settings-apply UPSTREAM_IPV6=1 >/dev/null

# Stopped during a slow check: the supervisor stops after the probe under
# way, not after all the probes that would follow.
health_daemon
echo 4 > "$STUB_STATE/probe-delay"
_p="$(probes)"; echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 eval '[ "$(probes)" -gt "$_p" ]' || fail "a slow check under way"
_s="$(date +%s)"; ctl stop >/dev/null
[ $(( $(date +%s) - _s )) -le 9 ] && pass || fail "stopped during a slow check: after the probe under way ($(( $(date +%s) - _s )) s)"
rm -f "$STUB_STATE/probe-delay"

# custom.conf sets the root's upstream itself: the switch back is a plain
# reload, which restores exactly what the files say (the commands would put
# back the settings' upstream instead), with the statistics kept.
queries_now() { ctl status | sed -n 's/.*"queries":\([0-9]*\).*/\1/p'; }
rm -f "$STUB_STATE/test-start-delay"
cat > "$D/custom.conf" <<'EOF'
forward-zone:
    name: "."
    forward-addr: 192.0.2.2
EOF
into_fallback
stub_counts 40 10; _q="$(queries_now)"
echo 3 > "$STUB_STATE/probe"; _m="$(calls_mark)"; ctl redirect on >/dev/null
wait_for 10 eval '[ -z "$(netdns)" ] && not_bypassed' && pass || fail "custom root: the fallback ends"
_n="$(calls_after "$_m" | grep -c '^unbound-control reload$')"
assert_eq "custom root: back with one plain reload" 1 "$_n"
[ "$_n" = 1 ] || printf 'calls after the mark:\n%s\nlog:\n%s\n' "$(calls_after "$_m")" "$(tail -n 8 "$D/log/module.log")" >&2
calls_after "$_m" | grep -q '^unbound-control \(forward_remove\|forward_add +t\|insecure_remove\|set_option val-permissive-mode: no\)' \
    && fail "custom root: the settings' upstream not put in its place" || pass
[ "$(queries_now)" -ge "$_q" ] && pass || fail "custom root: statistics kept across the reload ($_q -> $(queries_now))"
jump_present && pass || fail "custom root: the redirect stays on"
# The same when the test Unbound does not start and Unbound itself is
# asked: switched back once, not again when the fallback ends.
into_fallback
: > "$STUB_STATE/test-start-fails"
echo 3 > "$STUB_STATE/probe"; _m="$(calls_mark)"; ctl redirect on >/dev/null
wait_for 10 eval '[ -z "$(netdns)" ] && not_bypassed' && pass || fail "custom root: ends when the test Unbound does not start"
assert_eq "custom root: then too, one reload" 1 "$(calls_after "$_m" | grep -c '^unbound-control reload$')"
rm -f "$STUB_STATE/test-start-fails"
# A reload that Unbound does not survive: it is started again, on its own
# upstream, and the fallback is over.
into_fallback
_ub="$(cat "$STUB_STATE/unbound.pid")"
: > "$STUB_STATE/reload-dies"
echo 3 > "$STUB_STATE/probe"; ctl redirect on >/dev/null
new_ub() { _nu="$(cat "$STUB_STATE/unbound.pid" 2>/dev/null)"; [ -n "$_nu" ] && [ "$_nu" != "$_ub" ]; }
wait_for 20 eval '[ -z "$(netdns)" ] && new_ub && jump_present' && pass \
    || fail "custom root: a reload Unbound does not survive: started again (log: $(tail -n 3 "$D/log/module.log"))"
new_log_has "health: Unbound did not switch back from the network's DNS servers; restarting it" && pass \
    || fail "custom root: a failed switch back is logged"
rm -f "$STUB_STATE/reload-dies"
cp "$TMP/custom.keep" "$D/custom.conf"
ctl stop >/dev/null; wait_for 10 eval '! [ -f "$D/run/daemon.pid" ]'

rm -f "$STUB_STATE/dns-servers" "$STUB_STATE/probe-network" "$STUB_STATE/test-start-delay"
echo 3 > "$STUB_STATE/probe"
unset UNBOUND_HEALTH UNBOUND_HEALTH_RETRY

# The Action button explains each state it can leave.
mkdir -p "$TMP/act"; cp "$MOD/action.sh" "$TMP/act/"
act() { printf '#!/bin/sh\necho "%s"\n' "$1" > "$TMP/act/ctl.sh"; sh "$TMP/act/action.sh"; }
assert_contains "Action: network DNS fallback explained" "so the network's DNS servers answer" \
    "$(act 'redirect: on, network DNS fallback (Unbound cannot resolve here)')"
assert_contains "Action: on explained" "All DNS goes to Unbound again." "$(act 'redirect: on')"
assert_contains "Action: held off explained" "apps use the network's DNS until it can" "$(act 'redirect: held off')"
# Falling back off and Unbound down: the redirect is on and DNS is blocked.
# act_down FALLBACK STATUS: "on", with NETWORK_FALLBACK saved as FALLBACK and
# "ctl.sh status" answering STATUS (and noting that it was asked).
act_down() {
    printf 'NETWORK_FALLBACK=%s\n' "$1" > "$TMP/act/settings.conf"; rm -f "$TMP/act/asked"
    printf '#!/bin/sh\ncase "$1" in status) : > "%s"; echo %s ;; *) echo "redirect: on" ;; esac\n' \
        "$TMP/act/asked" "'$2'" > "$TMP/act/ctl.sh"
    UNBOUND_DATA="$TMP/act" sh "$TMP/act/action.sh"
}
_blocked_msg="DNS is blocked until Unbound runs, as falling back to the network's DNS is off."
_down='{"running":false,"redirect_enabled":true,"redirect_active":true,"ipv6":"ok","network_fallback":false}'
assert_contains "Action: on, Unbound down, redirect kept: DNS blocked" "$_blocked_msg" "$(act_down 0 "$_down")"
assert_not_contains "Action: on, Unbound down, redirect kept: not 'all DNS goes to Unbound'" "All DNS goes to Unbound again." \
    "$(act_down 0 "$_down")"
assert_contains "Action: on, Unbound running: as before" "All DNS goes to Unbound again." \
    "$(act_down 0 '{"running":true,"redirect_enabled":true,"redirect_active":true,"ipv6":"ok","network_fallback":false}')"
# Falling back on: as before, even if the redirect is still there for a
# moment after Unbound stopped; the status is not even read then.
assert_contains "Action: on, falling back on, Unbound down: as before" "All DNS goes to Unbound again." \
    "$(act_down 1 '{"running":false,"redirect_enabled":true,"redirect_active":true,"ipv6":"ok","network_fallback":true}')"
[ -e "$TMP/act/asked" ] && fail "Action: on, falling back on: the status is not read" || pass
# The status has the last word (the setting may have changed meanwhile).
assert_contains "Action: on, status says falling back on: as before" "All DNS goes to Unbound again." \
    "$(act_down 0 '{"running":false,"redirect_enabled":true,"redirect_active":true,"ipv6":"ok","network_fallback":true}')"

# Waiting for a restart (settings), a hold counts only once the supervisor
# has asked the new Unbound: before, that start may not even be over, and
# a second change would stop it and be taken for a failed start.
settled() {
    ( . "$MOD/lib/common.sh"; . "$MOD/lib/redirect.sh"; . "$MOD/lib/settings.sh"
      . "$MOD/lib/daemon.sh"; redirect_settled )
}
sleep 60 & fake_ub=$!
echo "$fake_ub" > "$D/run/unbound.pid"
echo "$fake_ub" > "$D/run/bypass"
settled && pass || fail "held off for the Unbound that runs: settled"
echo 1 > "$D/run/bypass"
settled && fail "a hold for an earlier Unbound counts as settled" || pass
kill "$fake_ub"; wait "$fake_ub" 2>/dev/null
rm -f "$D/run/unbound.pid" "$D/run/bypass"

# --- local network names ---------------------------------------------------------------
# On Wi-Fi or Ethernet, Unbound forwards the local zones to the network's own
# DNS servers, DNSSEC off for them ("+i"), and stops answering home.arpa and
# the private reverse zones itself while it does: all with unbound-control,
# never a reload or restart for a network change. The fake unbound-control
# keeps the forwards in ub.zones ("ZONE +i ADDR...") and the zones lifted in
# ub.lifted; a reload or a new Unbound empties both, as with the real one.
ln_fixed="lan. home.arpa. internal. home. localdomain."
ln_reverse="10.in-addr.arpa."
_i=16; while [ "$_i" -le 31 ]; do ln_reverse="$ln_reverse $_i.172.in-addr.arpa."; _i=$((_i + 1)); done
ln_reverse="$ln_reverse 168.192.in-addr.arpa. d.f.ip6.arpa."
ln_extra=""         # an announced domain forwarded too, when there is one
# zones_are ADDR...: every local zone (and $ln_extra) goes to ADDR..., no other.
zones_to() { for _z in $ln_fixed $ln_reverse $ln_extra; do echo "$_z +i $*"; done | sort; }
zones_now() { sort "$STUB_STATE/ub.zones" 2>/dev/null; }
zones_are() { [ "$(zones_now)" = "$(zones_to "$@")" ]; }
no_zones() { [ ! -s "$STUB_STATE/ub.zones" ]; }
lifted_now() { sort "$STUB_STATE/ub.lifted" 2>/dev/null | tr '\n' ' '; }
lifted_all() { [ "$(lifted_now)" = "$(for _z in home.arpa. $ln_reverse; do echo "$_z"; done | sort | tr '\n' ' ')" ]; }
lifted_none() { [ ! -s "$STUB_STATE/ub.lifted" ]; }
# before A B: both calls made since $_m, A first.
line_no() { calls_after "$_m" | grep -nFx -- "$1" | head -n 1 | cut -d: -f1; }
before() { _b1="$(line_no "$1")"; _b2="$(line_no "$2")"; [ -n "$_b1" ] && [ -n "$_b2" ] && [ "$_b1" -lt "$_b2" ]; }
proves() { grep -c "^dropexec prove 9999 9999 3003 5335 $1 10\$" "$STUB_STATE/calls.log"; }
proved_since() { calls_after "$_m" | sed -n 's/^dropexec prove 9999 9999 3003 5335 \([^ ]*\) 10$/\1/p' | sort | tr '\n' ' ' | sed 's/ $//'; }
reloads_since() { calls_after "$1" | grep -c '^unbound-control \(reload\|reload_keep_cache\|stop\)$'; }
# fp_change: the phone's addresses change, as on another network (net_key).
cp "$TMP/fib_trie" "$TMP/fib_trie.ln"; fp_n=23
fp_change() {
    fp_n=$((fp_n + 1))
    sed "s/192\.168\.1\.23\$/192.168.1.$fp_n/" "$TMP/fib_trie.ln" > "$TMP/fib_trie.new" && mv -f "$TMP/fib_trie.new" "$TMP/fib_trie"
}
ln_daemon() {   # a new supervisor, with Unbound answering and the redirect on
    ctl stop >/dev/null 2>&1
    sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
    wait_for 10 jump_present || fail "local names: supervisor up"
}
ctl stop >/dev/null 2>&1
rm -f "$STUB_STATE/transport" "$STUB_STATE/domains" "$STUB_STATE/default-network" "$STUB_STATE/ub.health"
echo 3 > "$STUB_STATE/probe"
printf ' /192.168.1.1 ' > "$STUB_STATE/dns-servers"
_m0="$(calls_mark)"; _m="$_m0"; log_mark="$(wc -l < "$D/log/module.log")"
ln_daemon
wait_for 10 zones_are 192.168.1.1 && pass \
    || fail "local names: on Wi-Fi, every local zone goes to its DNS server (ub.zones: $(zones_now | tr '\n' '|'))"
wait_for 10 lifted_all && pass || fail "local names: Unbound's own home.arpa and private reverse zones lifted ($(lifted_now))"
# A static zone beats a forward, so the forward goes first and nothing leaks.
for _z in 168.192.in-addr.arpa. home.arpa.; do
    before "unbound-control forward_add +i $_z 192.168.1.1" "unbound-control local_zone_remove $_z" && pass \
        || fail "local names: $_z forwarded before it is lifted"
done
calls_after "$_m" | grep -q '^unbound-control local_zone_remove lan\.$' && fail "local names: lan. is not Unbound's own: nothing lifted" || pass
wait_for 5 new_log_has 'local names: asking 192\.168\.1\.1 for lan\. ' && pass \
    || fail "local names: logged ($(tail -n 2 "$D/log/module.log"))"

# Mobile data: the forwards go, and Unbound answers its own zones again.
_m="$(calls_mark)"; log_mark="$(wc -l < "$D/log/module.log")"
echo CELLULAR > "$STUB_STATE/transport"; fp_change
wait_for 10 new_log_has 'local names: off (mobile data)' && pass || fail "local names: mobile data: logged"
no_zones && lifted_none && pass || fail "local names: mobile data: nothing forwarded, Unbound's own zones back ($(lifted_now))"
calls_after "$_m" | grep -qFx 'unbound-control local_zone 168.192.in-addr.arpa. static' && pass \
    || fail "local names: mobile data: 168.192.in-addr.arpa. answered by Unbound again"
before 'unbound-control local_zone 168.192.in-addr.arpa. static' 'unbound-control forward_remove +i 168.192.in-addr.arpa.' \
    && pass || fail "local names: mobile data: Unbound's own zone is back before the forward goes"
calls_after "$_m" | grep -qFx 'unbound-control flush_zone lan.' && pass || fail "local names: mobile data: answers from the Wi-Fi's server flushed"
# A VPN as the default network, or no network: nothing forwarded either.
echo 'WIFI|VPN' > "$STUB_STATE/transport"; fp_change
wait_for 10 new_log_has 'local names: off (VPN)' && no_zones && lifted_none && pass \
    || fail "local names: VPN: nothing forwarded, Unbound's own zones back ($(lifted_now))"
# Neither Wi-Fi nor mobile data (a Bluetooth tether): not called mobile data.
echo BLUETOOTH > "$STUB_STATE/transport"; fp_change
wait_for 10 new_log_has 'local names: off (not Wi-Fi or Ethernet: BLUETOOTH)' && no_zones && lifted_none && pass \
    || fail "local names: Bluetooth: named, nothing forwarded ($(grep 'local names: off' "$D/log/module.log" | tail -n 1))"
# The default network's own line not read: its type is not known.
rm -f "$STUB_STATE/transport"; : > "$STUB_STATE/no-default-line"; fp_change
wait_for 10 new_log_has "local names: off (Android did not list this network's type)" && no_zones && lifted_none && pass \
    || fail "local names: line not read: said so ($(grep 'local names: off' "$D/log/module.log" | tail -n 1))"
rm -f "$STUB_STATE/no-default-line"
echo none > "$STUB_STATE/default-network"; fp_change
wait_for 10 new_log_has 'local names: off (no network)' && no_zones && lifted_none && pass \
    || fail "local names: no network: nothing forwarded, Unbound's own zones back ($(lifted_now))"
# Back on Wi-Fi.
rm -f "$STUB_STATE/default-network"; fp_change
wait_for 10 eval 'zones_are 192.168.1.1 && lifted_all' && pass || fail "local names: back on Wi-Fi: forwarded again"
# Other servers on the next network: forwarded to them, and what the last
# ones answered is flushed.
_m="$(calls_mark)"; log_mark="$(wc -l < "$D/log/module.log")"
printf ' /192.168.2.1 ' > "$STUB_STATE/dns-servers"; fp_change
wait_for 10 new_log_has 'local names: asking 192\.168\.2\.1 for lan\. ' && zones_are 192.168.2.1 && pass \
    || fail "local names: new servers: forwarded to them"
calls_after "$_m" | grep -qFx 'unbound-control flush_zone lan.' && pass || fail "local names: new servers: the old ones' answers flushed"
calls_after "$_m" | grep -q '^unbound-control local_zone' && fail "local names: new servers: what is lifted stays lifted" || pass
lifted_all && pass || fail "local names: new servers: Unbound's own zones still lifted"
assert_eq "local names: no reload or restart for any network change" 0 "$(reloads_since "$_m0")"
# The same network: not read again (no process on a pass for it).
sleep 3
_m="$(calls_mark)"; sleep 3
calls_after "$_m" | grep -q '^dumpsys' && fail "local names: the network not read again while the addresses stay" || pass
# Unbound exits in the middle of a change: nothing more is asked of it, so
# its restart is not held up, and the next one gets every zone.
_m="$(calls_mark)"; _ub="$(cat "$STUB_STATE/unbound.pid")"
echo 20.172.in-addr.arpa. > "$STUB_STATE/dies-at"
printf ' /192.168.3.1 ' > "$STUB_STATE/dns-servers"; fp_change
wait_for 15 eval 'new_ub && zones_are 192.168.3.1 && lifted_all' && pass \
    || fail "local names: Unbound gone mid-change: the next one gets every zone"
assert_eq "local names: Unbound gone mid-change: nothing more asked of it" "" \
    "$(calls_after "$_m" | awk '/^unbound-control forward_add \+i 20\.172\.in-addr\.arpa\. / { on = 1; next }
        on && /^dumpsys/ { exit } on' | grep '^unbound-control \(forward\|local_zone\|flush_zone\)')"
printf ' /192.168.2.1 ' > "$STUB_STATE/dns-servers"; fp_change
wait_for 10 zones_are 192.168.2.1 || fail "local names: back to the other servers"

# A reload (settings, Clear DNS cache, a list update) or a restart drops
# the forwards: made again without a network change.
# again: the forwards made again since $_m, after that reload or restart.
again() { calls_after "$_m" | grep -qFx 'unbound-control forward_add +i lan. 192.168.2.1' && zones_are 192.168.2.1 && lifted_all; }
_ub="$(cat "$STUB_STATE/unbound.pid")"; _m="$(calls_mark)"
assert_contains "local names: a settings reload" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
wait_for 10 again && pass || fail "local names: forwarded again after a settings reload"
assert_eq "local names: the same Unbound after a settings reload" "$_ub" "$(cat "$STUB_STATE/unbound.pid")"
ctl settings-apply PREFETCH=1 >/dev/null; wait_for 10 zones_are 192.168.2.1
_m="$(calls_mark)"
assert_contains "local names: Clear DNS cache" '"ok":true' "$(ctl cache-clear)"
wait_for 10 again && pass || fail "local names: forwarded again after Clear DNS cache"
_m="$(calls_mark)"
assert_ok "local names: a list update" ctl block-add ln-reload.example
wait_for 10 again && pass || fail "local names: forwarded again after a list update"
ctl block-remove ln-reload.example >/dev/null; wait_for 10 zones_are 192.168.2.1
_m="$(calls_mark)"
ctl restart >/dev/null
wait_for 15 eval 'new_ub && again' && pass || fail "local names: forwarded again after a restart"

# The switch: applied at once, without a reload or restart.
_ub="$(cat "$STUB_STATE/unbound.pid")"; _m="$(calls_mark)"; log_mark="$(wc -l < "$D/log/module.log")"
assert_contains "local names off: applied" '"applied":true' "$(ctl settings-apply LOCAL_NAMES=0)"
wait_for 10 new_log_has 'local names: off (turned off in Settings)' && no_zones && lifted_none && pass \
    || fail "local names off: nothing forwarded, Unbound's own zones back"
assert_eq "local names off: no reload or restart" 0 "$(reloads_since "$_m")"
assert_contains "local names off: kept" '"LOCAL_NAMES":"0"' "$(ctl settings | grep -o '"settings":{[^}]*}')"
_m="$(calls_mark)"; log_mark="$(wc -l < "$D/log/module.log")"
assert_contains "local names on: applied" '"applied":true' "$(ctl settings-apply LOCAL_NAMES=1)"
wait_for 10 new_log_has 'local names: asking 192\.168\.2\.1 for lan\. ' && zones_are 192.168.2.1 && lifted_all && pass \
    || fail "local names on: forwarded again"
assert_eq "local names on: no reload or restart" 0 "$(reloads_since "$_m")"
assert_eq "local names on: the same Unbound" "$_ub" "$(cat "$STUB_STATE/unbound.pid")"
assert_eq "local names on: the default is not stored" "" "$(grep '^LOCAL_NAMES=' "$D/settings.conf")"
_dg="$(ctl diag | grep '^local names:')"
assert_contains "diag: local names, its servers and zones" \
    "local names: asking 192.168.2.1 for lan. home.arpa. internal. home. localdomain. 10.in-addr.arpa. 16.172.in-addr.arpa." "$_dg"
assert_contains "diag: local names, to the last zone" "31.172.in-addr.arpa. 168.192.in-addr.arpa. d.f.ip6.arpa." "$_dg"

# Another network with the same servers (two routers at 192.168.1.1): what
# the last one answered is flushed all the same.
_m="$(calls_mark)"
echo 150 > "$STUB_STATE/default-network"; fp_change
wait_for 10 eval 'calls_after "$_m" | grep -qFx "unbound-control flush_zone lan."' && pass \
    || fail "local names: a new network with the same servers: flushed"
calls_after "$_m" | grep -q '^unbound-control \(forward_add\|forward_remove\|local_zone\)' \
    && fail "local names: a new network with the same servers: nothing else changed" || pass

# A call that fails while Unbound stays up leaves the zone answered by Unbound
# itself or by the network's servers, never open to the internet: the
# forward goes before the lift, and the zone is back before the forward goes.
ln_ctl() { ctl settings-apply LOCAL_NAMES="$1" >/dev/null; }
ln_zone() { grep -q "^$1 " "$STUB_STATE/ub.zones" 2>/dev/null; }
ln_lift() { grep -qFx "$1" "$STUB_STATE/ub.lifted" 2>/dev/null; }
ln_heal() { rm -f "$STUB_STATE/fail-call"; ln_ctl 0; wait_for 10 eval 'no_zones && lifted_none'; ln_ctl 1; wait_for 10 eval 'zones_are 192.168.2.1 && lifted_all'; }
ln_ctl 0; wait_for 10 eval 'no_zones && lifted_none' || fail "local names: failing calls: off first"
echo '^forward_add \+i 168\.192\.in-addr\.arpa\. ' > "$STUB_STATE/fail-call"
log_mark="$(wc -l < "$D/log/module.log")"; _m="$(calls_mark)"
ln_ctl 1
wait_for 10 new_log_has 'did not take every change' || fail "local names: failing forward_add: noticed"
if ln_zone 168.192.in-addr.arpa. || ln_lift 168.192.in-addr.arpa.; then
    fail "local names: forward_add fails: the zone is still Unbound's own, not lifted ($(lifted_now))"
else pass; fi
ln_zone home.arpa. && ln_lift home.arpa. && pass || fail "local names: forward_add fails: the other zones still forwarded"
ln_heal
echo '^forward_remove \+i 10\.in-addr\.arpa\.$' > "$STUB_STATE/fail-call"
log_mark="$(wc -l < "$D/log/module.log")"; ln_ctl 0
wait_for 10 new_log_has 'did not take every change' || fail "local names: failing forward_remove: noticed"
assert_eq "local names: forward_remove fails: Unbound's own zones all back" "" "$(lifted_now)"
assert_eq "local names: forward_remove fails: only that forward is left" "10.in-addr.arpa. +i 192.168.2.1" "$(zones_now)"
rm -f "$STUB_STATE/fail-call"; ln_ctl 1
wait_for 10 eval 'zones_are 192.168.2.1 && lifted_all' && pass || fail "local names: after a failed forward_remove: forwarded again, lifted again"
echo '^local_zone 10\.in-addr\.arpa\. static$' > "$STUB_STATE/fail-call"
log_mark="$(wc -l < "$D/log/module.log")"; _m="$(calls_mark)"; ln_ctl 0
wait_for 10 new_log_has 'did not take every change' || fail "local names: failing local_zone: noticed"
calls_after "$_m" | grep -qFx 'unbound-control forward_remove +i 10.in-addr.arpa.' \
    && fail "local names: local_zone fails: the forward stays while the zone is not back" || pass
assert_eq "local names: local_zone fails: only that zone still lifted and forwarded" \
    "10.in-addr.arpa. 10.in-addr.arpa. +i 192.168.2.1" "$(lifted_now | sed 's/ $//') $(zones_now)"
ln_heal
# The lift fails after a good forward: the zone stays Unbound's own (its
# forward shadowed), and is lifted at the next look.
ln_ctl 0; wait_for 10 eval 'no_zones && lifted_none' || fail "local names: failing lift: off first"
echo '^local_zone_remove 168\.192\.in-addr\.arpa\.$' > "$STUB_STATE/fail-call"
log_mark="$(wc -l < "$D/log/module.log")"; ln_ctl 1
wait_for 10 new_log_has 'did not take every change' || fail "local names: failing local_zone_remove: noticed"
ln_zone 168.192.in-addr.arpa. && ! ln_lift 168.192.in-addr.arpa. && pass \
    || fail "local names: local_zone_remove fails: forwarded, still Unbound's own ($(lifted_now))"
ln_zone home.arpa. && ln_lift home.arpa. && pass || fail "local names: local_zone_remove fails: the other zones lifted"
rm -f "$STUB_STATE/fail-call"; fp_change
wait_for 10 eval 'zones_are 192.168.2.1 && lifted_all' && pass || fail "local names: after a failed lift: lifted at the next look"

# A reload from elsewhere (here Clear DNS cache, which takes Unbound 2 s)
# that lands between a zone's forward and its lift drops that forward:
# nothing is lifted after it until the supervisor makes every zone again.
ln_ctl 0; wait_for 10 eval 'no_zones && lifted_none' || fail "local names: a reload mid-change: off first"
echo 168.192.in-addr.arpa. > "$STUB_STATE/reload-at"
_m="$(calls_mark)"; log_mark="$(wc -l < "$D/log/module.log")"; ln_ctl 1
wait_for 15 eval 'new_log_has "cache: cleared" && zones_are 192.168.2.1 && lifted_all' && pass \
    || fail "local names: a reload mid-change: every zone forwarded and lifted after it ($(lifted_now))"
assert_eq "local names: a reload mid-change: nothing lifted until every zone is made again" "" \
    "$(calls_after "$_m" | awk '/^unbound-control reload$/ { on = 1; next } on && /^dumpsys/ { exit } on' \
        | grep '^unbound-control local_zone_remove')"

# A reload from elsewhere that lands just before a lift (after the check for
# run/localnames.reload) would leave that zone lifted on the reloaded
# Unbound, which forwards nothing: the lift is checked again after it, and
# the zone put back, until the supervisor makes every zone again.
ln_ctl 0; wait_for 10 eval 'no_zones && lifted_none' || fail "local names: a reload before a lift: off first"
echo 168.192.in-addr.arpa. > "$STUB_STATE/reload-before-lift"
_m="$(calls_mark)"; log_mark="$(wc -l < "$D/log/module.log")"; ln_ctl 1
wait_for 15 eval 'new_log_has "cache: cleared" && zones_are 192.168.2.1 && lifted_all' && pass \
    || fail "local names: a reload before a lift: every zone forwarded and lifted after it ($(lifted_now))"
assert_eq "local names: a reload before a lift: the zone put back before it is forwarded again" \
    "unbound-control local_zone 168.192.in-addr.arpa. static" \
    "$(calls_after "$_m" | awk '/^unbound-control local_zone_remove 168\.192\.in-addr\.arpa\.$/ { on = 1; next }
        on && /^unbound-control forward_add \+i 168\.192\.in-addr\.arpa\. / { exit }
        on && /^unbound-control local_zone 168\.192\.in-addr\.arpa\. static$/ { print; exit }')"

# Clear DNS cache marks local names for a full redo before its reload and
# again once Unbound answers; a pass in between may already have made every
# zone again on the reloaded Unbound. Turned off before the pass that takes
# the second mark, every zone still goes. Here the supervisor is held while
# the mark and the switch land, so that pass sees both.
ln_ctl 1; wait_for 10 eval 'zones_are 192.168.2.1 && lifted_all' || fail "local names: off after a reload: on first"
_dp="$(cat "$D/run/daemon.pid")"; kill -STOP "$_dp"
: > "$D/run/localnames.reload"; ln_ctl 0
kill -CONT "$_dp"
wait_for 10 eval 'no_zones && lifted_none' && pass \
    || fail "local names: turned off as a reload is marked done: every zone goes (forwarded: $(zones_now | tr '\n' '|') lifted: $(lifted_now))"
ln_ctl 1; wait_for 10 eval 'zones_are 192.168.2.1 && lifted_all' || fail "local names: off after a reload: on again"

# Zones custom.conf sets itself (a forward-zone, stub-zone, local-zone or
# domain-insecure for it) are left alone: not lifted, forwarded, removed or
# put back. Here a forward of lan, as the shipped custom.conf's example
# had before the module asked the network itself.
cat > "$D/custom.conf" <<'EOF'
server:
    domain-insecure: "lan"
forward-zone:
    name: "lan"
    forward-addr: 192.168.1.1
EOF
ln_all="$ln_fixed"; ln_fixed="home.arpa. internal. home. localdomain."
lan_calls() { calls_after "$_m" | grep -E '^unbound-control (forward_add|forward_remove|local_zone_remove|local_zone) (\+i )?lan\.( |$)'; }
_m="$(calls_mark)"; ctl restart >/dev/null
wait_for 15 eval 'new_ub && zones_are 192.168.2.1 && lifted_all' && pass || fail "local names: custom.conf's lan: the other zones forwarded ($(zones_now | head -n 3 | tr '\n' '|'))"
assert_eq "local names: custom.conf's lan: not touched when forwarding" "" "$(lan_calls)"
_m="$(calls_mark)"; log_mark="$(wc -l < "$D/log/module.log")"
echo CELLULAR > "$STUB_STATE/transport"; fp_change
wait_for 10 new_log_has 'local names: off (mobile data)' && no_zones && lifted_none && pass || fail "local names: custom.conf's lan: mobile data: the others undone"
assert_eq "local names: custom.conf's lan: not touched on mobile data" "" "$(lan_calls)"
_m="$(calls_mark)"; rm -f "$STUB_STATE/transport"; fp_change
wait_for 10 eval 'zones_are 192.168.2.1 && lifted_all' && pass || fail "local names: custom.conf's lan: back on Wi-Fi: the others forwarded"
assert_eq "local names: custom.conf's lan: not touched coming back" "" "$(lan_calls)"
_m="$(calls_mark)"; ln_ctl 0
wait_for 10 eval 'no_zones && lifted_none' && pass || fail "local names: custom.conf's lan: switch off: the others undone"
assert_eq "local names: custom.conf's lan: not touched with the switch off" "" "$(lan_calls)"
ln_ctl 1; wait_for 10 eval 'zones_are 192.168.2.1 && lifted_all' || fail "local names: custom.conf's lan: switch on again"
ln_fixed="$ln_all"; rm -f "$D/custom.conf"; ctl restart >/dev/null
wait_for 15 eval 'new_ub && zones_are 192.168.2.1 && lifted_all' && pass || fail "local names: without custom.conf, lan. forwarded again"

# Announced domains: only plain names of up to four labels, never arpa,
# and only once Unbound proves with DNSSEC that they do not exist on the
# internet (the fake dropexec answers prove.NAME, else "3 0": not proven).
echo '0 1' > "$STUB_STATE/prove.com"; echo '0 1' > "$STUB_STATE/prove.google.com"
for _n in arpa 'x;y' a.b.c.d.e; do echo '3 1' > "$STUB_STATE/prove.$_n"; done
_m="$(calls_mark)"
echo 101 > "$STUB_STATE/default-network"; echo 'com,google.com arpa x;y a.b.c.d.e Lan' > "$STUB_STATE/domains"; fp_change
wait_for 10 eval '[ "$(calls_after "$_m" | grep -c "^dropexec prove ")" -ge 2 ]' || fail "announced: asked about"
sleep 3
zones_are 192.168.2.1 && pass || fail "announced com, google.com, arpa, x;y, a.b.c.d.e: none forwarded ($(zones_now | grep -v 'arpa' | tr '\n' '|'))"
assert_eq "announced: only plain names, not arpa nor local already, asked about, once" "com google.com" "$(proved_since)"
echo '3 1' > "$STUB_STATE/prove.fritz.box"
_m="$(calls_mark)"; log_mark="$(wc -l < "$D/log/module.log")"; ln_extra=fritz.box.
echo 102 > "$STUB_STATE/default-network"; echo fritz.box > "$STUB_STATE/domains"; fp_change
wait_for 10 new_log_has 'local names: asking 192\.168\.2\.1 for .*fritz\.box\.' && zones_are 192.168.2.1 && pass \
    || fail "announced fritz.box, proven not to exist: forwarded ($(zones_now | grep -v 'arpa' | tr '\n' '|'))"
assert_eq "announced: asked through Unbound, as the download user" "fritz.box" "$(proved_since)"
calls_after "$_m" | grep -qFx 'unbound-control flush_zone fritz.box.' && pass || fail "announced: its answers flushed"
calls_after "$_m" | grep -q '^unbound-control local_zone_remove fritz' && fail "announced: nothing of Unbound's own lifted for it" || pass
assert_contains "diag: the announced domain" "announced: fritz.box (forwarded)" "$(ctl diag | grep '^local names:')"
echo '3 0' > "$STUB_STATE/prove.fritz.box"; _p="$(proves fritz.box)"; ln_extra=""
echo 103 > "$STUB_STATE/default-network"; fp_change
wait_for 10 eval '[ "$(proves fritz.box)" -gt "$_p" ] && zones_are 192.168.2.1' && pass \
    || fail "announced fritz.box, not proven: not forwarded ($(zones_now | grep -v 'arpa' | tr '\n' '|'))"
# The answer is kept for the network: new addresses on it do not ask again;
# another network does.
_p="$(proves fritz.box)"; echo '3 1' > "$STUB_STATE/prove.fritz.box"
fp_change; sleep 3
assert_eq "announced: the same network, new addresses: not asked again" "$_p" "$(proves fritz.box)"
zones_are 192.168.2.1 && pass || fail "announced: the same network: still not forwarded"
ln_extra=fritz.box.
echo 104 > "$STUB_STATE/default-network"; fp_change
wait_for 10 zones_are 192.168.2.1 && pass || fail "announced: another network: asked again, and forwarded"
assert_eq "announced: asked once for it" "$((_p + 1))" "$(proves fritz.box)"
# Unbound exits while a domain is proven: the others are not asked of it,
# so its restart is not held up; the next Unbound is asked about them all.
_ub="$(cat "$STUB_STATE/unbound.pid")"; _m="$(calls_mark)"
echo '3 1' > "$STUB_STATE/prove.one.example"; echo '3 1' > "$STUB_STATE/prove.two.example"
: > "$STUB_STATE/prove-dies"; ln_extra="one.example. two.example."
echo 110 > "$STUB_STATE/default-network"; echo 'one.example two.example' > "$STUB_STATE/domains"; fp_change
wait_for 15 eval 'new_ub && zones_are 192.168.2.1' && pass \
    || fail "announced, Unbound gone while proving: the next one forwards them ($(zones_now | grep -v arpa | tr '\n' '|'))"
assert_eq "announced, Unbound gone while proving: nothing more asked of it" "" \
    "$(calls_after "$_m" | awk '/^dropexec prove .* one\.example 10$/ { on = 1; next } on && /^dumpsys/ { exit } on' \
        | grep '^dropexec prove ')"
rm -f "$STUB_STATE/prove.one.example" "$STUB_STATE/prove.two.example"
echo fritz.box > "$STUB_STATE/domains"; ln_extra=fritz.box.; log_mark="$(wc -l < "$D/log/module.log")"
echo 111 > "$STUB_STATE/default-network"; fp_change
wait_for 10 eval 'new_log_has "local names: asking 192\.168\.2\.1 for .*fritz\.box\." && zones_are 192.168.2.1' \
    || fail "announced: fritz.box forwarded again"
# DNSSEC off: no announced domain, the fixed names still.
_m="$(calls_mark)"; ln_extra=""
assert_contains "announced, DNSSEC off: applied" '"applied":true' "$(ctl settings-apply DNSSEC=0)"
wait_for 10 zones_are 192.168.2.1 && pass || fail "announced, DNSSEC off: not forwarded"
echo 105 > "$STUB_STATE/default-network"; fp_change; sleep 3
assert_eq "announced, DNSSEC off: nothing asked about" "" "$(proved_since)"
zones_are 192.168.2.1 && pass || fail "announced, DNSSEC off: the fixed names still forwarded"
ln_extra=fritz.box.; log_mark="$(wc -l < "$D/log/module.log")"
ctl settings-apply DNSSEC=1 >/dev/null
wait_for 10 new_log_has 'local names: asking 192\.168\.2\.1 for .*fritz\.box\.' && zones_are 192.168.2.1 && pass \
    || fail "announced, DNSSEC on again: forwarded"
# A domain forwarded for the last network is unforwarded before it is
# proven for the next. When that fails, it stays forwarded and kept track
# of (tried again), and is not proven meanwhile.
echo '3 0' > "$STUB_STATE/prove.fritz.box"; echo '^forward_remove \+i fritz\.box\.$' > "$STUB_STATE/fail-call"
_m="$(calls_mark)"; log_mark="$(wc -l < "$D/log/module.log")"
echo 112 > "$STUB_STATE/default-network"; fp_change
wait_for 10 new_log_has 'did not take every change' && pass || fail "announced, a failed unforward: noticed"
assert_eq "announced, a failed unforward: not proven meanwhile" "" "$(proved_since)"
assert_contains "announced, a failed unforward: kept track of" " fritz.box." "$(sed -n 's/^zones=//p' "$D/run/localnames")"
rm -f "$STUB_STATE/fail-call"; ln_extra=""; fp_change
wait_for 10 zones_are 192.168.2.1 && pass || fail "announced, a failed unforward: unforwarded at the next look"
# The zones go before the domain is proven (forward_remove, then dropexec
# prove): wait for the call, then for the look to end (run/localnames keeps
# its answer), or it overlaps the next change.
wait_for 10 eval '[ "$(proved_since)" = fritz.box ]' && pass || fail "announced, a failed unforward: proven then ($(proved_since))"
wait_for 10 eval 'sed -n "s/^checked=//p" "$D/run/localnames" | grep -q "fritz\.box:0"' \
    || fail "announced, a failed unforward: the look over"
echo '3 1' > "$STUB_STATE/prove.fritz.box"; ln_extra=fritz.box.; log_mark="$(wc -l < "$D/log/module.log")"
echo 113 > "$STUB_STATE/default-network"; fp_change
# The log line comes once run/localnames is written, which options.conf reads.
wait_for 10 eval 'new_log_has "local names: asking 192\.168\.2\.1 for .*fritz\.box\." && zones_are 192.168.2.1' \
    || fail "announced: fritz.box forwarded again (after a failed unforward)"

# Rebind protection: the local names may answer with local addresses, the
# fixed ones whatever the switches say, the announced one once forwarded.
_m="$(calls_mark)"
ctl settings-apply REBIND_PROTECT=1 >/dev/null
_o="$(cat "$D/options.conf")"
for _n in lan home.arpa internal home localdomain fritz.box; do
    assert_contains "rebind: $_n may answer with local addresses" "private-domain: \"$_n\"" "$_o"
done
wait_for 10 zones_are 192.168.2.1 || fail "rebind: forwarded again after the reload"
sleep 2
assert_eq "rebind on: one reload, the setting's" 1 "$(reloads_since "$_m")"
# A domain options.conf does not have yet: written, and Unbound reloaded
# once for it.
echo '3 1' > "$STUB_STATE/prove.speedport.ip"
_m="$(calls_mark)"; ln_extra=speedport.ip.
echo 106 > "$STUB_STATE/default-network"; echo speedport.ip > "$STUB_STATE/domains"; fp_change
wait_for 10 eval 'grep -qF "private-domain: \"speedport.ip\"" "$D/options.conf" && zones_are 192.168.2.1 && lifted_all' && pass \
    || fail "rebind: the network's domain may answer with local addresses, and is forwarded"
sleep 3
assert_eq "rebind: Unbound reloaded once for it, keeping its cache" "unbound-control reload_keep_cache" \
    "$(calls_after "$_m" | grep '^unbound-control \(reload\|reload_keep_cache\|stop\)$')"
assert_eq "rebind: asked about once" "speedport.ip" "$(proved_since)"
ctl settings-apply LOCAL_NAMES=0 PREFETCH=0 >/dev/null      # options.conf written again
_o="$(cat "$D/options.conf")"
for _n in lan home.arpa internal home localdomain; do
    assert_contains "rebind, local names off: $_n" "private-domain: \"$_n\"" "$_o"
done
ctl settings-apply LOCAL_NAMES=1 PREFETCH=1 REBIND_PROTECT=0 >/dev/null
# Rebind protection set in custom.conf instead (private-address lines, as
# its example shows) must not strip the router's answers either.
_o="$(cat "$D/options.conf")"
for _n in lan home.arpa internal home localdomain; do
    assert_contains "rebind off: $_n still named, for custom.conf's rebind protection" "private-domain: \"$_n\"" "$_o"
done
assert_not_contains "rebind off: no private-address" "private-address" "$_o"
assert_not_contains "rebind off: the announced domain not named" 'private-domain: "speedport.ip"' "$_o"
# settings.sh writes them without localnames.sh too.
assert_contains "options.conf names the fixed zones without localnames.sh" 'private-domain: "localdomain"' \
    "$( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; OPTIONS_CONF="$TMP/options.alone"
        write_options_conf 2>/dev/null; cat "$TMP/options.alone")"
wait_for 10 zones_are 192.168.2.1 || fail "rebind off: forwarded"

# Maintenance passes (every 2 s here) read the network again, without
# asking about its domain again: a switch to mobile data that kept every
# address is found then.
export UNBOUND_MAINT=2
ln_daemon
wait_for 10 zones_are 192.168.2.1 || fail "maintenance: forwarded"
_p="$(proves speedport.ip)"; _m="$(calls_mark)"; sleep 5
assert_eq "maintenance: the network's domain not asked about again" "$_p" "$(proves speedport.ip)"
[ "$(calls_after "$_m" | grep -c '^dumpsys')" -ge 2 ] && pass || fail "maintenance: the network read again"
echo CELLULAR > "$STUB_STATE/transport"
wait_for 6 no_zones && pass || fail "maintenance: a switch to mobile data without new addresses found"
rm -f "$STUB_STATE/transport"
wait_for 6 zones_are 192.168.2.1 || fail "maintenance: back on Wi-Fi"
ctl settings-apply LOCAL_NAMES=0 >/dev/null
wait_for 6 no_zones || fail "maintenance: off"
sleep 1; _m="$(calls_mark)"; sleep 5
calls_after "$_m" | grep -q '^dumpsys' && fail "maintenance: off, the network is not read" || pass
ctl settings-apply LOCAL_NAMES=1 >/dev/null
wait_for 6 zones_are 192.168.2.1 || fail "maintenance: on again"
unset UNBOUND_MAINT

# The network DNS fallback forwards everything to the same servers. The
# local zones stay as they are, and switching back leaves them alone; an
# announced domain is not forwarded while in it, nor asked about.
export UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=1
rm -f "$STUB_STATE/domains"; ln_extra=""
into_fallback
zones_are 10.0.2.3 10.0.2.4 && pass || fail "fallback: the local zones go to the network's servers ($(zones_now | head -n 2 | tr '\n' '|'))"
in_net && pass || fail "fallback: the root forwarded as before"
_z="$(zones_now)"; _m="$(calls_mark)"
echo 3 > "$STUB_STATE/probe"; ctl redirect on >/dev/null
wait_for 10 eval '[ -z "$(netdns)" ] && not_bypassed' || fail "fallback over (local names)"
[ ! -e "$STUB_STATE/ub.forward" ] && pass || fail "fallback over: the root forward gone, as before"
assert_eq "fallback over: the local zones as they were" "$_z" "$(zones_now)"
calls_after "$_m" | grep -q '^unbound-control forward_remove +i [^.]' && fail "fallback over: no local zone touched" || pass
echo fritz.box > "$STUB_STATE/domains"; echo 107 > "$STUB_STATE/default-network"
into_fallback
wait_for 10 zones_are 10.0.2.3 10.0.2.4 && pass || fail "fallback: the announced domain not forwarded in it"
_m="$(calls_mark)"
echo 108 > "$STUB_STATE/default-network"; fp_change; sleep 3
in_fallback && pass || fail "fallback: still in it on the next network"
assert_eq "fallback: nothing asked about in it" "" "$(proved_since)"
echo 3 > "$STUB_STATE/probe"; ctl redirect on >/dev/null
wait_for 10 eval '[ -z "$(netdns)" ] && not_bypassed' || fail "fallback over (announced)"
ln_extra=fritz.box.
wait_for 10 zones_are 10.0.2.3 10.0.2.4 && pass || fail "fallback over: the announced domain asked about, and forwarded"
assert_eq "fallback over: asked about once" "fritz.box" "$(proved_since)"
# Unbound cannot resolve and does not fall back (turned off): an announced
# domain is not asked about meanwhile (each proof would wait for its
# timeout), and is once it resolves again. One proven before stays.
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
echo '3 1' > "$STUB_STATE/prove.router.example"
health_daemon
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 eval '[ -s "$D/run/health.error" ]' || fail "cannot resolve, no fallback (log: $(tail -n 3 "$D/log/module.log"))"
_m="$(calls_mark)"; fp_change
wait_for 10 eval 'calls_after "$_m" | grep -q "^dumpsys"' || fail "cannot resolve: the same network looked at"
sleep 2
zones_are 10.0.2.3 10.0.2.4 && pass \
    || fail "cannot resolve: the domain proven before stays forwarded ($(zones_now | grep -v arpa | tr '\n' '|'))"
_m="$(calls_mark)"; ln_extra=""
echo 114 > "$STUB_STATE/default-network"; echo router.example > "$STUB_STATE/domains"; fp_change
wait_for 10 eval 'calls_after "$_m" | grep -qFx "unbound-control flush_zone lan."' || fail "cannot resolve: the new network looked at"
assert_eq "cannot resolve: the announced domain not asked about" "" "$(proved_since)"
echo 3 > "$STUB_STATE/probe"; ctl redirect on >/dev/null
wait_for 10 not_bypassed || fail "cannot resolve, no fallback: resolves again"
ln_extra=router.example.; fp_change
wait_for 10 zones_are 10.0.2.3 10.0.2.4 && pass || fail "resolves again: the announced domain asked about, and forwarded"
assert_eq "resolves again: asked about once" "router.example" "$(proved_since)"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
ctl stop >/dev/null
unset UNBOUND_HEALTH UNBOUND_HEALTH_RETRY
rm -f "$STUB_STATE/dns-servers" "$STUB_STATE/transport" "$STUB_STATE/domains" "$STUB_STATE/default-network" \
    "$STUB_STATE"/prove.* "$STUB_STATE/ub.health"
echo 3 > "$STUB_STATE/probe"; ln_extra=""
cp "$TMP/fib_trie.ln" "$TMP/fib_trie"; rm -f "$TMP/fib_trie.ln"

# --- daemon: status in the module list ----------------------------------------------
# "Starting" until Unbound answers. What ctl.sh changes shows at once, not
# at the next check (60 s here).
echo 3 > "$STUB_STATE/start-delay"
UNBOUND_POLL=60 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_desc 2 "Starting" "module list: starting"
wait_for 10 jump_present
rm -f "$STUB_STATE/start-delay"
wait_desc 3 "$RUNNING · $(blocked_now)" "module list: running"
c0="$(cat "$D/blocklist.count")"
ctl block-add status.example >/dev/null
assert_eq "one more blocked" "$((c0 + 1))" "$(cat "$D/blocklist.count")"
wait_desc 3 "$RUNNING · $(blocked_now)" "module list: a list edit shows at once"
ctl block-remove status.example >/dev/null
wait_desc 3 "$RUNNING · $(blocked_now)" "module list: and so does undoing it"
[ "$(grep -c "$(printf '\t1\t')" "$D/lists/sources.list")" -gt 0 ] && pass || fail "test needs an enabled list"
touch "$STUB_STATE/curl.fail"
ctl update-lists --force >/dev/null 2>&1
rm -f "$STUB_STATE/curl.fail"
wait_desc 3 "$RUNNING · $(blocked_now) · Last list update failed" "module list: a failed list update shows at once"
ctl update-lists --force >/dev/null 2>&1
wait_desc 3 "$RUNNING · $(blocked_now)" "module list: gone after an update that works"
ctl redirect off >/dev/null
wait_desc 3 "Redirect off · Unbound runs, but apps use the network's DNS" "module list: redirect off at once"
ctl redirect on >/dev/null
wait_desc 3 "$RUNNING · $(blocked_now)" "module list: redirect on at once"
# The resolver's name follows a settings change.
assert_contains "resolver changed" '"applied":true' "$(ctl settings-apply RESOLVER=quad9)"
wait_desc 5 "Running · Quad9 (encrypted) · $(blocked_now)" "module list: the new resolver"
ctl settings-apply RESOLVER=recursive >/dev/null
wait_desc 5 "$RUNNING · $(blocked_now)" "module list: back to recursive"
# A restart is no "Not running" in between, and the file is only written
# when the status changes.
echo 2 > "$STUB_STATE/start-delay"
seen=""
ctl restart >/dev/null
for i in $(seq 1 25); do
    case "$(desc)" in "[Running"*) ;; *) seen="$seen $(desc)" ;; esac
    sleep 0.2
done
rm -f "$STUB_STATE/start-delay"
assert_eq "module list stays at running during a restart" "" "$seen"
wait_for 10 jump_present
ino="$(stat -c %i "$MOD/module.prop")"
wake; sleep 1; wake; sleep 1
assert_eq "module.prop not rewritten while nothing changes" "$ino" "$(stat -c %i "$MOD/module.prop")"
ctl stop >/dev/null
assert_eq "module list: stopped" "[Stopped · Apps use the network's DNS] $BASE" "$(desc)"

# --- daemon: notifications for lasting problems ------------------------------------
# A problem that lasts UNBOUND_NOTIFY_AFTER seconds (3 here) is posted once
# with "cmd notification post", as the shell user.
export UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=1 UNBOUND_NOTIFY_AFTER=3
posts() { grep -c '^cmd \[notification\] \[post\]' "$STUB_STATE/calls.log"; }
last_post() { grep '^cmd \[notification\] \[post\]' "$STUB_STATE/calls.log" | tail -n 1; }
post_line() {  # TITLE TEXT: the call that posts them
    printf 'cmd [notification] [post] [-S] [bigtext] [-i] [@stat_sys_warning] [-t] [%s] [unbound-dns] [%s]' "$1" "$2"
}
posted_more() { [ "$(posts)" -gt "$1" ]; }
assert_contains "notifications on by default" '"NOTIFY":"1"' "$(ctl settings | grep -o '"settings":{[^}]*}')"
health_daemon
n0="$(posts)"
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 bypassed || fail "held off (notifications)"
sleep 1
assert_eq "not posted before the problem has lasted" "$n0" "$(posts)"
wait_for 8 posted_more "$n0" && pass || fail "posted once held off has lasted"
assert_eq "held off: what is posted" \
    "$(post_line "Blocking is off on this network" "Unbound cannot resolve names on this network, so apps use the network's DNS without blocking until it can again.")" \
    "$(last_post)"
grep -q '^dropexec run 2000 2000 - [^ ]*/cmd notification post ' "$STUB_STATE/calls.log" && pass \
    || fail "posted as the shell user (2000), through cmd"
new_log_has "notify: Blocking is off on this network" && pass || fail "post logged"
sleep 4
assert_eq "posted once while it lasts" "$((n0 + 1))" "$(posts)"
# Over; the same kind again within 6 hours is not posted again.
echo 3 > "$STUB_STATE/probe"
wait_for 10 jump_present
wait_for 10 not_bypassed || fail "resolves again (notifications)"
echo none > "$STUB_STATE/probe"; counts 30 30
wait_for 10 bypassed || fail "held off again (notifications)"
sleep 5
assert_eq "the same kind not posted again within 6 hours" "$((n0 + 1))" "$(posts)"
# Another kind is: DNS fails with falling back off.
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
wait_for 10 posted_more "$((n0 + 1))" && pass || fail "another kind of problem is posted"
assert_eq "DNS fails: what is posted" \
    "$(post_line "DNS fails on this network" "Unbound cannot resolve names on this network, and falling back to the network's DNS is off in the module's settings.")" \
    "$(last_post)"
echo 3 > "$STUB_STATE/probe"
ctl redirect on >/dev/null
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
wait_for 10 not_bypassed
# The network DNS fallback is a problem of its own (a new supervisor, which
# has posted nothing yet); held off after it is another kind, posted too.
printf ' /10.0.2.3 ' > "$STUB_STATE/dns-servers"
health_daemon
n0="$(posts)"
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 in_fallback || fail "network DNS fallback (notifications)"
wait_for 8 posted_more "$n0" && pass || fail "network DNS fallback is posted"
assert_eq "network DNS fallback: what is posted" \
    "$(post_line "Network DNS fallback" "Unbound cannot resolve names on this network, so the network's DNS servers answer. Blocking still works, but DNSSEC is off and the network sees your lookups.")" \
    "$(last_post)"
echo none > "$STUB_STATE/probe-network"; ctl redirect on >/dev/null
wait_for 10 bypassed || fail "held off after the fallback (notifications)"
wait_for 8 posted_more "$((n0 + 1))" && pass || fail "held off after the network DNS fallback is posted as well"
assert_contains "held off after the fallback: what is posted" "[Blocking is off on this network]" "$(last_post)"
rm -f "$STUB_STATE/dns-servers" "$STUB_STATE/probe-network"
echo 3 > "$STUB_STATE/probe"; ctl redirect on >/dev/null
wait_for 10 not_bypassed
# Turned off: saved without restarting Unbound, and nothing is posted.
ub_pid="$(cat "$STUB_STATE/unbound.pid")"
assert_contains "notifications off" '"applied":true' "$(ctl settings-apply NOTIFY=0)"
assert_eq "Unbound not restarted for it" "$ub_pid" "$(cat "$STUB_STATE/unbound.pid")"
assert_contains "setting kept" '"NOTIFY":"0"' "$(ctl settings | grep -o '"settings":{[^}]*}')"
n1="$(posts)"
ctl block-add too-big.example >/dev/null 2>&1
wait_for 10 jump_present
sleep 5
assert_eq "nothing posted with notifications off" "$n1" "$(posts)"
# Turned on while the problem lasts: posted then. A blocklist that did not
# load: its report is what is posted.
assert_contains "notifications on again" '"applied":true' "$(ctl settings-apply NOTIFY=1)"
assert_eq "the default is not stored" "" "$(grep '^NOTIFY=' "$D/settings.conf")"
wait_for 10 posted_more "$n1" && pass || fail "a problem that began with notifications off is posted once they are on"
assert_eq "blocklist: what is posted" \
    "$(post_line "The blocklist did not load" "$(cat "$D/run/blocklist.error")")" "$(last_post)"
ctl block-remove too-big.example >/dev/null
# Unbound that keeps failing to start.
n1="$(posts)"
echo BROKEN >> "$D/custom.conf"
ctl restart >/dev/null
wait_for 15 posted_more "$n1" && pass || fail "Unbound that does not start is posted"
assert_eq "not running: what is posted" \
    "$(post_line "Unbound DNS is not running" "Unbound keeps failing to start, so apps use the network's DNS without blocking. The module's WebUI shows why.")" \
    "$(last_post)"
sed -i '/BROKEN/d' "$D/custom.conf"
ctl restart >/dev/null
wait_for 10 jump_present
# Posting refused: logged, and not tried again while the problem lasts.
ctl stop >/dev/null
touch "$STUB_STATE/cmd.fail"
health_daemon
n1="$(posts)"
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 posted_more "$n1" && pass || fail "a post was tried"
sleep 4
assert_eq "a refused post is not tried again while it lasts" "$((n1 + 1))" "$(posts)"
new_log_has "notify: could not post: Blocking is off on this network" && pass || fail "refused post logged"
rm -f "$STUB_STATE/cmd.fail"; echo 3 > "$STUB_STATE/probe"
# Android 9 has no command for it: nothing is run.
ctl stop >/dev/null
echo 28 > "$STUB_STATE/sdk"
health_daemon
n1="$(grep -c 'notification post' "$STUB_STATE/calls.log")"
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 new_log_has "notify: not posted, as Android before 10 cannot: Blocking is off" && pass \
    || fail "Android 9: not posted, and logged"
assert_eq "Android 9: cmd not run" "$n1" "$(grep -c 'notification post' "$STUB_STATE/calls.log")"
rm -f "$STUB_STATE/sdk"; echo 3 > "$STUB_STATE/probe"
ctl stop >/dev/null
unset UNBOUND_HEALTH UNBOUND_HEALTH_RETRY

# Lists whose downloads keep failing. Each list keeps since when.
failing_of() { sed -n 's/^failing=//p' "$D/lists/cache/$1.meta"; }
lid="$(cut -f1 "$D/lists/sources.list" | head -n 1)"
touch "$STUB_STATE/curl.fail"
ctl update-lists --force >/dev/null 2>&1
f1="$(failing_of "$lid")"
[ -n "$f1" ] && pass || fail "a failed download keeps since when it fails"
sleep 1
ctl update-lists --force >/dev/null 2>&1
assert_eq "and keeps it while it keeps failing" "$f1" "$(failing_of "$lid")"
# Failing for less than a day: not posted.
n1="$(posts)"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
sleep 5
assert_eq "lists failing for less than a day: not posted" "$n1" "$(posts)"
ctl stop >/dev/null
# For a day (0 seconds here): posted.
nl="$(grep -c "$(printf '\t1\t')" "$D/lists/sources.list")"
first="$(grep "$(printf '\t1\t')" "$D/lists/sources.list" | head -n 1 | cut -f3)"
UNBOUND_NOTIFY_LISTS_AFTER=0 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 posted_more "$n1" && pass || fail "lists failing for a day are posted"
if [ "$nl" = 1 ]; then
    want="$(post_line "A blocklist does not download" "\"$first\" has failed to download for a day. The module's WebUI shows why.")"
else
    want="$(post_line "$nl blocklists do not download" "\"$first\" and $((nl - 1)) more have failed to download for a day. The module's WebUI shows why.")"
fi
assert_eq "lists: what is posted" "$want" "$(last_post)"
ctl stop >/dev/null
rm -f "$STUB_STATE/curl.fail"
ctl update-lists --force >/dev/null 2>&1
assert_eq "a download that works ends it" "" "$(failing_of "$lid")"
unset UNBOUND_NOTIFY_AFTER

# --- daemon: kernel without IPv6 NAT ---------------------------------------------
touch "$STUB_STATE/ip6tables.nonat"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present && pass || fail "ipv4 redirect without ipv6 nat"
assert_contains "status ipv6 unsupported" '"ipv6":"unsupported"' "$(ctl status)"
ctl stop >/dev/null

# With falling back off the IPv6 DNS is rejected instead. Maintenance passes
# (every 2 s here) are where the IPv6 rules are checked and put back.
v6_block_present() { grep -qx -- '-j UNBOUND_DNS6' "$STUB_STATE/ip6tables/filter/OUTPUT" 2>/dev/null \
    && grep -qx -- '-p udp --dport 53 -j REJECT' "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6" 2>/dev/null; }
UNBOUND_POLL=1 UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present || fail "fail closed: redirect up"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
wait_for 10 v6_block_present && pass || fail "fail closed: IPv6 DNS rejected without IPv6 NAT"
assert_contains "fail closed: status says ipv6 blocked" '"ipv6":"blocked"' "$(ctl status)"
head -n 1 "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6" | grep -q -- '--uid-owner' && pass || fail "fail closed: exempt uids first"
assert_eq "fail closed: packets without a socket let through the IPv6 reject, after the uids, before the rejects" ok \
    "$(socketless_ok "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6")"
# NAT64 discovery (ipv4only.arpa) is exempt here too, as in UNBOUND_DNS:
# after the uids, before the rejects.
nat64_v6="-p udp --dport 53 -m string --algo bm --icase --from 60 --to 75 --hex-string |08|ipv4only|04|arpa|00| -m string --algo bm --icase --from 61 --to 65535 ! --hex-string |08|ipv4only|04|arpa|00| -j RETURN"
assert_eq "fail closed: NAT64 discovery exempt from the IPv6 reject, after the uids, before the rejects" ok \
    "$(awk -v r="$nat64_v6" '/--uid-owner/ { u = NR } $0 == r { n = NR } /REJECT/ && !j { j = NR }
        END { if (u && n > u && n < j) print "ok"; else print "uids to " u ", NAT64 at " n ", rejects from " j }' \
        "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6")"
assert_contains "diag: the IPv6 reject chain" "-- ip6tables filter UNBOUND_DNS6" "$(ctl diag)"
rm -f "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6"; : > "$STUB_STATE/ip6tables/filter/OUTPUT"   # another app flushed them
wait_for 10 v6_block_present && pass || fail "fail closed: the IPv6 reject put back"
# While Unbound is down the reject stays, and is put back, as the redirect
# is; so it is from the supervisor's start while Unbound cannot start.
echo 1000 > "$STUB_STATE/start-fails"; kill "$(cat "$D/run/unbound.pid")"
wait_for 10 eval 'ctl status | grep -q "\"running\":false"' || fail "fail closed, no IPv6 NAT: Unbound down"
v6_block_present && pass || fail "fail closed: IPv6 DNS still rejected while Unbound is down"
assert_contains "fail closed: status says ipv6 blocked while Unbound is down" '"ipv6":"blocked"' "$(ctl status)"
rm -f "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6"; : > "$STUB_STATE/ip6tables/filter/OUTPUT"
wait_for 10 v6_block_present && pass || fail "fail closed: the IPv6 reject put back while Unbound is down"
ctl stop >/dev/null
v6_block_present && fail "fail closed: Stop removes the IPv6 reject" || pass
UNBOUND_POLL=1 UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 v6_block_present && pass || fail "fail closed: IPv6 DNS rejected from the start while Unbound cannot start"
rm -f "$STUB_STATE/start-fails"; : > "$D/run/restart"
wait_for 20 eval 'ctl status | grep -q "\"running\":true"' || fail "fail closed, no IPv6 NAT: Unbound up again"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
wait_for 10 eval '! v6_block_present' && pass || fail "falling back on: IPv6 DNS not rejected"
wait_for 10 eval 'ctl status | grep -q "\"ipv6\":\"unsupported\""' && pass || fail "falling back on: ipv6 unsupported again"
# Without the string match the reject is built all the same, without the
# NAT64 exemption.
touch "$STUB_STATE/ip6tables.nostring"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
wait_for 10 v6_block_present && pass || fail "fail closed: IPv6 DNS rejected again, without the string match"
grep -q ipv4only "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6" && fail "fail closed: no NAT64 exemption without the string match" || pass
rm -f "$STUB_STATE/ip6tables.nostring"
ctl redirect off >/dev/null
v6_block_present && fail "redirect off: no IPv6 reject" || pass
ctl redirect on >/dev/null
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
ctl stop >/dev/null

# The reject cannot be built (no filter table): logged once, not on every
# pass; a maintenance pass tries again and succeeds once the cause is gone.
touch "$STUB_STATE/ip6tables.nofilter"
log_mark="$(wc -l < "$D/log/module.log")"
UNBOUND_POLL=1 UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present || fail "v6 reject fails: redirect up"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
wait_for 10 new_log_has "could not reject IPv6 DNS" || fail "v6 reject fails: logged"
_m="$(calls_mark)"; sleep 7
assert_eq "v6 reject fails: logged once over several passes" 1 "$(new_log_count 'could not reject IPv6 DNS')"
[ "$(calls_after "$_m" | grep -c '^ip6tables .*-N')" -le 4 ] && pass || fail "v6 reject fails: not retried on every pass"
rm -f "$STUB_STATE/ip6tables.nofilter"
wait_for 10 v6_block_present && pass || fail "v6 reject fails: built once the cause is gone"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
ctl stop >/dev/null
rm -f "$STUB_STATE/ip6tables.nonat"

# --- daemon: falling back off keeps the redirect while Unbound is down -----------
# DNS then fails (nothing listens on Unbound's port) instead of going to the
# network's servers. Only the supervisor reads the setting: saved without a
# reload. The way out still works: the Action button, Stop, falling back on.
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present || fail "fail closed: redirect up"
_m="$(calls_mark)"; _r="$(ctl settings-apply NETWORK_FALLBACK=0)"
assert_contains "falling back off: applied" '"applied":true' "$_r"
assert_eq "falling back off: no reload or restart" 0 "$(reloads_since "$_m")"
assert_contains "falling back off: status says so" '"network_fallback":false' "$(ctl status)"
log_mark="$(wc -l < "$D/log/module.log")"
# Kept down: every start fails (written first, so no start can win the race).
echo 1000 > "$STUB_STATE/start-fails"; kill "$(cat "$D/run/unbound.pid")"
wait_for 10 eval 'ctl status | grep -q "\"running\":false"' || fail "fail closed: Unbound down"
jump_present && pass || fail "fail closed: redirect kept while Unbound is down"
wait_for 5 new_log_has 'redirect: kept while Unbound is not running (falling back is off)' && pass || fail "fail closed: logged"
sleep 3                                                     # a pass a second here, each with a failed start
assert_eq "fail closed: logged once over several passes" 1 "$(new_log_count 'redirect: kept while Unbound is not running')"
iptables -w -t nat -D OUTPUT -j UNBOUND_DNS                 # another app removed it
wait_for 5 jump_present && pass || fail "fail closed: put back while Unbound is down"
ctl redirect off >/dev/null; wait_for 10 jump_absent && pass || fail "fail closed: Action still turns the redirect off"
_r="$(ctl redirect on)"; wait_for 10 jump_present && pass || fail "fail closed: redirect back on while Unbound is down"
assert_eq "fail closed: redirect on says so while Unbound is down" "redirect: on" "$_r"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
wait_for 10 jump_absent && pass || fail "falling back on while Unbound is down: redirect removed"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null; wait_for 10 jump_present || fail "fail closed again"
# Unbound recovers (the supervisor's own start), then a second outage: the
# redirect is kept again, never removed meanwhile, and logged again, once.
log_mark="$(wc -l < "$D/log/module.log")"
rm -f "$STUB_STATE/start-fails"; : > "$D/run/restart"
wait_for 20 new_log_has 'unbound: running (pid' || fail "fail closed: recovers before a second outage"
log_mark="$(wc -l < "$D/log/module.log")"; _m="$(calls_mark)"
echo 1000 > "$STUB_STATE/start-fails"; kill "$(cat "$D/run/unbound.pid")"
wait_for 10 eval 'ctl status | grep -q "\"running\":false"' || fail "fail closed: second outage: Unbound down"
wait_for 5 new_log_has 'redirect: kept while Unbound is not running' && pass || fail "fail closed: second outage: logged again"
sleep 3
jump_present && pass || fail "fail closed: second outage: redirect kept"
assert_eq "fail closed: second outage: redirect never removed" "" \
    "$(calls_after "$_m" | grep -- '-t nat -D OUTPUT -j UNBOUND_DNS')"
assert_eq "fail closed: second outage: logged once" 1 "$(new_log_count 'redirect: kept while Unbound is not running')"
ctl stop >/dev/null; jump_absent && pass || fail "fail closed: Stop removes the redirect"
# So does disabling the module in the manager.
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present || fail "fail closed: redirect while Unbound cannot start"
touch "$MOD/disable"
wait_for 10 eval '[ ! -f "$D/run/daemon.pid" ]' || fail "fail closed: supervisor stops when the module is disabled"
jump_absent && pass || fail "fail closed: disabling the module removes the redirect"
rm -f "$MOD/disable"
# At the start: in place before Unbound answers.
rm -f "$STUB_STATE/start-fails"; echo 5 > "$STUB_STATE/start-delay"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 3 jump_present && pass || fail "fail closed: redirect in place before Unbound answers"
rm -f "$STUB_STATE/start-delay"
wait_for 30 eval 'ctl status | grep -q "\"running\":true"' || fail "fail closed: Unbound up after the start"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
ctl stop >/dev/null

# --- daemon: the way out while Unbound is starting ---------------------------------
# With falling back off the redirect stays while Unbound starts, and a start
# can take a minute or more. Turning the redirect off, falling back on or
# disabling the module still removes it at once, not once the start is over.
# slow_start: Unbound killed; the start that follows takes 12 s to answer.
slow_start() {
    _ub0="$(cat "$D/run/unbound.pid" 2>/dev/null)"
    echo 12 > "$STUB_STATE/start-delay"; kill "$_ub0"
    wait_for 10 eval '_ub1="$(cat "$D/run/unbound.pid" 2>/dev/null)"; [ -n "$_ub1" ] && [ "$_ub1" != "$_ub0" ] && [ -d "/proc/$_ub1" ]'
}
start_over() { wait_for 20 eval '[ -f "$STUB_STATE/unbound.pid" ]'; }
UNBOUND_START_TIMEOUT=30 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present || fail "way out: redirect up"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
slow_start || fail "way out: a slow start (Action)"
jump_present && pass || fail "way out: redirect kept while Unbound starts"
_t0="$(date +%s)"; _r="$(ctl redirect off)"; _dt=$(( $(date +%s) - _t0 ))
assert_eq "way out: redirect off while Unbound starts says so" "redirect: off" "$_r"
[ "$_dt" -le 5 ] && pass || fail "way out: redirect off while Unbound starts acts at once (took $_dt s)"
jump_absent && pass || fail "way out: redirect off while Unbound starts removes it"
start_over || fail "way out: the start ends (Action)"
assert_eq "way out: redirect on again" "redirect: on" "$(ctl redirect on)"
slow_start || fail "way out: a slow start (falling back on)"
jump_present || fail "way out: redirect kept while Unbound starts again"
assert_contains "way out: falling back on while Unbound starts: applied" '"applied":true' "$(ctl settings-apply NETWORK_FALLBACK=1)"
wait_for 5 jump_absent && pass || fail "way out: falling back on while Unbound starts removes the redirect at once"
start_over || fail "way out: the start ends (falling back on)"
wait_for 10 jump_present && pass || fail "way out: redirect back once Unbound answers"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
slow_start || fail "way out: a slow start (disabled)"
jump_present || fail "way out: redirect kept while Unbound starts once more"
touch "$MOD/disable"
wait_for 5 jump_absent && pass || fail "way out: disabling the module while Unbound starts removes the redirect at once"
wait_for 25 eval '[ ! -f "$D/run/daemon.pid" ]' || fail "way out: supervisor stops once the start is over"
jump_absent && pass || fail "way out: no redirect once the supervisor of a disabled module stops"
rm -f "$MOD/disable" "$STUB_STATE/start-delay"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
ctl stop >/dev/null

# --- daemon: falling back off says DNS is blocked while Unbound is down ----------
# The module list, the notification and the Action button all say so; with
# falling back on they say what they did before (tests above).
export UNBOUND_NOTIFY_AFTER=3
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present || fail "say so: redirect up"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
n1="$(posts)"
echo 1000 > "$STUB_STATE/start-fails"; kill "$(cat "$D/run/unbound.pid")"
wait_desc 10 "⚠ Not running · DNS is blocked until Unbound runs (falling back is off)" "say so: module list while Unbound is down"
wait_for 15 posted_more "$n1" && pass || fail "say so: Unbound that does not start is posted"
assert_eq "say so: what is posted" \
    "$(post_line "Unbound DNS is not running" "Unbound keeps failing to start, and falling back to the network's DNS is off, so DNS is blocked until it runs. The module's WebUI shows why.")" \
    "$(last_post)"
_a="$(sh "$MOD/action.sh")"                      # Action: redirect off
assert_contains "say so: Action turns the redirect off" "Apps now use the network's DNS" "$_a"
_a="$(sh "$MOD/action.sh")"                      # Action: redirect on again
assert_contains "say so: Action back on, Unbound down" "DNS is blocked until Unbound runs, as falling back to the network's DNS is off." "$_a"
# The switch turned on while Unbound is down: the old text again.
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
wait_for 10 jump_absent || fail "say so: redirect removed with falling back on"
wait_desc 10 "⚠ Not running · Unbound does not start, so apps use the network's DNS" "say so: module list with falling back on"
ctl stop >/dev/null
rm -f "$STUB_STATE/start-fails"
# A hold from before, then the switch turned off while Unbound is down: the
# redirect is applied and no hold is left to say "held off". The network's
# DNS fails too, so the hold stays (a look that switched to the network's
# servers would end it before Unbound goes down).
export UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=1
health_daemon
echo none > "$STUB_STATE/probe"; echo none > "$STUB_STATE/probe-network"; counts 10 10
wait_for 10 bypassed || fail "say so: held off"
wait_for 10 jump_absent || fail "say so: redirect held off"
echo 1000 > "$STUB_STATE/start-fails"; kill "$(cat "$D/run/unbound.pid")"
wait_for 10 eval 'ctl status | grep -q "\"running\":false"' || fail "say so: Unbound down after the hold"
[ -f "$D/run/bypass" ] && pass || fail "say so: the hold is still there once Unbound is down"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
wait_for 10 jump_present && pass || fail "say so: redirect applied once falling back is off"
[ -f "$D/run/bypass" ] && fail "say so: no stale hold under fail closed" || pass
assert_eq "say so: redirect on is not held off" "redirect: on" "$(ctl redirect on)"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
ctl stop >/dev/null
rm -f "$STUB_STATE/start-fails" "$STUB_STATE/probe-network"; echo 3 > "$STUB_STATE/probe"
counts 0 0
unset UNBOUND_NOTIFY_AFTER UNBOUND_HEALTH UNBOUND_HEALTH_RETRY

# --- daemon: run by busybox ash, as on the phone ----------------------------------
# The root managers run module scripts with their busybox, but "sh" on PATH
# is Android's own shell (mksh), which nohup runs: ctl.sh must run itself
# under the busybox whatever started it. mksh reads some patterns otherwise
# (an unquoted | is an alternative there), and a supervisor left under it
# after a hot install went round a loop for ever. Here "sh" is mksh too,
# where there is one, and UNBOUND_BUSYBOX names the busybox.
# Some busybox ash builds (1.38) keep a "got a signal" flag after any trapped
# signal: "read" then never returns, at 100% of a core. So the supervisor
# keeps no signal handlers while it runs: a wake cuts its sleep short
# (Unbound's end is one). It sleeps 30 s here, so each check below relies on
# that. UNBOUND_TEST_BUSYBOX names another busybox to use.
bb_sh="${UNBOUND_TEST_BUSYBOX:-busybox}"
if command -v "$bb_sh" >/dev/null 2>&1; then
    bb_path="$(command -v "$bb_sh")"
    mkdir -p "$TMP/bbsh"
    if command -v mksh >/dev/null 2>&1; then
        ln -sf "$(command -v mksh)" "$TMP/bbsh/sh"
    else
        echo "note: no mksh; dash plays Android's sh in the busybox supervisor checks"
        ln -sf "$(command -v dash || echo /bin/sh)" "$TMP/bbsh/sh"
    fi
    bbctl() {
        PATH="$TMP/bbsh:$PATH" UNBOUND_NO_BUSYBOX_REEXEC='' UNBOUND_BUSYBOX="$bb_path" UNBOUND_POLL=30 \
            "$TMP/bbsh/sh" "$MOD/ctl.sh" "$@"
    }
    # bb_under WHEN: the supervisor is run by the busybox.
    bb_under() {
        [ "/proc/$(bb_pid)/exe" -ef "$bb_path" ] && pass \
            || fail "busybox supervisor: run by the busybox $1 ($(readlink "/proc/$(bb_pid)/exe"))"
    }
    bb_pid() { cat "$D/run/daemon.pid" 2>/dev/null; }
    bb_cpu() { awk '{ print $14 + $15 }' "/proc/$(bb_pid)/stat" 2>/dev/null; }
    # bb_idle WHEN: the supervisor takes next to no CPU for 3 s.
    bb_idle() {
        _c0="$(bb_cpu)"; sleep 3; _c1="$(bb_cpu)"
        [ -n "$_c0" ] && [ -n "$_c1" ] && [ $((_c1 - _c0)) -lt 100 ] && pass \
            || fail "busybox supervisor: idle $1 (${_c0:-?} to ${_c1:-?} ticks in 3 s)"
    }
    # bb_term WHAT: SIGTERM stops the supervisor, and a fresh shell cleans up.
    bb_term() {
        log_mark="$(wc -l < "$D/log/module.log")"; _bp="$(bb_pid)"
        kill "$_bp"
        wait_for 15 eval '[ ! -d "/proc/$_bp" ]' && pass || fail "busybox supervisor: $1: SIGTERM stops it"
        new_log_has 'daemon: stopped' && pass || fail "busybox supervisor: $1: SIGTERM: daemon: stopped logged"
        ctl status | grep -q '"running":false' && pass || fail "busybox supervisor: $1: SIGTERM: no Unbound left behind"
        jump_absent && pass || fail "busybox supervisor: $1: SIGTERM: the redirect removed"
        [ ! -e "$D/run/daemon.pid" ] && pass || fail "busybox supervisor: $1: SIGTERM: its pid file removed"
        [ -d "/proc/$_bp" ] && kill -9 "$_bp" 2>/dev/null
        ctl stop >/dev/null
    }
    log_mark="$(wc -l < "$D/log/module.log")"
    bbctl daemon >/dev/null 2>&1 &
    wait_for 15 jump_present || fail "busybox supervisor: redirect up"
    bb_under "at boot"
    # Unbound's start and every look have had children exit by now; then a
    # wake, as ctl.sh does after a change.
    wake; sleep 2
    bb_idle "after its start"
    # What versions before this one sent to wake it: ignored, not its end.
    kill -USR1 "$(bb_pid)"; sleep 1
    [ -d "/proc/$(bb_pid)" ] && pass || fail "busybox supervisor: SIGUSR1 ignored"
    bb_idle "after a SIGUSR1"
    ctl redirect off >/dev/null
    wait_for 10 jump_absent && pass || fail "busybox supervisor: woken at once (redirect off)"
    ctl redirect on >/dev/null
    wait_for 10 jump_present && pass || fail "busybox supervisor: woken at once (redirect on)"
    # Unbound's end ends its sleep.
    log_mark="$(wc -l < "$D/log/module.log")"
    kill -9 "$(cat "$STUB_STATE/unbound.pid")"
    wait_for 10 new_log_has "unbound: running" && pass || fail "busybox supervisor: Unbound's end noticed at once"
    bb_idle "after Unbound's restart"
    bb_term "started at boot"

    # A hot install after the old supervisor was killed with kill -9: the new
    # one runs alone, idle and awake, and what the old one held is let go.
    bbctl daemon >/dev/null 2>&1 &
    wait_for 15 jump_present || fail "busybox supervisor: kill -9: setup: redirect up"
    _old="$(bb_pid)"
    wait_for 5 eval '[ -s "$D/run/daemon.sleep" ]'      # between passes
    _oldsl="$(cat "$D/run/daemon.sleep")"
    kill -9 "$_old"; wait_for 5 eval '[ ! -d "/proc/$_old" ]'
    # Its sleep (a fork, with its command line) would end within a poll, 30 s
    # here. Its Unbound's keeper must end with that Unbound, which the
    # takeover stops: the count of supervisors below checks that.
    kill "$_oldsl" 2>/dev/null
    mkdir "$D/run/update.lock" && echo "$_old" > "$D/run/update.lock/pid"     # held when killed
    printf ' /192.168.1.1 ' > "$STUB_STATE/dns-servers"      # on Wi-Fi with a DNS server
    log_mark="$(wc -l < "$D/log/module.log")"
    bbctl takeover >/dev/null 2>&1
    wait_for 15 eval '[ -n "$(bb_pid)" ] && [ "$(bb_pid)" != "$_old" ] && [ -d "/proc/$(bb_pid)" ]' && pass \
        || fail "busybox supervisor: kill -9: a new one took over"
    wait_for 10 jump_present && pass || fail "busybox supervisor: kill -9: redirect on"
    bb_under "after a hot install"
    _ns="$(supervisors)"
    [ "$_ns" = 1 ] && pass || {
        fail "busybox supervisor: kill -9: one supervisor ($_ns)"
        ps -eo pid,ppid,stat,etime,args | grep "[c]tl\.sh daemon" >&2
    }
    wait_for 10 new_log_has 'local names: asking 192\.168\.1\.1 ' && pass \
        || fail "busybox supervisor: kill -9: local names"
    bb_idle "after the takeover"
    _t0="$(date +%s)"
    ctl rebuild >/dev/null 2>&1 && [ $(( $(date +%s) - _t0 )) -lt 10 ] && pass \
        || fail "busybox supervisor: kill -9: the old one's lock does not block"
    # A switch to mobile data (its addresses change), seen by the next pass.
    log_mark="$(wc -l < "$D/log/module.log")"
    cp "$TMP/fib_trie" "$TMP/fib_trie.bb"
    sed 's/192\.168\.1\.23$/192.168.1.99/' "$TMP/fib_trie.bb" > "$TMP/fib_trie.new" && mv -f "$TMP/fib_trie.new" "$TMP/fib_trie"
    echo CELLULAR > "$STUB_STATE/transport"; wake
    wait_for 10 new_log_has 'local names: off (mobile data)' && pass \
        || fail "busybox supervisor: kill -9: local names after a switch to mobile data"
    bb_term "after a takeover"
    mv -f "$TMP/fib_trie.bb" "$TMP/fib_trie"; rm -f "$STUB_STATE/transport" "$STUB_STATE/dns-servers"
else
    echo "note: no busybox; the supervisor is not run by busybox ash here"
fi

# --- daemon: kernel without the string match -------------------------------------
touch "$STUB_STATE/iptables.nostring" "$STUB_STATE/ip6tables.nostring"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present && pass || fail "redirect works without string match"
assert_not_contains "no bypass rule without string match" "ipv4only" "$(nat iptables UNBOUND_DNS)"
assert_contains "status reports missing bypass" '"nat64_bypass_v6":"unsupported"' "$(ctl status)"
ctl stop >/dev/null
rm -f "$STUB_STATE/iptables.nostring" "$STUB_STATE/ip6tables.nostring"

# --- settings: validation (nothing written on bad input) ----------------------------
json="$(ctl settings)"
assert_json "settings json" "$json"
assert_contains "default resolver" '"RESOLVER":"recursive"' "$json"
assert_contains "server name sent by default" '"HIDE_SNI":"0"' "$json"
assert_contains "anchor keys listed" '"id":20326' "$json"
before_settings="$(cat "$D/settings.conf")"
for bad in "RESOLVER=mullvad" "CACHE_SIZE=huge" "THREADS=9" "THREADS=1;id" "CACHE_MIN_TTL=-1" \
           "LOG_LEVEL=" "NOPE=1" "DNSSEC=yes" "RESOLVER=custom" "FORWARDERS=1.2.3.4" \
           "FORWARDERS=1.2.3.4#a b" 'FORWARDERS=$(id)#x.com' "FORWARDERS=1.2.3.4#x.com;reboot" \
           "FORWARDERS=256.1.1.1#dns.example" "FORWARDERS=1.1.1.01#dns.example" \
           "FORWARDERS=1.1.1.1@0#dns.example" "FORWARDERS=1.1.1.1@65536#dns.example" \
           "PREFETCH"; do
    assert_fails "reject setting: $bad" ctl settings-apply "$bad"
done
assert_fails "min ttl above max rejected" ctl settings-apply CACHE_MIN_TTL=600 CACHE_MAX_TTL=300
assert_fails "one bad value rejects all" ctl settings-apply CACHE_SIZE=large THREADS=99
assert_eq "settings untouched by bad input" "$before_settings" "$(cat "$D/settings.conf")"
[ -f "$D/forwarders.list" ] && fail "no forwarders written on bad input" || pass

# --- settings: rendering without a running Unbound (installer path) ------------------
assert_contains "apply without daemon only saves" '"applied":false' "$(ctl settings-apply RESOLVER=quad9)"
opts="$(cat "$D/options.conf")"
assert_contains "quad9 forward zone" 'forward-tls-upstream: yes' "$opts"
assert_contains "quad9 server" 'forward-addr: 9.9.9.9@853#dns.quad9.net' "$opts"
assert_contains "quad9 ipv6 server" 'forward-addr: 2620:fe::fe@853#dns.quad9.net' "$opts"
assert_contains "ca bundle in chroot" "tls-cert-bundle: \"$D/ca.pem\"" "$opts"
[ -s "$D/ca.pem" ] && pass || fail "ca.pem installed"
assert_contains "status shows resolver" '"resolver":"quad9"' "$(ctl status)"
assert_not_contains "server name sent by default" 'tls-use-sni' "$opts"
assert_contains "hide server name: saved" '"applied":false' "$(ctl settings-apply HIDE_SNI=1)"
assert_contains "hide server name: not sent" 'tls-use-sni: no' "$(cat "$D/options.conf")"
assert_contains "hide server name: the certificate is still checked" 'forward-addr: 9.9.9.9@853#dns.quad9.net' "$(cat "$D/options.conf")"
ctl settings-apply RESOLVER=recursive >/dev/null
assert_not_contains "hide server name: nothing to hide when recursive" 'tls-use-sni' "$(cat "$D/options.conf")"
ctl settings-apply RESOLVER=quad9 HIDE_SNI=0 >/dev/null
assert_not_contains "hide server name off: sent again" 'tls-use-sni' "$(cat "$D/options.conf")"
assert_fails "hide server name: only 0 or 1" ctl settings-apply HIDE_SNI=yes
ctl settings-apply RESOLVER=controld >/dev/null
assert_contains "controld server" 'forward-addr: 76.76.2.0@853#p0.freedns.controld.com' "$(cat "$D/options.conf")"
ctl settings-apply RESOLVER=cloudflare >/dev/null
assert_contains "cloudflare server" 'forward-addr: 1.1.1.1@853#cloudflare-dns.com' "$(cat "$D/options.conf")"
assert_contains "server: highest port, one-letter name" '"ok":true' \
    "$(ctl settings-apply "RESOLVER=custom" "FORWARDERS=192.0.2.255@65535#a")"
ctl settings-apply "RESOLVER=custom" "FORWARDERS=192.0.2.1#dns.example,2001:db8::1@8853#dns.example" >/dev/null
assert_eq "custom servers stored" "192.0.2.1#dns.example
2001:db8::1@8853#dns.example" "$(cat "$D/forwarders.list")"
assert_contains "custom server rendered" 'forward-addr: 2001:db8::1@8853#dns.example' "$(cat "$D/options.conf")"
ctl settings-apply RESOLVER=recursive >/dev/null
assert_not_contains "recursive has no forward zone" 'forward-zone' "$(cat "$D/options.conf")"

ctl settings-apply CACHE_SIZE=large THREADS=3 DNSSEC=0 REBIND_PROTECT=1 QNAME_MIN=0 LOG_LEVEL=2 \
    CACHE_MIN_TTL=60 CACHE_MAX_TTL=3600 PREFETCH=0 SERVE_EXPIRED=0 UPSTREAM_IPV6=0 >/dev/null
opts="$(cat "$D/options.conf")"
for want in "msg-cache-size: 32m" "rrset-cache-size: 64m" "num-threads: 3" "msg-cache-slabs: 4" \
            'module-config: "iterator"' "private-address: 192.168.0.0/16" "qname-minimisation: no" \
            "verbosity: 2" "cache-min-ttl: 60" "cache-max-ttl: 3600" "prefetch: no" "serve-expired: no" \
            "private-address: 127.0.0.0/8" "private-address: 0.0.0.0/8" \
            "private-address: ::1/128" "private-address: ::/128"; do
    assert_contains "renders $want" "$want" "$opts"
done
# IPv6 to DNS servers off: Unbound still listens on ::1, where the phone's
# IPv6 DNS is redirected, and sends from IPv4 only.
rt="$(cat "$D/runtime.conf")"
assert_contains "ipv6 upstream off: still listens on ::1" "interface: ::1@5335" "$rt"
assert_contains "ipv6 upstream off: do-ip6 for ::1" "do-ip6: yes" "$rt"
assert_contains "ipv6 upstream off: sends from IPv4 only" "outgoing-interface: 0.0.0.0" "$rt"
: > "$TMP/if_inet6"; ctl setup
rt="$(cat "$D/runtime.conf")"
assert_contains "ipv6 upstream off, no ::1: no IPv6" "do-ip6: no" "$rt"
assert_not_contains "ipv6 upstream off, no ::1: no outgoing-interface" "outgoing-interface" "$rt"
printf '00000000000000000000000000000001 01 80 10 80       lo\n' > "$TMP/if_inet6"; ctl setup
ctl settings-apply DNSSEC=1 DNSSEC_PERMISSIVE=1 >/dev/null
assert_contains "permissive dnssec" "val-permissive-mode: yes" "$(cat "$D/options.conf")"
ctl block-add null-answer.example >/dev/null
ctl settings-apply BLOCK_ANSWER=null >/dev/null
assert_contains "block answer 0.0.0.0" '"null-answer.example." always_null' "$(cat "$D/blocklist.conf")"
ctl block-remove null-answer.example >/dev/null
ctl settings-reset >/dev/null
assert_eq "reset restores defaults" "$(ctl settings | grep -o '"settings":{[^}]*}' | sed 's/"settings"//')" \
    "$(ctl settings | grep -o '"defaults":{[^}]*}' | sed 's/"defaults"//')"
[ -f "$D/forwarders.list" ] && fail "reset removes custom servers" || pass
assert_contains "reset rebuilds nxdomain blocks" "always_nxdomain" "$(cat "$D/blocklist.conf")"

# Settings are written one at a time (the settings lock): a write waits while
# another holds the lock, so two at once cannot lose either change.
lock_holder settings
ctl set refresh_hours 6 >/dev/null 2>&1 & _sw1=$!
ctl redirect off >/dev/null 2>&1 & _sw2=$!
sleep 2
_s="$(cat "$D/settings.conf" 2>/dev/null)"
assert_not_contains "settings lock: a setting not written while it is held" "REFRESH_HOURS=6" "$_s"
assert_not_contains "settings lock: the redirect not written while it is held" "REDIRECT=0" "$_s"
release_holder settings
wait "$_sw1" "$_sw2"
_s="$(cat "$D/settings.conf" 2>/dev/null)"
assert_contains "settings lock: the setting written once it is free" "REFRESH_HOURS=6" "$_s"
assert_contains "settings lock: the redirect written once it is free" "REDIRECT=0" "$_s"
ctl set refresh_hours 12 >/dev/null; ctl redirect on >/dev/null

# The lock itself. One still being taken (made, its pid not written yet) is
# not broken; one whose holder died before writing its pid is, once it has
# had no pid for 10 s. Takers that all find a dead holder's lock at once get
# it one at a time (each waits up to 60 s, so none goes ahead without it).
printf '. "$UNBOUND_MODDIR/lib/common.sh"\nlock "$1" && echo got || echo busy\n' > "$TMP/lock1.sh"
mkdir "$D/run/fresh.lock"
assert_eq "lock: one being taken (no pid yet) is not broken" "busy" "$(sh "$TMP/lock1.sh" fresh ctl.sh)"
[ -d "$D/run/fresh.lock" ] && [ ! -e "$D/run/fresh.lock/pid" ] && pass || fail "lock: one being taken is left as it is"
touch -d "@$(( $(date +%s) - 20 ))" "$D/run/fresh.lock"
assert_eq "lock: one with no pid for 10 s is taken" "got" "$(sh "$TMP/lock1.sh" fresh ctl.sh)"
rm -rf "$D/run/fresh.lock"
# Each taker notes the pid in the lock as it gets it and as it lets go:
# printed when two held it at once.
printf '%s\n' '. "$UNBOUND_MODDIR/lib/common.sh"' 'lock_wait "$1" 60 || exit 1' \
    'echo "in $$ holder=$(cat "$RUN/$1.lock/pid" 2>/dev/null)" >> "$2"; sleep 0.1' \
    'echo "out $$ holder=$(cat "$RUN/$1.lock/pid" 2>/dev/null)" >> "$2"' 'unlock "$1"' > "$TMP/lockone.sh"
sh -c ':' & _dead=$!; wait "$_dead"
# lock_stress WHAT: eight takers at once after a dead holder, three times.
lock_stress() {
    _both=0; _miss=0; _died=0; _r=0; _bad=""
    while [ "$_r" -lt 3 ]; do
        mkdir -p "$D/run/stress.lock"; echo "$_dead" > "$D/run/stress.lock/pid"; : > "$TMP/lock.trace"
        _k=0; _ws=""
        while [ "$_k" -lt 8 ]; do
            sh "$TMP/lockone.sh" stress "$TMP/lock.trace" ctl.sh 2>/dev/null & _ws="$_ws $!"; _k=$((_k + 1))
        done
        _st=""
        for _w in $_ws; do wait "$_w"; _e=$?; _st="$_st $_w:$_e"; [ "$_e" = 0 ] || _died=$((_died + 1)); done
        if awk '/^in/ { n++; if (n > 1) o = 1 } /^out/ { n-- } END { exit !o }' "$TMP/lock.trace"; then
            _both=$((_both + 1))
            [ -n "$_bad" ] || _bad="exits:$_st
$(cat "$TMP/lock.trace")"
        fi
        [ "$(grep -c '^in' "$TMP/lock.trace")" = 8 ] || _miss=$((_miss + 1))
        _r=$((_r + 1))
    done
    assert_eq "lock: eight takers at once after a dead holder ($1): runs where two held it" 0 "$_both"
    [ -z "$_bad" ] || printf '%s\n' "$_bad" | sed 's/^/    lock | /' >&2
    assert_eq "lock: eight takers at once ($1): runs where one never got it" 0 "$_miss"
    assert_eq "lock: eight takers at once ($1): takers that did not finish" 0 "$_died"
    [ ! -e "$D/run/stress.lock" ] && [ ! -e "$D/run/stress.lock.break" ] && pass || fail "lock: eight takers leave no lock ($1)"
}
lock_stress "this system's mkdir"
# The same with a mkdir that, like the uutils mkdir before 0.11 (Ubuntu
# 26.04), refuses a folder that is there but says it made one that another
# made at the same moment: the lock must not rest on mkdir failing.
mkdir -p "$TMP/racymkdir"
printf '#!/bin/sh\n[ "$1" = -p ] && exec %s "$@"\neval "_d=\\${$#}"\n[ -e "$_d" ] && { echo "mkdir: $_d: File exists" >&2; exit 1; }\n%s "$@" 2>/dev/null || [ -d "$_d" ]\n' \
    "$(command -v mkdir)" "$(command -v mkdir)" > "$TMP/racymkdir/mkdir"
chmod 755 "$TMP/racymkdir/mkdir"
_path="$PATH"; PATH="$TMP/racymkdir:$PATH"
lock_stress "a mkdir that says it made a folder another made"
PATH="$_path"

# --- settings: applied to a running Unbound, rolled back when it fails ------------
echo 'cache-max-ttl: 999' > "$STUB_STATE/fail-if"
_sn="$(snapshots)"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
# Its first statistics snapshot (the fake's read-then-zero is not atomic,
# so one beside a settings change's could count twice): after it.
wait_for 10 sh -c "[ \$(grep -c '^unbound-control stats\$' '$STUB_STATE/calls.log') -gt $_sn ]" \
    || fail "settings: first statistics snapshot"
reloads() { calls_after "$_m" | grep '^unbound-control \(reload\|reload_keep_cache\|stop\)$'; }
# A settings change reloads Unbound, keeping its cache, counters and redirect.
_ub="$(cat "$STUB_STATE/unbound.pid")"; echo 7 > "$STUB_STATE/ub.cached"; echo 5 > "$STUB_STATE/ub.queries"
_q0="$(queries_now)"; log_mark="$(wc -l < "$D/log/module.log")"; _m="$(calls_mark)"
assert_contains "settings reload: applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
[ ! -f "$D/run/cache.max" ] && pass || fail "settings reload: the cache's limit is read again"   # before any status call
assert_eq "settings reload: keeps the cache" "unbound-control reload_keep_cache" "$(reloads)"
assert_eq "settings reload: same Unbound" "$_ub" "$(cat "$STUB_STATE/unbound.pid")"
assert_eq "settings reload: cached answers kept" 7 "$(cat "$STUB_STATE/ub.cached")"
assert_eq "settings reload: counters kept" "$_q0" "$(queries_now)"
new_log_has "redirect: removed" && fail "settings reload: the redirect stays on" || pass
# Rebind protection turned on (with another setting): a plain reload.
_m="$(calls_mark)"; ctl settings-apply REBIND_PROTECT=1 PREFETCH=1 >/dev/null
assert_eq "rebind on: a plain reload" "unbound-control reload" "$(reloads)"
assert_eq "rebind on: cache emptied" 0 "$(cat "$STUB_STATE/ub.cached")"
_m="$(calls_mark)"; ctl settings-apply REBIND_PROTECT=0 >/dev/null
assert_eq "rebind off: keeps the cache" "unbound-control reload_keep_cache" "$(reloads)"
# A new block answer: the blocklist just loaded is the last good one.
ctl settings-apply BLOCK_ANSWER=null >/dev/null
assert_eq "block answer: last good blocklist" "$(stat -c %i "$D/blocklist.conf")" "$(stat -c %i "$D/run/blocklist.good")"
ctl settings-apply BLOCK_ANSWER=nxdomain >/dev/null
# Unbound dies during the reload without a word: rolled back.
touch "$STUB_STATE/reload-dies"
out="$(ctl settings-apply PREFETCH=0)"
assert_contains "died in the reload: not applied" '"ok":false' "$out"
assert_not_contains "died in the reload: rolled back" "PREFETCH=0" "$(cat "$D/settings.conf")"
wait_for 10 jump_present && pass || fail "died in the reload: Unbound and the redirect back"
# Unbound still starting: restarted with the new settings, as before.
echo 3 > "$STUB_STATE/start-delay"; kill "$(cat "$STUB_STATE/unbound.pid")"; sleep 1
_m="$(calls_mark)"
assert_contains "still starting: applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
calls_after "$_m" | grep -q '^unbound-control reload' && fail "still starting: no reload" || pass
rm -f "$STUB_STATE/start-delay"; ctl settings-apply PREFETCH=1 >/dev/null
# New listening addresses (::1 gone from loopback): a restart.
: > "$TMP/if_inet6"; _ub="$(cat "$STUB_STATE/unbound.pid")"; _m="$(calls_mark)"
assert_contains "new addresses: applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
calls_after "$_m" | grep -q '^unbound-control reload' && fail "new addresses: no reload" || pass
[ "$(cat "$STUB_STATE/unbound.pid")" != "$_ub" ] && pass || fail "new addresses: Unbound restarted"
printf '00000000000000000000000000000001 01 80 10 80       lo\n' > "$TMP/if_inet6"
ctl settings-apply PREFETCH=1 >/dev/null
# IPv6 to DNS servers off or on: only a start takes where Unbound sends
# from. A restart, listening on ::1 either way.
for _v in 0 1; do
    _ub="$(cat "$STUB_STATE/unbound.pid")"; _m="$(calls_mark)"
    assert_contains "ipv6 upstream $_v: applied" '"applied":true' "$(ctl settings-apply UPSTREAM_IPV6=$_v)"
    calls_after "$_m" | grep -q '^unbound-control reload' && fail "ipv6 upstream $_v: no reload" || pass
    [ "$(cat "$STUB_STATE/unbound.pid")" != "$_ub" ] && pass || fail "ipv6 upstream $_v: Unbound restarted"
    assert_contains "ipv6 upstream $_v: listens on ::1" "interface: ::1@5335" "$(cat "$D/runtime.conf")"
done
assert_not_contains "ipv6 upstream on: sends from IPv6 too" "outgoing-interface" "$(cat "$D/runtime.conf")"
# A list update under way (it reloads Unbound itself): a restart, which its
# reload takes for "stopped on purpose", as before.
sh -c 'mkdir -p "$1/run/update.lock"; echo $$ > "$1/run/update.lock/pid"; sleep 30; :' ctl.sh "$D" & _holder=$!
for _i in 1 2 3 4 5; do [ -f "$D/run/update.lock/pid" ] && break; sleep 1; done
_m="$(calls_mark)"
assert_contains "list update under way: applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
calls_after "$_m" | grep -q '^unbound-control reload' && fail "list update under way: no reload" || pass
kill "$_holder" 2>/dev/null; wait "$_holder" 2>/dev/null; rm -rf "$D/run/update.lock"
_m="$(calls_mark)"; ctl settings-apply PREFETCH=1 >/dev/null
assert_eq "update lock released after a settings reload" "unbound-control reload_keep_cache" "$(reloads)"
[ ! -e "$D/run/update.lock" ] && pass || fail "settings reload leaves no update lock"
# A new block answer while a list update runs (the blocklist is rebuilt
# under the same lock): given up after UNBOUND_UPDATE_WAIT seconds, with the
# previous settings kept and Unbound untouched.
sh -c 'mkdir -p "$1/run/update.lock"; echo $$ > "$1/run/update.lock/pid"; sleep 30; :' ctl.sh "$D" & _holder=$!
for _i in 1 2 3 4 5; do [ -f "$D/run/update.lock/pid" ] && break; sleep 1; done
_ub="$(cat "$STUB_STATE/unbound.pid")"; _bc="$(cat "$D/blocklist.conf")"
out="$(export UNBOUND_UPDATE_WAIT=2; ctl settings-apply BLOCK_ANSWER=null 2>&1)"
kill "$_holder" 2>/dev/null; wait "$_holder" 2>/dev/null; rm -rf "$D/run/update.lock"
assert_contains "block answer during a list update: not applied" '"ok":false' "$out"
assert_contains "block answer during a list update: says why" "list update" "$out"
assert_not_contains "block answer during a list update: setting kept" "BLOCK_ANSWER=null" "$(cat "$D/settings.conf")"
assert_eq "block answer during a list update: blocklist kept" "$_bc" "$(cat "$D/blocklist.conf")"
assert_eq "block answer during a list update: same Unbound" "$_ub" "$(cat "$STUB_STATE/unbound.pid")"
[ ! -e "$D/run/backup" ] && pass || fail "block answer during a list update: no backup left"
[ ! -e "$D/run/apply.lock" ] && pass || fail "block answer during a list update: no apply lock left"
# custom.conf replaced by hand, root-only: a reload reads it as the Unbound
# user, so it is made readable to it again, as at a start.
chmod 0600 "$D/custom.conf"
assert_contains "root-only custom.conf: applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
assert_eq "custom.conf readable by Unbound again" "640 3003" "$(stat -c '%a %g' "$D/custom.conf")"
assert_eq "settings reload: config files Unbound's to read" "640 3003 640 3003" \
    "$(stat -c '%a %g' "$D/unbound.conf" "$D/runtime.conf" | tr '\n' ' ' | sed 's/ $//')"
ctl settings-apply PREFETCH=1 >/dev/null
assert_contains "apply reaches unbound" '"applied":true' "$(ctl settings-apply CACHE_SIZE=small)"
out="$(ctl settings-apply CACHE_MAX_TTL=999)"
assert_contains "bad apply reported" '"ok":false' "$out"
assert_contains "bad apply shows unbound's error" "value out of range" "$out"
assert_not_contains "setting rolled back" "CACHE_MAX_TTL=999" "$(cat "$D/settings.conf")"
assert_contains "earlier setting kept" "CACHE_SIZE=small" "$(cat "$D/settings.conf")"
wait_for 10 jump_present && pass || fail "unbound and redirect back after rollback"
rm -f "$STUB_STATE/fail-if"

printf 'server:\n    # my addition\n' > "$TMP/custom.txt"
assert_contains "custom-set applies" '"applied":true' "$(ctl custom-set "$(base64 < "$TMP/custom.txt" | tr -d '\n')")"
assert_eq "custom-get returns it" "$(cat "$TMP/custom.txt")" "$(ctl custom-get)"
printf 'server:\n    BROKEN: yes\n' > "$TMP/broken.txt"
out="$(ctl custom-set "$(base64 < "$TMP/broken.txt" | tr -d '\n')")"
assert_contains "broken custom.conf rejected" '"ok":false' "$out"
assert_eq "custom.conf restored" "$(cat "$TMP/custom.txt")" "$(cat "$D/custom.conf")"
assert_fails "custom-set rejects bad encoding" ctl custom-set 'not base64!'

# custom.conf may not undo where Unbound runs: refused on save, with the
# options named; comments and quoted text do not count.
b64() { printf '%s' "$1" | base64 | tr -d '\n'; }
for bad in 'server:\n    username: ""\n' 'server: chroot: ""\n' 'server:\n    PIDFILE : "/data/x"\n' \
        'server:interface:0.0.0.0\n' 'include: "/data/adb/x.conf"\n' 'remote-control:\n    control-interface: 0.0.0.0\n'; do
    _txt="$(printf "$bad")"
    out="$(ctl custom-set "$(b64 "$_txt")" 2>&1)"
    assert_contains "refused: $(printf '%s' "$_txt" | tr '\n' ' ')" "may not set" "$out"
done
assert_contains "refusal names the options" "may not set username, chroot:" \
    "$(ctl custom-set "$(b64 'server:
    username: ""
    chroot: ""')" 2>&1)"
assert_eq "custom.conf unchanged after refusals" "$(cat "$TMP/custom.txt")" "$(cat "$D/custom.conf")"
# One custom-set waiting for its turn, another refused meanwhile: each keeps
# its own text, so the waiting one installs what it checked.
lock_holder apply
printf 'server:\n    # waited for its turn\n' > "$TMP/custom-wait.txt"
ctl custom-set "$(base64 < "$TMP/custom-wait.txt" | tr -d '\n')" > "$TMP/cs.out" 2>&1 & _cs=$!
wait_for 5 sh -c "ls '$D'/run/custom.new* >/dev/null 2>&1" || fail "custom-set waiting: staged"
ctl custom-set "$(b64 'server:
    username: ""')" >/dev/null 2>&1 && fail "custom-set meanwhile: refused" || pass
release_holder apply; wait "$_cs"
assert_eq "custom-set waiting: its own text installed" "$(cat "$TMP/custom-wait.txt")" "$(cat "$D/custom.conf")"
ls "$D"/run/custom.new* >/dev/null 2>&1 && fail "custom-set: nothing staged left" || pass
# A quoted heredoc keeps the text exactly as written.
cat > "$TMP/custom-ok.txt" <<'EOF'
# username: "" here is only a comment
server:
    local-data: "x.example. TXT 'include: y'"
    local-data: 'y.example. TXT "chroot: z"'
    private-address: 10.0.0.0/8   # pidfile: in a comment
EOF
assert_contains "comments and quoted text are fine" '"applied":true' \
    "$(ctl custom-set "$(base64 < "$TMP/custom-ok.txt" | tr -d '\n')")"
assert_eq "all of it saved, all five lines checked" "$(cat "$TMP/custom-ok.txt")" "$(cat "$D/custom.conf")"
# The module's own settings come after custom.conf in unbound.conf.
assert_eq "custom.conf read before where Unbound runs" \
    'include: "/data/adb/unbound/custom.conf"' \
    "$(grep -n 'custom.conf"$\|^    username: "inet"$' "$D/unbound.conf" | sort -n | head -n 1 | cut -d: -f2-)"
# Edited by hand to set one: not used at the next start, and status says so.
printf 'server:\n    username: ""\n' >> "$D/custom.conf"
ctl restart >/dev/null
custom_refused() { ctl status | grep -q '"custom_refused":"username"'; }
wait_for 15 custom_refused && pass || fail "hand-edited custom.conf refused: $(ctl status)"
assert_eq "hand-edited custom.conf left out" "" "$(grep '^include: .*custom\.conf"$' "$D/unbound.conf")"
assert_contains "refusal logged" "custom.conf: not used, it sets username" "$(cat "$D/log/module.log")"
wait_for 10 jump_present && pass || fail "Unbound runs without the refused custom.conf"
sed -i '/username: ""/d' "$D/custom.conf"
ctl restart >/dev/null
custom_used() { grep -q '^include: .*custom\.conf"$' "$D/unbound.conf" && ctl status | grep -q '"running":true,.*"custom_refused":""'; }
wait_for 15 custom_used && pass || fail "custom.conf used again once fixed"
wait_for 10 jump_present && pass || fail "redirect back after custom.conf fixed"
# Refused, then replaced through the WebUI: used at once, without a restart.
printf 'server:\n    username: ""\n' >> "$D/custom.conf"
ctl restart >/dev/null
wait_for 15 custom_refused || fail "refused again"
assert_contains "fixed custom.conf applied" '"applied":true' "$(ctl custom-set "$(base64 < "$TMP/custom-ok.txt" | tr -d '\n')")"
wait_for 5 custom_used && pass || fail "a fixed custom.conf is used after a reload"

# --- trust anchor -----------------------------------------------------------------------
assert_contains "anchor up to date" '"changed":false' "$(ctl anchor-update)"
touch "$STUB_STATE/anchor.fail"
assert_contains "anchor failure reported" "no address" "$(ctl anchor-update)"
rm -f "$STUB_STATE/anchor.fail"
echo 152 > "$STUB_STATE/anchor.exit"
assert_contains "anchor stopped by the CPU limit" "stopped: used too much CPU time" "$(ctl anchor-update)"
rm -f "$STUB_STATE/anchor.exit"
touch "$STUB_STATE/anchor.update"; _m="$(calls_mark)"
assert_contains "anchor updated" '"applied":true' "$(ctl anchor-update)"
calls_after "$_m" | grep -qx 'unbound-control reload_keep_cache' && pass || fail "anchor updated with a reload"
assert_contains "new anchor installed" "99999" "$(cat "$D/var/root.key")"
rm -f "$STUB_STATE/anchor.update"
# unbound-anchor runs unprivileged (nobody, inet group) in its own folder,
# reached through fd 3; root reads the result back with that user's rights.
assert_contains "unbound-anchor runs unprivileged" \
    "dropexec run 9999 9999 3003 $MOD/bin/unbound-anchor -v -a /proc/self/fd/3/anchor.key -C /proc/self/fd/3/anchor.conf" \
    "$(grep "^dropexec run" "$STUB_STATE/calls.log")"
assert_contains "new anchor read with that user's rights" "dropexec read 9999 9999 $D/run/anchor anchor.key" \
    "$(grep "^dropexec read" "$STUB_STATE/calls.log")"
[ ! -e "$D/run/anchor" ] && pass || fail "anchor work folder left behind"
assert_contains "work folder emptied as that user, not walked by root" "dropexec clear 9999 9999 $D/run/anchor" \
    "$(grep "^dropexec clear" "$STUB_STATE/calls.log")"
# A folder left by an earlier check, with a link swapped in: removed before
# the next check without following the link.
mkdir -p "$TMP/anchor-victim" "$D/run/anchor/sub"; echo keep > "$TMP/anchor-victim/file"
ln -s "$TMP/anchor-victim" "$D/run/anchor/sub/link"; ln -s "$TMP/anchor-victim" "$D/run/anchor/link"
assert_contains "check runs after a folder left behind" '"ok":true' "$(ctl anchor-update)"
assert_eq "links in the old folder not followed" "keep" "$(cat "$TMP/anchor-victim/file")"
[ ! -e "$D/run/anchor" ] && pass || fail "old anchor folder not removed"
# What it leaves is not trusted: a link instead of the anchor is refused.
echo "not an anchor" > "$STUB_STATE/anchor.victim"; touch "$STUB_STATE/anchor.link"
_before="$(cat "$D/var/root.key")"
assert_contains "linked anchor refused" "could not be read" "$(ctl anchor-update)"
assert_eq "installed anchor unchanged" "$_before" "$(cat "$D/var/root.key")"
assert_eq "link target untouched" "not an anchor" "$(cat "$STUB_STATE/anchor.victim")"
rm -f "$STUB_STATE/anchor.link" "$STUB_STATE/anchor.victim"
assert_contains "anchor reset" '"applied":true' "$(ctl anchor-reset)"
assert_eq "built-in anchor restored" "$(cat "$MOD/conf/root.key")" "$(cat "$D/var/root.key")"
# Once running, Unbound rewrites root.key in its own format: tab-separated
# fields and state comments. The status must read that too.
TAB="$(printf '\t')"
{
    echo "; autotrust trust anchor file"
    echo ";;id: . 1"
    echo ";;last_queried: 1795690000 ;;Wed Nov 26 10:00:00 2026"
    echo ";;last_success: 1795690000 ;;Wed Nov 26 10:00:00 2026"
    echo ";;query_failed: 0"
    echo ".${TAB}172800${TAB}IN${TAB}DNSKEY${TAB}257 3 8 AwEAAaz/tAm8 ;{id = 20326 (ksk), size = 2048b} ;;state=2 [  VALID  ] ;;count=0 ;;lastchange=1795600000 ;;Tue Nov 25 10:00:00 2026"
    echo ".${TAB}172800${TAB}IN${TAB}DNSKEY${TAB}257 3 8 AwEAAa96jeuk ;{id = 38696 (ksk), size = 2048b} ;;state=1 [ ADDPEND ] ;;count=2 ;;lastchange=1795600000 ;;Tue Nov 25 10:00:00 2026"
} > "$D/var/root.key"
json="$(ctl settings)"
assert_json "settings json with autotrust file" "$json"
assert_contains "autotrust key 20326 read" '{"id":20326,"state":"VALID"}' "$json"
assert_contains "autotrust key 38696 read" '{"id":38696,"state":"ADDPEND"}' "$json"
assert_contains "autotrust last success read" '"last_success":1795690000' "$json"
cp "$MOD/conf/root.key" "$D/var/root.key"
ctl stop >/dev/null
ctl settings-reset >/dev/null

# --- root never follows what the Unbound user leaves in var/ ----------------------
# A compromised Unbound owns var/ and could plant links there. Nothing root
# does may write, chown or read through them.
victim="$TMP/victim"; mkdir -p "$victim/dir"
echo precious > "$victim/file"; chmod 0600 "$victim/file"
victim_intact() {
    [ "$(cat "$victim/file")" = precious ] && [ "$(stat -c '%u:%g %a' "$victim/file")" = "0:0 600" ] \
        && [ -z "$(ls -A "$victim/dir")" ]
}
plant() {
    rm -rf "$D/var/root.key"
    ln -s "$victim/file" "$D/var/root.key"
    for n in module.log unbound.log unbound.stderr; do rm -f "$D/var/$n"; ln -s "$victim/file" "$D/var/$n"; done
    rm -f "$D/var/unbound.log.1" "$D/var/module.log.1"
    ln -s "$victim/dir" "$D/var/unbound.log.1"; ln -s "$victim/dir" "$D/var/module.log.1"
}
plain_root_key() { [ -f "$D/var/root.key" ] && [ ! -L "$D/var/root.key" ]; }
# root.key turned into a folder holding links: emptied as the Unbound user
# (never walked by root), then replaced by the anchor.
rm -rf "$D/var/root.key"; mkdir -p "$D/var/root.key/sub"
ln -s "$victim/dir" "$D/var/root.key/sub/link"; ln -s "$victim/file" "$D/var/root.key/file"
assert_contains "anchor reset over a planted folder" '"ok":true' "$(ctl anchor-reset)"
victim_intact && pass || fail "anchor reset followed a link in a planted folder"
plain_root_key && pass || fail "planted folder not replaced by root.key"
assert_contains "planted folder emptied as the Unbound user" "dropexec clear 3003 3003 $D/var/root.key" \
    "$(grep "^dropexec clear" "$STUB_STATE/calls.log")"
plant
ctl setup
victim_intact && pass || fail "setup left the planted links alone"
plain_root_key && pass || fail "setup replaced the planted root.key"
assert_eq "built-in anchor after a planted link" "$(cat "$MOD/conf/root.key")" "$(cat "$D/var/root.key")"
[ ! -e "$D/var/module.log" ] && [ ! -L "$D/var/unbound.stderr" ] && pass || fail "old log names removed from var/"
assert_eq "root.key owned by the Unbound user" "3003:3003" "$(stat -c '%u:%g' "$D/var/root.key")"
plant
assert_contains "anchor reset with a planted link" '"ok":true' "$(ctl anchor-reset)"
victim_intact && pass || fail "anchor reset did not follow the link"
plain_root_key && pass || fail "anchor reset replaced the link"
# anchor-update needs a running Unbound (planted after its start, which
# would replace them); with a newer anchor to install, both its read of the
# old anchor and its write of the new one meet the links.
ctl start >/dev/null; wait_for 10 jump_present || fail "anchor update with a planted link: Unbound running"
plant
touch "$STUB_STATE/anchor.update"
assert_contains "anchor update with a planted link" '"applied":true' "$(ctl anchor-update)"
rm -f "$STUB_STATE/anchor.update"
victim_intact && pass || fail "anchor update did not read or write through the link"
assert_eq "anchor update: unbound-anchor given the built-in anchor, not the link's target" \
    "$(cat "$MOD/conf/root.key")" "$(cat "$STUB_STATE/anchor.given")"
ctl stop >/dev/null
plant
ctl settings-apply CACHE_SIZE=small >/dev/null
victim_intact && pass || fail "settings apply (backup) did not follow the link"
echo BROKEN >> "$D/custom.conf"
plant
ctl settings-apply CACHE_SIZE=large >/dev/null
sed -i '/^BROKEN$/d' "$D/custom.conf"
victim_intact && pass || fail "rollback did not follow the link"
# A folder or a pipe in place of root.key is replaced too, and never blocks.
rm -rf "$D/var/root.key"; mkdir "$D/var/root.key"; ln -s "$victim/file" "$D/var/root.key/x"
ctl setup
plain_root_key && pass || fail "folder in place of root.key replaced"
victim_intact && pass || fail "folder contents not followed"
rm -f "$D/var/root.key"; mkfifo "$D/var/root.key"
json="$(timeout 10 sh "$MOD/ctl.sh" settings)"
assert_contains "settings readable with a pipe as root.key" '"keys":[]' "$json"
ctl setup
plain_root_key && pass || fail "pipe in place of root.key replaced"
ctl stop >/dev/null
ctl settings-reset >/dev/null

# --- the cache kept across restarts -----------------------------------------------------
# The fake unbound-control dumps $STUB_STATE/ub.cached answers, answer I
# with 300 x I seconds left, and loads a dump by counting its answers.
cache_up() {    # a supervisor started, its Unbound answering, the redirect on
    log_mark="$(wc -l < "$D/log/module.log")"
    sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
    { wait_for 10 new_log_has "unbound: running" && wait_for 10 jump_present; } || fail "cache: up"
}
restart_wait() {    # a Restart, back once the new Unbound has loaded
    log_mark="$(wc -l < "$D/log/module.log")"
    ctl restart >/dev/null
    { wait_for 10 new_log_has "unbound: running" && wait_for 10 jump_present; } || fail "cache: restarted"
}
# aged_start AGE: stop (which saves), date the save AGE seconds back, start.
# The time in its first line counts, not the file's own (now, after sed):
# a file copied back from a backup is as old as its save.
aged_start() {
    ctl stop >/dev/null
    sed -i "1s/ saved [0-9]*\$/ saved $(( $(date +%s) - $1 ))/" "$D/run/cache.dump"
    cache_up
}
# loaded_in A B: how many loaded answers have a TTL from A to B.
loaded_in() { awk -v a="$1" -v b="$2" '/^msg /{ if ($7 >= a && $7 <= b) n++ } END { print n + 0 }' "$STUB_STATE/loaded"; }
cache_up
# A Restart keeps the cache: saved before the stop, loaded after the start.
echo 4 > "$STUB_STATE/ub.cached"
restart_wait
assert_eq "restart: cache kept" 4 "$(cat "$STUB_STATE/ub.cached")"
assert_eq "restart: saved file root's, 0600" "600 0" "$(stat -c '%a %u' "$D/run/cache.dump" 2>/dev/null)"
head -n 1 "$D/run/cache.dump" | grep -q '^# unbound [^ ]* saved [0-9][0-9]*$' && pass || fail "restart: the save's time in the file"
new_log_has "cache: 4 answers kept from 0 minutes ago" && pass || fail "restart: load logged"
# Ten minutes old: TTLs 600 lower (a start takes a second or two); 300 and 600 are gone.
echo 4 > "$STUB_STATE/ub.cached"; aged_start 600
assert_eq "10 minutes old: two kept" 2 "$(cat "$STUB_STATE/ub.cached")"
assert_eq "10 minutes old: aged" "1 1" "$(loaded_in 290 300) $(loaded_in 590 600)"
# A day old: nothing left to keep; Unbound runs as usual.
echo 4 > "$STUB_STATE/ub.cached"; aged_start 86400
assert_eq "a day old: nothing kept" 0 "$(cat "$STUB_STATE/ub.cached")"
new_log_has "cache: 0 answers kept from 1440 minutes ago" && pass || fail "a day old: logged"
# Saved "in the future" (the clock went back): not used, deleted.
echo 4 > "$STUB_STATE/ub.cached"; aged_start -3600
assert_eq "from the future: not loaded" 0 "$(cat "$STUB_STATE/ub.cached")"
[ ! -e "$D/run/cache.dump" ] && pass || fail "from the future: deleted"
new_log_has "cache: saved in the future (clock changed); not used" && pass || fail "from the future: logged"
# A saved cache Unbound refuses: deleted.
echo 4 > "$STUB_STATE/ub.cached"; touch "$STUB_STATE/load-refuses"
restart_wait
[ ! -e "$D/run/cache.dump" ] && pass || fail "refused: deleted"
new_log_has "cache: Unbound refused the saved cache; deleted it" && pass || fail "refused: logged"
rm -f "$STUB_STATE/load-refuses"
# A dump cut short (Unbound gone mid-way) never replaces a good file.
echo 3 > "$STUB_STATE/ub.cached"; restart_wait
cp "$D/run/cache.dump" "$TMP/cache.keep"; echo 5 > "$STUB_STATE/ub.cached"; touch "$STUB_STATE/dump-cut"
grep -q '^msg ' "$TMP/cache.keep" && pass || fail "cut-short dump: a saved cache to keep"
restart_wait
cmp -s "$TMP/cache.keep" "$D/run/cache.dump" && pass || fail "cut-short dump: the good file kept"
ls "$D"/run/cache.dump.tmp.* >/dev/null 2>&1 && fail "cut-short dump: nothing left over" || pass
rm -f "$STUB_STATE/dump-cut"
# Still starting (not answering): nothing to save, the file stays.
cp "$D/run/cache.dump" "$TMP/cache.keep"
grep -q '^msg ' "$TMP/cache.keep" && pass || fail "still starting: a saved cache to keep"
echo 10 > "$STUB_STATE/start-delay"; kill "$(cat "$STUB_STATE/unbound.pid")"; sleep 1
ctl restart >/dev/null
cmp -s "$TMP/cache.keep" "$D/run/cache.dump" && pass || fail "still starting: the file stays"
rm -f "$STUB_STATE/start-delay"
wait_for 20 jump_present || fail "still starting: back"
# An Unbound whose start has not loaded the saved cache (run/cache.loaded
# names another) never saves over it: it would replace it with an empty one.
cp "$D/run/cache.dump" "$TMP/cache.keep"; echo 1 > "$STUB_STATE/ub.cached"
( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/cachesave.sh"
  echo 1 > "$RUN/cache.loaded.x"; mv -f "$RUN/cache.loaded" "$RUN/cache.loaded.keep"; mv -f "$RUN/cache.loaded.x" "$RUN/cache.loaded"
  cache_save; echo "rc=$?" > "$TMP/cs.rc"; mv -f "$RUN/cache.loaded.keep" "$RUN/cache.loaded" )
assert_eq "not loaded: no save" "rc=1" "$(cat "$TMP/cs.rc")"
cmp -s "$TMP/cache.keep" "$D/run/cache.dump" && pass || fail "not loaded: the file stays"
ctl stop >/dev/null
# In the network DNS fallback: nothing saved (answers from the network's
# servers are not kept).
export UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=1
into_fallback
cp "$D/run/cache.dump" "$TMP/cache.keep"; echo 6 > "$STUB_STATE/ub.cached"
grep -q '^msg ' "$TMP/cache.keep" && pass || fail "fallback: a saved cache to keep"
ctl stop >/dev/null
cmp -s "$TMP/cache.keep" "$D/run/cache.dump" && pass || fail "fallback: nothing saved"
unset UNBOUND_HEALTH UNBOUND_HEALTH_RETRY
# No network DNS servers listed from here on: nothing for the local names.
echo 3 > "$STUB_STATE/probe"; rm -f "$STUB_STATE/ub.health" "$STUB_STATE/dns-servers"
# A crash: the next start loads the last periodic save.
log_mark="$(wc -l < "$D/log/module.log")"
UNBOUND_MAINT=2 UNBOUND_CACHE_SAVE=1 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
{ wait_for 10 new_log_has "unbound: running" && wait_for 10 jump_present; } || fail "crash: up"
_t0="$(stat -c %Y "$D/run/cache.dump" 2>/dev/null)"; echo 5 > "$STUB_STATE/ub.cached"
wait_for 10 eval '[ "$(stat -c %Y "$D/run/cache.dump" 2>/dev/null)" != "$_t0" ]' && pass || fail "periodic save"
log_mark="$(wc -l < "$D/log/module.log")"
kill -9 "$(cat "$STUB_STATE/unbound.pid")"
{ wait_for 15 new_log_has "unbound: running" && wait_for 10 jump_present; } || fail "crash: back"
assert_eq "crash: the last save loaded" 5 "$(cat "$STUB_STATE/ub.cached")"
# Unchanged since the last save: not written again.
_t1="$(stat -c %Y "$D/run/cache.dump")"; sleep 5
assert_eq "periodic save skipped when nothing changed" "$_t1" "$(stat -c %Y "$D/run/cache.dump")"
# A stop whose save takes long: the SIGTERM sent after 3 s (stop_daemon)
# does not start the supervisor's cleanup over, so the cache is saved once.
ctl stop >/dev/null; cache_up
echo 5 > "$STUB_STATE/dump-delay"; _m="$(calls_mark)"
ctl stop >/dev/null
assert_eq "a stop's slow save: done once" 1 "$(calls_after "$_m" | grep -c '^unbound-control dump_cache$')"
assert_eq "a stop's slow save: whole" EOF "$(tail -n 1 "$D/run/cache.dump")"
# Forgotten where answers must not come back.
ctl stop >/dev/null; cache_up
echo 3 > "$STUB_STATE/ub.cached"; restart_wait
[ -e "$D/run/cache.dump" ] && pass || fail "forget: a saved cache first"
ctl cache-clear >/dev/null
[ ! -e "$D/run/cache.dump" ] && pass || fail "Clear DNS cache: saved cache deleted"
# Turned off: applied without touching Unbound; nothing saved or loaded then.
echo 3 > "$STUB_STATE/ub.cached"; restart_wait
_m="$(calls_mark)"
assert_contains "keep off: applied" '"applied":true' "$(ctl settings-apply CACHE_KEEP=0)"
[ ! -e "$D/run/cache.dump" ] && pass || fail "keep off: saved cache deleted"
calls_after "$_m" | grep -q '^unbound-control \(reload\|reload_keep_cache\|stop\)$' && fail "keep off: Unbound untouched" || pass
echo 3 > "$STUB_STATE/ub.cached"; restart_wait
[ ! -e "$D/run/cache.dump" ] && pass || fail "keep off: nothing saved at a stop"
cp "$TMP/cache.keep" "$D/run/cache.dump"; restart_wait     # a file left from before
assert_eq "keep off: nothing loaded" 0 "$(cat "$STUB_STATE/ub.cached")"
ctl settings-apply CACHE_KEEP=1 >/dev/null
# Rebind protection turned on: the saved cache goes, with a reload...
rm -f "$D/run/cache.dump"; echo 3 > "$STUB_STATE/ub.cached"; restart_wait
[ -e "$D/run/cache.dump" ] && pass || fail "rebind: a saved cache first"
ctl settings-apply REBIND_PROTECT=1 >/dev/null
[ ! -e "$D/run/cache.dump" ] && pass || fail "rebind on (reload): saved cache deleted"
ctl settings-apply REBIND_PROTECT=0 >/dev/null
# ...and with a restart (a list update under way), where the save before
# the stop would otherwise write the old answers back.
echo 3 > "$STUB_STATE/ub.cached"; restart_wait
sh -c 'mkdir -p "$1/run/update.lock"; echo $$ > "$1/run/update.lock/pid"; sleep 30; :' ctl.sh "$D" & _holder=$!
for _i in 1 2 3 4 5; do [ -f "$D/run/update.lock/pid" ] && break; sleep 1; done
log_mark="$(wc -l < "$D/log/module.log")"
assert_contains "rebind on (restart): applied" '"applied":true' "$(ctl settings-apply REBIND_PROTECT=1)"
kill "$_holder" 2>/dev/null; wait "$_holder" 2>/dev/null; rm -rf "$D/run/update.lock"
new_log_has "unbound: running" && pass || fail "rebind on (restart): restarted"
[ ! -e "$D/run/cache.dump" ] && pass || fail "rebind on (restart): no saved cache"
assert_eq "rebind on (restart): nothing loaded" 0 "$(cat "$STUB_STATE/ub.cached")"
ctl settings-apply REBIND_PROTECT=0 >/dev/null
# The troubleshooting report says what is saved.
echo 2 > "$STUB_STATE/ub.cached"; restart_wait
_dg="$(ctl diag)"
assert_contains "diag: a saved cache section" "== saved cache" "$_dg"
assert_contains "diag: its size and age" "saved cache: " "$_dg"
# A saved cache the ageing does not understand (a new Unbound's format,
# say): nothing loaded, the file deleted.
echo 3 > "$STUB_STATE/ub.cached"; ctl stop >/dev/null
sed -i 's/^END_RRSET_CACHE$/NEWTHING 1 2 3\nEND_RRSET_CACHE/' "$D/run/cache.dump"
cache_up
assert_eq "not understood: nothing loaded" 0 "$(cat "$STUB_STATE/ub.cached")"
[ ! -e "$D/run/cache.dump" ] && pass || fail "not understood: deleted"
new_log_has "cache: saved cache not understood; deleted it" && pass || fail "not understood: logged"
# Saved by another Unbound version (a module update): not used.
echo 3 > "$STUB_STATE/ub.cached"; restart_wait; ctl stop >/dev/null
cp "$MOD/bin/BUILDINFO" "$TMP/BUILDINFO.keep"
printf 'abi=x86_64\nunbound=9.9.9 openssl=3.5.9\n' > "$MOD/bin/BUILDINFO"
cache_up
assert_eq "another version: nothing loaded" 0 "$(cat "$STUB_STATE/ub.cached")"
[ ! -e "$D/run/cache.dump" ] && pass || fail "another version: deleted"
new_log_has "cache: saved by another Unbound version; not used" && pass || fail "another version: logged"
cp "$TMP/BUILDINFO.keep" "$MOD/bin/BUILDINFO"
# "Clear DNS cache" while Unbound is still starting (it cannot reload yet):
# the saved cache goes all the same.
echo 3 > "$STUB_STATE/ub.cached"; restart_wait
[ -e "$D/run/cache.dump" ] && pass || fail "clear while starting: a saved cache first"
echo 10 > "$STUB_STATE/start-delay"; kill "$(cat "$STUB_STATE/unbound.pid")"; sleep 1
ctl cache-clear >/dev/null 2>&1
[ ! -e "$D/run/cache.dump" ] && pass || fail "clear while starting: saved cache deleted"
rm -f "$STUB_STATE/start-delay"
wait_for 20 jump_present || fail "clear while starting: back"
# A saved time that is not a number: not understood, deleted.
echo 3 > "$STUB_STATE/ub.cached"; restart_wait; ctl stop >/dev/null
sed -i '1s/ saved [0-9]*$/ saved soon/' "$D/run/cache.dump"
cache_up
assert_eq "saved time not a number: nothing loaded" 0 "$(cat "$STUB_STATE/ub.cached")"
[ ! -e "$D/run/cache.dump" ] && pass || fail "saved time not a number: deleted"
# Unbound stopped on purpose while it loads (a Restart then): not a
# refusal; the saved cache stays for the next start.
echo 3 > "$STUB_STATE/ub.cached"; restart_wait
log_mark="$(wc -l < "$D/log/module.log")"; touch "$STUB_STATE/load-stopped"
ctl restart >/dev/null
wait_for 20 eval '[ ! -f "$STUB_STATE/load-stopped" ] && [ "$(cat "$STUB_STATE/ub.cached")" = 3 ]' \
    && pass || fail "stopped while loading: loaded at the next start"
new_log_has "cache: Unbound refused" && fail "stopped while loading: not a refusal" || pass
wait_for 10 jump_present || fail "stopped while loading: back"
# Rebind protection turned on, the supervisor saving just before the
# reload empties Unbound's cache: that save does not stay either.
touch "$STUB_STATE/reload-saves"
ctl settings-apply REBIND_PROTECT=1 >/dev/null
[ ! -f "$STUB_STATE/reload-saves" ] && pass || fail "rebind on: saved during the apply"
[ ! -e "$D/run/cache.dump" ] && pass || fail "rebind on: a save just before the reload deleted"
ctl settings-apply REBIND_PROTECT=0 >/dev/null
# A save under way when the saved cache is forgotten (Clear DNS cache) ends
# first: it never lands after.
sh -c 'mkdir -p "$1/run/cachesave.lock"; echo $$ > "$1/run/cachesave.lock/pid"; sleep 3; echo x > "$1/run/cache.dump"; rm -rf "$1/run/cachesave.lock"' ctl.sh "$D" & _holder=$!
for _i in 1 2 3 4 5; do [ -f "$D/run/cachesave.lock/pid" ] && break; sleep 1; done
ctl cache-clear >/dev/null 2>&1
wait "$_holder"
[ ! -e "$D/run/cache.dump" ] && pass || fail "a save under way ends before the saved cache is forgotten"
ctl stop >/dev/null
# Unbound's spoofing defence: when it empties its own cache, the saved copy
# goes too (a poisoned answer must not come back at the next start).
ub_warn() { echo 'Dec 10 12:00:00 unbound[4242:1] warning: unwanted reply total reached threshold (10000000) you may be under attack. defensive action: clearing the cache' >> "$D/log/unbound.log"; }
warn_count() { grep -c 'emptied its cache after a flood of unwanted replies' "$D/log/module.log"; }
rm -f "$D/run/unwanted.pos" "$D/run/unwanted.last" "$D/run/cache.dump"
cache_up
echo 4 > "$STUB_STATE/ub.cached"; restart_wait
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: a saved cache first"
ub_warn; ctl stop >/dev/null
[ ! -e "$D/run/cache.dump" ] && pass || fail "spoofing: the stop's save deletes the saved cache"
assert_eq "spoofing: logged" 1 "$(warn_count)"
case "$(cat "$D/run/unwanted.last" 2>/dev/null)" in ''|*[!0-9]*) fail "spoofing: the time kept" ;; *) pass ;; esac
# Once: the same line is not found again.
cache_up; ctl stop >/dev/null
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: once: saved again"
assert_eq "spoofing: once: logged once" 1 "$(warn_count)"
# Other warnings do not count.
echo 'Dec 10 12:00:01 unbound[4242:1] warning: something else' >> "$D/log/unbound.log"
cache_up; ctl stop >/dev/null
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: other lines do not delete"
# The start's load: the warning came while the supervisor was not looking.
ub_warn; cache_up
[ ! -e "$D/run/cache.dump" ] && pass || fail "spoofing: the start's load deletes the saved cache"
new_log_has "cache: [0-9]* answers kept" && fail "spoofing: no load" || pass
assert_eq "spoofing: the start's load: logged" 2 "$(warn_count)"
# A log that shrank (emptied by hand): scanned from its start again.
ctl stop >/dev/null
echo 999999 > "$D/run/unwanted.pos"; : > "$D/log/unbound.log"; ub_warn
cache_up
[ ! -e "$D/run/cache.dump" ] && pass || fail "spoofing: a shrunk log: deleted"
assert_eq "spoofing: a shrunk log: logged" 3 "$(warn_count)"
# A half-written warning waits for its newline.
ctl stop >/dev/null; cache_up
echo 4 > "$STUB_STATE/ub.cached"; restart_wait
printf 'Dec 10 12:00:00 unbound[4242:1] warning: unwanted reply total reached thr' >> "$D/log/unbound.log"
restart_wait
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: half a warning: nothing yet"
printf 'eshold (10000000) you may be under attack. defensive action: clearing the cache\n' >> "$D/log/unbound.log"
ctl stop >/dev/null
[ ! -e "$D/run/cache.dump" ] && pass || fail "spoofing: half a warning, then whole: deleted"
assert_eq "spoofing: half a warning: logged" 4 "$(warn_count)"
# Lines rotated away are still found: the log is replaced in one step, the
# warning last, so no maintenance pass comes between.
cache_up; echo 4 > "$STUB_STATE/ub.cached"; ctl stop >/dev/null
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: rotation: a saved cache first"
rm -f "$D/log/unbound.log.1" "$D/run/unwanted.pos"; : > "$D/log/unbound.log"
log_mark="$(wc -l < "$D/log/module.log")"
UNBOUND_POLL=1 UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
{ wait_for 10 new_log_has "unbound: running" && wait_for 10 jump_present; } || fail "spoofing: rotation: up"
{
    _n=0; while [ "$_n" -lt 9000 ]; do echo "Dec 10 12:00:00 unbound[4242:0] info: ordinary filler line number $_n padding padding"; _n=$((_n + 1)); done
    echo 'Dec 10 12:00:00 unbound[4242:1] warning: unwanted reply total reached threshold (10000000) you may be under attack. defensive action: clearing the cache'
} > "$D/log/unbound.log.new"
mv -f "$D/log/unbound.log.new" "$D/log/unbound.log"
wait_for 10 test -f "$D/log/unbound.log.1" && pass || fail "spoofing: rotation: log rotated"
wait_for 10 test ! -e "$D/run/cache.dump" && pass || fail "spoofing: rotated lines: saved cache deleted"
assert_eq "spoofing: rotated lines: logged" 5 "$(warn_count)"
# A scan that cannot take its lock is not "nothing found": a start does not
# load the saved cache unscanned, and a rotation waits for the next pass.
ctl stop >/dev/null 2>&1
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1" "$D/run/unwanted.pos"
cache_up; echo 4 > "$STUB_STATE/ub.cached"; ctl stop >/dev/null
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: busy: a saved cache first"
: > "$D/log/unbound.log"
lock_holder unwanted
log_mark="$(wc -l < "$D/log/module.log")"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 40 new_log_has "the saved cache is not loaded" && pass || fail "spoofing: busy: the start gave up on the scan and said so"
release_holder unwanted
wait_for 10 jump_present || fail "spoofing: busy: up"
new_log_has "cache: [0-9]* answers kept" && fail "spoofing: busy: no load unscanned" || pass
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: busy: the saved cache stays"
ctl stop >/dev/null 2>&1
# A log over 512 KiB is not rotated while the scan cannot have its lock.
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1" "$D/run/unwanted.pos"; : > "$D/log/unbound.log"
UNBOUND_POLL=1 UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present || fail "spoofing: busy rotation: up"
lock_holder unwanted
{ _n=0; while [ "$_n" -lt 9000 ]; do echo "Dec 10 12:00:00 unbound[4242:0] info: ordinary filler line number $_n padding padding"; _n=$((_n + 1)); done; } > "$D/log/unbound.log.new"
mv -f "$D/log/unbound.log.new" "$D/log/unbound.log"
wait_for 20 test -f "$D/log/unbound.log.1" && fail "spoofing: busy: not rotated while the lock is held" || pass
release_holder unwanted
wait_for 15 test -f "$D/log/unbound.log.1" && pass || fail "spoofing: busy: rotated once the lock is free"
ctl stop >/dev/null 2>&1
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1"
# A warning Unbound writes after the last scan but before the log is emptied
# (copy, then empty) is still found, and kept in the rotated copy.
rm -f "$D/run/unwanted.pos" "$D/run/unwanted.last" "$D/log/unbound.log.1"
{ _n=0; while [ "$_n" -lt 9000 ]; do echo "Dec 10 12:00:00 unbound[4242:0] info: ordinary filler line number $_n padding padding"; _n=$((_n + 1)); done; } > "$D/log/unbound.log"
log_mark="$(wc -l < "$D/log/module.log")"
(
    . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/blocked.sh"; . "$MOD/lib/cachesave.sh"
    # Right after the second scan is when the warning arrives.
    eval "$(sed -n '/^_unwanted_scan_locked() {/,/^}/p' "$MOD/lib/cachesave.sh" | sed 's/^_unwanted_scan_locked()/_real_scan()/')"
    _sc=0
    _unwanted_scan_locked() {
        _real_scan; _r=$?
        _sc=$((_sc + 1))
        [ "$_sc" = 2 ] && ub_warn
        return "$_r"
    }
    rotate_logs
)
grep -q 'unwanted reply total reached threshold' "$D/log/unbound.log.1" && pass || fail "spoofing: a late warning: kept in the rotated copy"
new_log_has "emptied its cache after a flood of unwanted replies" && pass || fail "spoofing: a late warning: found"
case "$(cat "$D/run/unwanted.last" 2>/dev/null)" in ''|*[!0-9]*) fail "spoofing: a late warning: the time kept" ;; *) pass ;; esac
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1" "$D/run/unwanted.pos"
# The troubleshooting report.
assert_contains "diag: spoofing defence" "spoofing defence: Unbound emptied its cache after a flood of unwanted replies" "$(ctl diag)"
ctl stop >/dev/null 2>&1
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1"
# Left over from saves cut short (the phone shut down): gone when the
# supervisor starts; one a live process is writing stays.
sh -c 'exit 0' & _dead=$!; wait "$_dead"
: > "$D/run/cache.dump.tmp.$_dead"; : > "$D/run/cache.dump.tmp.$$"
: > "$D/run/unwanted.tmp.$_dead"; : > "$D/run/unwanted.tmp.$$"
cache_up
[ ! -e "$D/run/cache.dump.tmp.$_dead" ] && pass || fail "a cut-short save's leftover deleted"
[ -e "$D/run/cache.dump.tmp.$$" ] && pass || fail "a save under way left alone"
[ ! -e "$D/run/unwanted.tmp.$_dead" ] && pass || fail "a cut-short spoofing scan's leftover deleted"
[ -e "$D/run/unwanted.tmp.$$" ] && pass || fail "a spoofing scan under way left alone"
rm -f "$D/run/cache.dump.tmp.$$" "$D/run/unwanted.tmp.$$"
ctl stop >/dev/null
# A start that fails leaves no mark of an earlier Unbound: one that gets
# its pid later (pids repeat across reboots) must not save before loading.
cp "$D/custom.conf" "$TMP/custom.keep"; echo "BROKEN" >> "$D/custom.conf"
echo 4242 > "$D/run/cache.loaded"
log_mark="$(wc -l < "$D/log/module.log")"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 15 new_log_has "unbound: failed to start" || fail "stale mark: a failed start"
[ ! -e "$D/run/cache.loaded" ] && pass || fail "stale mark: gone after a failed start"
ctl stop >/dev/null; cp "$TMP/custom.keep" "$D/custom.conf"
# The troubleshooting report, with the saved cache gone mid-way or from
# before this format: still a report.
cache_up; echo 2 > "$STUB_STATE/ub.cached"; ctl stop >/dev/null
sed -i '1s/ saved [0-9]*$//' "$D/run/cache.dump"
_dg="$(ctl diag)"
assert_contains "diag: a saved cache of unknown age" "bytes, age unknown" "$_dg"
assert_contains "diag: to its end" "== unbound log" "$_dg"
rm -f "$D/run/cache.dump"; echo 0 > "$STUB_STATE/ub.cached"

# --- blocked lookups ------------------------------------------------------------------
ctl stop >/dev/null 2>&1
rm -f "$D/log/unbound.log" "$D/log/blocked" "$D/run/blocked.pos"; mkdir -p "$D/log"
# blocked_line NAME ZONE [TYPE] [TIME]: a line as Unbound's log-local-actions writes it.
blocked_line() { printf '%s unbound[4242:0] info: %s. %s 127.0.0.1@41234 %s. A IN\n' \
    "${4:-Dec 07 12:04:31}" "$2" "${3:-always_nxdomain}" "$1" >> "$D/log/unbound.log"; }
assert_contains "blocked: off by default" '"LOG_BLOCKED":"0"' "$(ctl settings)"
assert_fails "blocked: LOG_BLOCKED=2 rejected" ctl settings-apply LOG_BLOCKED=2
blocked_line a.example a.example; blocked_line b.example b.example
bj="$(ctl blocked)"
assert_json "blocked json (off)" "$bj"
assert_contains "blocked: off" '"on":false' "$bj"
assert_contains "blocked: nothing while off" '"names":[]' "$bj"
assert_ok "blocked: turn on" ctl settings-apply LOG_BLOCKED=1
bj="$(ctl blocked)"
assert_contains "blocked: on" '"on":true' "$bj"
assert_contains "blocked: earlier lines not counted" '"total":0' "$bj"
blocked_line ads.example.com ads.example.com; blocked_line ads.example.com ads.example.com
blocked_line ads.example.com ads.example.com
blocked_line x.tracker.net tracker.net always_null "Dec 07 12:05:00"
bj="$(ctl blocked)"
assert_json "blocked json" "$bj"
assert_contains "blocked: newest first" '"names":[{"name":"x.tracker.net","zone":"tracker.net","count":1,"last":"Dec 07 12:05:00"}' "$bj"
assert_contains "blocked: counted" '"name":"ads.example.com","zone":"ads.example.com","count":3' "$bj"
assert_contains "blocked: total" '"total":4' "$bj"
blocked_line ok.ads.example.com ok.ads.example.com transparent
blocked_line localhost localhost static
bj="$(ctl blocked)"
assert_not_contains "blocked: transparent not a block" 'ok.ads.example.com' "$bj"
assert_not_contains "blocked: static not a block" '"localhost"' "$bj"
assert_contains "blocked: total unchanged" '"total":4' "$bj"
printf 'Dec 07 12:06:00 unbound[4242:0] info: half.example. always_nxdomain 127.0.0.1@1 half.ex' >> "$D/log/unbound.log"
assert_not_contains "blocked: cut line waits" 'half.' "$(ctl blocked)"
printf 'ample. A IN\n' >> "$D/log/unbound.log"
bj="$(ctl blocked)"
assert_contains "blocked: finished line counted once" '"name":"half.example","zone":"half.example","count":1' "$bj"
blocked_line 'we\\"ird\\032.example' weird.example
assert_json "blocked json with escapes" "$(ctl blocked)"
printf '[1796600000] unbound[4242:0] info: epoch.example. always_nxdomain 127.0.0.1@1 epoch.example. A IN\n' >> "$D/log/unbound.log"
assert_contains "blocked: epoch log time" '"name":"epoch.example"' "$(ctl blocked)"
cp "$D/log/unbound.log" "$D/log/unbound.log.1"; : > "$D/log/unbound.log"
blocked_line rot.example rot.example; blocked_line rot.example rot.example
assert_contains "blocked: after rotation" '"name":"rot.example","zone":"rot.example","count":2' "$(ctl blocked)"
n=1; while [ "$n" -le 510 ]; do blocked_line "cap$n.example" cap.example; n=$((n + 1)); done
bj="$(ctl blocked)"
assert_json "blocked json at the cap" "$bj"
assert_eq "blocked: at most 500 names" 500 "$(printf '%s' "$bj" | grep -o '"name"' | wc -l | tr -d ' ')"
assert_not_contains "blocked: oldest dropped" '"cap10.example"' "$bj"
assert_contains "blocked: first kept" '"cap11.example"' "$bj"
assert_contains "blocked: last kept" '"cap510.example"' "$bj"
bt="$(ls -ln "$D/log/blocked")"
case "$bt" in -rw-------\ *\ 0\ *) pass ;; *) fail "blocked: tally is root's, mode 600 ($bt)" ;; esac
blocked_line gone.example gone.example
assert_ok "blocked: clear" ctl blocked-clear
bj="$(ctl blocked)"
assert_contains "blocked: cleared total" '"total":0' "$bj"
assert_contains "blocked: cleared names" '"names":[]' "$bj"
since="$(printf '%s' "$bj" | sed 's/.*"since":\([0-9]*\).*/\1/')"
[ $(( $(date +%s) - since )) -le 5 ] && pass || fail "blocked: since is now ($since)"
blocked_line new.example new.example
assert_not_contains "blocked: pre-clear line not counted" 'gone.example' "$(ctl blocked)"
assert_contains "blocked: post-clear line counted" '"name":"new.example"' "$(ctl blocked)"
blocked_line late.example late.example
assert_ok "blocked: turn off" ctl settings-apply LOG_BLOCKED=0
assert_contains "blocked: switching off keeps the latest lookups" '"name":"late.example"' "$(ctl blocked)"
blocked_line after.example after.example
bj="$(ctl blocked)"
assert_contains "blocked: list kept when off" '"name":"new.example"' "$bj"
assert_not_contains "blocked: nothing counted when off" 'after.example' "$bj"
assert_contains "blocked: reported off" '"on":false' "$bj"
# The switch applies at once: options.conf for the next start, set_option for the running one.
assert_contains "blocked: on, Unbound down: saved only" '"applied":false' "$(ctl settings-apply LOG_BLOCKED=1)"
assert_contains "blocked: options.conf has the line" 'log-local-actions: yes' "$(cat "$D/options.conf")"
ctl settings-apply LOG_BLOCKED=0 >/dev/null
assert_not_contains "blocked: options.conf without it when off" 'log-local-actions' "$(cat "$D/options.conf")"
cache_up
_m="$(calls_mark)"; _ub="$(cat "$STUB_STATE/unbound.pid")"
assert_contains "blocked: on, applied at once" '"applied":true' "$(ctl settings-apply LOG_BLOCKED=1)"
_c="$(calls_after "$_m")"
assert_contains "blocked: set_option yes" 'unbound-control set_option log-local-actions: yes' "$_c"
assert_not_contains "blocked: no reload (on)" 'reload' "$_c"
assert_not_contains "blocked: no stop (on)" 'stop' "$_c"
assert_eq "blocked: same Unbound (on)" "$_ub" "$(cat "$STUB_STATE/unbound.pid")"
assert_contains "blocked: options.conf has the line (running)" 'log-local-actions: yes' "$(cat "$D/options.conf")"
_m="$(calls_mark)"
assert_contains "blocked: off, applied at once" '"applied":true' "$(ctl settings-apply LOG_BLOCKED=0)"
_c="$(calls_after "$_m")"
assert_contains "blocked: set_option no" 'unbound-control set_option log-local-actions: no' "$_c"
assert_not_contains "blocked: no reload (off)" 'reload' "$_c"
assert_not_contains "blocked: no stop (off)" 'stop' "$_c"
assert_eq "blocked: same Unbound (off)" "$_ub" "$(cat "$STUB_STATE/unbound.pid")"
assert_not_contains "blocked: options.conf without it (running)" 'log-local-actions' "$(cat "$D/options.conf")"
# Unbound still starting (alive, not answering yet): the switch waits for it, then reaches it.
echo 3 > "$STUB_STATE/start-delay"; kill "$(cat "$STUB_STATE/unbound.pid")"; sleep 1
_m="$(calls_mark)"
assert_contains "blocked: on while Unbound starts: applied" '"applied":true' "$(ctl settings-apply LOG_BLOCKED=1)"
_c="$(calls_after "$_m")"
assert_eq "blocked: on while Unbound starts: set_option sent once" 1 "$(printf '%s\n' "$_c" | grep -c 'set_option log-local-actions: yes')"
rm -f "$STUB_STATE/start-delay"
wait_for 10 jump_present || fail "blocked: Unbound back after the starting test"
_m="$(calls_mark)"
assert_contains "blocked: with another setting, applied" '"applied":true' "$(ctl settings-apply LOG_BLOCKED=1 PREFETCH=0)"
assert_contains "blocked: another setting reloads" 'reload' "$(calls_after "$_m")"
assert_contains "blocked: options.conf has the line (with reload)" 'log-local-actions: yes' "$(cat "$D/options.conf")"
ctl settings-apply LOG_BLOCKED=1 >/dev/null
blocked_line reset.example reset.example
ctl settings-reset >/dev/null
assert_contains "blocked: reset keeps the latest lookups" '"name":"reset.example"' "$(ctl blocked)"
assert_contains "blocked: reset turns it off" '"LOG_BLOCKED":"0"' "$(ctl settings)"
assert_not_contains "blocked: reset, no line" 'log-local-actions' "$(cat "$D/options.conf")"
daemon_gone() { ! [ -f "$D/run/daemon.pid" ]; }
# Blocked lines stay out of every view of Unbound's log.
for _lb in 1 0; do
    ctl settings-apply LOG_BLOCKED=$_lb >/dev/null
    : > "$D/log/unbound.log"
    blocked_line v1.example v1.example; echo 'error: x' >> "$D/log/unbound.log"
    blocked_line v2.example v2.example always_null
    blocked_line v3.example v3.example transparent
    blocked_line localhost localhost static
    blocked_line v4.example v4.example inform
    _o="$(ctl log unbound 200)"
    assert_contains "blocked: log view keeps errors (LOG_BLOCKED=$_lb)" 'error: x' "$_o"
    assert_not_contains "blocked: log view without blocked lines (LOG_BLOCKED=$_lb)" 'always_' "$_o"
    assert_not_contains "blocked: log view without transparent lines (LOG_BLOCKED=$_lb)" ' transparent ' "$_o"
    assert_not_contains "blocked: log view without static lines (LOG_BLOCKED=$_lb)" ' static ' "$_o"
    assert_contains "blocked: log view keeps inform lines (LOG_BLOCKED=$_lb)" ' inform ' "$_o"
    _o="$(ctl diag)"
    assert_contains "blocked: diag keeps errors (LOG_BLOCKED=$_lb)" 'error: x' "$_o"
    assert_not_contains "blocked: diag without blocked lines (LOG_BLOCKED=$_lb)" 'always_' "$_o"
    assert_not_contains "blocked: diag without transparent lines (LOG_BLOCKED=$_lb)" ' transparent ' "$_o"
done
ctl settings-reset >/dev/null 2>&1
# A refused setting shows Unbound's error, not the blocked line logged after it
# (the supervisor of the tests above is still running).
ctl settings-apply LOG_BLOCKED=1 >/dev/null
echo 'cache-max-ttl: 999' > "$STUB_STATE/fail-if"; touch "$STUB_STATE/log-after-error"
_o="$(ctl settings-apply CACHE_MAX_TTL=999 2>&1)"
assert_contains "blocked: refused setting shows the error" 'value out of range' "$_o"
assert_not_contains "blocked: refused setting without blocked line" 'always_nxdomain' "$_o"
rm -f "$STUB_STATE/fail-if" "$STUB_STATE/log-after-error"
ctl stop >/dev/null 2>&1
ctl settings-reset >/dev/null 2>&1; rm -f "$D/log/unbound.log" "$D/log/blocked" "$D/run/blocked.pos"
# The supervisor folds by itself.
ctl settings-apply LOG_BLOCKED=1 >/dev/null
: > "$D/log/unbound.log"
blocked_has() { grep -q "$1" "$D/log/blocked" 2>/dev/null; }
UNBOUND_POLL=1 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
blocked_line pass.example pass.example
wait_for 5 blocked_has pass.example && pass || fail "blocked: supervisor folds each pass"
ctl stop >/dev/null 2>&1
wait_for 10 daemon_gone
# Rotation keeps everything but the blocked lines, and counts them first.
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1" "$D/log/blocked" "$D/run/blocked.pos"
: > "$D/log/unbound.log"
UNBOUND_POLL=1 UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
# The marker lines first: a rotation can then never come between them and the filler.
blocked_line big.example big.example; echo 'error: keep me' >> "$D/log/unbound.log"
_n=0; while [ "$_n" -lt 9000 ]; do echo "Dec 07 12:00:00 unbound[4242:0] info: ordinary filler line number $_n padding padding"; _n=$((_n + 1)); done >> "$D/log/unbound.log"
wait_for 10 test -f "$D/log/unbound.log.1" && pass || fail "blocked: log rotated"
assert_contains "blocked: rotated copy keeps other lines" 'keep me' "$(cat "$D/log/unbound.log.1")"
assert_not_contains "blocked: rotated copy without blocked lines" 'always_nxdomain' "$(cat "$D/log/unbound.log.1")"
assert_contains "blocked: counted before rotating" 'big.example' "$(ctl blocked)"
ctl stop >/dev/null 2>&1
wait_for 10 daemon_gone
# Blocked lookups Unbound logs while the log is rotated (after the first
# count, before the log is emptied) are counted, each once: none goes with
# the lines left out of the copy, and none is counted twice.
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1" "$D/run/blocked.pos" "$D/run/unwanted.pos"
{ _n=0; while [ "$_n" -lt 9000 ]; do echo "Dec 07 12:00:00 unbound[4242:0] info: ordinary filler line number $_n padding padding"; _n=$((_n + 1)); done; } > "$D/log/unbound.log"
(
    . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/blocked.sh"; . "$MOD/lib/cachesave.sh"
    eval "$(sed -n '/^_unwanted_scan_locked() {/,/^}/p' "$MOD/lib/cachesave.sh" | sed 's/^_unwanted_scan_locked()/_real_scan()/')"
    eval "$(sed -n '/^_blocked_fold() {/,/^}/p' "$MOD/lib/blocked.sh" | sed 's/^_blocked_fold()/_real_fold()/')"
    # One before the copy, one after the last scan, one after the last count.
    _sc=0; _fc=0
    _unwanted_scan_locked() {
        _real_scan; _r=$?
        _sc=$((_sc + 1))
        case "$_sc" in 1) blocked_line early.example early.example ;; 2) blocked_line mid.example mid.example ;; esac
        return "$_r"
    }
    _blocked_fold() {
        _real_fold
        _fc=$((_fc + 1))
        [ "$_fc" = 2 ] && blocked_line late.example late.example
        return 0
    }
    rotate_logs
)
bj="$(ctl blocked)"
for _x in early mid late; do
    assert_contains "blocked: logged during rotation: $_x counted once" "\"name\":\"$_x.example\",\"zone\":\"$_x.example\",\"count\":1" "$bj"
done
assert_not_contains "blocked: logged during rotation: not in the copy" 'always_nxdomain' "$(cat "$D/log/unbound.log.1")"
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1"
# The main page's Blocked tile: the total from the status, and whether
# recording is on (the tile asks for it when off).
ctl settings-apply LOG_BLOCKED=0 >/dev/null
st="$(ctl status)"
assert_json "status with recording off: JSON" "$st"
assert_contains "status: recording off" '"blocked_recording":false' "$st"
ctl settings-apply LOG_BLOCKED=1 >/dev/null; ctl blocked-clear >/dev/null
blocked_line tile.example tile.example; blocked_line tile2.example tile2.example; blocked_line tile.example tile.example
ctl blocked >/dev/null      # a fold, as the supervisor does every pass
st="$(ctl status)"
assert_json "status with recording on: JSON" "$st"
assert_contains "status: recording on" '"blocked_recording":true' "$st"
assert_contains "status: lookups blocked" '"blocked_lookups":3,' "$st"
assert_contains "status: since when" "\"blocked_since\":$(head -n 1 "$D/log/blocked" | cut -f 2)," "$st"
rm -f "$D/log/blocked"
assert_contains "status: no record yet" '"blocked_lookups":0,' "$(ctl status)"
ctl settings-reset >/dev/null 2>&1; rm -f "$D/log/unbound.log" "$D/log/unbound.log.1"

# --- module disabled in the manager -> daemon stops and restores ------------------
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
touch "$MOD/disable"
daemon_gone() { ! [ -f "$D/run/daemon.pid" ]; }
wait_for 10 daemon_gone && pass || fail "daemon stops when module disabled"
jump_absent && pass || fail "rules removed when module disabled"
assert_eq "private dns restored" "hostname" "$(cat "$STUB_STATE/settings/private_dns_mode")"
assert_eq "private dns spec restored" "dns.example.net" "$(cat "$STUB_STATE/settings/private_dns_specifier")"
rm -f "$MOD/disable"

# --- rules removed by something else are put back ---------------------------------
v6_jump_present() { grep -qx -- '-j UNBOUND_DNS' "$STUB_STATE/ip6tables/nat/OUTPUT" 2>/dev/null; }
dot_jump_present() { grep -qx -- '-j UNBOUND_DOT' "$STUB_STATE/iptables/filter/OUTPUT" 2>/dev/null; }
calls_since() { tail -n "+$(( $1 + 1 ))" "$STUB_STATE/calls.log"; }
ncalls() { wc -l < "$STUB_STATE/calls.log"; }
# Another firewall app's own chains and rules, one of them above ours.
iptables -w -t nat -N FW_APP; iptables -w -t nat -A FW_APP -p udp --dport 53 -j RETURN
iptables -w -N fw_app; iptables -w -A fw_app -m owner --uid-owner 10099 -j DROP
iptables -w -A OUTPUT -j fw_app

UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
iptables -w -t nat -I OUTPUT -j FW_APP
sleep 1
# Looking every poll uses iptables-save only: never the xtables lock.
_m=$(ncalls); sleep 3
assert_contains "polls read the nat table" "iptables-save -t nat" "$(calls_since "$_m")"
calls_since "$_m" | grep -Eq '^ip6?tables ' && fail "polls ran iptables (takes the lock)" || pass

# The IPv4 jump is checked at every poll (1 s here; maintenance far away).
_m=$(ncalls)
iptables -w -t nat -D OUTPUT -j UNBOUND_DNS
wait_for 4 jump_present && pass || fail "nat jump restored at the next poll"
# The jump comes back first; the log line follows once IPv6 is checked too.
wait_for 4 grep -q "redirect: put back our rules that were removed: iptables/UNBOUND_DNS" "$D/log/module.log" \
    && pass || fail "restore logged: $(tail -n 3 "$D/log/module.log")"
calls_since "$_m" | grep -Eq -- '-F UNBOUND_DOT|^ip6tables .*-F ' && fail "restore rebuilt rules that were still there" || pass
assert_eq "other app's nat chain untouched" "-p udp --dport 53 -j RETURN" "$(cat "$STUB_STATE/iptables/nat/FW_APP")"
assert_eq "other app's filter chain untouched" "-m owner --uid-owner 10099 -j DROP" "$(cat "$STUB_STATE/iptables/filter/fw_app")"
grep -qx -- '-j fw_app' "$STUB_STATE/iptables/filter/OUTPUT" && pass || fail "other app's jump kept"
grep -qx -- '-j FW_APP' "$STUB_STATE/iptables/nat/OUTPUT" && pass || fail "other app's nat jump kept"

# The rest (IPv6, DoT block) only at maintenance.
ip6tables -w -t nat -D OUTPUT -j UNBOUND_DNS
iptables -w -D OUTPUT -j UNBOUND_DOT
sleep 3
v6_jump_present && fail "ipv6 jump restored before maintenance" || pass
ctl stop >/dev/null
wait_for 10 daemon_gone
iptables -w -t nat -D OUTPUT -j FW_APP; iptables -w -t nat -F FW_APP; iptables -w -t nat -X FW_APP
iptables -w -D OUTPUT -j fw_app; iptables -w -F fw_app; iptables -w -X fw_app

UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
sleep 1
_m=$(ncalls)
ip6tables -w -t nat -D OUTPUT -j UNBOUND_DNS
iptables -w -D OUTPUT -j UNBOUND_DOT
wait_for 6 v6_jump_present && pass || fail "ipv6 jump restored at maintenance"
wait_for 6 dot_jump_present && pass || fail "dot jump restored at maintenance"
calls_since "$_m" | grep -q -- '^iptables .*-t nat -F UNBOUND_DNS' && fail "ipv4 nat rebuilt although intact" || pass
ctl stop >/dev/null
wait_for 10 daemon_gone

# Without iptables-save the check falls back to iptables -C.
touch "$STUB_STATE/nosave"
UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
sleep 1
iptables -w -t nat -D OUTPUT -j UNBOUND_DNS
wait_for 4 jump_present && pass || fail "nat jump restored without iptables-save"
assert_contains "status without iptables-save" '"redirect_active":true' "$(ctl status)"
ctl stop >/dev/null
wait_for 10 daemon_gone
rm -f "$STUB_STATE/nosave"

# --- a chain already in place is rebuilt without an empty moment --------------------
# Its jump stays live meanwhile, so the new rules go in after the old ones,
# which are then deleted: DNS never meets an empty chain, which would send it
# to the network's servers. Where the rules cannot be listed it is flushed.
# our_rules: what our chains hold now.
our_rules() {
    for _c in iptables/nat/UNBOUND_DNS ip6tables/nat/UNBOUND_DNS iptables/filter/UNBOUND_DOT \
              ip6tables/filter/UNBOUND_DOT ip6tables/filter/UNBOUND_DNS6; do
        echo "== $_c"; cat "$STUB_STATE/$_c" 2>/dev/null
    done
}
# live_jumps: our jumps in OUTPUT now, as FAMILY/CHAIN words.
live_jumps() {
    for _f in iptables ip6tables; do
        cat "$STUB_STATE/$_f/nat/OUTPUT" "$STUB_STATE/$_f/filter/OUTPUT" 2>/dev/null \
            | sed -n "s|^-j \(UNBOUND_[A-Z0-9]*\)$|$_f/\1|p"
    done | tr '\n' ' '
}
# flushed_live MARK LIVE: the calls after MARK that emptied one of our
# chains while OUTPUT still jumped to it. LIVE: live_jumps at MARK.
flushed_live() {
    calls_after "$1" | awk -v live="$2" '
        BEGIN { n = split(live, l, " "); for (i = 1; i <= n; i++) on[l[i]] = 1 }
        $1 == "iptables" || $1 == "ip6tables" {
            op = ""; t = ""; j = ""
            for (i = 2; i < NF; i++) {
                if ($i ~ /^-[ADFI]$/) { op = $i; t = $(i + 1) }
                if ($i == "-j") j = $(i + 1)
            }
            if (t == "OUTPUT" && j ~ /^UNBOUND_/) {
                if (op == "-D") delete on[$1 "/" j]
                else if (op == "-I" || op == "-A") on[$1 "/" j] = 1
            } else if (op == "-F" && (($1 "/" t) in on)) print
        }'
}
rapply() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/redirect.sh"; redirect_apply ) >/dev/null 2>&1; }
rremove() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/redirect.sh"; redirect_remove ) >/dev/null 2>&1; }
rapply                                      # built afresh: the rules as they should be
_want="$(our_rules)"
# Rules of an older version, other ones, with their jumps in place.
for _c in iptables/nat/UNBOUND_DNS ip6tables/nat/UNBOUND_DNS; do
    printf '%s\n' '-m owner --uid-owner 4242 -j RETURN' '-p udp --dport 53 -j REDIRECT --to-ports 5335' > "$STUB_STATE/$_c"
done
for _c in iptables/filter/UNBOUND_DOT ip6tables/filter/UNBOUND_DOT; do
    printf '%s\n' '-m owner --uid-owner 4242 -j RETURN' '-p tcp --dport 853 -j REJECT --reject-with tcp-reset' > "$STUB_STATE/$_c"
done
_live="$(live_jumps)"; _m="$(calls_mark)"
rapply
assert_eq "rebuild: no chain emptied while its jump was live" "" "$(flushed_live "$_m" "$_live")"
assert_eq "rebuild: the new rules only, once each" "$_want" "$(our_rules)"
# The IPv6 reject (no IPv6 NAT, falling back off), from before its NAT64 exemption.
rremove; touch "$STUB_STATE/ip6tables.nonat"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
rapply
_want="$(our_rules)"
printf '%s\n' '-m owner --uid-owner 3003 -j RETURN' '-p udp --dport 53 -j REJECT' \
    '-p tcp --dport 53 -j REJECT --reject-with tcp-reset' > "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6"
_live="$(live_jumps)"; _m="$(calls_mark)"
rapply
assert_eq "rebuild: IPv6 reject not emptied while its jump was live" "" "$(flushed_live "$_m" "$_live")"
assert_eq "rebuild: the IPv6 reject holds the new rules only" "$_want" "$(our_rules)"
rremove; rm -f "$STUB_STATE/ip6tables.nonat"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
# Rules that cannot be listed: flushed and filled, as before.
rapply
_want="$(our_rules)"
touch "$STUB_STATE/iptables.nolist"
printf '%s\n' '-p udp --dport 53 -j REDIRECT --to-ports 5335' > "$STUB_STATE/iptables/nat/UNBOUND_DNS"
_m="$(calls_mark)"
rapply
calls_after "$_m" | grep -q -- '-t nat -F UNBOUND_DNS$' && pass || fail "rebuild without a listing: flushed"
assert_eq "rebuild without a listing: the new rules only" "$_want" "$(our_rules)"
rm -f "$STUB_STATE/iptables.nolist"; rremove

# --- hot install: the new version's supervisor takes over ------------------------
dpid() { cat "$D/run/daemon.pid" 2>/dev/null; }
new_dpid() { _np="$(dpid)"; [ -n "$_np" ] && [ "$_np" != "$1" ] && [ -d "/proc/$_np" ]; }
log_mark="$(wc -l < "$D/log/module.log")"

# Fresh install: nothing running, it starts one.
ctl takeover >/dev/null 2>&1
wait_for 10 jump_present && pass || fail "takeover: fresh: redirect on"
[ -n "$(dpid)" ] && [ -d "/proc/$(dpid)" ] && pass || fail "takeover: fresh: a supervisor runs"
new_log_has "install: the new version took over without a reboot" && pass \
    || fail "takeover: logged (log: $(tail -n 3 "$D/log/module.log"))"

# Update: the running (old) supervisor stops, a new one starts, one only.
# Falling back on, nothing is kept: no marker, as before there was one.
old="$(dpid)"
rm -f "$TMP/takeover.done"
{ ctl takeover >/dev/null 2>&1; : > "$TMP/takeover.done"; } & _tkp=$!
_seen=0; _i=0
while [ ! -f "$TMP/takeover.done" ] && [ "$_i" -lt 900 ]; do
    [ -e "$D/run/takeover" ] && _seen=1
    sleep 0.1; _i=$((_i + 1))
done
wait "$_tkp"
assert_eq "takeover: update: no marker with falling back on" 0 "$_seen"
wait_for 30 new_dpid "$old" && pass || fail "takeover: update: a new supervisor"
# Gone, or a zombie its parent has yet to reap (as the module's alive() sees
# it): where the reaper is slow, an old supervisor that has exited can still
# have a /proc entry for a second.
wait_for 5 eval '! [ -d "/proc/$old" ] || grep -q "^[^(]*([^)]*) Z " "/proc/$old/stat"' && pass \
    || fail "takeover: update: the old supervisor is gone"
wait_for 10 jump_present && pass || fail "takeover: update: redirect back on"
assert_eq "takeover: update: one supervisor" 1 "$(supervisors)"
assert_contains "takeover: update: status" '"redirect_active":true' "$(ctl status)"

# An old supervisor that does not stop is killed after UNBOUND_TAKEOVER_WAIT.
ctl stop >/dev/null; wait_for 10 daemon_gone
sh -c 'trap "" TERM; while :; do sleep 1; done; :' ctl.sh & _stuck=$!
echo "$_stuck" > "$D/run/daemon.pid"
log_mark="$(wc -l < "$D/log/module.log")"
UNBOUND_TAKEOVER_WAIT=2 ctl takeover >/dev/null 2>&1
wait_for 10 eval '! [ -d "/proc/$_stuck" ] || grep -q "^[^(]*([^)]*) Z " "/proc/$_stuck/stat"' && pass \
    || fail "takeover: stuck: the old supervisor killed"
kill -9 "$_stuck" 2>/dev/null; wait "$_stuck" 2>/dev/null   # never hang on a failure
wait_for 10 new_dpid "$_stuck" && pass || fail "takeover: stuck: a new supervisor"
new_log_has "install: the old supervisor did not stop; killed it" && pass || fail "takeover: stuck: logged"
wait_for 10 jump_present && pass || fail "takeover: stuck: redirect on"
ctl stop >/dev/null; wait_for 10 daemon_gone

# Falling back off: the redirect stays through the switch-over (no gap for
# apps to reach the network's DNS), also when the old supervisor is killed.
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
ctl start >/dev/null
wait_for 10 jump_present || fail "fail closed: takeover: setup: redirect on"
old="$(dpid)"
# The new supervisor rebuilds the chains it finds, their jumps live: never
# by emptying one first, and with each rule once at the end.
_rules0="$(our_rules)"; _live="$(live_jumps)"
_m="$(calls_mark)"; log_mark="$(wc -l < "$D/log/module.log")"; ctl takeover >/dev/null 2>&1
wait_for 30 new_dpid "$old" && pass || fail "fail closed: takeover: a new supervisor"
wait_for 10 new_log_has 'redirect: on' || fail "fail closed: takeover: the new supervisor applies the redirect"
assert_eq "fail closed: takeover never removed the redirect" "" \
    "$(calls_after "$_m" | grep -- '-t nat -D OUTPUT -j UNBOUND_DNS')"
assert_eq "fail closed: takeover: no chain emptied while its jump was live" "" "$(flushed_live "$_m" "$_live")"
assert_eq "fail closed: takeover: the chains hold each rule once" "$_rules0" "$(our_rules)"
jump_present && pass || fail "fail closed: takeover: redirect on"
[ -e "$D/run/takeover" ] && fail "fail closed: takeover: marker gone" || pass
ctl stop >/dev/null; wait_for 10 daemon_gone
jump_absent && pass || fail "fail closed: stop still removes the redirect"
ctl start >/dev/null
wait_for 10 jump_present || fail "fail closed: stuck: setup: redirect on"
sh -c 'trap "" TERM; while :; do sleep 1; done; :' ctl.sh & _stuck=$!
kill -9 "$(dpid)" 2>/dev/null; sleep 1
echo "$_stuck" > "$D/run/daemon.pid"
_rules0="$(our_rules)"; _live="$(live_jumps)"
_m="$(calls_mark)"; log_mark="$(wc -l < "$D/log/module.log")"
UNBOUND_TAKEOVER_WAIT=2 ctl takeover >/dev/null 2>&1
kill -9 "$_stuck" 2>/dev/null; wait "$_stuck" 2>/dev/null   # never hang on a failure
wait_for 10 new_dpid "$_stuck" && pass || fail "fail closed: stuck: a new supervisor"
wait_for 10 new_log_has 'redirect: on' || fail "fail closed: stuck: the new supervisor applies the redirect"
assert_eq "fail closed: stuck: never removed the redirect" "" \
    "$(calls_after "$_m" | grep -- '-t nat -D OUTPUT -j UNBOUND_DNS')"
assert_eq "fail closed: stuck: no chain emptied while its jump was live" "" "$(flushed_live "$_m" "$_live")"
assert_eq "fail closed: stuck: the chains hold each rule once" "$_rules0" "$(our_rules)"
jump_present && pass || fail "fail closed: stuck: redirect on"
[ -e "$D/run/takeover" ] && fail "fail closed: stuck: marker gone" || pass
# A supervisor that stops for such a takeover leaves the module list to the
# new one: it does not say apps use the network's DNS, as the redirect stays.
wait_for 10 eval 'desc | grep -q "Running ·"' || fail "fail closed: exit: running first (module list shows: $(desc))"
: > "$D/run/takeover"; kill "$(dpid)"; wait_for 10 daemon_gone
jump_present && pass || fail "fail closed: exit for a takeover: redirect kept"
assert_not_contains "fail closed: exit for a takeover: module list not 'Stopped'" "Stopped · Apps use the network's DNS" "$(desc)"
rm -f "$D/run/takeover"
ctl stop >/dev/null; wait_for 10 daemon_gone
jump_absent && pass || fail "fail closed: stop after such an exit removes the redirect"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null

# hotinstall.sh, as KernelSU runs it: returns at once, the takeover goes on.
_t0="$(date +%s)"
_hout="$(sh "$MOD/hotinstall.sh" 2>&1)"
[ $(( $(date +%s) - _t0 )) -lt 2 ] && pass || fail "hotinstall.sh returns at once"
assert_eq "hotinstall.sh says so" "- Starting Unbound" "$_hout"
wait_for 10 jump_present && pass || fail "hotinstall.sh: Unbound running"
[ -d "/proc/$(dpid)" ] && pass || fail "hotinstall.sh: a supervisor runs"
ctl stop >/dev/null; wait_for 10 daemon_gone

# --- disabling in the manager is noticed at once (inotifyd watches the folder) ---
if command -v toybox >/dev/null 2>&1; then
    UNBOUND_POLL=60 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
    wait_for 10 jump_present
    sleep 1
    touch "$MOD/disable"
    wait_for 3 daemon_gone && pass || fail "disable noticed within 3 s"
    assert_eq "module list: the description as installed once disabled" "$BASE" "$(desc)"
    rm -f "$MOD/disable"
    wait_for 5 jump_absent
else
    echo "note: toybox not installed; skipped the inotifyd check"
fi

# --- without inotifyd, disabling is still noticed within the 10 s fallback ---
touch "$STUB_STATE/no-inotifyd"
UNBOUND_POLL=60 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
sleep 1
touch "$MOD/disable"
wait_for 14 daemon_gone && pass || fail "disable noticed within the fallback interval"
assert_eq "module list: the description as installed once disabled (no inotifyd)" "$BASE" "$(desc)"
assert_contains "fallback logged" "checking for disable every 10 s" "$(cat "$D/log/module.log")"
rm -f "$MOD/disable" "$STUB_STATE/no-inotifyd"

# --- trust store: certificates turned off in Android's settings are left out ------------
# The system store ($CS here) has one file per certificate; "removed" copies
# (DER, one folder per Android user) mark the ones turned off.
if ! command -v openssl >/dev/null 2>&1; then
    echo "note: no openssl; the trust store checks are skipped"
else
CS="$TMP/cacerts"; MU="$TMP/misc"; TMISC=""
mkdir -p "$CS" "$MU/0/cacerts-removed" "$MU/0/cacerts-added" "$MU/10/cacerts-removed"
tctl() { UNBOUND_CA_BUNDLE='' UNBOUND_CA_STORES="$TMP/nostore $CS" UNBOUND_MISC_USER="${TMISC:-$MU}" sh "$MOD/ctl.sh" "$@"; }
mkcert() { openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout /dev/null -subj "/CN=$1" -days 30 -out "$2" 2>/dev/null; }
chash() { openssl x509 -noout -subject_hash_old -in "$1"; }
store() { { openssl x509 -in "$1"; openssl x509 -noout -text -in "$1"; } > "$CS/$(chash "$1").$2"; }
der() { openssl x509 -outform DER -in "$1"; }
in_bundle() {    # FILE CERT: the certificate's body is in FILE
    _ib="$(openssl x509 -in "$2" | grep -v -- '-----' | tr -d '\n')"
    case "$(tr -d '\n' < "$1")" in *"$_ib"*) return 0 ;; esac
    return 1
}
turn_off() { der "$1" > "$MU/0/cacerts-removed/$(chash "$1").0"; }    # a certificate turned off for user 0
reloads() { grep -c '^unbound-control reload_keep_cache' "$STUB_STATE/calls.log"; }
unmatched() { tail -n +"$((log_mark + 1))" "$D/log/module.log" | grep -c 'was not found in the system store'; }
TT="$TMP/trust"; mkdir -p "$TT"
for n in Alpha Beta Gamma Elsewhere Foxtrot Golf Juliett Kilo Lima Mike November; do mkcert "$n" "$TT/$n.pem"; done
mkcert Alpha "$TT/Alpha2.pem"
A="$TT/Alpha.pem"; A2="$TT/Alpha2.pem"; B="$TT/Beta.pem"; C="$TT/Gamma.pem"; E="$TT/Elsewhere.pem"
F="$TT/Foxtrot.pem"; G="$TT/Golf.pem"; J="$TT/Juliett.pem"; K="$TT/Kilo.pem"; L="$TT/Lima.pem"
M="$TT/Mike.pem"; N="$TT/November.pem"
store "$A" 0; store "$A2" 1; store "$B" 0; store "$C" 0
rm -f "$D/run/ca.pem" "$D/run/ca.stamp" "$D/run/ca.info" "$D/run/ca.unmatched"
log_mark="$(wc -l < "$D/log/module.log")"
tctl update-lists --force >/dev/null 2>&1
ok=1; for c in "$A" "$A2" "$B" "$C"; do in_bundle "$D/run/ca.pem" "$c" || ok=0; done
[ "$ok" = 1 ] && pass || fail "trust: every store certificate (the .1 file too)"

der "$A2" > "$MU/0/cacerts-removed/$(chash "$A").0"
openssl x509 -in "$B" > "$MU/10/cacerts-removed/$(chash "$B").0"
der "$C" > "$MU/0/cacerts-added/$(chash "$C").0"
der "$E" > "$MU/0/cacerts-removed/$(chash "$E").0"
tctl update-lists --force >/dev/null 2>&1
in_bundle "$D/run/ca.pem" "$A" && pass || fail "trust: removals: A stays"
in_bundle "$D/run/ca.pem" "$A2" && fail "trust: removals: A2 (DER, user 0) is left out" || pass
in_bundle "$D/run/ca.pem" "$B" && fail "trust: removals: B (PEM, user 10) is left out" || pass
in_bundle "$D/run/ca.pem" "$C" && pass || fail "trust: removals: C (an added copy is no removal) stays"
assert_eq "trust: removals: the unmatched one logged" 1 "$(unmatched)"
assert_contains "trust: removals: diag" "trust store: 2 certificates, 2 turned off in Android settings left out" "$(tctl diag)"
# Once: a new fingerprint (the file touched) logs nothing again.
touch -t 202001010000 "$MU/0/cacerts-removed/$(chash "$E").0"
tctl update-lists --force >/dev/null 2>&1
assert_eq "trust: unmatched logged once" 1 "$(unmatched)"

# A bundle written by an older release's supervisor (every certificate, the
# turned-off ones too) is not the file the stamp describes: rebuilt.
cat "$CS"/*.[0-9] > "$D/run/ca.pem"
in_bundle "$D/run/ca.pem" "$B" && pass || fail "trust: old-style bundle: B is back in (test setup)"
tctl update-lists --force >/dev/null 2>&1
in_bundle "$D/run/ca.pem" "$A2" && fail "trust: old-style bundle: A2 left out again" || pass
in_bundle "$D/run/ca.pem" "$B" && fail "trust: old-style bundle: B left out again" || pass
in_bundle "$D/run/ca.pem" "$C" && pass || fail "trust: old-style bundle: C stays"
assert_eq "trust: the stamp holds the fingerprint and the bundle's checksum" 2 "$(wc -l < "$D/run/ca.stamp")"
# An old one-line stamp counts as different: one rebuild, a two-line stamp.
head -n 1 "$D/run/ca.stamp" > "$D/run/ca.stamp.old"; mv -f "$D/run/ca.stamp.old" "$D/run/ca.stamp"
_ino="$(ls -i "$D/run/ca.pem")"
tctl update-lists --force >/dev/null 2>&1
[ "$(ls -i "$D/run/ca.pem")" != "$_ino" ] && pass || fail "trust: a one-line stamp: rebuilt"
assert_eq "trust: a one-line stamp: a two-line stamp after" 2 "$(wc -l < "$D/run/ca.stamp")"
_ino="$(ls -i "$D/run/ca.pem")"
tctl update-lists --force >/dev/null 2>&1
[ "$(ls -i "$D/run/ca.pem")" = "$_ino" ] && pass || fail "trust: nothing changed: not rebuilt"

# Inputs that cannot be read never fail the bundle.
TMISC="$TMP/nomisc"
tctl update-lists --force >/dev/null 2>&1
ok=1; for c in "$A" "$A2" "$B" "$C"; do in_bundle "$D/run/ca.pem" "$c" || ok=0; done
[ "$ok" = 1 ] && pass || fail "trust: unreadable inputs: no removal folder, all four in"
TMISC=""
head -c 200 /dev/urandom > "$MU/0/cacerts-removed/$(chash "$A").5"
tctl update-lists --force >/dev/null 2>&1
in_bundle "$D/run/ca.pem" "$A" && in_bundle "$D/run/ca.pem" "$C" && pass || fail "trust: unreadable inputs: a removed file of random bytes"
printf -- '-----BEGIN CERTIFICATE-----\n!!notbase64!!\n-----END CERTIFICATE-----\n' > "$CS/$(chash "$E").0"
tctl update-lists --force >/dev/null 2>&1
grep -q 'notbase64' "$D/run/ca.pem" && pass || fail "trust: unreadable inputs: a store file that cannot be decoded is kept"
rm -f "$MU/0/cacerts-removed/$(chash "$A").5" "$CS/$(chash "$E").0" "$MU/0/cacerts-removed/$(chash "$E").0"

# A build that fails to write the whole bundle keeps the old bundle and
# stamp (a full /data must not leave a short one in place).
cp "$D/run/ca.pem" "$TMP/ca.before"; cp "$D/run/ca.stamp" "$TMP/stamp.before"
store "$F" 9; mv "$CS/$(chash "$F").9" "$CS/00000000.9"
_out="$( UNBOUND_CA_BUNDLE='' UNBOUND_CA_STORES="$CS" UNBOUND_MISC_USER="$MU"
    . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/trust.sh"
    cat() { case "$1" in *00000000.9) return 1 ;; esac; command cat "$@"; }
    ca_bundle )"
assert_eq "trust: a failed build: the old bundle is printed" "$D/run/ca.pem" "$_out"
cmp -s "$TMP/ca.before" "$D/run/ca.pem" && pass || fail "trust: a failed build: the old bundle kept"
cmp -s "$TMP/stamp.before" "$D/run/ca.stamp" && pass || fail "trust: a failed build: the stamp kept"
assert_eq "trust: a failed build: no work folder left" "" "$(ls -d "$D"/run/ca.work.* 2>/dev/null)"
rm -f "$CS/00000000.9"
# One build at a time (the trust lock): a build waits for another's end,
# and clears the work folders a killed one left.
mkdir -p "$D/run/ca.work.99999"
lock_holder trust
cp "$D/run/ca.stamp" "$TMP/stamp.before"
touch -t 202002030000 "$MU/0/cacerts-removed/$(chash "$A").0"
tctl update-lists --force >/dev/null 2>&1 & _ul=$!
sleep 3
cmp -s "$TMP/stamp.before" "$D/run/ca.stamp" && pass || fail "trust: lock: nothing built while the holder has the lock"
release_holder trust
wait "$_ul"
cmp -s "$TMP/stamp.before" "$D/run/ca.stamp" && fail "trust: lock: built after the release" || pass
assert_eq "trust: lock: the stale work folder removed" "" "$(ls -d "$D"/run/ca.work.* 2>/dev/null)"

# The supervisor picks up a change within a pass; with DNS-over-TLS it
# restarts Unbound (a reload does not make it read the bundle again).
store "$F" 0; store "$G" 0; store "$J" 0; store "$K" 0; store "$L" 0; store "$M" 0; store "$N" 0
ctl_stop_trust() { tctl stop >/dev/null 2>&1; }
tdaemon() {
    log_mark="$(wc -l < "$D/log/module.log")"
    UNBOUND_CA_BUNDLE='' UNBOUND_CA_STORES="${TSTORES:-$TMP/nostore $CS}" UNBOUND_MISC_USER="$MU" UNBOUND_POLL=1 UNBOUND_MAINT=2 UNBOUND_CACHE_SAVE=1 \
        sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
    { wait_for 10 new_log_has "unbound: running" && wait_for 10 jump_present; } || fail "trust: the supervisor is up"
}
lacks() { ! in_bundle "$D/ca.pem" "$1"; }
tctl settings-apply RESOLVER=quad9 >/dev/null
tdaemon
assert_eq "trust: the start's bundle is the copy" "$(cksum < "$D/ca.pem")" "$(cat "$D/run/ca.started" 2>/dev/null)"
echo 7 > "$STUB_STATE/ub.cached"
in_bundle "$D/ca.pem" "$F" && pass || fail "trust: DoT: the chroot copy holds F at first"
r0="$(reloads)"; starts() { grep -c 'unbound: running' "$D/log/module.log"; }; s0="$(starts)"
turn_off "$F"
wait_for 10 lacks "$F" && pass || fail "trust: DoT: the chroot copy lacks F within 10 s"
wait_for 20 eval '[ "$(starts)" = "$((s0 + 1))" ]' && pass || fail "trust: DoT: Unbound started again"
wait_for 10 jump_present || fail "trust: DoT: the redirect back"
assert_eq "trust: DoT: no reload for it" "$r0" "$(reloads)"
assert_eq "trust: DoT: the saved cache loaded back" 7 "$(cat "$STUB_STATE/ub.cached")"
new_log_has "cache: 7 answers kept" && pass || fail "trust: DoT: the load logged"
new_log_has "trust: restarting Unbound so DNS-over-TLS uses the new bundle" && pass || fail "trust: DoT: logged"
sleep 6
assert_eq "trust: DoT: one restart only" "$((s0 + 1))" "$(starts)"

# A list update rebuilds run/ca.pem first; the supervisor then finds the
# chroot copy behind and restarts once.
s1="$(starts)"
turn_off "$G"
tctl update-lists --force >/dev/null 2>&1
wait_for 10 lacks "$G" && pass || fail "trust: after a list update: the chroot copy lacks G within 10 s"
sleep 8
assert_eq "trust: after a list update: one restart (the update's own reload is no start)" "$((s1 + 1))" "$(starts)"
wait_for 10 jump_present

# While a list update holds its lock, nothing is installed or restarted.
lock_holder update
s2="$(starts)"
turn_off "$J"
sleep 5
assert_eq "trust: list update running: no restart" "$s2" "$(starts)"
in_bundle "$D/ca.pem" "$J" && pass || fail "trust: list update running: the chroot copy unchanged"
release_holder update
wait_for 10 lacks "$J" && pass || fail "trust: after the list update: the chroot copy lacks J within 10 s"
wait_for 20 eval '[ "$(starts)" = "$((s2 + 1))" ]' && pass || fail "trust: after the list update: one restart"
wait_for 10 jump_present

# A settings change under way (the apply lock) holds the restart off too:
# its stop would save the cache from before the change, and the start load
# it back.
lock_holder apply
s6="$(starts)"
turn_off "$M"
sleep 5
assert_eq "trust: settings change running: no restart" "$s6" "$(starts)"
in_bundle "$D/ca.pem" "$M" && pass || fail "trust: settings change running: the chroot copy unchanged"
release_holder apply
wait_for 10 lacks "$M" && pass || fail "trust: after the settings change: the chroot copy lacks M within 10 s"
wait_for 20 eval '[ "$(starts)" = "$((s6 + 1))" ]' && pass || fail "trust: after the settings change: one restart"
wait_for 10 jump_present
sleep 3
assert_eq "trust: after the settings change: still one restart" "$((s6 + 1))" "$(starts)"
[ ! -e "$D/run/apply.lock" ] && [ ! -e "$D/run/update.lock" ] && pass || fail "trust: both locks released"

# A copy that cannot be installed: no "updated" line, no restart; the next
# pass tries again.
mkdir "$D/ca.pem.tmp"    # the install's rename then fails
log_mark="$(wc -l < "$D/log/module.log")"; s7="$(starts)"
turn_off "$N"
sleep 5
new_log_has "trust: certificate bundle updated" && fail "trust: install failed: no 'updated' line" || pass
assert_eq "trust: install failed: no restart" "$s7" "$(starts)"
in_bundle "$D/ca.pem" "$N" && pass || fail "trust: install failed: the chroot copy unchanged"
[ ! -e "$D/run/update.lock" ] && [ ! -e "$D/run/apply.lock" ] && pass || fail "trust: install failed: both locks released"
rm -rf "$D/ca.pem.tmp"
wait_for 10 lacks "$N" && pass || fail "trust: install works again: the chroot copy lacks N within 10 s"
wait_for 20 eval '[ "$(starts)" = "$((s7 + 1))" ]' && pass || fail "trust: install works again: one restart"
wait_for 10 jump_present

tctl settings-apply RESOLVER=recursive >/dev/null
sleep 3
r3="$(reloads)"; s3="$(starts)"
turn_off "$K"
wait_for 10 lacks "$K" && pass || fail "trust: recursive: the chroot copy lacks K within 10 s"
sleep 4
assert_eq "trust: recursive: no reload" "$r3" "$(reloads)"
assert_eq "trust: recursive: no restart" "$s3" "$(starts)"

# The copy installed under the recursive resolver (no restart then) is not
# what a DNS-over-TLS Unbound has read: switching to it by a reload (which
# keeps the old TLS context) is followed by one restart.
log_mark="$(wc -l < "$D/log/module.log")"; s5="$(starts)"
tctl settings-apply RESOLVER=quad9 >/dev/null
wait_for 20 eval '[ "$(starts)" = "$((s5 + 1))" ]' && pass || fail "trust: switched to DoT with a stale copy: Unbound restarted"
assert_eq "trust: switched to DoT: one restart line" 1 "$(new_log_count 'trust: restarting')"
new_log_has "trust: certificate bundle updated" && fail "trust: switched to DoT: no new 'updated' line" || pass
wait_for 10 jump_present
assert_eq "trust: the new start's bundle is the copy" "$(cksum < "$D/ca.pem")" "$(cat "$D/run/ca.started" 2>/dev/null)"
sleep 4
assert_eq "trust: switched to DoT: still one restart" "$((s5 + 1))" "$(starts)"

# An Unbound that started with no copy at all (Android's store not found
# yet), under the recursive resolver: once the store is there and the copy
# installed, a switch to DNS-over-TLS by a reload is followed by one restart.
LATER="$TMP/later-store"
nocopy_daemon() {    # RESOLVER: a supervisor started with no store and no copy
    ctl_stop_trust; wait_for 10 daemon_gone
    tctl settings-apply "RESOLVER=$1" >/dev/null
    rm -rf "$LATER"; mkdir -p "$LATER"
    rm -f "$D/ca.pem" "$D/run/ca.pem" "$D/run/ca.stamp" "$D/run/ca.started"
    TSTORES="$LATER" tdaemon
}
nocopy_daemon recursive
[ ! -e "$D/run/ca.started" ] && [ ! -e "$D/ca.pem" ] && pass || fail "trust: no store: the start read no bundle"
cp "$CS"/* "$LATER/"
wait_for 10 test -s "$D/ca.pem" && pass || fail "trust: no store: the copy installed once the store is there"
wait_for 10 jump_present
log_mark="$(wc -l < "$D/log/module.log")"; s9="$(starts)"
tctl settings-apply RESOLVER=quad9 >/dev/null
wait_for 20 eval '[ "$(starts)" = "$((s9 + 1))" ]' && pass || fail "trust: started without a copy, switched to DoT: Unbound restarted"
wait_for 10 jump_present
assert_eq "trust: started without a copy: now started with it" "$(cksum < "$D/ca.pem")" "$(cat "$D/run/ca.started" 2>/dev/null)"

# The same with DNS-over-TLS from the start: options.conf, written while
# there was no copy, has no tls-cert-bundle line; the restart for the copy
# writes it first, or DNS-over-TLS could not check any certificate.
nocopy_daemon quad9
assert_not_contains "trust: no copy: options.conf without the bundle (test setup)" "tls-cert-bundle" "$(cat "$D/options.conf")"
s10="$(starts)"
cp "$CS"/* "$LATER/"
wait_for 20 eval '[ "$(starts)" = "$((s10 + 1))" ]' && pass || fail "trust: copy installed: Unbound restarted"
assert_contains "trust: copy installed: options.conf names the bundle" "tls-cert-bundle: \"$D/ca.pem\"" "$(cat "$D/options.conf")"
wait_for 10 jump_present
ctl_stop_trust; wait_for 10 daemon_gone
tdaemon

# Unbound down: the copy is installed, no reload.
cp "$D/custom.conf" "$TMP/custom.keep"; echo "BROKEN" >> "$D/custom.conf"
log_mark="$(wc -l < "$D/log/module.log")"
kill "$(cat "$STUB_STATE/unbound.pid")" 2>/dev/null
wait_for 15 new_log_has "unbound: failed to start" || fail "trust: Unbound down: a failed start"
r4="$(reloads)"
turn_off "$L"
wait_for 10 lacks "$L" && pass || fail "trust: Unbound down: the chroot copy lacks L within 10 s"
assert_eq "trust: Unbound down: no reload" "$r4" "$(reloads)"
new_log_has "trust: restarting" && fail "trust: Unbound down: no restart" || pass
ctl_stop_trust; cp "$TMP/custom.keep" "$D/custom.conf"
wait_for 10 daemon_gone
tctl settings-apply RESOLVER=recursive >/dev/null
fi

done_testing
