#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): disabled in the manager, rules put back, hot install.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

# --- module disabled in the manager -> daemon stops and restores ------------------
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
touch "$MOD/disable"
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
mark=$(ncalls); sleep 3; passes 1
assert_contains "polls read the nat table" "iptables-save -t nat" "$(calls_since "$mark")"
calls_since "$mark" | grep -Eq '^ip6?tables ' && fail "polls ran iptables (takes the lock)" || pass

# The IPv4 jump is checked at every poll (1 s here; maintenance far away).
mark=$(ncalls)
iptables -w -t nat -D OUTPUT -j UNBOUND_DNS
wait_for 4 jump_present && pass || fail "nat jump restored at the next poll"
# The jump comes back first; the log line follows once IPv6 is checked too.
wait_for 4 grep -q "redirect: put back our rules that were removed: iptables/UNBOUND_DNS" "$DATA/log/module.log" \
    && pass || fail "restore logged: $(tail -n 3 "$DATA/log/module.log")"
calls_since "$mark" | grep -Eq -- '-F UNBOUND_DOT|^ip6tables .*-F ' && fail "restore rebuilt rules that were still there" || pass
assert_eq "other app's nat chain untouched" "-p udp --dport 53 -j RETURN" "$(cat "$STUB_STATE/iptables/nat/FW_APP")"
assert_eq "other app's filter chain untouched" "-m owner --uid-owner 10099 -j DROP" "$(cat "$STUB_STATE/iptables/filter/fw_app")"
grep -qx -- '-j fw_app' "$STUB_STATE/iptables/filter/OUTPUT" && pass || fail "other app's jump kept"
grep -qx -- '-j FW_APP' "$STUB_STATE/iptables/nat/OUTPUT" && pass || fail "other app's nat jump kept"
# A chain another app emptied, its jump left in place, lets DNS past
# Unbound as a removed jump does: refilled at the next poll too.
log_mark="$(wc -l < "$DATA/log/module.log")"
iptables -w -t nat -F UNBOUND_DNS
wait_for 4 grep -q -- '-j REDIRECT' "$STUB_STATE/iptables/nat/UNBOUND_DNS" && pass \
    || fail "emptied nat chain refilled at the next poll"
wait_for 4 new_log_has "redirect: put back our rules that were removed: iptables/UNBOUND_DNS" && pass \
    || fail "emptied nat chain: refill logged"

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
mark=$(ncalls)
ip6tables -w -t nat -D OUTPUT -j UNBOUND_DNS
iptables -w -D OUTPUT -j UNBOUND_DOT
wait_for 6 v6_jump_present && pass || fail "ipv6 jump restored at maintenance"
wait_for 6 dot_jump_present && pass || fail "dot jump restored at maintenance"
calls_since "$mark" | grep -q -- '^iptables .*-t nat -F UNBOUND_DNS' && fail "ipv4 nat rebuilt although intact" || pass
# Emptied, their jumps left in place: refilled at maintenance.
ip6tables -w -t nat -F UNBOUND_DNS; iptables -w -F UNBOUND_DOT; ip6tables -w -F UNBOUND_DOT
wait_for 6 grep -q -- '-j REDIRECT' "$STUB_STATE/ip6tables/nat/UNBOUND_DNS" && pass \
    || fail "emptied ipv6 nat chain refilled at maintenance"
wait_for 6 grep -q -- '--dport 853 -j REJECT' "$STUB_STATE/iptables/filter/UNBOUND_DOT" && pass \
    || fail "emptied ipv4 dot chain refilled at maintenance"
wait_for 6 grep -q -- '--dport 853 -j REJECT' "$STUB_STATE/ip6tables/filter/UNBOUND_DOT" && pass \
    || fail "emptied ipv6 dot chain refilled at maintenance"
ctl stop >/dev/null
wait_for 10 daemon_gone

# Without iptables-save the check falls back to iptables -C.
touch "$STUB_STATE/nosave"
UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
sleep 1
iptables -w -t nat -D OUTPUT -j UNBOUND_DNS
wait_for 4 jump_present && pass || fail "nat jump restored without iptables-save"
iptables -w -t nat -F UNBOUND_DNS
wait_for 4 grep -q -- '-j REDIRECT' "$STUB_STATE/iptables/nat/UNBOUND_DNS" && pass \
    || fail "emptied nat chain refilled without iptables-save"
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
rapply() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/apps.sh"; . "$MOD/lib/login.sh"; . "$MOD/lib/redirect.sh"; . "$MOD/lib/hotspot.sh"; redirect_apply ) >/dev/null 2>&1; }
rremove() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/apps.sh"; . "$MOD/lib/login.sh"; . "$MOD/lib/redirect.sh"; . "$MOD/lib/hotspot.sh"; redirect_remove ) >/dev/null 2>&1; }
rapply                                      # built afresh: the rules as they should be
_want="$(our_rules)"
# Rules of an older version, other ones, with their jumps in place.
for _c in iptables/nat/UNBOUND_DNS ip6tables/nat/UNBOUND_DNS; do
    printf '%s\n' '-m owner --uid-owner 4242 -j RETURN' '-p udp --dport 53 -j REDIRECT --to-ports 5335' > "$STUB_STATE/$_c"
