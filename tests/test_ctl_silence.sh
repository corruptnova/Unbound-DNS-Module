#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): lookups that get no answer at all, not
# even SERVFAIL: on a network that lets DNS through to its own servers only and
# swallows the rest, or in a dead spot; and when that is no reason to do
# anything (slow networks, sites whose servers are gone).
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

# A look every second here. The next one after a report is 30 s away.
export UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=30; unset UNBOUND_HEALTH_LOOKS
# What Unbound, the network's servers and Unbound's memory of its servers saw
# since $mark: "ask" (Unbound asked), "network" (the network's servers asked,
# all at once), "forget", "drop" (the lookups it is working on), "switch" (to
# the network's servers), "empty" (its cache), in order.
seen() {
    calls_after "$mark" | awk '
        /^dropexec probe 9999 9999 3003 5335 [0-9a-f]+\.com [0-9]+$/ { print "ask" }
        /^dropexec probe 3003 3003 3003 53 [0-9a-f]+\.com [0-9]+ 10\.0\.2\.3 10\.0\.2\.4$/ { print "network" }
        /^unbound-control flush_infra all$/ { print "forget" }
        /^unbound-control flush_requestlist$/ { print "drop" }
        /^unbound-control forward_add \+i \. / { print "switch" }
        /^unbound-control flush_zone \.$/ { print "empty" }' | tr '\n' ' '
}
seen_is() { [ "$(seen)" = "$1 " ]; }
# seen_times WHAT: how often.
seen_times() { seen | tr ' ' '\n' | grep -c "^$1\$"; }
# quiet: nothing said, nothing changed.
quiet() { not_bypassed && jump_present && [ -z "$(netdns)" ] && [ ! -e "$DATA/run/health.error" ]; }
# nobody, everybody: which servers answer.
nobody() { echo none > "$STUB_STATE/probe"; echo none > "$STUB_STATE/probe-network"; }
everybody() { echo 3 > "$STUB_STATE/probe"; echo 3 > "$STUB_STATE/probe-network"; }
# again: a new supervisor, everything answers, nothing looked up yet.
again() { everybody; printf ' /10.0.2.3,/10.0.2.4 ' > "$STUB_STATE/dns-servers"; health_daemon; mark="$(calls_mark)"; }

# --- noticed, and what is asked ---------------------------------------------------
# Ten lookups, no reply to any. Unbound is asked first, without making it
# forget what it knows of its servers; then the network's own servers; then
# Unbound again, from scratch, as the connection may just have come back: a
# lookup from before goes on for minutes, and new ones for its name wait for it.
again
echo none > "$STUB_STATE/probe"; counts 10 0 0
wait_for 15 in_fallback && pass || fail "a network that swallows lookups: its own servers used"
assert_eq "what was asked, in order" "ask network forget drop ask switch forget drop ask" "$(seen | sed 's/ $//')"
jump_present && pass || fail "in the fallback, the redirect stays"

# --- no reason to look ------------------------------------------------------------
again
counts 4 0 0; passes 2
assert_eq "four lookups: too few to tell" "" "$(seen)"
counts 104 0 30; passes 2
assert_eq "30 of 100 lookups answered: not looked at" "" "$(seen)"
# On a slow network Unbound's replies come too late for the app, which are not
# counted, but the records it gets fill its cache.
counts 114 0 30 10; passes 2
assert_eq "no reply in time, but new records: not looked at" "" "$(seen)"
# Answered from an expired entry: not a lookup without an answer.
counts 124 0 40 10 10; passes 2
assert_eq "answered from expired entries: not looked at" "" "$(seen)"
# Of twenty more, ten were, and nothing came for the other ten.
counts 144 0 50 10 20
wait_for 5 seen_is ask && pass || fail "the others without an answer: looked at (seen: $(seen))"

# --- looked at, and nothing is wrong ------------------------------------------------
# A few sites whose servers are gone, on a phone that looks up little else.
again
counts 10 0 2
wait_for 5 seen_is ask && pass || fail "2 of 10 lookups answered: Unbound is asked (seen: $(seen))"
passes 2
assert_eq "it answers: nothing else asked, nothing forgotten" "ask " "$(seen)"
quiet && pass || fail "it answers: nothing said or changed"
# That must not hide a network that goes silent a moment later.
echo none > "$STUB_STATE/probe"; counts 20 0 2
wait_for 15 in_fallback && pass || fail "silent right after: noticed all the same"

