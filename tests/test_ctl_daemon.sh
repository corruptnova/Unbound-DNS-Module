#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): the supervisor's status, notifications,
# kernels without IPv6 NAT or the string match, falling back off, busybox ash.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

# --- daemon: status in the module list ----------------------------------------------
# "Starting" until Unbound answers. What ctl.sh changes shows at once, not
# at the next check (60 s here).
echo 3 > "$STUB_STATE/start-delay"
UNBOUND_POLL=60 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_desc 2 "Starting" "module list: starting"
wait_for 10 jump_present
rm -f "$STUB_STATE/start-delay"
wait_desc 3 "$RUNNING · $(blocked_now)" "module list: running"
c0="$(cat "$DATA/blocklist.count")"
ctl block-add status.example >/dev/null
assert_eq "one more blocked" "$((c0 + 1))" "$(cat "$DATA/blocklist.count")"
wait_desc 3 "$RUNNING · $(blocked_now)" "module list: a list edit shows at once"
ctl block-remove status.example >/dev/null
wait_desc 3 "$RUNNING · $(blocked_now)" "module list: and so does undoing it"
[ "$(grep -c "$(printf '\t1\t')" "$DATA/lists/sources.list")" -gt 0 ] && pass || fail "test needs an enabled list"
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
wake; sleep 1; wake; sleep 1; passes 1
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
logged "notify: Blocking is off on this network" && pass || fail "post logged"
sleep 4; passes 1
assert_eq "posted once while it lasts" "$((n0 + 1))" "$(posts)"
# Over; the same kind again within 6 hours is not posted again.
echo 3 > "$STUB_STATE/probe"
wait_for 10 jump_present
wait_for 10 not_bypassed || fail "resolves again (notifications)"
echo none > "$STUB_STATE/probe"; counts 30 30
wait_for 10 bypassed || fail "held off again (notifications)"
sleep 5; passes 1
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
sleep 5; passes 1
assert_eq "nothing posted with notifications off" "$n1" "$(posts)"
# Turned on while the problem lasts: posted then. A blocklist that did not
# load: its report is what is posted.
assert_contains "notifications on again" '"applied":true' "$(ctl settings-apply NOTIFY=1)"
assert_eq "the default is not stored" "" "$(grep '^NOTIFY=' "$DATA/settings.conf")"
wait_for 10 posted_more "$n1" && pass || fail "a problem that began with notifications off is posted once they are on"
assert_eq "blocklist: what is posted" \
    "$(post_line "The blocklist did not load" "$(cat "$DATA/run/blocklist.error")")" "$(last_post)"
ctl block-remove too-big.example >/dev/null
# Unbound that keeps failing to start.
n1="$(posts)"
echo BROKEN >> "$DATA/custom.conf"
ctl restart >/dev/null
wait_for 15 posted_more "$n1" && pass || fail "Unbound that does not start is posted"
assert_eq "not running: what is posted" \
    "$(post_line "Unbound DNS is not running" "Unbound keeps failing to start, so apps use the network's DNS without blocking. The module's WebUI shows why.")" \
    "$(last_post)"
sed -i '/BROKEN/d' "$DATA/custom.conf"
ctl restart >/dev/null
wait_for 10 jump_present
# Posting refused: logged, and not tried again while the problem lasts.
ctl stop >/dev/null
touch "$STUB_STATE/cmd.fail"
health_daemon
n1="$(posts)"
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 posted_more "$n1" && pass || fail "a post was tried"
sleep 4; passes 1
assert_eq "a refused post is not tried again while it lasts" "$((n1 + 1))" "$(posts)"
logged "notify: could not post: Blocking is off on this network" && pass || fail "refused post logged"
rm -f "$STUB_STATE/cmd.fail"; echo 3 > "$STUB_STATE/probe"
# Android 9 has no command for it: nothing is run.
ctl stop >/dev/null
echo 28 > "$STUB_STATE/sdk"
health_daemon
n1="$(grep -c 'notification post' "$STUB_STATE/calls.log")"
echo none > "$STUB_STATE/probe"; counts 10 10
logged "notify: not posted, as Android before 10 cannot: Blocking is off" && pass \
    || fail "Android 9: not posted, and logged"
