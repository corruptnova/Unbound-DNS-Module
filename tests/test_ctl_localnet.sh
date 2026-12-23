#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): Android 17 lets Unbound's user onto a
# local network only with a permission. What localnet does for it:
# test_localnet_kernel.sh, and on Android itself tests/emulator/smoke.sh.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

LNT="$STUB_STATE/localnet.table"; LNU="$STUB_STATE/localnet.uids"
allowed() { [ "$(cat "$LNU" 2>/dev/null)" = 3003 ]; }
asked() { calls_after "$1" | grep -c '^localnet allow 3003$'; }
diag_says() { assert_contains "$1" "Unbound on local networks: $2" "$(ctl diag)"; }
# An older Android has no such table: asked once, and never again.
_m="$(calls_mark)"
UNBOUND_MAINT=1 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present; passes; sleep 1; passes 1
assert_eq "local networks: older Android: asked once" 1 "$(asked "$_m")"
grep -q 'local networks:' "$D/log/module.log" && fail "local networks: older Android: logged" || pass
diag_says "local networks: older Android: diag" "no permission needed"
_m="$(calls_mark)"; ctl stop >/dev/null; wait_for 10 daemon_gone
assert_eq "local networks: older Android: nothing to take back" "" "$(calls_after "$_m" | grep '^localnet')"

# The supervisor starts before Android has filled its table: asked on every
# pass until it has, and from then on only at maintenance.
echo empty > "$LNT"; : > "$STUB_STATE/booting"; log_mark="$(wc -l < "$D/log/module.log")"; _m="$(calls_mark)"
UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present; passes 1
[ "$(asked "$_m")" -ge 2 ] && pass || fail "local networks: at boot: asked on each pass"
echo odd > "$LNT"; passes 1         # half filled looks like this
new_log_has 'local networks:' && fail "local networks: at boot: logged before Android is up" || pass
echo filled > "$LNT"; passes
allowed && pass || fail "local networks: at boot: given once the table is filled"
new_log_has "local networks: Unbound may reach them (this Android asks for a permission)" && pass || fail "local networks: logged"
calls_after "$_m" | grep -q '^unbound-control .*flush_infra all' && pass || fail "local networks: servers Unbound could not reach are asked again"
diag_says "local networks: given: diag" "allowed"
rm -f "$STUB_STATE/booting"; _m="$(calls_mark)"; passes 1
assert_eq "local networks: given: not asked on ordinary passes" 0 "$(asked "$_m")"
ctl stop >/dev/null; wait_for 10 daemon_gone
allowed && fail "local networks: a stop takes it back" || pass
assert_eq "local networks: taken back from Unbound's user" 1 "$(calls_after "$_m" | grep -c '^localnet remove 3003$')"

# Given before Unbound starts. Android's system restarts and forgets it: back
# at a maintenance pass.
_m="$(calls_mark)"
UNBOUND_MAINT=1 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
assert_eq "local networks: given before Unbound starts" "localnet allow 3003" \
    "$(calls_after "$_m" | grep -E '^(localnet allow|unbound started)' | head -n 1)"
: > "$LNU"; wait_for 10 allowed && pass || fail "local networks: given back at a maintenance pass"
ctl stop >/dev/null; wait_for 10 daemon_gone

# A table of another form: said once, and asked again only at maintenance.
# Never filled though Android is up: nothing to say.
for _t in odd empty; do
    echo "$_t" > "$LNT"; log_mark="$(wc -l < "$D/log/module.log")"
    UNBOUND_MAINT=1 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
    wait_for 10 jump_present; passes; sleep 1; passes; sleep 1; passes
    _n=0; [ "$_t" = empty ] || _n=1
    assert_eq "local networks: $_t table: logged" "$_n" "$(tail -n "+$((log_mark + 1))" "$D/log/module.log" | grep -c 'local networks: .*may not reach them')"
    ctl stop >/dev/null; wait_for 10 daemon_gone
done
diag_says "local networks: diag, never filled" "unknown"
echo odd > "$LNT"; diag_says "local networks: diag, another form" "unknown (localnet: Android's table has another form (a test))"
echo filled > "$LNT"; : > "$LNU"; diag_says "local networks: diag, not given" "not allowed"
rm -f "$LNT" "$LNU"

done_testing
