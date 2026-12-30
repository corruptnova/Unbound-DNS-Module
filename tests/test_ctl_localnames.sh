#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): local network names.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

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
zones_to() { for zones_before in $ln_fixed $ln_reverse $ln_extra; do echo "$zones_before +i $*"; done | sort; }
zones_now() { sort "$STUB_STATE/ub.zones" 2>/dev/null; }
zones_are() { [ "$(zones_now)" = "$(zones_to "$@")" ]; }
no_zones() { [ ! -s "$STUB_STATE/ub.zones" ]; }
lifted_now() { sort "$STUB_STATE/ub.lifted" 2>/dev/null | tr '\n' ' '; }
lifted_all() { [ "$(lifted_now)" = "$(for zones_before in home.arpa. $ln_reverse; do echo "$zones_before"; done | sort | tr '\n' ' ')" ]; }
lifted_none() { [ ! -s "$STUB_STATE/ub.lifted" ]; }
# before A B: both calls made since $mark, A first.
line_no() { calls_after "$mark" | grep -nFx -- "$1" | head -n 1 | cut -d: -f1; }
before() { _b1="$(line_no "$1")"; _b2="$(line_no "$2")"; [ -n "$_b1" ] && [ -n "$_b2" ] && [ "$_b1" -lt "$_b2" ]; }
proves() { grep -c "^dropexec prove 9999 9999 3003 5335 $1 10\$" "$STUB_STATE/calls.log"; }
proved_since() { calls_after "$mark" | sed -n 's/^dropexec prove 9999 9999 3003 5335 \([^ ]*\) 10$/\1/p' | sort | tr '\n' ' ' | sed 's/ $//'; }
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
first_mark="$(calls_mark)"; mark="$first_mark"; log_mark="$(wc -l < "$DATA/log/module.log")"
ln_daemon
wait_for 10 zones_are 192.168.1.1 && pass \
    || fail "local names: on Wi-Fi, every local zone goes to its DNS server (ub.zones: $(zones_now | tr '\n' '|'))"
wait_for 10 lifted_all && pass || fail "local names: Unbound's own home.arpa and private reverse zones lifted ($(lifted_now))"
# A static zone beats a forward, so the forward goes first and nothing leaks.
for zones_before in 168.192.in-addr.arpa. home.arpa.; do
    before "unbound-control forward_add +i $zones_before 192.168.1.1" "unbound-control local_zone_remove $zones_before" && pass \
        || fail "local names: $zones_before forwarded before it is lifted"
done
calls_after "$mark" | grep -q '^unbound-control local_zone_remove lan\.$' && fail "local names: lan. is not Unbound's own: nothing lifted" || pass
wait_for 5 new_log_has 'local names: asking 192\.168\.1\.1 for lan\. ' && pass \
    || fail "local names: logged ($(tail -n 2 "$DATA/log/module.log"))"

# Mobile data: the forwards go, and Unbound answers its own zones again.
mark="$(calls_mark)"; log_mark="$(wc -l < "$DATA/log/module.log")"
echo CELLULAR > "$STUB_STATE/transport"; fp_change
logged 'local names: off (mobile data)' && pass || fail "local names: mobile data: logged"
no_zones && lifted_none && pass || fail "local names: mobile data: nothing forwarded, Unbound's own zones back ($(lifted_now))"
calls_after "$mark" | grep -qFx 'unbound-control local_zone 168.192.in-addr.arpa. static' && pass \
    || fail "local names: mobile data: 168.192.in-addr.arpa. answered by Unbound again"
before 'unbound-control local_zone 168.192.in-addr.arpa. static' 'unbound-control forward_remove +i 168.192.in-addr.arpa.' \
    && pass || fail "local names: mobile data: Unbound's own zone is back before the forward goes"
calls_after "$mark" | grep -qFx 'unbound-control flush_zone lan.' && pass || fail "local names: mobile data: answers from the Wi-Fi's server flushed"
# A VPN as the default network, or no network: nothing forwarded either.
echo 'WIFI|VPN' > "$STUB_STATE/transport"; fp_change
wait_for 10 new_log_has 'local names: off (VPN)' && no_zones && lifted_none && pass \
    || fail "local names: VPN: nothing forwarded, Unbound's own zones back ($(lifted_now))"