assert_eq "Android 9: cmd not run" "$n1" "$(grep -c 'notification post' "$STUB_STATE/calls.log")"
rm -f "$STUB_STATE/sdk"; echo 3 > "$STUB_STATE/probe"
ctl stop >/dev/null
unset UNBOUND_HEALTH UNBOUND_HEALTH_RETRY

# Lists whose downloads keep failing. Each list keeps since when.
failing_of() { sed -n 's/^failing=//p' "$DATA/lists/cache/$1.meta"; }
lid="$(cut -f1 "$DATA/lists/sources.list" | head -n 1)"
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
sleep 5; passes 1
assert_eq "lists failing for less than a day: not posted" "$n1" "$(posts)"
ctl stop >/dev/null
# For a day (0 seconds here): posted.
list_count="$(grep -c "$(printf '\t1\t')" "$DATA/lists/sources.list")"
first="$(grep "$(printf '\t1\t')" "$DATA/lists/sources.list" | head -n 1 | cut -f3)"
UNBOUND_NOTIFY_LISTS_AFTER=0 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 posted_more "$n1" && pass || fail "lists failing for a day are posted"
if [ "$list_count" = 1 ]; then
    want="$(post_line "A blocklist does not download" "\"$first\" has failed to download for a day. The module's WebUI shows why.")"
else
    want="$(post_line "$list_count blocklists do not download" "\"$first\" and $((list_count - 1)) more have failed to download for a day. The module's WebUI shows why.")"
fi
assert_eq "lists: what is posted" "$want" "$(last_post)"
ctl stop >/dev/null
rm -f "$STUB_STATE/curl.fail"
ctl update-lists --force >/dev/null 2>&1
assert_eq "a download that works ends it" "" "$(failing_of "$lid")"
unset UNBOUND_NOTIFY_AFTER

# --- daemon: kernel without IPv6 NAT ---------------------------------------------
touch "$STUB_STATE/ip6tables.nonat"
# The DNS-over-TLS block is a filter-table rule, which needs no NAT: IPv6
# port 853 is blocked here all the same, or apps would get past Unbound.
v6_dot_present() { grep -qx -- '-j UNBOUND_DOT' "$STUB_STATE/ip6tables/filter/OUTPUT" 2>/dev/null \
    && grep -q -- '--dport 853 -j REJECT' "$STUB_STATE/ip6tables/filter/UNBOUND_DOT" 2>/dev/null; }
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present && pass || fail "ipv4 redirect without ipv6 nat"
assert_contains "status ipv6 unsupported" '"ipv6":"unsupported"' "$(ctl status)"
v6_dot_present && pass || fail "no ipv6 nat: IPv6 DNS-over-TLS blocked all the same"
assert_eq "no ipv6 nat: packets without a socket let through the IPv6 DNS-over-TLS block" ok \
    "$(socketless_ok "$STUB_STATE/ip6tables/filter/UNBOUND_DOT")"
ctl stop >/dev/null
v6_dot_present && fail "no ipv6 nat: Stop removes the IPv6 DNS-over-TLS block" || pass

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
nat64_v6="! -s ::1 -p udp --dport 53 -m string --algo bm --icase --from 60 --to 75 --hex-string |08|ipv4only|04|arpa|00| -m string --algo bm --icase --from 61 --to 65535 ! --hex-string |08|ipv4only|04|arpa|00| -j RETURN"
assert_eq "fail closed: NAT64 discovery exempt from the IPv6 reject, after the uids, before the rejects" ok \
    "$(awk -v rule="$nat64_v6" '/--uid-owner/ { uids = NR } $0 == rule { nat64 = NR } /REJECT/ && !reject { reject = NR }
        END { if (uids && nat64 > uids && nat64 < reject) print "ok"; else print "uids to " uids ", NAT64 at " nat64 ", rejects from " reject }' \
        "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6")"
