#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): the network DNS fallback.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

# --- daemon: network DNS fallback ---------------------------------------------------
# Unbound cannot resolve, but the network's DNS servers answer: Unbound
# forwards to them, so blocking goes on, and a test Unbound checks when it
# could resolve on its own again. Each check waits twice as long as the one
# before, so "redirect on" is used to ask at once.
export UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=1
fwd() { grep -c "^unbound-control forward_add +i \. $1\$" "$STUB_STATE/calls.log"; }
printf ' /10.0.2.3,/10.0.2.4 ' > "$STUB_STATE/dns-servers"
health_daemon
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 eval '[ "$(netdns)" = "10.0.2.3 10.0.2.4" ]' && pass || fail "fallback: switched to the network's DNS servers"
assert_eq "fallback: forwarded once, DNSSEC off" 1 "$(fwd '10.0.2.3 10.0.2.4')"
grep -q '^unbound-control set_option val-permissive-mode: yes$' "$STUB_STATE/calls.log" && pass \
    || fail "fallback: DNSSEC failures let through"
jump_present && pass || fail "fallback: the redirect stays"
assert_contains "fallback: not held off" '"bypassed":false' "$(ctl status)"
wait_for 5 [ -s "$DATA/run/health.error" ]
assert_contains "fallback: says why" "so the network's DNS servers answer. Blocking still works, but DNSSEC is off" "$(ctl status)"
logged "health: switched to the network's DNS servers (10.0.2.3 10.0.2.4)" && pass || fail "fallback: logged"
wait_desc 5 "⚠ Network DNS fallback · Unbound cannot resolve here · $(blocked_now | sed 's/ blocked$/ still blocked/')" "module list: network DNS fallback"
sleep 3; passes 1
grep -q '^dropexec probe .* 5336 ' "$STUB_STATE/calls.log" && pass || fail "fallback: checks ask the test Unbound"
assert_eq "fallback: switched once across checks" 1 "$(grep -c "health: switched to the network's DNS servers" "$DATA/log/module.log")"
assert_eq "fallback: redirect on says so" "redirect: on, network DNS fallback (Unbound cannot resolve here)" "$(ctl redirect on)"
# The network's DNS fails too: held off, Unbound back to its own upstream.
echo none > "$STUB_STATE/probe-network"; ctl redirect on >/dev/null
wait_for 10 bypassed && pass || fail "fallback: held off when the network's DNS fails too"
grep -q '^unbound-control forward_remove +i \.$' "$STUB_STATE/calls.log" && pass || fail "fallback: switched back before holding off"
assert_eq "fallback: no servers in use while held off" "" "$(netdns)"
logged "health: the network's DNS servers do not answer either; redirect held off" && pass || fail "held off logged"
echo 3 > "$STUB_STATE/probe-network"; ctl redirect on >/dev/null
wait_for 10 in_fallback && pass || fail "fallback: back to the network's DNS once it answers"
jump_present && pass || fail "fallback: redirect back on with the network's DNS"
# Normal resolving back: restored, cache flushed.
echo 3 > "$STUB_STATE/probe"; mark="$(calls_mark)"; ctl redirect on >/dev/null
wait_for 10 eval 'not_bypassed && [ -z "$(netdns)" ]' && pass || fail "fallback: over once Unbound resolves"
calls_after "$mark" | grep -q '^unbound-control forward_remove +i \.$' && pass || fail "fallback: recursive again"
calls_after "$mark" | grep -q '^unbound-control set_option val-permissive-mode: no$' && pass || fail "fallback: DNSSEC enforced again"
calls_after "$mark" | grep -q '^unbound-control flush_zone \.$' && pass || fail "fallback: cache flushed on the way back"
jump_present && pass || fail "fallback: redirect still on afterwards"
logged "health: Unbound resolves again; all DNS goes to it" && pass || fail "fallback: end logged"
# A recheck asked for just as Unbound resolved again is not waited for.
touch "$DATA/run/recheck"; started="$(date +%s)"
assert_eq "redirect on: a stale recheck" "redirect: on" "$(ctl redirect on)"
[ $(( $(date +%s) - started )) -le 5 ] && pass || fail "redirect on: a stale recheck is not waited for"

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
touch "$DATA/run/recheck"; wake
sleep 2
assert_eq "slow look: redirect off waits for it" "redirect: off" "$(ctl redirect off)"
jump_absent && pass || fail "slow look: the redirect is off"
rm -f "$STUB_STATE/test-start-delay" "$STUB_STATE/probe-delay"; unset UNBOUND_PROBE_TIMEOUT
echo 3 > "$STUB_STATE/probe"; ctl redirect on >/dev/null
export UNBOUND_POLL=1 UNBOUND_HEALTH_RETRY=1