# The counters were zeroed meanwhile (statistics, a reload); the cache was not.
again
counts 100 0 90 50; passes 2
counts 10 0 0 50
wait_for 5 seen_is ask && pass || fail "counters zeroed meanwhile: counted from zero (seen: $(seen))"

# The connection comes back while the network is looked at: its servers
# answer, and by then Unbound's do too. No lookup goes to the network's.
again
nobody; echo 1 > "$STUB_STATE/dead-spot-ends"; counts 10 0 0
wait_for 10 seen_is "ask network forget drop ask" && pass || fail "back meanwhile: Unbound asked once more (seen: $(seen))"
passes 2
assert_eq "back meanwhile: that is all" "ask network forget drop ask " "$(seen)"
quiet && pass || fail "back meanwhile: no lookup goes to the network's servers"

# Without a network there is nobody to ask, nor anything to say.
again
nobody; echo none > "$STUB_STATE/default-network"; counts 10 0 0
wait_for 5 seen_is ask || fail "no network: Unbound is asked"
passes 2
assert_eq "no network: that is all" "ask " "$(seen)"
quiet && pass || fail "no network: nothing said or changed"
rm -f "$STUB_STATE/default-network"

# --- a dead spot --------------------------------------------------------------------
# Nobody answers. Most likely it passes: the redirect stays, so nothing goes
# unblocked once it does, and Unbound keeps its cache. The questions the module
# asks are lookups without an answer too, and no reason for another look.
again
nobody; : > "$STUB_STATE/probe-counts"
counts 10 0 0
wait_for 10 eval '[ "$(seen_times ask)" -ge 2 ]' && pass || fail "a dead spot: looked at"
passes 3
assert_eq "a dead spot: one look, nobody answers" "ask network forget drop ask " "$(seen)"
quiet && pass || fail "a dead spot: nothing said or changed"
logged "health: no DNS server answers (a dead spot?)" && pass || fail "a dead spot: in the log, for whoever wonders"
rm -f "$STUB_STATE/probe-counts"
# lookups N: N more, all without an answer; then until the look at them is over.
total=1000
lookups() { looks="$(seen_times network)"; total=$((total + $1)); counts "$total" 0 0; wait_for 10 eval '[ "$(seen_times network)" -gt "$looks" ]' && passes 1; }
mark="$(calls_mark)"
lookups 10 || fail "a dead spot: looked at again"
quiet && pass || fail "a dead spot, second look: still nothing said or changed"
assert_eq "a dead spot: Unbound keeps its servers and its cache" 0 "$(seen | grep -c 'switch\|empty')"
# For the third time in a row: only Android's own way may work here.
lookups 10
wait_for 10 bypassed && pass || fail "nobody answers at three looks in a row: redirect held off"
logged "health: the network's DNS servers do not answer either; redirect held off" && pass || fail "held off: logged"
assert_eq "held off: Unbound was not switched, so its cache was not emptied" 0 "$(seen | grep -c 'switch\|empty')"
assert_eq "a dead spot: logged once, not at each look" 1 "$(new_log_count "no DNS server answers")"
# While it is held off, nothing is blocked: it ends as soon as the network's
# servers answer again, not at the next look (30 s away).
passes 2; bypassed && pass || fail "held off while nobody answers"
everybody
wait_for 8 eval 'not_bypassed && jump_present' && pass || fail "the dead spot is over: the redirect is back at once"
assert_eq "the dead spot is over: Unbound kept its cache" 0 "$(seen | grep -c 'switch\|empty')"

# It ends just after Unbound was asked, and the network's servers would answer a
# moment later. That is no network that lets lookups through to its own servers
# only: Unbound is asked again before anything is made of it. So at the third
# look (Unbound's second question there), and at one while it is held off.
again
nobody; lookups 10; lookups 10
mark="$(calls_mark)"; echo 2 > "$STUB_STATE/dead-spot-ends"; counts 5000 0 0
wait_for 10 eval '[ ! -e "$STUB_STATE/dead-spot-ends" ]' || fail "over at the end of the third look: looked at"
passes 2
wait_for 8 eval 'not_bypassed && jump_present' && pass || fail "over at the end of the third look: the redirect stays or is back"
assert_eq "over at the end of the third look: not switched, the cache kept" 0 "$(seen | grep -c 'switch\|empty')"
again
nobody; lookups 10; lookups 10; lookups 10
wait_for 10 bypassed || fail "over during a later look: held off before"
mark="$(calls_mark)"; echo 1 > "$STUB_STATE/dead-spot-ends"; ctl redirect on >/dev/null
wait_for 10 eval 'not_bypassed && jump_present' && pass || fail "over during a later look: the redirect is back"
passes 2
assert_eq "over during a later look: not switched, the cache kept" 0 "$(seen | grep -c 'switch\|empty')"