assert_contains "diag: the IPv6 reject chain" "-- ip6tables filter UNBOUND_DNS6" "$(ctl diag)"
rm -f "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6"; : > "$STUB_STATE/ip6tables/filter/OUTPUT"   # another app flushed them
wait_for 10 v6_block_present && pass || fail "fail closed: the IPv6 reject put back"
wait_for 10 v6_dot_present && pass || fail "no ipv6 nat: the IPv6 DNS-over-TLS block put back"
# Emptied, its jump left in place: refilled too.
ip6tables -w -F UNBOUND_DNS6
wait_for 10 v6_block_present && pass || fail "fail closed: the emptied IPv6 reject refilled"
# While Unbound is down the reject stays, and is put back, as the redirect
# is; so it is from the supervisor's start while Unbound cannot start.
echo 1000 > "$STUB_STATE/start-fails"; kill "$(cat "$DATA/run/unbound.pid")"
wait_for 10 eval 'ctl status | grep -q "\"running\":false"' || fail "fail closed, no IPv6 NAT: Unbound down"
v6_block_present && pass || fail "fail closed: IPv6 DNS still rejected while Unbound is down"
assert_contains "fail closed: status says ipv6 blocked while Unbound is down" '"ipv6":"blocked"' "$(ctl status)"
rm -f "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6"; : > "$STUB_STATE/ip6tables/filter/OUTPUT"
wait_for 10 v6_block_present && pass || fail "fail closed: the IPv6 reject put back while Unbound is down"
ctl stop >/dev/null
v6_block_present && fail "fail closed: Stop removes the IPv6 reject" || pass
UNBOUND_POLL=1 UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 v6_block_present && pass || fail "fail closed: IPv6 DNS rejected from the start while Unbound cannot start"
rm -f "$STUB_STATE/start-fails"; : > "$DATA/run/restart"
wait_for 20 eval 'ctl status | grep -q "\"running\":true"' || fail "fail closed, no IPv6 NAT: Unbound up again"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
wait_for 10 eval '! v6_block_present' && pass || fail "falling back on: IPv6 DNS not rejected"
wait_for 10 eval 'ctl status | grep -q "\"ipv6\":\"unsupported\""' && pass || fail "falling back on: ipv6 unsupported again"
v6_dot_present && pass || fail "falling back on: IPv6 DNS-over-TLS still blocked"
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
log_mark="$(wc -l < "$DATA/log/module.log")"
UNBOUND_POLL=1 UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present || fail "v6 reject fails: redirect up"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
wait_for 10 new_log_has "could not reject IPv6 DNS" || fail "v6 reject fails: logged"
mark="$(calls_mark)"; sleep 7
assert_eq "v6 reject fails: logged once over several passes" 1 "$(new_log_count 'could not reject IPv6 DNS')"
[ "$(calls_after "$mark" | grep -c '^ip6tables .*-N UNBOUND_DNS6')" -le 4 ] && pass || fail "v6 reject fails: not retried on every pass"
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
mark="$(calls_mark)"; said="$(ctl settings-apply NETWORK_FALLBACK=0)"
assert_contains "falling back off: applied" '"applied":true' "$said"
assert_eq "falling back off: no reload or restart" 0 "$(reloads_since "$mark")"
assert_contains "falling back off: status says so" '"network_fallback":false' "$(ctl status)"
log_mark="$(wc -l < "$DATA/log/module.log")"
# Kept down: every start fails (written first, so no start can win the race).
echo 1000 > "$STUB_STATE/start-fails"; kill "$(cat "$DATA/run/unbound.pid")"
wait_for 10 eval 'ctl status | grep -q "\"running\":false"' || fail "fail closed: Unbound down"
jump_present && pass || fail "fail closed: redirect kept while Unbound is down"
wait_for 5 new_log_has 'redirect: kept while Unbound is not running (falling back is off)' && pass || fail "fail closed: logged"
sleep 3; passes 1                                                     # a pass a second here, each with a failed start
assert_eq "fail closed: logged once over several passes" 1 "$(new_log_count 'redirect: kept while Unbound is not running')"
iptables -w -t nat -D OUTPUT -j UNBOUND_DNS                 # another app removed it
wait_for 5 jump_present && pass || fail "fail closed: put back while Unbound is down"
ctl redirect off >/dev/null; wait_for 10 jump_absent && pass || fail "fail closed: Action still turns the redirect off"
said="$(ctl redirect on)"; wait_for 10 jump_present && pass || fail "fail closed: redirect back on while Unbound is down"
assert_eq "fail closed: redirect on says so while Unbound is down" "redirect: on" "$said"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
wait_for 10 jump_absent && pass || fail "falling back on while Unbound is down: redirect removed"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null; wait_for 10 jump_present || fail "fail closed again"
# Unbound recovers (the supervisor's own start), then a second outage: the
# redirect is kept again, never removed meanwhile, and logged again, once.
log_mark="$(wc -l < "$DATA/log/module.log")"
rm -f "$STUB_STATE/start-fails"; : > "$DATA/run/restart"
wait_for 20 new_log_has 'unbound: running (pid' || fail "fail closed: recovers before a second outage"
log_mark="$(wc -l < "$DATA/log/module.log")"; mark="$(calls_mark)"
echo 1000 > "$STUB_STATE/start-fails"; kill "$(cat "$DATA/run/unbound.pid")"
wait_for 10 eval 'ctl status | grep -q "\"running\":false"' || fail "fail closed: second outage: Unbound down"
wait_for 5 new_log_has 'redirect: kept while Unbound is not running' && pass || fail "fail closed: second outage: logged again"
sleep 3; passes 1
jump_present && pass || fail "fail closed: second outage: redirect kept"
assert_eq "fail closed: second outage: redirect never removed" "" \
    "$(calls_after "$mark" | grep -- '-t nat -D OUTPUT -j UNBOUND_DNS')"