# No DNS servers listed for the network: held off, as before.
rm -f "$STUB_STATE/dns-servers"
health_daemon
mark="$(calls_mark)"
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 bypassed && pass || fail "fallback: no DNS servers found: held off"
assert_eq "fallback: no DNS servers found: none in use" "" "$(netdns)"
calls_after "$mark" | grep -q '^unbound-control forward_add' && fail "fallback: no DNS servers found: not switched" || pass
logged "health: no DNS servers found for this network; redirect held off" && pass || fail "fallback: no DNS servers found: logged"

# A new network (or new servers) is looked at within a pass, not at the
# next check (30 s away here). A look takes 2 to 3 s on an idle machine, so
# these wait 10: only the next check is later than that.
export UNBOUND_HEALTH_RETRY=30
into_fallback
printf ' /192.168.1.1 ' > "$STUB_STATE/dns-servers"
wait_for 10 eval '[ "$(fwd 192.168.1.1)" = 1 ] && [ "$(netdns)" = 192.168.1.1 ]' && pass || fail "fallback: new network's servers used"
into_fallback
echo 3 > "$STUB_STATE/probe"; printf ' /192.168.5.1 ' > "$STUB_STATE/dns-servers"
wait_for 10 eval '[ -z "$(netdns)" ] && not_bypassed' && pass || fail "fallback: a working network ends it within a pass"

# A reload (a blocklist change, a cache clear) drops the switch to the
# network's servers: made again within a pass, not at the next check.
printf ' /10.0.2.3,/10.0.2.4 ' > "$STUB_STATE/dns-servers"; echo none > "$STUB_STATE/probe"
into_fallback
mark="$(calls_mark)"
ctl block-add reload-test.example >/dev/null
wait_for 10 eval 'in_net && calls_after "$mark" | grep -q "^unbound-control set_option val-permissive-mode: yes$"' && pass \
    || fail "fallback: switched again after a blocklist change"
ctl cache-clear >/dev/null
wait_for 10 in_net && pass || fail "fallback: switched again after a cache clear"
in_fallback && ! bypassed && jump_present && pass || fail "fallback: still in the fallback after reloads"
ctl block-remove reload-test.example >/dev/null
wait_for 10 in_net || fail "fallback: switched again after the block is removed"

# No network for a moment (between two networks): the fallback goes on.
echo none > "$STUB_STATE/default-network"; ctl redirect on >/dev/null
sleep 2
in_fallback && in_net && ! bypassed && pass || fail "fallback: kept while there is no network"
rm -f "$STUB_STATE/default-network"
export UNBOUND_HEALTH_RETRY=1

# Lost some other way: made again at the next check, never held off.
into_fallback
log_mark="$(wc -l < "$DATA/log/module.log")"
rm -f "$STUB_STATE/ub.forward"; ctl redirect on >/dev/null
wait_for 10 eval 'in_net && in_fallback && ! bypassed' && ! new_log_has "redirect held off" && pass \
    || fail "fallback: a lost switch made again at the next check"