done
for _c in iptables/filter/UNBOUND_DOT ip6tables/filter/UNBOUND_DOT; do
    printf '%s\n' '-m owner --uid-owner 4242 -j RETURN' '-p tcp --dport 853 -j REJECT --reject-with tcp-reset' > "$STUB_STATE/$_c"
done
_live="$(live_jumps)"; mark="$(calls_mark)"
rapply
assert_eq "rebuild: no chain emptied while its jump was live" "" "$(flushed_live "$mark" "$_live")"
assert_eq "rebuild: the new rules only, once each" "$_want" "$(our_rules)"
# The IPv6 reject (no IPv6 NAT, falling back off), from before its NAT64 exemption.
rremove; touch "$STUB_STATE/ip6tables.nonat"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
rapply
_want="$(our_rules)"
printf '%s\n' '-m owner --uid-owner 3003 -j RETURN' '-p udp --dport 53 -j REJECT' \
    '-p tcp --dport 53 -j REJECT --reject-with tcp-reset' > "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6"
_live="$(live_jumps)"; mark="$(calls_mark)"
rapply
assert_eq "rebuild: IPv6 reject not emptied while its jump was live" "" "$(flushed_live "$mark" "$_live")"
assert_eq "rebuild: the IPv6 reject holds the new rules only" "$_want" "$(our_rules)"
rremove; rm -f "$STUB_STATE/ip6tables.nonat"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
# Rules that cannot be listed: flushed and filled, as before.
rapply
_want="$(our_rules)"
touch "$STUB_STATE/iptables.nolist"
printf '%s\n' '-p udp --dport 53 -j REDIRECT --to-ports 5335' > "$STUB_STATE/iptables/nat/UNBOUND_DNS"
mark="$(calls_mark)"
rapply
calls_after "$mark" | grep -q -- '-t nat -F UNBOUND_DNS$' && pass || fail "rebuild without a listing: flushed"
assert_eq "rebuild without a listing: the new rules only" "$_want" "$(our_rules)"
rm -f "$STUB_STATE/iptables.nolist"; rremove

# --- DNS servers with a link-local IPv6 address (what approute does for them:
# test_apps_kernel.sh) ------------------------------------------------------------
LINKLOCAL="$STUB_STATE/approute.linklocal"
rapply; [ -e "$LINKLOCAL" ] && pass || fail "link-local: on with the redirect"
rremove; [ ! -e "$LINKLOCAL" ] && pass || fail "link-local: off with it"
mark="$(calls_mark)"; rremove
assert_eq "link-local: off already: nothing asked" "" "$(calls_after "$mark" | grep '^approute')"
UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present; passes
# The route goes with its interface, so no pass can take it for granted.
rm -f "$LINKLOCAL"; passes 0; [ -e "$LINKLOCAL" ] && pass || fail "link-local: said again on an ordinary pass"
: > "$STUB_STATE/approute.fail"; log_mark="$(wc -l < "$DATA/log/module.log")"
passes 2
assert_eq "link-local: a failure is logged once" 1 "$(tail -n "+$((log_mark + 1))" "$DATA/log/module.log" | grep -c 'link-local')"
# Failing as the redirect goes too: done on a later pass.
ctl redirect off >/dev/null; [ -e "$LINKLOCAL" ] && pass || fail "link-local: setup: still there"
rm -f "$STUB_STATE/approute.fail"; passes 0
[ ! -e "$LINKLOCAL" ] && pass || fail "link-local: off on a pass after the redirect"
ctl redirect on >/dev/null; [ -e "$LINKLOCAL" ] && pass || fail "link-local: on again"
ctl stop >/dev/null; wait_for 10 daemon_gone
[ ! -e "$LINKLOCAL" ] && pass || fail "link-local: off at a stop"
# IPv6 DNS that is not redirected needs nothing.
touch "$STUB_STATE/ip6tables.nonat"; mark="$(calls_mark)"; rapply
assert_eq "link-local: no IPv6 NAT: nothing asked" "" "$(calls_after "$mark" | grep '^approute linklocal')"
rremove; rm -f "$STUB_STATE/ip6tables.nonat"