# Neither Wi-Fi nor mobile data (a Bluetooth tether): not called mobile data.
echo BLUETOOTH > "$STUB_STATE/transport"; fp_change
wait_for 10 new_log_has 'local names: off (not Wi-Fi or Ethernet: BLUETOOTH)' && no_zones && lifted_none && pass \
    || fail "local names: Bluetooth: named, nothing forwarded ($(grep 'local names: off' "$DATA/log/module.log" | tail -n 1))"
# The default network's own line not read: its type is not known.
rm -f "$STUB_STATE/transport"; : > "$STUB_STATE/no-default-line"; fp_change
wait_for 10 new_log_has "local names: off (Android did not list this network's type)" && no_zones && lifted_none && pass \
    || fail "local names: line not read: said so ($(grep 'local names: off' "$DATA/log/module.log" | tail -n 1))"
rm -f "$STUB_STATE/no-default-line"
echo none > "$STUB_STATE/default-network"; fp_change
wait_for 10 new_log_has 'local names: off (no network)' && no_zones && lifted_none && pass \
    || fail "local names: no network: nothing forwarded, Unbound's own zones back ($(lifted_now))"
# Back on Wi-Fi.
rm -f "$STUB_STATE/default-network"; fp_change
wait_for 10 eval 'zones_are 192.168.1.1 && lifted_all' && pass || fail "local names: back on Wi-Fi: forwarded again"
# Other servers on the next network: forwarded to them, and what the last
# ones answered is flushed.
mark="$(calls_mark)"; log_mark="$(wc -l < "$DATA/log/module.log")"
printf ' /192.168.2.1 ' > "$STUB_STATE/dns-servers"; fp_change
wait_for 10 new_log_has 'local names: asking 192\.168\.2\.1 for lan\. ' && zones_are 192.168.2.1 && pass \
    || fail "local names: new servers: forwarded to them"
calls_after "$mark" | grep -qFx 'unbound-control flush_zone lan.' && pass || fail "local names: new servers: the old ones' answers flushed"
calls_after "$mark" | grep -q '^unbound-control local_zone' && fail "local names: new servers: what is lifted stays lifted" || pass
lifted_all && pass || fail "local names: new servers: Unbound's own zones still lifted"
assert_eq "local names: no reload or restart for any network change" 0 "$(reloads_since "$first_mark")"
# The same network: not read again (no process on a pass for it).
sleep 3
mark="$(calls_mark)"; sleep 3; passes 1
calls_after "$mark" | grep -q '^dumpsys' && fail "local names: the network not read again while the addresses stay" || pass
# Unbound exits in the middle of a change: nothing more is asked of it, so
# its restart is not held up, and the next one gets every zone.
mark="$(calls_mark)"; old_unbound="$(cat "$STUB_STATE/unbound.pid")"
echo 20.172.in-addr.arpa. > "$STUB_STATE/dies-at"
printf ' /192.168.3.1 ' > "$STUB_STATE/dns-servers"; fp_change
wait_for 15 eval 'new_ub && zones_are 192.168.3.1 && lifted_all' && pass \
    || fail "local names: Unbound gone mid-change: the next one gets every zone"
assert_eq "local names: Unbound gone mid-change: nothing more asked of it" "" \
    "$(calls_after "$mark" | awk '/^unbound-control forward_add \+i 20\.172\.in-addr\.arpa\. / { on = 1; next }
        on && /^dumpsys/ { exit } on' | grep '^unbound-control \(forward\|local_zone\|flush_zone\)')"
printf ' /192.168.2.1 ' > "$STUB_STATE/dns-servers"; fp_change
wait_for 10 zones_are 192.168.2.1 || fail "local names: back to the other servers"

# A reload (settings, Clear DNS cache, a list update) or a restart drops
# the forwards: made again without a network change.
# again: the forwards made again since $mark, after that reload or restart.
again() { calls_after "$mark" | grep -qFx 'unbound-control forward_add +i lan. 192.168.2.1' && zones_are 192.168.2.1 && lifted_all; }
old_unbound="$(cat "$STUB_STATE/unbound.pid")"; mark="$(calls_mark)"
assert_contains "local names: a settings reload" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
wait_for 10 again && pass || fail "local names: forwarded again after a settings reload"
assert_eq "local names: the same Unbound after a settings reload" "$old_unbound" "$(cat "$STUB_STATE/unbound.pid")"
ctl settings-apply PREFETCH=1 >/dev/null; wait_for 10 zones_are 192.168.2.1
mark="$(calls_mark)"
assert_contains "local names: Clear DNS cache" '"ok":true' "$(ctl cache-clear)"
wait_for 10 again && pass || fail "local names: forwarded again after Clear DNS cache"
mark="$(calls_mark)"
assert_ok "local names: a list update" ctl block-add ln-reload.example
wait_for 10 again && pass || fail "local names: forwarded again after a list update"
ctl block-remove ln-reload.example >/dev/null; wait_for 10 zones_are 192.168.2.1
mark="$(calls_mark)"
ctl restart >/dev/null
wait_for 15 eval 'new_ub && again' && pass || fail "local names: forwarded again after a restart"

