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
mark="$(calls_mark)"
UNBOUND_MAINT=1 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present; passes; sleep 1; passes 1
assert_eq "local networks: older Android: asked once" 1 "$(asked "$mark")"
grep -q 'local networks:' "$DATA/log/module.log" && fail "local networks: older Android: logged" || pass
diag_says "local networks: older Android: diag" "no permission needed"
mark="$(calls_mark)"; ctl stop >/dev/null; wait_for 10 daemon_gone
assert_eq "local networks: older Android: nothing to take back" "" "$(calls_after "$mark" | grep '^localnet')"

# Android has no entry for Unbound's user, and would crash over one: said once,
# and nothing is given. One that r7 made, still there after an update without a
# reboot, goes before anything else.
echo noblock > "$LNT"; echo 3003 > "$LNU"; log_mark="$(wc -l < "$DATA/log/module.log")"; mark="$(calls_mark)"
UNBOUND_MAINT=1 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present; passes; sleep 1; passes; sleep 1; passes
assert_eq "local networks: no entry: r7's is taken back first" "localnet remove 3003" "$(calls_after "$mark" | grep '^localnet' | head -n 1)"
allowed && fail "local networks: no entry: r7's is still there" || pass
assert_eq "local networks: no entry: logged once" 1 "$(tail -n "+$((log_mark + 1))" "$DATA/log/module.log" | grep -c 'local networks: .*may not reach them.*Android has no entry for user 3003')"
diag_says "local networks: no entry: diag" "not allowed"
ctl status | grep -q '"running":true' && pass || fail "local networks: no entry: Unbound runs"
ctl stop >/dev/null; wait_for 10 daemon_gone

# The supervisor starts before Android has filled its table: asked on every
# pass until it has, and from then on only at maintenance.
echo empty > "$LNT"; : > "$STUB_STATE/booting"; log_mark="$(wc -l < "$DATA/log/module.log")"; mark="$(calls_mark)"
UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present; passes 1
[ "$(asked "$mark")" -ge 2 ] && pass || fail "local networks: at boot: asked on each pass"
echo odd > "$LNT"; passes 1         # half filled looks like this
new_log_has 'local networks:' && fail "local networks: at boot: logged before Android is up" || pass
echo filled > "$LNT"; passes
allowed && pass || fail "local networks: at boot: given once the table is filled"
new_log_has "local networks: Unbound may reach them (this Android asks for a permission)" && pass || fail "local networks: logged"
calls_after "$mark" | grep -q '^unbound-control .*flush_infra all' && pass || fail "local networks: servers Unbound could not reach are asked again"
diag_says "local networks: given: diag" "allowed"
rm -f "$STUB_STATE/booting"; mark="$(calls_mark)"; passes 1
assert_eq "local networks: given: not asked on ordinary passes" 0 "$(asked "$mark")"
ctl stop >/dev/null; wait_for 10 daemon_gone
allowed && fail "local networks: a stop takes it back" || pass
assert_eq "local networks: taken back from Unbound's user" 1 "$(calls_after "$mark" | grep -c '^localnet remove 3003$')"

# Given before Unbound starts. Android's system restarts and forgets it: back
# at a maintenance pass.
mark="$(calls_mark)"
UNBOUND_MAINT=1 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
assert_eq "local networks: given before Unbound starts" "localnet allow 3003" \
    "$(calls_after "$mark" | grep -E '^(localnet allow|unbound started)' | head -n 1)"
: > "$LNU"; wait_for 10 allowed && pass || fail "local networks: given back at a maintenance pass"
ctl stop >/dev/null; wait_for 10 daemon_gone

# A table of another form: said once, and asked again only at maintenance.
# Never filled though Android is up: nothing to say.
for _t in odd empty; do
    echo "$_t" > "$LNT"; log_mark="$(wc -l < "$DATA/log/module.log")"
    UNBOUND_MAINT=1 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
    wait_for 10 jump_present; passes; sleep 1; passes; sleep 1; passes
    warnings=0; [ "$_t" = empty ] || warnings=1
    assert_eq "local networks: $_t table: logged" "$warnings" "$(tail -n "+$((log_mark + 1))" "$DATA/log/module.log" | grep -c 'local networks: .*may not reach them')"
    ctl stop >/dev/null; wait_for 10 daemon_gone
done
diag_says "local networks: diag, never filled" "unknown"
echo odd > "$LNT"; diag_says "local networks: diag, another form" "unknown (localnet: Android's table has another form (a test))"
echo filled > "$LNT"; : > "$LNU"; diag_says "local networks: diag, not given" "not allowed"
rm -f "$LNT" "$LNU"

# --- a blocklist on a server at home --------------------------------------------------
# Downloads run as "nobody", whom Android 17 keeps off local networks. One
# from a server there runs as Unbound's user, and can reach only that server.
mkdir -p "$STUB_STATE/home"; echo 192.168.7.7 > "$STUB_STATE/home/nas.test"; echo fd00::7 > "$STUB_STATE/home/nas6.test"
for _n in far near port six; do echo "0.0.0.0 $_n.example.com" > "$STUB_STATE/www/$_n.txt"; done
for _u in lists.example/far.txt nas.test/near.txt nas.test:8443/port.txt nas6.test/six.txt; do
    ctl list-add "https://$_u" "${_u##*/}" >/dev/null
done
# ran FILE: the user and the pin (if any) of FILE's download.
ran() { calls_after "$mark" | sed -n "s|^dropexec run \([0-9]*\) \([0-9]*\) 3003 $MOD/bin/curl .*/$1\$|\1 \2 &|p" | sed 's/^\([0-9]* [0-9]*\) .*\( --connect-to [^ ]*\).*/\1\2/; s/ dropexec .*//'; }
looked() { calls_after "$mark" | grep -c '^dropexec local 9999 9999 3003 '; }

echo filled > "$LNT"; echo 3003 > "$LNU"; mark="$(calls_mark)"
assert_ok "lists at home: update" ctl update-lists --force
assert_eq "lists at home: one on the internet: as nobody" "9999 9999" "$(ran far.txt)"
assert_eq "lists at home: one at home: as Unbound's user, that server only" "3003 3003 --connect-to ::192.168.7.7:" "$(ran near.txt)"
assert_eq "lists at home: with a port" "3003 3003 --connect-to ::192.168.7.7:" "$(ran port.txt)"
assert_eq "lists at home: over IPv6" "3003 3003 --connect-to ::[fd00::7]:" "$(ran six.txt)"
assert_eq "lists at home: every server is looked up as nobody" "$(calls_after "$mark" | grep -c "^dropexec run .* $MOD/bin/curl ")" "$(looked)"
for _n in far near port six; do
    grep -q "\"$_n.example.com\.\"" "$DATA/blocklist.conf" && pass || fail "lists at home: $_n is in the blocklist"
done
# Unbound's user may not either (the module is off, or the table is of another form).
: > "$LNU"; mark="$(calls_mark)"; ctl update-lists --force
assert_eq "lists at home: no permission to use: as nobody" "9999 9999" "$(ran near.txt)"
assert_eq "lists at home: no permission to use: not looked up" 0 "$(looked)"
# An older Android lets "nobody" there too.
rm -f "$LNT" "$LNU"; mark="$(calls_mark)"; ctl update-lists --force
assert_eq "lists at home: older Android: as nobody" "9999 9999" "$(ran near.txt)"
assert_eq "lists at home: older Android: not looked up" 0 "$(looked)"

done_testing