# --- the Wi-Fi login app: exempt before the first unlock, and followed -------------
# At boot the supervisor starts before the phone is first unlocked, while the
# names in /data/data and /data/user/N are still encrypted: the app's uid is
# read from its device-encrypted folder (/data/user_de/N/PKG), there from
# the start. A maintenance pass rebuilds our rules when the uids change
# (another user added or removed, the app installed later), with no moment
# in which a chain is empty.
_lpkg=com.google.android.captiveportallogin
mkdir -p "$TMP/userde/0/$_lpkg" "$TMP/locked"; chown 10123 "$TMP/userde/0/$_lpkg"
UNBOUND_APPDATA="$TMP/locked" UNBOUND_USERDATA="$TMP/locked" UNBOUND_MAINT=2 \
    sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present || fail "login app: setup: redirect up"
assert_contains "login app exempt before the first unlock" "--uid-owner 10123 -j RETURN" \
    "$(cat "$STUB_STATE/iptables/nat/UNBOUND_DNS")"
log_mark="$(wc -l < "$DATA/log/module.log")"; _live="$(live_jumps)"; mark="$(calls_mark)"
mkdir -p "$TMP/userde/11/$_lpkg"; chown 1110123 "$TMP/userde/11/$_lpkg"     # a user added
# Logged once every rule is rebuilt.
wait_for 10 new_log_has 'redirect: rebuilt, as the apps it lets past changed' && pass \
    || fail "login app: rebuilt at a maintenance pass, and logged"
for _c in iptables/nat/UNBOUND_DNS ip6tables/nat/UNBOUND_DNS iptables/filter/UNBOUND_DOT ip6tables/filter/UNBOUND_DOT; do
    grep -q -- '--uid-owner 1110123 -j RETURN' "$STUB_STATE/$_c" && pass || fail "login app: a new user's copy exempt in $_c"
done
assert_eq "login app: no chain emptied while its jump was live" "" "$(flushed_live "$mark" "$_live")"
# Once: the next maintenance passes leave the rules alone.
sleep 1; mark="$(calls_mark)"; sleep 5
calls_after "$mark" | grep -q -- '-A UNBOUND_DNS ' && fail "login app: rebuilt again although nothing changed" || pass
rm -rf "$TMP/userde/11"                                                       # the user removed
wait_for 10 eval '! grep -q 1110123 "$STUB_STATE/iptables/nat/UNBOUND_DNS"' && pass \
    || fail "login app: a removed user's uid dropped at a maintenance pass"
ctl stop >/dev/null; wait_for 10 daemon_gone
rm -rf "$TMP/userde" "$TMP/locked"

# --- hot install: the new version's supervisor takes over ------------------------
dpid() { cat "$DATA/run/daemon.pid" 2>/dev/null; }
new_dpid() { new_pid="$(dpid)"; [ -n "$new_pid" ] && [ "$new_pid" != "$1" ] && [ -d "/proc/$new_pid" ]; }
log_mark="$(wc -l < "$DATA/log/module.log")"

# Fresh install: nothing running, it starts one.
ctl takeover >/dev/null 2>&1
wait_for 10 jump_present && pass || fail "takeover: fresh: redirect on"
[ -n "$(dpid)" ] && [ -d "/proc/$(dpid)" ] && pass || fail "takeover: fresh: a supervisor runs"
new_log_has "install: the new version took over without a reboot" && pass \
    || fail "takeover: logged (log: $(tail -n 3 "$DATA/log/module.log"))"

# Update: the running (old) supervisor stops, a new one starts, one only.
# Falling back on, nothing is kept: no marker, as before there was one.
old="$(dpid)"
# An update that waits for a reboot: until then the old version runs on, and its
# Unbound reads its files again at each list update. New ones could end it (a
# port it has not open) or have it refuse apps: the install leaves them alone.
cp -R "$MOD" "$TMP/next"; echo "# the next version" >> "$TMP/next/conf/unbound.conf"
read_files() { ( cd "$DATA" && stat -c '%n %i' unbound.conf runtime.conf options.conf ); }
files_read="$(read_files)"
UNBOUND_MODDIR="$TMP/next" sh "$TMP/next/ctl.sh" setup >/dev/null 2>&1 && pass || fail "update for later: set-up"
assert_eq "update for later: what the running Unbound reads stays" "$files_read" "$(read_files)"
rm -f "$TMP/takeover.done"
{ ctl takeover >/dev/null 2>&1; : > "$TMP/takeover.done"; } & _tkp=$!
_seen=0; _i=0
while [ ! -f "$TMP/takeover.done" ] && [ "$_i" -lt 900 ]; do
    [ -e "$DATA/run/takeover" ] && _seen=1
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
[ "$(read_files)" != "$files_read" ] && pass || fail "takeover: update: the new supervisor wrote its own"
assert_eq "takeover: update: one supervisor" 1 "$(supervisors)"
assert_contains "takeover: update: status" '"redirect_active":true' "$(ctl status)"