# The switch: applied at once, without a reload or restart.
old_unbound="$(cat "$STUB_STATE/unbound.pid")"; mark="$(calls_mark)"; log_mark="$(wc -l < "$DATA/log/module.log")"
assert_contains "local names off: applied" '"applied":true' "$(ctl settings-apply LOCAL_NAMES=0)"
wait_for 10 new_log_has 'local names: off (turned off in Settings)' && no_zones && lifted_none && pass \
    || fail "local names off: nothing forwarded, Unbound's own zones back"
assert_eq "local names off: no reload or restart" 0 "$(reloads_since "$mark")"
assert_contains "local names off: kept" '"LOCAL_NAMES":"0"' "$(ctl settings | grep -o '"settings":{[^}]*}')"
mark="$(calls_mark)"; log_mark="$(wc -l < "$DATA/log/module.log")"
assert_contains "local names on: applied" '"applied":true' "$(ctl settings-apply LOCAL_NAMES=1)"
wait_for 10 new_log_has 'local names: asking 192\.168\.2\.1 for lan\. ' && zones_are 192.168.2.1 && lifted_all && pass \
    || fail "local names on: forwarded again"
assert_eq "local names on: no reload or restart" 0 "$(reloads_since "$mark")"
assert_eq "local names on: the same Unbound" "$old_unbound" "$(cat "$STUB_STATE/unbound.pid")"
assert_eq "local names on: the default is not stored" "" "$(grep '^LOCAL_NAMES=' "$DATA/settings.conf")"
diag="$(ctl diag | grep '^local names:')"
assert_contains "diag: local names, its servers and zones" \
    "local names: asking 192.168.2.1 for lan. home.arpa. internal. home. localdomain. 10.in-addr.arpa. 16.172.in-addr.arpa." "$diag"
assert_contains "diag: local names, to the last zone" "31.172.in-addr.arpa. 168.192.in-addr.arpa. d.f.ip6.arpa." "$diag"

# Another network with the same servers (two routers at 192.168.1.1): what
# the last one answered is flushed all the same.
mark="$(calls_mark)"
echo 150 > "$STUB_STATE/default-network"; fp_change
wait_for 10 eval 'calls_after "$mark" | grep -qFx "unbound-control flush_zone lan."' && pass \
    || fail "local names: a new network with the same servers: flushed"
calls_after "$mark" | grep -q '^unbound-control \(forward_add\|forward_remove\|local_zone\)' \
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
log_mark="$(wc -l < "$DATA/log/module.log")"; mark="$(calls_mark)"
ln_ctl 1
wait_for 10 new_log_has 'did not take every change' || fail "local names: failing forward_add: noticed"
if ln_zone 168.192.in-addr.arpa. || ln_lift 168.192.in-addr.arpa.; then
    fail "local names: forward_add fails: the zone is still Unbound's own, not lifted ($(lifted_now))"
else pass; fi
ln_zone home.arpa. && ln_lift home.arpa. && pass || fail "local names: forward_add fails: the other zones still forwarded"
ln_heal
echo '^forward_remove \+i 10\.in-addr\.arpa\.$' > "$STUB_STATE/fail-call"
log_mark="$(wc -l < "$DATA/log/module.log")"; ln_ctl 0
wait_for 10 new_log_has 'did not take every change' || fail "local names: failing forward_remove: noticed"
assert_eq "local names: forward_remove fails: Unbound's own zones all back" "" "$(lifted_now)"
assert_eq "local names: forward_remove fails: only that forward is left" "10.in-addr.arpa. +i 192.168.2.1" "$(zones_now)"
rm -f "$STUB_STATE/fail-call"; ln_ctl 1
wait_for 10 eval 'zones_are 192.168.2.1 && lifted_all' && pass || fail "local names: after a failed forward_remove: forwarded again, lifted again"
echo '^local_zone 10\.in-addr\.arpa\. static$' > "$STUB_STATE/fail-call"
log_mark="$(wc -l < "$DATA/log/module.log")"; mark="$(calls_mark)"; ln_ctl 0
wait_for 10 new_log_has 'did not take every change' || fail "local names: failing local_zone: noticed"
calls_after "$mark" | grep -qFx 'unbound-control forward_remove +i 10.in-addr.arpa.' \
    && fail "local names: local_zone fails: the forward stays while the zone is not back" || pass
