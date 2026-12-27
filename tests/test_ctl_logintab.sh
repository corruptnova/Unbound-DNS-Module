#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): "Sign in to network" stays in
# Android's login app and does not open the browser (login.sh, logintab_*):
# Android's flag for it at -1, on this phone only, while DNS is redirected.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

DEVICE_CONFIG="$STUB_STATE/device_config"; mkdir -p "$DEVICE_CONFIG"
FLAG=captive_portal_login/captive_portal_custom_tabs
# What Google has pushed, and an override of someone else's for another flag.
echo "$FLAG=0" > "$DEVICE_CONFIG/pushed"; echo "other/flag=-1" > "$DEVICE_CONFIG/local"
echo 36 > "$STUB_STATE/sdk"
# is VALUE: the phone's own value for the flag; "none": there is none.
is() { _flag_value="$(sed -n "s|^$FLAG=||p" "$DEVICE_CONFIG/local")"; [ "${_flag_value:-none}" = "$1" ]; }
marked() { grep -qx 'LOGIN_TAB_OFF=1' "$DATA/settings.conf"; }
# ours: set and noted; gone: nothing of ours, not in the settings either.
ours() { is -1 && marked; }
gone() { is none && ! grep -q LOGIN_TAB "$DATA/settings.conf" && grep -qx 'other/flag=-1' "$DEVICE_CONFIG/local"; }
show() { cat "$DEVICE_CONFIG/local" "$DATA/settings.conf"; calls_after "${mark:-1}" | grep device_config; tail -n 5 "$DATA/log/module.log"; }
asked() { calls_after "$mark" | grep -c "^device_config $1"; }
up() { UNBOUND_MAINT="${1:-600}" sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 & wait_for 10 jump_present || fail "login tab: setup: redirect up"; }
down() { ctl stop >/dev/null; wait_for 10 daemon_gone; }

# --- only once Android has started ------------------------------------------------------
: > "$STUB_STATE/booting"; mark="$(calls_mark)"
up; passes
is none && [ "$(asked '')" = 0 ] && pass || fail "login tab: Android not started: not even asked: $(show)"
rm -f "$STUB_STATE/booting"; passes
ours && pass || fail "login tab: set once Android has started: $(show)"
calls_after "$mark" | grep -qx 'device_config override captive_portal_login captive_portal_custom_tabs -1' && pass || fail "login tab: the command: $(show)"
grep -qx 'other/flag=-1' "$DEVICE_CONFIG/local" && pass || fail "login tab: other flags left alone: $(show)"
grep -q "sign-in pages open in Android's login app" "$DATA/log/module.log" && pass || fail "login tab: logged: $(show)"
passes 3
assert_eq "login tab: set once" 1 "$(asked override)"
assert_eq "login tab: not looked at on every pass" 2 "$(asked list_local_overrides)"
assert_contains "login tab: in the diagnostics" "sign-in pages in the browser: -1 (kept in the login app by the module)" "$(ctl diag)"

# --- the switch, and Stop -----------------------------------------------------------------
ctl redirect off >/dev/null; passes
gone && pass || fail "login tab: redirect off: Google's value counts again: $(show)"
grep -q "sign-in pages open as Android chooses" "$DATA/log/module.log" && pass || fail "login tab: taken back: logged: $(show)"
mark="$(calls_mark)"; passes 2
assert_eq "login tab: redirect off: left alone from then on" 0 "$(asked '')"
ctl redirect on >/dev/null; passes
ours && pass || fail "login tab: redirect on again: $(show)"
# Someone else's value since then, not seen yet: it stays.
sed -i "s|^$FLAG=.*|$FLAG=1|" "$DEVICE_CONFIG/local"; ctl redirect off >/dev/null; passes
is 1 && ! marked && pass || fail "login tab: redirect off: someone else's value stays: $(show)"
sed -i "\\|^$FLAG=|d" "$DEVICE_CONFIG/local"; ctl redirect on >/dev/null; passes
ours && pass || fail "login tab: redirect on once more: $(show)"
down
gone && pass || fail "login tab: stopped: taken back: $(show)"