# An old supervisor that does not stop is killed after UNBOUND_TAKEOVER_WAIT.
ctl stop >/dev/null; wait_for 10 daemon_gone
sh -c 'trap "" TERM; while :; do sleep 1; done; :' ctl.sh & _stuck=$!
echo "$_stuck" > "$DATA/run/daemon.pid"
log_mark="$(wc -l < "$DATA/log/module.log")"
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
mark="$(calls_mark)"; log_mark="$(wc -l < "$DATA/log/module.log")"; ctl takeover >/dev/null 2>&1
wait_for 30 new_dpid "$old" && pass || fail "fail closed: takeover: a new supervisor"
wait_for 10 new_log_has 'redirect: on' || fail "fail closed: takeover: the new supervisor applies the redirect"
assert_eq "fail closed: takeover never removed the redirect" "" \
    "$(calls_after "$mark" | grep -- '-t nat -D OUTPUT -j UNBOUND_DNS')"
assert_eq "fail closed: takeover: no chain emptied while its jump was live" "" "$(flushed_live "$mark" "$_live")"
assert_eq "fail closed: takeover: the chains hold each rule once" "$_rules0" "$(our_rules)"
jump_present && pass || fail "fail closed: takeover: redirect on"
[ -e "$DATA/run/takeover" ] && fail "fail closed: takeover: marker gone" || pass
ctl stop >/dev/null; wait_for 10 daemon_gone
jump_absent && pass || fail "fail closed: stop still removes the redirect"
ctl start >/dev/null
wait_for 10 jump_present || fail "fail closed: stuck: setup: redirect on"
sh -c 'trap "" TERM; while :; do sleep 1; done; :' ctl.sh & _stuck=$!
kill -9 "$(dpid)" 2>/dev/null; sleep 1
echo "$_stuck" > "$DATA/run/daemon.pid"
_rules0="$(our_rules)"; _live="$(live_jumps)"
mark="$(calls_mark)"; log_mark="$(wc -l < "$DATA/log/module.log")"
UNBOUND_TAKEOVER_WAIT=2 ctl takeover >/dev/null 2>&1
kill -9 "$_stuck" 2>/dev/null; wait "$_stuck" 2>/dev/null   # never hang on a failure
wait_for 10 new_dpid "$_stuck" && pass || fail "fail closed: stuck: a new supervisor"
wait_for 10 new_log_has 'redirect: on' || fail "fail closed: stuck: the new supervisor applies the redirect"
assert_eq "fail closed: stuck: never removed the redirect" "" \
    "$(calls_after "$mark" | grep -- '-t nat -D OUTPUT -j UNBOUND_DNS')"
assert_eq "fail closed: stuck: no chain emptied while its jump was live" "" "$(flushed_live "$mark" "$_live")"
assert_eq "fail closed: stuck: the chains hold each rule once" "$_rules0" "$(our_rules)"
jump_present && pass || fail "fail closed: stuck: redirect on"
[ -e "$DATA/run/takeover" ] && fail "fail closed: stuck: marker gone" || pass
# A supervisor that stops for such a takeover leaves the module list to the
# new one: it does not say apps use the network's DNS, as the redirect stays.
wait_for 10 eval 'desc | grep -q "Running ·"' || fail "fail closed: exit: running first (module list shows: $(desc))"
: > "$DATA/run/takeover"; kill "$(dpid)"; wait_for 10 daemon_gone
jump_present && pass || fail "fail closed: exit for a takeover: redirect kept"
assert_not_contains "fail closed: exit for a takeover: module list not 'Stopped'" "Stopped · Apps use the network's DNS" "$(desc)"
rm -f "$DATA/run/takeover"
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
log_mark="$(wc -l < "$DATA/log/module.log")"
UNBOUND_POLL=60 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
wait_for 10 new_log_has "checking for disable every 10 s" && pass || fail "fallback logged: $(tail -n 5 "$DATA/log/module.log")"
touch "$MOD/disable"
wait_for 14 daemon_gone && pass || fail "disable noticed within the fallback interval"
assert_eq "module list: the description as installed once disabled (no inotifyd)" "$BASE" "$(desc)"
rm -f "$MOD/disable" "$STUB_STATE/no-inotifyd"

done_testing