# Its servers answer, but not Unbound's questions: held off for good, and no
# reason to look at it again and again.
again
echo none > "$STUB_STATE/probe"; echo "^forward_add " > "$STUB_STATE/fail-call"; counts 10 0 0
wait_for 10 bypassed && pass || fail "Unbound does not take the network's servers: held off"
passes 1; looks="$(seen_times ask)"; passes 3
assert_eq "Unbound does not take the network's servers: the next look is not at once" "$looks" "$(seen_times ask)"
rm -f "$STUB_STATE/fail-call"

# Two such looks, then lookups are answered again: the next dead spot starts over.
again
nobody
lookups 10; lookups 10
quiet && pass || fail "two looks: nothing said or changed"
total=$((total + 20)); counts "$total" 0 20; passes 2
total=$((total + 10)); looks="$(seen_times network)"; counts "$total" 0 20
wait_for 10 eval '[ "$(seen_times network)" -gt "$looks" ]' && passes 1
quiet && pass || fail "answered in between: counted from the start"

# SERVFAIL counts the same: Unbound gave up on servers that do not answer.
again
nobody
counts 10 10; wait_for 10 eval '[ "$(seen_times network)" -ge 1 ]' || fail "SERVFAIL in a dead spot: looked at"
passes 2
quiet && pass || fail "SERVFAIL in a dead spot: nothing said or changed at first"

# --- a network whose servers nobody knows ----------------------------------------------
# Android names none that Unbound can ask (link-local ones, say), so they cannot
# tell a dead spot from a network that lets no lookups out. That lookups fail
# does: in a dead spot they get no answer. Held off at the first look then.
again
nobody; printf ' /fe80::1%%wlan0 ' > "$STUB_STATE/dns-servers"; counts 10 10
wait_for 10 bypassed && pass || fail "no servers known, lookups refused: held off at the first look"
logged "health: no DNS servers found for this network; redirect held off" && pass || fail "no servers known: logged"
# No answers: it may be a dead spot, so not before the third look.
again
nobody; printf ' /fe80::1%%wlan0 ' > "$STUB_STATE/dns-servers"
for look in 1 2; do
    asked="$(seen_times ask)"; counts "${look}0" 0 0
    wait_for 10 eval '[ "$(seen_times ask)" -ge $((asked + 2)) ]' || fail "no servers known, no answers: look $look"
    passes 1
done
quiet && pass || fail "no servers known, no answers at two looks: nothing said or changed"
counts 30 0 0
wait_for 10 bypassed && pass || fail "no servers known, no answers at three looks in a row: held off"
assert_eq "no servers known: nobody but Unbound is asked" 0 "$(seen_times network)"

# --- falling back is off --------------------------------------------------------------
# Then the network's servers are never asked, not even whether they answer; that
# lookups fail is said at the first look.
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
again
nobody; counts 10 0 0
wait_for 10 eval 'ctl status | grep -q "DNS fails until it can again"' && pass || fail "falling back off: said at once"
! bypassed && jump_present && pass || fail "falling back off: the redirect stays"
assert_eq "falling back off: the network's servers are not asked" 0 "$(seen_times network)"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null

# Turned off while the redirect is held off in a dead spot: it is back, and
# nobody asks the network's servers any more, not even whether that is over.
again
nobody; lookups 10; lookups 10; lookups 10
wait_for 10 bypassed || fail "turned off in a dead spot: held off before"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
wait_for 10 eval '! bypassed && jump_present' && pass || fail "turned off in a dead spot: the redirect is back"
mark="$(calls_mark)"; passes 4
assert_eq "turned off in a dead spot: the network's servers are not asked" 0 "$(seen_times network)"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null

done_testing