assert_eq "local names: local_zone fails: only that zone still lifted and forwarded" \
    "10.in-addr.arpa. 10.in-addr.arpa. +i 192.168.2.1" "$(lifted_now | sed 's/ $//') $(zones_now)"
ln_heal
# The lift fails after a good forward: the zone stays Unbound's own (its
# forward shadowed), and is lifted at the next look.
ln_ctl 0; wait_for 10 eval 'no_zones && lifted_none' || fail "local names: failing lift: off first"
echo '^local_zone_remove 168\.192\.in-addr\.arpa\.$' > "$STUB_STATE/fail-call"
log_mark="$(wc -l < "$DATA/log/module.log")"; ln_ctl 1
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
mark="$(calls_mark)"; log_mark="$(wc -l < "$DATA/log/module.log")"; ln_ctl 1
wait_for 15 eval 'new_log_has "cache: cleared" && zones_are 192.168.2.1 && lifted_all' && pass \
    || fail "local names: a reload mid-change: every zone forwarded and lifted after it ($(lifted_now))"
assert_eq "local names: a reload mid-change: nothing lifted until every zone is made again" "" \
    "$(calls_after "$mark" | awk '/^unbound-control reload$/ { on = 1; next } on && /^dumpsys/ { exit } on' \
        | grep '^unbound-control local_zone_remove')"

# A reload from elsewhere that lands just before a lift (after the check for
# run/localnames.reload) would leave that zone lifted on the reloaded
# Unbound, which forwards nothing: the lift is checked again after it, and
# the zone put back, until the supervisor makes every zone again.
ln_ctl 0; wait_for 10 eval 'no_zones && lifted_none' || fail "local names: a reload before a lift: off first"
echo 168.192.in-addr.arpa. > "$STUB_STATE/reload-before-lift"
mark="$(calls_mark)"; log_mark="$(wc -l < "$DATA/log/module.log")"; ln_ctl 1
wait_for 15 eval 'new_log_has "cache: cleared" && zones_are 192.168.2.1 && lifted_all' && pass \
    || fail "local names: a reload before a lift: every zone forwarded and lifted after it ($(lifted_now))"
assert_eq "local names: a reload before a lift: the zone put back before it is forwarded again" \
    "unbound-control local_zone 168.192.in-addr.arpa. static" \
    "$(calls_after "$mark" | awk '/^unbound-control local_zone_remove 168\.192\.in-addr\.arpa\.$/ { on = 1; next }
        on && /^unbound-control forward_add \+i 168\.192\.in-addr\.arpa\. / { exit }
        on && /^unbound-control local_zone 168\.192\.in-addr\.arpa\. static$/ { print; exit }')"

# Clear DNS cache marks local names for a full redo before its reload and
# again once Unbound answers; a pass in between may already have made every
# zone again on the reloaded Unbound. Turned off before the pass that takes
# the second mark, every zone still goes. Here the supervisor is held while
# the mark and the switch land, so that pass sees both.
ln_ctl 1; wait_for 10 eval 'zones_are 192.168.2.1 && lifted_all' || fail "local names: off after a reload: on first"
supervisor_pid="$(cat "$DATA/run/daemon.pid")"; kill -STOP "$supervisor_pid"
: > "$DATA/run/localnames.reload"; ln_ctl 0
kill -CONT "$supervisor_pid"
wait_for 10 eval 'no_zones && lifted_none' && pass \
    || fail "local names: turned off as a reload is marked done: every zone goes (forwarded: $(zones_now | tr '\n' '|') lifted: $(lifted_now))"
ln_ctl 1; wait_for 10 eval 'zones_are 192.168.2.1 && lifted_all' || fail "local names: off after a reload: on again"

# Zones custom.conf sets itself (a forward-zone, stub-zone, local-zone or
# domain-insecure for it) are left alone: not lifted, forwarded, removed or
# put back. Here a forward of lan, as the shipped custom.conf's example
# had before the module asked the network itself.
cat > "$DATA/custom.conf" <<'EOF'
server:
    domain-insecure: "lan"