assert_eq "fail closed: second outage: logged once" 1 "$(new_log_count 'redirect: kept while Unbound is not running')"
ctl stop >/dev/null; jump_absent && pass || fail "fail closed: Stop removes the redirect"
# So does disabling the module in the manager.
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present || fail "fail closed: redirect while Unbound cannot start"
touch "$MOD/disable"
wait_for 10 eval '[ ! -f "$DATA/run/daemon.pid" ]' || fail "fail closed: supervisor stops when the module is disabled"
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
    _ub0="$(cat "$DATA/run/unbound.pid" 2>/dev/null)"
    echo 12 > "$STUB_STATE/start-delay"; kill "$_ub0"
    wait_for 10 eval '_ub1="$(cat "$DATA/run/unbound.pid" 2>/dev/null)"; [ -n "$_ub1" ] && [ "$_ub1" != "$_ub0" ] && [ -d "/proc/$_ub1" ]'
}
start_over() { wait_for 20 eval '[ -f "$STUB_STATE/unbound.pid" ]'; }
UNBOUND_START_TIMEOUT=30 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present || fail "way out: redirect up"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
slow_start || fail "way out: a slow start (Action)"
jump_present && pass || fail "way out: redirect kept while Unbound starts"
started="$(date +%s)"; said="$(ctl redirect off)"; took=$(( $(date +%s) - started ))
assert_eq "way out: redirect off while Unbound starts says so" "redirect: off" "$said"
[ "$took" -le 5 ] && pass || fail "way out: redirect off while Unbound starts acts at once (took $took s)"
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
wait_for 25 eval '[ ! -f "$DATA/run/daemon.pid" ]' || fail "way out: supervisor stops once the start is over"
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
echo 1000 > "$STUB_STATE/start-fails"; kill "$(cat "$DATA/run/unbound.pid")"
wait_desc 10 "⚠ Not running · DNS is blocked until Unbound runs (falling back is off)" "say so: module list while Unbound is down"
wait_for 15 posted_more "$n1" && pass || fail "say so: Unbound that does not start is posted"
assert_eq "say so: what is posted" \
    "$(post_line "Unbound DNS is not running" "Unbound keeps failing to start, and falling back to the network's DNS is off, so DNS is blocked until it runs. The module's WebUI shows why.")" \
    "$(last_post)"