# Settings applied meanwhile reload Unbound, which drops the switch: the
# same Unbound is switched again, with the redirect on all along.
into_fallback
old_unbound="$(cat "$STUB_STATE/unbound.pid")"; mark="$(calls_mark)"; log_mark="$(wc -l < "$DATA/log/module.log")"
assert_contains "fallback: settings applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
wait_for 10 eval 'in_net && in_fallback && jump_present && [ "$(cat "$STUB_STATE/unbound.pid")" = "$old_unbound" ]' && pass \
    || fail "fallback: switched again after a settings reload"
assert_contains "fallback: resolver changed" '"applied":true' "$(ctl settings-apply RESOLVER=quad9)"
wait_for 10 eval 'in_net && in_fallback && jump_present && [ "$(cat "$STUB_STATE/unbound.pid")" = "$old_unbound" ]' \
    || fail "fallback: switched after the resolver change"
assert_eq "fallback: the redirect never removed during the settings reloads" "" \
    "$(calls_after "$mark" | grep -- '-t nat -D OUTPUT -j UNBOUND_DNS')"
new_log_has 'redirect: held off\|redirect: removed' && fail "fallback: the redirect held off during the settings reloads" || pass
echo 3 > "$STUB_STATE/probe"; mark="$(calls_mark)"; ctl redirect on >/dev/null
wait_for 10 eval '[ -z "$(netdns)" ]'
assert_contains "fallback: a resolver changed meanwhile is restored" \
    "unbound-control forward_add +t . 9.9.9.9@853#dns.quad9.net 149.112.112.112@853#dns.quad9.net 2620:fe::fe@853#dns.quad9.net 2620:fe::9@853#dns.quad9.net" \
    "$(calls_after "$mark")"
assert_eq "fallback: DNSSEC on again for DNS-over-TLS" "unbound-control insecure_remove ." \
    "$(calls_after "$mark" | grep '^unbound-control \(forward_add\|insecure_remove\) ' | grep -A1 '^unbound-control forward_add +t' | tail -n 1)"
ctl settings-apply RESOLVER=recursive PREFETCH=1 >/dev/null

# Turning the redirect off, or falling back off, ends it.
into_fallback
mark="$(calls_mark)"
assert_eq "fallback: redirect off" "redirect: off" "$(ctl redirect off)"
wait_for 5 eval '[ -z "$(netdns)" ]' && calls_after "$mark" | grep -q '^unbound-control forward_remove +i \.$' && pass \
    || fail "fallback: redirect off restores Unbound"