forward-zone:
    name: "lan"
    forward-addr: 192.168.1.1
EOF
ln_all="$ln_fixed"; ln_fixed="home.arpa. internal. home. localdomain."
lan_calls() { calls_after "$mark" | grep -E '^unbound-control (forward_add|forward_remove|local_zone_remove|local_zone) (\+i )?lan\.( |$)'; }
mark="$(calls_mark)"; ctl restart >/dev/null
wait_for 15 eval 'new_ub && zones_are 192.168.2.1 && lifted_all' && pass || fail "local names: custom.conf's lan: the other zones forwarded ($(zones_now | head -n 3 | tr '\n' '|'))"
assert_eq "local names: custom.conf's lan: not touched when forwarding" "" "$(lan_calls)"
mark="$(calls_mark)"; log_mark="$(wc -l < "$DATA/log/module.log")"
echo CELLULAR > "$STUB_STATE/transport"; fp_change
wait_for 10 new_log_has 'local names: off (mobile data)' && no_zones && lifted_none && pass || fail "local names: custom.conf's lan: mobile data: the others undone"
assert_eq "local names: custom.conf's lan: not touched on mobile data" "" "$(lan_calls)"
mark="$(calls_mark)"; rm -f "$STUB_STATE/transport"; fp_change
wait_for 10 eval 'zones_are 192.168.2.1 && lifted_all' && pass || fail "local names: custom.conf's lan: back on Wi-Fi: the others forwarded"
assert_eq "local names: custom.conf's lan: not touched coming back" "" "$(lan_calls)"
mark="$(calls_mark)"; ln_ctl 0
wait_for 10 eval 'no_zones && lifted_none' && pass || fail "local names: custom.conf's lan: switch off: the others undone"
assert_eq "local names: custom.conf's lan: not touched with the switch off" "" "$(lan_calls)"
ln_ctl 1; wait_for 10 eval 'zones_are 192.168.2.1 && lifted_all' || fail "local names: custom.conf's lan: switch on again"
ln_fixed="$ln_all"; rm -f "$DATA/custom.conf"; ctl restart >/dev/null
wait_for 15 eval 'new_ub && zones_are 192.168.2.1 && lifted_all' && pass || fail "local names: without custom.conf, lan. forwarded again"

# Announced domains: only plain names of up to four labels, never arpa,
# and only once Unbound proves with DNSSEC that they do not exist on the
# internet (the fake dropexec answers prove.NAME, else "3 0": not proven).
echo '0 1' > "$STUB_STATE/prove.com"; echo '0 1' > "$STUB_STATE/prove.google.com"
for _n in arpa 'x;y' a.b.c.d.e; do echo '3 1' > "$STUB_STATE/prove.$_n"; done
mark="$(calls_mark)"
echo 101 > "$STUB_STATE/default-network"; echo 'com,google.com arpa x;y a.b.c.d.e Lan' > "$STUB_STATE/domains"; fp_change
wait_for 10 eval '[ "$(calls_after "$mark" | grep -c "^dropexec prove ")" -ge 2 ]' || fail "announced: asked about"
sleep 3; passes 1
zones_are 192.168.2.1 && pass || fail "announced com, google.com, arpa, x;y, a.b.c.d.e: none forwarded ($(zones_now | grep -v 'arpa' | tr '\n' '|'))"
assert_eq "announced: only plain names, not arpa nor local already, asked about, once" "com google.com" "$(proved_since)"
echo '3 1' > "$STUB_STATE/prove.fritz.box"
mark="$(calls_mark)"; log_mark="$(wc -l < "$DATA/log/module.log")"; ln_extra=fritz.box.
echo 102 > "$STUB_STATE/default-network"; echo fritz.box > "$STUB_STATE/domains"; fp_change
wait_for 10 new_log_has 'local names: asking 192\.168\.2\.1 for .*fritz\.box\.' && zones_are 192.168.2.1 && pass \
    || fail "announced fritz.box, proven not to exist: forwarded ($(zones_now | grep -v 'arpa' | tr '\n' '|'))"