said="$(sh "$MOD/action.sh")"                      # Action: redirect off
assert_contains "say so: Action turns the redirect off" "Apps now use the network's DNS" "$said"
said="$(sh "$MOD/action.sh")"                      # Action: redirect on again
assert_contains "say so: Action back on, Unbound down" "DNS is blocked until Unbound runs, as falling back to the network's DNS is off." "$said"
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
echo 1000 > "$STUB_STATE/start-fails"; kill "$(cat "$DATA/run/unbound.pid")"
wait_for 10 eval 'ctl status | grep -q "\"running\":false"' || fail "say so: Unbound down after the hold"
[ -f "$DATA/run/bypass" ] && pass || fail "say so: the hold is still there once Unbound is down"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
wait_for 10 jump_present && pass || fail "say so: redirect applied once falling back is off"
[ -f "$DATA/run/bypass" ] && fail "say so: no stale hold under fail closed" || pass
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
    bb_pid() { cat "$DATA/run/daemon.pid" 2>/dev/null; }
    bb_cpu() { awk '{ print $14 + $15 }' "/proc/$(bb_pid)/stat" 2>/dev/null; }
    # bb_idle WHEN: the supervisor takes next to no CPU for 3 s.
    bb_idle() {
        _c0="$(bb_cpu)"; sleep 3; _c1="$(bb_cpu)"
        [ -n "$_c0" ] && [ -n "$_c1" ] && [ $((_c1 - _c0)) -lt 100 ] && pass \
            || fail "busybox supervisor: idle $1 (${_c0:-?} to ${_c1:-?} ticks in 3 s)"
    }
    # bb_term WHAT: SIGTERM stops the supervisor, and a fresh shell cleans up.
    bb_term() {
        log_mark="$(wc -l < "$DATA/log/module.log")"; blackbox_pid="$(bb_pid)"
        kill "$blackbox_pid"
        wait_for 15 eval '[ ! -d "/proc/$blackbox_pid" ]' && pass || fail "busybox supervisor: $1: SIGTERM stops it"
        logged 'daemon: stopped' && pass || fail "busybox supervisor: $1: SIGTERM: daemon: stopped logged"
        ctl status | grep -q '"running":false' && pass || fail "busybox supervisor: $1: SIGTERM: no Unbound left behind"
        jump_absent && pass || fail "busybox supervisor: $1: SIGTERM: the redirect removed"
        [ ! -e "$DATA/run/daemon.pid" ] && pass || fail "busybox supervisor: $1: SIGTERM: its pid file removed"
        [ -d "/proc/$blackbox_pid" ] && kill -9 "$blackbox_pid" 2>/dev/null
        ctl stop >/dev/null
    }
    log_mark="$(wc -l < "$DATA/log/module.log")"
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
    log_mark="$(wc -l < "$DATA/log/module.log")"
    kill -9 "$(cat "$STUB_STATE/unbound.pid")"
    logged "unbound: running" && pass || fail "busybox supervisor: Unbound's end noticed at once"
    bb_idle "after Unbound's restart"
    bb_term "started at boot"

    # A hot install after the old supervisor was killed with kill -9: the new
    # one runs alone, idle and awake, and what the old one held is let go.
    bbctl daemon >/dev/null 2>&1 &
    wait_for 15 jump_present || fail "busybox supervisor: kill -9: setup: redirect up"
    _old="$(bb_pid)"
    wait_for 5 eval '[ -s "$DATA/run/daemon.sleep" ]'      # between passes
    _oldsl="$(cat "$DATA/run/daemon.sleep")"
    kill -9 "$_old"; wait_for 5 eval '[ ! -d "/proc/$_old" ]'
    # Its sleep (a fork, with its command line) would end within a poll, 30 s
    # here. Its Unbound's keeper must end with that Unbound, which the
    # takeover stops: the count of supervisors below checks that.
    kill "$_oldsl" 2>/dev/null
    mkdir "$DATA/run/update.lock" && echo "$_old" > "$DATA/run/update.lock/pid"     # held when killed
    printf ' /192.168.1.1 ' > "$STUB_STATE/dns-servers"      # on Wi-Fi with a DNS server
    log_mark="$(wc -l < "$DATA/log/module.log")"
    bbctl takeover >/dev/null 2>&1
    wait_for 15 eval '[ -n "$(bb_pid)" ] && [ "$(bb_pid)" != "$_old" ] && [ -d "/proc/$(bb_pid)" ]' && pass \
        || fail "busybox supervisor: kill -9: a new one took over"
    wait_for 10 jump_present && pass || fail "busybox supervisor: kill -9: redirect on"
    bb_under "after a hot install"
    supervisor_count="$(supervisors)"
    [ "$supervisor_count" = 1 ] && pass || {
        fail "busybox supervisor: kill -9: one supervisor ($supervisor_count)"
        ps -eo pid,ppid,stat,etime,args | grep "[c]tl\.sh daemon" >&2
    }
    logged 'local names: asking 192\.168\.1\.1 ' && pass \
        || fail "busybox supervisor: kill -9: local names"
    bb_idle "after the takeover"
    started="$(date +%s)"
    ctl rebuild >/dev/null 2>&1 && [ $(( $(date +%s) - started )) -lt 10 ] && pass \
        || fail "busybox supervisor: kill -9: the old one's lock does not block"
    # A switch to mobile data (its addresses change), seen by the next pass.
    log_mark="$(wc -l < "$DATA/log/module.log")"
    cp "$TMP/fib_trie" "$TMP/fib_trie.bb"
    sed 's/192\.168\.1\.23$/192.168.1.99/' "$TMP/fib_trie.bb" > "$TMP/fib_trie.new" && mv -f "$TMP/fib_trie.new" "$TMP/fib_trie"
    echo CELLULAR > "$STUB_STATE/transport"; wake
    logged 'local names: off (mobile data)' && pass \
        || fail "busybox supervisor: kill -9: local names after a switch to mobile data"
    bb_term "after a takeover"
    mv -f "$TMP/fib_trie.bb" "$TMP/fib_trie"; rm -f "$STUB_STATE/transport" "$STUB_STATE/dns-servers"

    # Started by the busybox itself but not in its standalone mode (by hand,
    # or the emulator test's ctl helper): ctl.sh switches once more, so that
    # awk, sed and the rest are the busybox's own, not Android's.
    env -u ASH_STANDALONE PATH="$TMP/bbsh:$PATH" UNBOUND_NO_BUSYBOX_REEXEC='' UNBOUND_BUSYBOX="$bb_path" \
        UNBOUND_POLL=30 "$bb_path" sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
    wait_for 15 jump_present || fail "busybox supervisor: no standalone mode: setup: redirect up"
    bb_under "started by it without standalone mode"
    tr '\0' '\n' < "/proc/$(bb_pid)/environ" | grep -qx 'ASH_STANDALONE=1' && pass \
        || fail "busybox supervisor: started without standalone mode: switched to it"
    bb_term "started without standalone mode"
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