# --- the phone switched off: it stays, and is still known as ours at the next start ------------
up; wait_for 10 ours || fail "login tab: setup: set again: $(show)"
kill -9 "$(cat "$DATA/run/daemon.pid")"; pkill -9 -f "$MOD/bin/unbound" 2>/dev/null
ours && pass || fail "login tab: killed: still there"
mark="$(calls_mark)"; up; passes
ours && [ "$(asked override)" = 0 ] && pass || fail "login tab: started again: not set twice: $(show)"
# --- the module disabled ---------------------------------------------------------------------
touch "$MOD/disable"; wake; wait_for 15 daemon_gone || fail "login tab: setup: disabled"
gone && pass || fail "login tab: disabled: taken back: $(show)"
rm -f "$MOD/disable"
# Killed, then stopped by hand.
up; wait_for 10 ours || fail "login tab: setup: set again (2): $(show)"
kill -9 "$(cat "$DATA/run/daemon.pid")"; ctl stop >/dev/null
gone && pass || fail "login tab: stopped without a supervisor: taken back: $(show)"

# --- emptied by Android (rescue mode), and changed by someone else, meanwhile --------------------
up 2; wait_for 10 ours || fail "login tab: setup: set again (3): $(show)"
sed -i "\\|^$FLAG=|d" "$DEVICE_CONFIG/local"
wait_for 10 ours && pass || fail "login tab: emptied: back on a maintenance pass: $(show)"
sed -i "s|^$FLAG=.*|$FLAG=1|" "$DEVICE_CONFIG/local"; wait_for 10 eval '! marked' && is 1 && pass || fail "login tab: someone else's value stays: $(show)"
mark="$(calls_mark)"; down
is 1 && [ "$(asked clear_override)" = 0 ] && pass || fail "login tab: and is not taken back: $(show)"
# -1 by someone else, too.
sed -i "s|^$FLAG=.*|$FLAG=-1|" "$DEVICE_CONFIG/local"; mark="$(calls_mark)"
up 2; wait_for 10 eval '[ "$(asked list_local_overrides)" -ge 2 ]'; down
is -1 && ! marked && [ "$(asked clear_override)$(asked override)" = 00 ] && pass || fail "login tab: someone else's -1: neither set nor taken back: $(show)"
sed -i "\\|^$FLAG=|d" "$DEVICE_CONFIG/local"

# --- Android does not answer for a moment ---------------------------------------------------------
up 2; wait_for 10 ours || fail "login tab: setup: set again (4): $(show)"
: > "$STUB_STATE/device_config.fail"; mark="$(calls_mark)"
wait_for 10 eval '[ "$(asked list_local_overrides)" -ge 2 ]'; passes
ours && pass || fail "login tab: no answer: still known as ours: $(show)"
ctl redirect off >/dev/null; passes; marked && pass || fail "login tab: not taken back yet: still known as ours: $(show)"
rm -f "$STUB_STATE/device_config.fail"
wait_for 10 gone && pass || fail "login tab: taken back once Android answers: $(show)"
ctl redirect on >/dev/null; down

# --- where it cannot be done --------------------------------------------------------------------------
: > "$STUB_STATE/device_config.refuse"; log_mark="$(wc -l < "$DATA/log/module.log")"; mark="$(calls_mark)"
up 2; wait_for 10 eval '[ "$(asked override)" -ge 2 ]'; passes; down
gone && pass || fail "login tab: refused: nothing noted: $(show)"
assert_eq "login tab: refused: said once" 1 "$(tail -n "+$((log_mark + 1))" "$DATA/log/module.log" | grep -c 'sign-in pages')"
rm -f "$STUB_STATE/device_config.refuse"
for _v in 34 ""; do         # Android 14 has no "override"; a phone that does not say
    echo "$_v" > "$STUB_STATE/sdk"; mark="$(calls_mark)"
    up; passes; down
    gone && [ "$(asked '')" = 0 ] && pass || fail "login tab: Android '$_v': not even asked: $(show)"
done

done_testing