assert_eq "announced: asked through Unbound, as the download user" "fritz.box" "$(proved_since)"
calls_after "$mark" | grep -qFx 'unbound-control flush_zone fritz.box.' && pass || fail "announced: its answers flushed"
calls_after "$mark" | grep -q '^unbound-control local_zone_remove fritz' && fail "announced: nothing of Unbound's own lifted for it" || pass
assert_contains "diag: the announced domain" "announced: fritz.box (forwarded)" "$(ctl diag | grep '^local names:')"
echo '3 0' > "$STUB_STATE/prove.fritz.box"; proves_before="$(proves fritz.box)"; ln_extra=""
echo 103 > "$STUB_STATE/default-network"; fp_change
wait_for 10 eval '[ "$(proves fritz.box)" -gt "$proves_before" ] && zones_are 192.168.2.1' && pass \
    || fail "announced fritz.box, not proven: not forwarded ($(zones_now | grep -v 'arpa' | tr '\n' '|'))"
# The answer is kept for the network: new addresses on it do not ask again;
# another network does.
proves_before="$(proves fritz.box)"; echo '3 1' > "$STUB_STATE/prove.fritz.box"
fp_change; sleep 3; passes 1
assert_eq "announced: the same network, new addresses: not asked again" "$proves_before" "$(proves fritz.box)"
zones_are 192.168.2.1 && pass || fail "announced: the same network: still not forwarded"
ln_extra=fritz.box.
echo 104 > "$STUB_STATE/default-network"; fp_change
wait_for 10 zones_are 192.168.2.1 && pass || fail "announced: another network: asked again, and forwarded"
assert_eq "announced: asked once for it" "$((proves_before + 1))" "$(proves fritz.box)"
# Unbound exits while a domain is proven: the others are not asked of it,
# so its restart is not held up; the next Unbound is asked about them all.
old_unbound="$(cat "$STUB_STATE/unbound.pid")"; mark="$(calls_mark)"
echo '3 1' > "$STUB_STATE/prove.one.example"; echo '3 1' > "$STUB_STATE/prove.two.example"
: > "$STUB_STATE/prove-dies"; ln_extra="one.example. two.example."
echo 110 > "$STUB_STATE/default-network"; echo 'one.example two.example' > "$STUB_STATE/domains"; fp_change
wait_for 15 eval 'new_ub && zones_are 192.168.2.1' && pass \
    || fail "announced, Unbound gone while proving: the next one forwards them ($(zones_now | grep -v arpa | tr '\n' '|'))"
assert_eq "announced, Unbound gone while proving: nothing more asked of it" "" \
    "$(calls_after "$mark" | awk '/^dropexec prove .* one\.example 10$/ { on = 1; next } on && /^dumpsys/ { exit } on' \
        | grep '^dropexec prove ')"
rm -f "$STUB_STATE/prove.one.example" "$STUB_STATE/prove.two.example"
echo fritz.box > "$STUB_STATE/domains"; ln_extra=fritz.box.; log_mark="$(wc -l < "$DATA/log/module.log")"
echo 111 > "$STUB_STATE/default-network"; fp_change
wait_for 10 eval 'new_log_has "local names: asking 192\.168\.2\.1 for .*fritz\.box\." && zones_are 192.168.2.1' \
    || fail "announced: fritz.box forwarded again"
# DNSSEC off: no announced domain, the fixed names still.
mark="$(calls_mark)"; ln_extra=""
assert_contains "announced, DNSSEC off: applied" '"applied":true' "$(ctl settings-apply DNSSEC=0)"
wait_for 10 zones_are 192.168.2.1 && pass || fail "announced, DNSSEC off: not forwarded"
echo 105 > "$STUB_STATE/default-network"; fp_change; sleep 3; passes 1
assert_eq "announced, DNSSEC off: nothing asked about" "" "$(proved_since)"
zones_are 192.168.2.1 && pass || fail "announced, DNSSEC off: the fixed names still forwarded"
ln_extra=fritz.box.; log_mark="$(wc -l < "$DATA/log/module.log")"
ctl settings-apply DNSSEC=1 >/dev/null
wait_for 10 new_log_has 'local names: asking 192\.168\.2\.1 for .*fritz\.box\.' && zones_are 192.168.2.1 && pass \
    || fail "announced, DNSSEC on again: forwarded"