# --- Unbound's pid file gone while a new Unbound starts ---------------------------------
# ctl.sh stops Unbound for a restart; the supervisor, woken by its end, starts
# the next one at once. The old pid's file must not take the new pid with it.
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 15 jump_present || fail "pid file: the redirect is up"
# The moment between stop_unbound's look at the file and its rm: it looks, and
# reads the old pid, but by then the supervisor has written the new one.
new_unbound="$(cat "$DATA/run/unbound.pid")"
(
    MODDIR="$MOD"; UNBOUND_MODDIR="$MOD"; UNBOUND_DATA="$DATA"
    . "$MOD/lib/common.sh"; . "$MOD/lib/daemon.sh"
    unbound_pid() { echo 999999999; }
    stop_unbound
)
assert_eq "pid file: a stop leaves the next Unbound's alone" "$new_unbound" "$(cat "$DATA/run/unbound.pid" 2>/dev/null)"
# And should it vanish all the same (or stay empty, on a full /data), the
# supervisor finds its Unbound without it, and writes it again.
running_again() {
    _ub1="$(cat "$DATA/run/unbound.pid" 2>/dev/null)"
    [ -n "$_ub1" ] && [ "$_ub1" != "$_ub0" ] && [ "$_ub1" = "$(cat "$STUB_STATE/unbound.pid" 2>/dev/null)" ] && jump_present
}
# unbounds: how many of this test's Unbounds run.
unbounds() {
    _count=0
    for _process in /proc/[0-9]*; do
        # No grep: its own command line would match.
        case "$(cat "$_process/cmdline" 2>/dev/null | tr '\000' ' ')" in *"$MOD/bin/unbound -d"*) _count=$((_count + 1)) ;; esac
    done
    echo "$_count"
}
for how in gone empty; do
    _ub0="$(cat "$STUB_STATE/unbound.pid")"
    (
        until _pid="$(cat "$DATA/run/unbound.pid" 2>/dev/null)"; [ -n "$_pid" ] && [ "$_pid" != "$_ub0" ]; do :; done
        if [ "$how" = gone ]; then rm -f "$DATA/run/unbound.pid"; else true > "$DATA/run/unbound.pid"; fi
    ) &
    _thief=$!
    kill "$_ub0"
    wait_for 15 running_again && pass || fail "pid file $how during a start: Unbound and the redirect are back"
    kill "$_thief" 2>/dev/null; wait "$_thief" 2>/dev/null
    assert_eq "pid file $how during a start: one Unbound" 1 "$(unbounds)"