ctl redirect on >/dev/null; counts 20 20
wait_for 10 in_fallback && pass || fail "fallback: entered again once the redirect is back on"
said="$(ctl settings-apply NETWORK_FALLBACK=0)"
wait_for 10 eval 'jump_present && [ -z "$(netdns)" ] && ! bypassed && ctl status | grep -q "DNS fails until it can again"' && pass \
    || fail "fallback: falling back off restores Unbound (apply: $said; status: $(ctl status | grep -o '"bypassed.*network_dns":"[^"]*"'); log: $(tail -n 4 "$DATA/log/module.log"))"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null

# Unbound does not take its own upstream back: it is restarted, so it never
# stays on the network's servers unnoticed.
into_fallback
old_ub="$(cat "$STUB_STATE/unbound.pid")"
touch "$STUB_STATE/forward-remove-fails"
echo 3 > "$STUB_STATE/probe"; ctl redirect on >/dev/null
wait_for 10 eval '[ -f "$STUB_STATE/unbound.pid" ] && [ "$(cat "$STUB_STATE/unbound.pid")" != "$old_ub" ] && jump_present' && pass \
    || fail "fallback: Unbound restarted when it does not switch back"
logged "health: Unbound did not switch back from the network's DNS servers; restarting it" && pass \
    || fail "fallback: restart logged"
rm -f "$STUB_STATE/forward-remove-fails"

# Stopped mid-check: the test Unbound goes with the supervisor.
into_fallback
echo 30 > "$STUB_STATE/test-start-delay"
wait_for 5 test_ub || fail "fallback: a check under way"
ctl stop >/dev/null
wait_for 10 eval '! test_ub' && pass || fail "fallback: no test Unbound left after a stop"

# Entering it reads dumpsys once after Unbound was last asked, not twice in a row.
health_daemon
mark="$(calls_mark)"
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 in_fallback || fail "into the fallback (dumpsys)"
assert_eq "fallback: dumpsys read once on entry" 1 \
    "$(calls_after "$mark" | awk '/^unbound-control forward_add/ { exit } /^dropexec probe .* 5335 / { n = 0; next } /^dumpsys connectivity/ { n++ } END { print n + 0 }')"
# Diagnostics show what the test Unbound wrote at the last check. The
# supervisor is stopped first: its next check starts a test Unbound, which
# empties that log.
ctl stop >/dev/null
echo "test-unbound-diag-line" > "$DATA/run/test-unbound.log"
assert_contains "diagnostics: the test Unbound's output" "test-unbound-diag-line" "$(ctl diag)"

# The test Unbound cannot start (something else on port 5336): Unbound itself
# is asked, on its own upstream, so the fallback still ends.
into_fallback
touch "$STUB_STATE/test-start-fails"
log_mark="$(wc -l < "$DATA/log/module.log")"; mark="$(calls_mark)"
ctl redirect on >/dev/null
calls_after "$mark" | grep -q '^unbound-control forward_remove +i \.$' && pass \
    || fail "fallback: Unbound itself asked when the test Unbound cannot start"
wait_for 10 eval 'in_net && in_fallback && ! bypassed' && pass || fail "fallback: back to the network's DNS when Unbound still cannot resolve"
logged "health: the test Unbound did not start (error: can't bind socket" && pass || fail "fallback: a test Unbound that does not start is logged"
ctl redirect on >/dev/null
assert_eq "fallback: logged once" 1 "$(tail -n +"$((log_mark + 1))" "$DATA/log/module.log" | grep -c 'the test Unbound did not start')"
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
old_unbound="$(cat "$STUB_STATE/unbound.pid")"; mark="$(calls_mark)"; started="$(date +%s)"
assert_contains "held off: a restart's settings applied though the checks are slow" '"applied":true' \
    "$(ctl settings-apply UPSTREAM_IPV6=0)"
took=$(( $(date +%s) - started ))
calls_after "$mark" | grep -q '^unbound-control reload' && fail "held off, slow checks: a restart, not a reload" || pass
[ "$(cat "$STUB_STATE/unbound.pid")" != "$old_unbound" ] && pass || fail "held off, slow checks: Unbound restarted"
[ "$took" -gt "$UNBOUND_APPLY_TIMEOUT" ] && pass \
    || fail "held off, slow checks: the restart took ${took} s, not the more than UNBOUND_APPLY_TIMEOUT it needs here"
bypassed && pass || fail "held off, slow checks: held off with the new Unbound"
rm -f "$STUB_STATE/probe-delay"; unset UNBOUND_PROBE_TIMEOUT
echo 3 > "$STUB_STATE/probe"; echo 3 > "$STUB_STATE/probe-network"; ctl redirect on >/dev/null
wait_for 10 not_bypassed || fail "resolves again (slow checks)"
ctl settings-apply UPSTREAM_IPV6=1 >/dev/null

# Stopped during a slow check: the supervisor stops after the probe under
# way, not after all the probes that would follow.
health_daemon
echo 4 > "$STUB_STATE/probe-delay"
probes_before="$(probes)"; echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 eval '[ "$(probes)" -gt "$probes_before" ]' || fail "a slow check under way"
started="$(date +%s)"; ctl stop >/dev/null
[ $(( $(date +%s) - started )) -le 9 ] && pass || fail "stopped during a slow check: after the probe under way ($(( $(date +%s) - started )) s)"
rm -f "$STUB_STATE/probe-delay"

# custom.conf sets the root's upstream itself: the switch back is a plain
# reload, which restores exactly what the files say (the commands would put
# back the settings' upstream instead), with the statistics kept.
rm -f "$STUB_STATE/test-start-delay"
cat > "$DATA/custom.conf" <<'EOF'
forward-zone:
    name: "."
    forward-addr: 192.0.2.2
EOF
into_fallback
stub_counts 40 10; queries_before="$(queries_now)"
echo 3 > "$STUB_STATE/probe"; mark="$(calls_mark)"; ctl redirect on >/dev/null
wait_for 10 eval '[ -z "$(netdns)" ] && not_bypassed' && pass || fail "custom root: the fallback ends"
reloads="$(calls_after "$mark" | grep -c '^unbound-control reload$')"
assert_eq "custom root: back with one plain reload" 1 "$reloads"
[ "$reloads" = 1 ] || printf 'calls after the mark:\n%s\nlog:\n%s\n' "$(calls_after "$mark")" "$(tail -n 8 "$DATA/log/module.log")" >&2
calls_after "$mark" | grep -q '^unbound-control \(forward_remove\|forward_add +t\|insecure_remove\|set_option val-permissive-mode: no\)' \
    && fail "custom root: the settings' upstream not put in its place" || pass
[ "$(queries_now)" -ge "$queries_before" ] && pass || fail "custom root: statistics kept across the reload ($queries_before -> $(queries_now))"
jump_present && pass || fail "custom root: the redirect stays on"
# The same when the test Unbound does not start and Unbound itself is
# asked: switched back once, not again when the fallback ends.
into_fallback
: > "$STUB_STATE/test-start-fails"
echo 3 > "$STUB_STATE/probe"; mark="$(calls_mark)"; ctl redirect on >/dev/null
wait_for 10 eval '[ -z "$(netdns)" ] && not_bypassed' && pass || fail "custom root: ends when the test Unbound does not start"
assert_eq "custom root: then too, one reload" 1 "$(calls_after "$mark" | grep -c '^unbound-control reload$')"
rm -f "$STUB_STATE/test-start-fails"
# A reload that Unbound does not survive: it is started again, on its own
# upstream, and the fallback is over.
into_fallback
old_unbound="$(cat "$STUB_STATE/unbound.pid")"
: > "$STUB_STATE/reload-dies"
echo 3 > "$STUB_STATE/probe"; ctl redirect on >/dev/null
wait_for 20 eval '[ -z "$(netdns)" ] && new_ub && jump_present' && pass \
    || fail "custom root: a reload Unbound does not survive: started again (log: $(tail -n 3 "$DATA/log/module.log"))"
logged "health: Unbound did not switch back from the network's DNS servers; restarting it" && pass \
    || fail "custom root: a failed switch back is logged"
rm -f "$STUB_STATE/reload-dies"
cp "$TMP/custom.keep" "$DATA/custom.conf"
ctl stop >/dev/null; wait_for 10 eval '! [ -f "$DATA/run/daemon.pid" ]'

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
    ( . "$MOD/lib/common.sh"; . "$MOD/lib/apps.sh"; . "$MOD/lib/login.sh"; . "$MOD/lib/redirect.sh"; . "$MOD/lib/hotspot.sh"; . "$MOD/lib/settings.sh"
      . "$MOD/lib/daemon.sh"; redirect_settled )
}
sleep 60 & fake_ub=$!
echo "$fake_ub" > "$DATA/run/unbound.pid"
echo "$fake_ub" > "$DATA/run/bypass"
settled && pass || fail "held off for the Unbound that runs: settled"
echo 1 > "$DATA/run/bypass"
settled && fail "a hold for an earlier Unbound counts as settled" || pass
kill "$fake_ub"; wait "$fake_ub" 2>/dev/null
rm -f "$DATA/run/unbound.pid" "$DATA/run/bypass"

done_testing