# A domain forwarded for the last network is unforwarded before it is
# proven for the next. When that fails, it stays forwarded and kept track
# of (tried again), and is not proven meanwhile.
echo '3 0' > "$STUB_STATE/prove.fritz.box"; echo '^forward_remove \+i fritz\.box\.$' > "$STUB_STATE/fail-call"
mark="$(calls_mark)"; log_mark="$(wc -l < "$DATA/log/module.log")"
echo 112 > "$STUB_STATE/default-network"; fp_change
logged 'did not take every change' && pass || fail "announced, a failed unforward: noticed"
assert_eq "announced, a failed unforward: not proven meanwhile" "" "$(proved_since)"
assert_contains "announced, a failed unforward: kept track of" " fritz.box." "$(sed -n 's/^zones=//p' "$DATA/run/localnames")"
rm -f "$STUB_STATE/fail-call"; ln_extra=""; fp_change
wait_for 10 zones_are 192.168.2.1 && pass || fail "announced, a failed unforward: unforwarded at the next look"
# The zones go before the domain is proven (forward_remove, then dropexec
# prove): wait for the call, then for the look to end (run/localnames keeps
# its answer), or it overlaps the next change.
wait_for 10 eval '[ "$(proved_since)" = fritz.box ]' && pass || fail "announced, a failed unforward: proven then ($(proved_since))"
wait_for 10 eval 'sed -n "s/^checked=//p" "$DATA/run/localnames" | grep -q "fritz\.box:0"' \
    || fail "announced, a failed unforward: the look over"
echo '3 1' > "$STUB_STATE/prove.fritz.box"; ln_extra=fritz.box.; log_mark="$(wc -l < "$DATA/log/module.log")"
echo 113 > "$STUB_STATE/default-network"; fp_change
# The log line comes once run/localnames is written, which options.conf reads.
wait_for 10 eval 'new_log_has "local names: asking 192\.168\.2\.1 for .*fritz\.box\." && zones_are 192.168.2.1' \
    || fail "announced: fritz.box forwarded again (after a failed unforward)"

# Rebind protection: the local names may answer with local addresses, the
# fixed ones whatever the switches say, the announced one once forwarded.
mark="$(calls_mark)"
ctl settings-apply REBIND_PROTECT=1 >/dev/null
options="$(cat "$DATA/options.conf")"
for _n in lan home.arpa internal home localdomain fritz.box; do
    assert_contains "rebind: $_n may answer with local addresses" "private-domain: \"$_n\"" "$options"
done
wait_for 10 zones_are 192.168.2.1 || fail "rebind: forwarded again after the reload"
sleep 2; passes 1
assert_eq "rebind on: one reload, the setting's" 1 "$(reloads_since "$mark")"
# A domain options.conf does not have yet: written, and Unbound reloaded
# once for it.
echo '3 1' > "$STUB_STATE/prove.speedport.ip"
mark="$(calls_mark)"; ln_extra=speedport.ip.
echo 106 > "$STUB_STATE/default-network"; echo speedport.ip > "$STUB_STATE/domains"; fp_change
wait_for 10 eval 'grep -qF "private-domain: \"speedport.ip\"" "$DATA/options.conf" && zones_are 192.168.2.1 && lifted_all' && pass \
    || fail "rebind: the network's domain may answer with local addresses, and is forwarded"
sleep 3; passes 1
assert_eq "rebind: Unbound reloaded once for it, keeping its cache" "unbound-control reload_keep_cache" \
    "$(calls_after "$mark" | grep '^unbound-control \(reload\|reload_keep_cache\|stop\)$')"
assert_eq "rebind: asked about once" "speedport.ip" "$(proved_since)"
ctl settings-apply LOCAL_NAMES=0 PREFETCH=0 >/dev/null      # options.conf written again
options="$(cat "$DATA/options.conf")"
for _n in lan home.arpa internal home localdomain; do
    assert_contains "rebind, local names off: $_n" "private-domain: \"$_n\"" "$options"
done
ctl settings-apply LOCAL_NAMES=1 PREFETCH=1 REBIND_PROTECT=0 >/dev/null
# Rebind protection set in custom.conf instead (private-address lines, as
# its example shows) must not strip the router's answers either.
options="$(cat "$DATA/options.conf")"
for _n in lan home.arpa internal home localdomain; do
    assert_contains "rebind off: $_n still named, for custom.conf's rebind protection" "private-domain: \"$_n\"" "$options"