done
# Nor does it stay away when that happens once the supervisor has read it.
pid_there() { [ "$(cat "$DATA/run/unbound.pid" 2>/dev/null)" = "$(cat "$STUB_STATE/unbound.pid")" ]; }
for how in gone empty; do
    _ub0="$(cat "$STUB_STATE/unbound.pid")"
    if [ "$how" = gone ]; then rm -f "$DATA/run/unbound.pid"; else true > "$DATA/run/unbound.pid"; fi
    wait_for 10 pid_there && pass || fail "pid file $how while Unbound runs: written again"
    assert_eq "pid file $how while Unbound runs: that one goes on" "$_ub0" "$(cat "$STUB_STATE/unbound.pid")"
done
ctl stop >/dev/null

# --- a wake just as the supervisor goes to sleep ------------------------------------------
# Its child has the supervisor's own traps for a moment, and a SIGTERM then is
# lost: the sleep went on to its end, and the wake waited for that (30 s).
cat > "$TMP/nap.sh" <<'X'
. "$MOD/lib/common.sh"; . "$MOD/lib/daemon.sh"
trap '' USR1; trap 'exit 3' TERM INT
for _n in 1 2 3 4 5; do true > "$RUN/wake"; nap 4; done
[ ! -e "$RUN/daemon.sleep" ] && echo woken
X
started="$(date +%s)"
assert_eq "wake while falling asleep: runs through" woken "$(MOD="$MOD" sh "$TMP/nap.sh" 2>/dev/null)"
[ $(( $(date +%s) - started )) -lt 4 ] && pass || fail "wake while falling asleep: not lost (five sleeps of 4 s took $(( $(date +%s) - started )) s)"
rm -f "$DATA/run/wake"

done_testing
