#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): apps without blocking.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

LIST="$D/lists/apps.list"
R4="$STUB_STATE/iptables/nat/UNBOUND_DNS"; R6="$STUB_STATE/ip6tables/nat/UNBOUND_DNS"
app_rule() { echo "-p $2 --dport 53 -m owner --uid-owner $1 -j REDIRECT --to-ports 5337"; }
# has_app UID / no_app UID: every rule of the app is there, or none is.
has_app() {
    for _hf in "$R4" "$R6"; do for _hp in udp tcp; do
        grep -qxF -- "$(app_rule "$1" "$_hp")" "$_hf" || return 1
    done; done
}
no_app() { ! grep -q -- "--uid-owner $1 -j REDIRECT" "$R4" "$R6"; }
# app NAME UID...: installed, one folder per user as Android has them.
app() {
    _an="$1"; shift
    for _au in "$@"; do
        mkdir -p "$TMP/userde/$((_au / 100000))/$_an"; chown "$_au" "$TMP/userde/$((_au / 100000))/$_an"
    done
}
app com.bank.app 10200 1010200
app com.game.fun 10201
app com.android.settings 1000
app com.android.browser 10050
cat > "$STUB_STATE/packages" <<'X'
com.bank.app 10200,1010200 user
com.game.fun 10201 user
com.android.settings 1000 system
com.android.browser 10050 system
X

# --- none chosen: nothing changes ---------------------------------------------------
UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present || fail "apps: setup: redirect up"; passes
grep -q 5337 "$R4" "$R6" && fail "apps: no rule for the apps' port without apps" || pass
assert_contains "apps: none in settings" '"apps":0' "$(ctl settings)"
_before="$(cat "$R4")"

# --- added: each user's uid, both families, over live rules -------------------------
_live="$(live_jumps)"; _m="$(calls_mark)"; log_mark="$(wc -l < "$D/log/module.log")"
assert_eq "apps: added at once" '{"ok":true,"applied":true}' "$(ctl app-add com.bank.app)"
has_app 10200 && pass || fail "apps: added: rules there when the command returns: $(cat "$R4")"
has_app 1010200 && pass || fail "apps: added: the second user's too"
assert_eq "apps: added: no chain emptied while its jump was live" "" "$(flushed_live "$_m" "$_live")"
assert_eq "apps: rules after the exempt ones, before the general redirect" ok "$(awk '
    /-j RETURN/ { r = NR } /--to-ports 5337/ { if (!a) a = NR; z = NR } /--to-ports 5335/ && !g { g = NR }
    END { if (r && a > r && z < g) print "ok"; else print "RETURN to " r ", apps " a "-" z ", general from " g }' "$R4")"
new_log_has 'apps: com.bank.app added to the apps without blocking' && pass || fail "apps: logged"
assert_contains "apps: port 853 still blocked for it" "$(cat "$STUB_STATE/iptables/filter/UNBOUND_DOT" | grep -c 10200)" 0
ctl app-add com.bank.app >/dev/null
assert_eq "apps: added twice: listed once" com.bank.app "$(cat "$LIST")"
assert_contains "apps: one in settings" '"apps":1' "$(ctl settings)"
ctl app-add com.game.fun >/dev/null
has_app 10201 && has_app 10200 && pass || fail "apps: a second one beside the first"

# --- refused ------------------------------------------------------------------------
_l="$(cat "$LIST")"
for _b in '' com 'com.a;id' '../x.y' '.a.b' 'com.a b' '1com.a' "$(printf 'com.a\ncom.b')"; do
    assert_fails "apps: refused: '$_b'" ctl app-add "$_b"
done
assert_contains "apps: not installed: says so" "is not installed" "$(ctl app-add com.none.here 2>&1)"
assert_contains "apps: part of Android: says why" "runs as part of Android" "$(ctl app-add com.android.settings 2>&1)"
assert_eq "apps: refused ones not listed" "$_l" "$(cat "$LIST")"

# --- what the page reads ------------------------------------------------------------
json="$(ctl apps)"
assert_json "apps: json" "$json"
assert_contains "apps: json: a chosen one" '{"package":"com.bank.app","system":false,"on":true,"installed":true}' "$json"
assert_contains "apps: json: a system app, not chosen" '{"package":"com.android.browser","system":true,"on":false,"installed":true}' "$json"
assert_not_contains "apps: json: none that cannot be chosen" 'com.android.settings' "$json"
assert_contains "apps: json: the Android version" '"sdk":34' "$json"

# --- removed ------------------------------------------------------------------------
assert_eq "apps: removed at once" '{"ok":true,"applied":true}' "$(ctl app-remove com.game.fun)"
no_app 10201 && has_app 10200 && pass || fail "apps: removed: its rules only"
ctl app-remove com.bank.app >/dev/null
assert_eq "apps: all removed: the rules as before" "$_before" "$(cat "$R4")"

# --- redirect off, supervisor stopped: kept for later ---------------------------------
ctl redirect off >/dev/null
assert_eq "apps: redirect off: saved" '{"ok":true,"applied":false}' "$(ctl app-add com.bank.app)"
ctl redirect on >/dev/null; has_app 10200 && pass || fail "apps: there once the redirect is on"
ctl stop >/dev/null; wait_for 10 daemon_gone
assert_eq "apps: stopped: saved" '{"ok":true,"applied":false}' "$(ctl app-add com.game.fun)"

# --- followed: reinstalled with another uid, uninstalled ------------------------------
UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 has_app 10201 && has_app 10200 && pass || fail "apps: there from the start"
rm -rf "$TMP/userde/0/com.game.fun"; app com.game.fun 10333
wait_for 10 has_app 10333 && no_app 10201 && pass || fail "apps: reinstalled: the new uid followed"
rm -rf "$TMP/userde/0/com.game.fun"; sed -i '/com.game.fun/d' "$STUB_STATE/packages"
wait_for 10 no_app 10333 && pass || fail "apps: uninstalled: no rule for its uid"
assert_contains "apps: json: uninstalled, still listed" '{"package":"com.game.fun","system":false,"on":true,"installed":false}' "$(ctl apps)"
assert_eq "apps: an uninstalled one can be removed" '{"ok":true,"applied":true}' "$(ctl app-remove com.game.fun)"
# A list edited by hand: only what is a package name, never a system uid.
printf '%s\n' 'com.bank.app' '../..' 'com.android.settings' '; reboot' > "$LIST"; : > "$D/run/apps.changed"; passes
has_app 10200 && no_app 1000 && pass || fail "apps: edited by hand: only valid names, no system uid"
ctl stop >/dev/null; wait_for 10 daemon_gone

done_testing