done
assert_not_contains "rebind off: no private-address" "private-address" "$options"
assert_not_contains "rebind off: the announced domain not named" 'private-domain: "speedport.ip"' "$options"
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
proves_before="$(proves speedport.ip)"; mark="$(calls_mark)"; sleep 5; passes 1
assert_eq "maintenance: the network's domain not asked about again" "$proves_before" "$(proves speedport.ip)"
[ "$(calls_after "$mark" | grep -c '^dumpsys')" -ge 2 ] && pass || fail "maintenance: the network read again"
echo CELLULAR > "$STUB_STATE/transport"
wait_for 6 no_zones && pass || fail "maintenance: a switch to mobile data without new addresses found"
rm -f "$STUB_STATE/transport"
wait_for 6 zones_are 192.168.2.1 || fail "maintenance: back on Wi-Fi"
ctl settings-apply LOCAL_NAMES=0 >/dev/null
wait_for 6 no_zones || fail "maintenance: off"
sleep 1; mark="$(calls_mark)"; sleep 5; passes 1
calls_after "$mark" | grep -q '^dumpsys' && fail "maintenance: off, the network is not read" || pass
ctl settings-apply LOCAL_NAMES=1 >/dev/null
wait_for 6 zones_are 192.168.2.1 || fail "maintenance: on again"
unset UNBOUND_MAINT

# Android makes a new Wi-Fi the default network only once it has checked it,
# some seconds after its addresses came. It is looked for until a pass would
# have come by itself, however many come meanwhile (one every 2 s as a network
# comes up, with a DNS server at home on Android 17). Here, one when woken.
export UNBOUND_POLL=60 UNBOUND_MAINT=600
ln_daemon; passes 1
zones_are 192.168.2.1 || fail "checked first: forwarded"
echo CELLULAR > "$STUB_STATE/transport"; fp_change; passes 1
no_zones || fail "checked first: off on mobile data"
fp_change; passes 4
no_zones && pass || fail "checked first: still off while Android checks it"
rm -f "$STUB_STATE/transport"; passes 1
zones_are 192.168.2.1 && pass || fail "checked first: forwarded once it is the default network"
# The same where the look that found the new addresses was for something else:
# here, the supervisor's start.
ctl stop >/dev/null; echo CELLULAR > "$STUB_STATE/transport"; ln_daemon; passes 4
no_zones && pass || fail "checked first, at the start: still off while Android checks it"
rm -f "$STUB_STATE/transport"; passes 1
zones_are 192.168.2.1 && pass || fail "checked first, at the start: forwarded once it is the default network"
export UNBOUND_POLL=1; unset UNBOUND_MAINT

# The network DNS fallback forwards everything to the same servers. The
# local zones stay as they are, and switching back leaves them alone; an
# announced domain is not forwarded while in it, nor asked about.
export UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=1
rm -f "$STUB_STATE/domains"; ln_extra=""
into_fallback
zones_are 10.0.2.3 10.0.2.4 && pass || fail "fallback: the local zones go to the network's servers ($(zones_now | head -n 2 | tr '\n' '|'))"
in_net && pass || fail "fallback: the root forwarded as before"
zones_before="$(zones_now)"; mark="$(calls_mark)"
echo 3 > "$STUB_STATE/probe"; ctl redirect on >/dev/null
wait_for 10 eval '[ -z "$(netdns)" ] && not_bypassed' || fail "fallback over (local names)"
[ ! -e "$STUB_STATE/ub.forward" ] && pass || fail "fallback over: the root forward gone, as before"
assert_eq "fallback over: the local zones as they were" "$zones_before" "$(zones_now)"
calls_after "$mark" | grep -q '^unbound-control forward_remove +i [^.]' && fail "fallback over: no local zone touched" || pass
echo fritz.box > "$STUB_STATE/domains"; echo 107 > "$STUB_STATE/default-network"
into_fallback
wait_for 10 zones_are 10.0.2.3 10.0.2.4 && pass || fail "fallback: the announced domain not forwarded in it"
mark="$(calls_mark)"
echo 108 > "$STUB_STATE/default-network"; fp_change; sleep 3; passes 1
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
wait_for 10 eval '[ -s "$DATA/run/health.error" ]' || fail "cannot resolve, no fallback (log: $(tail -n 3 "$DATA/log/module.log"))"
mark="$(calls_mark)"; fp_change
wait_for 10 eval 'calls_after "$mark" | grep -q "^dumpsys"' || fail "cannot resolve: the same network looked at"
sleep 2; passes 1
zones_are 10.0.2.3 10.0.2.4 && pass \
    || fail "cannot resolve: the domain proven before stays forwarded ($(zones_now | grep -v arpa | tr '\n' '|'))"
mark="$(calls_mark)"; ln_extra=""
echo 114 > "$STUB_STATE/default-network"; echo router.example > "$STUB_STATE/domains"; fp_change
wait_for 10 eval 'calls_after "$mark" | grep -qFx "unbound-control flush_zone lan."' || fail "cannot resolve: the new network looked at"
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

done_testing
