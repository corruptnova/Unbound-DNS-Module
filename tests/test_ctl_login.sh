#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): the Wi-Fi login app past Unbound.
# What the rules do on a real kernel: test_login_kernel.sh.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

LOGIN_UIDS="$STUB_STATE/approute.login"; LOGIN6_UIDS="${LOGIN_UIDS}6"
MARKS="$STUB_STATE/iptables/mangle/UNBOUND_LOGIN"; MASQ="$STUB_STATE/iptables/nat/UNBOUND_LOGIN"
OUT="$STUB_STATE/iptables/mangle/OUTPUT"; POST="$STUB_STATE/iptables/nat/POSTROUTING"
SRC='-s 203.0.113.53'; BIT='0x200000/0x200000'
uids() { tr '\n' ' ' 2>/dev/null < "$LOGIN_UIDS"; }
uids_are() { [ "$(uids)" = "$1" ]; }
# whole UID...: every rule there, for these uids and no other.
whole() {
    uids_are "$* " && grep -qsxF -- '-j UNBOUND_LOGIN' "$OUT" && grep -qsxF -- '-j UNBOUND_LOGIN' "$POST" \
        && [ "$(cat "$MASQ" 2>/dev/null)" = "$SRC -m mark --mark $BIT -j MASQUERADE" ] \
        && [ "$(cat "$MARKS" 2>/dev/null)" = "$(for _w in 0 "$@"; do echo "$SRC -m owner --uid-owner $_w -j MARK --set-xmark $BIT"; done
            echo "$SRC -m owner ! --socket-exists -j MARK --set-xmark $BIT")" ]
}
nothing() {
    [ ! -e "$LOGIN_UIDS" ] && [ ! -e "$LOGIN6_UIDS" ] && [ ! -e "$MARKS" ] && [ ! -e "$MASQ" ] && ! grep -qs UNBOUND_LOGIN "$OUT" "$POST"
}
show() { echo "uids: $(uids)"; head -n 9 "$OUT" "$POST" "$MARKS" "$MASQ" 2>&1; }
# in_order MARK PATTERN...: since MARK, calls matching these came in this order.
in_order() {
    _order_mark="$1"; shift; _last_line=0
    for _pattern in "$@"; do
        _line="$(calls_after "$_order_mark" | grep -nE -- "$_pattern" | head -n 1 | cut -d: -f1)"
        [ -n "$_line" ] && [ "$_line" -gt "$_last_line" ] || return 1
        _last_line="$_line"
    done
}

# --- set up with the redirect, after it ------------------------------------------------
# The fixture's phone: the first user's copy has root's uid (never an app's: no
# rule for it), the second user's 1010099.
mark="$(calls_mark)"
UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present || fail "login: setup: redirect up"; passes
whole 1010099 && pass || fail "login: every rule there: $(show)"
in_order "$mark" 'nat -I OUTPUT -j UNBOUND_DNS' '-I POSTROUTING -j UNBOUND_LOGIN' 'mangle -I OUTPUT -j UNBOUND_LOGIN' 'approute set login 1010099' \
    && pass || fail "login: the routing rules last: $(calls_after "$mark" | grep 'approute\|-I ')"
awk -v want="$SRC -m mark --mark $BIT -j RETURN" '$0 == want { r = NR } /REDIRECT/ && !d { d = NR } END { exit !(r && r < d) }' \
    "$STUB_STATE/iptables/nat/UNBOUND_DNS" && pass || fail "login: let past the redirect: $(cat "$STUB_STATE/iptables/nat/UNBOUND_DNS")"
calls_after "$mark" | grep '^ip6tables' | grep -q 'LOGIN\|203\.0\.113' && fail "login: IPv6 left alone" || pass
assert_eq "login: the routing rules set once in the first pass" 1 "$(calls_after "$mark" | grep -c '^approute set login 1010099$')"
assert_eq "login: not sent to a link-local IPv6 server, as Unbound would answer" 1010099 "$(cat "$LOGIN6_UIDS" 2>/dev/null)"
diag="$(ctl diag)"
assert_contains "login: in the diagnostics" "its rules: 1010099" "$diag"
assert_contains "login: with the rules' counters" "iptables mangle UNBOUND_LOGIN" "$diag"

# --- the redirect off, and Stop: gone before it ------------------------------------------
mark="$(calls_mark)"; ctl redirect off >/dev/null
nothing && pass || fail "login: redirect off: nothing left: $(show)"
in_order "$mark" 'approute set login$' 'mangle -D OUTPUT -j UNBOUND_LOGIN' '-D POSTROUTING -j UNBOUND_LOGIN' 'nat -D OUTPUT -j UNBOUND_DNS' \
    && pass || fail "login: redirect off: the routing rules first: $(calls_after "$mark" | grep 'approute\|-D ')"
ctl redirect on >/dev/null; whole 1010099 && pass || fail "login: redirect on again: $(show)"
ctl stop >/dev/null; wait_for 10 daemon_gone
nothing && pass || fail "login: stopped: nothing left: $(show)"

# --- kept up to date on maintenance passes ----------------------------------------------
UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 whole 1010099 || fail "login: setup: started again"
sleep 1; mark="$(calls_mark)"; sleep 5
assert_eq "login: nothing rebuilt while all is in place" "" "$(calls_after "$mark" | grep -- '-[NFAID] [A-Z]* *.*UNBOUND_LOGIN')"
calls_after "$mark" | grep -q '^approute set login 1010099$' && pass || fail "login: the routing rules set again at a maintenance pass"
rm -f "$LOGIN_UIDS"; wait_for 10 whole 1010099 && pass || fail "login: routing rules something else removed: back"
: > "$MARKS"; wait_for 10 whole 1010099 && pass || fail "login: an emptied chain: back: $(show)"
: > "$POST"; wait_for 10 whole 1010099 && pass || fail "login: a jump something else removed: back: $(show)"
# Another user added, and removed: rebuilt over live rules, never empty.
mark="$(calls_mark)"; mkdir -p "$TMP/userde/11/com.android.captiveportallogin"; chown 1110099 "$TMP/userde/11/com.android.captiveportallogin"
wait_for 10 whole 1110099 1010099 && pass || fail "login: a new user's copy: $(show)"
rm -rf "$TMP/userde/11"
wait_for 10 whole 1010099 && pass || fail "login: a removed user's gone: $(show)"
calls_after "$mark" | grep -q -- '-F UNBOUND_LOGIN' && fail "login: a chain emptied while in use" || pass
ctl stop >/dev/null; wait_for 10 daemon_gone

# --- IPv6 DNS that is not redirected: the login app reaches such a server by itself ---------
: > "$STUB_STATE/ip6tables.nonat"
UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present; passes
whole 1010099 && [ ! -e "$LOGIN6_UIDS" ] && pass || fail "login: no IPv6 NAT: link-local servers left alone: $(show)"
ctl stop >/dev/null; wait_for 10 daemon_gone; rm -f "$STUB_STATE/ip6tables.nonat"

# --- kernels that cannot do it: on Unbound, as every app ------------------------------------
: > "$STUB_STATE/iptables.nomangle"; log_mark="$(wc -l < "$DATA/log/module.log")"
UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present && wait_for 10 new_log_has 'login app.s lookups cannot be told apart here' && pass || fail "login: no mangle table: redirect up, and logged"
sleep 5     # a few maintenance passes: each tries again, and clears what it made
wait_for 3 nothing && pass || fail "login: no mangle table: nothing left: $(show)"
assert_eq "login: no mangle table: logged once" 1 "$(tail -n "+$((log_mark + 1))" "$DATA/log/module.log" | grep -c 'login app.s lookups')"
ctl stop >/dev/null; wait_for 10 daemon_gone; rm -f "$STUB_STATE/iptables.nomangle"

: > "$STUB_STATE/approute.old"; mark="$(calls_mark)"
UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present; passes
nothing && ! calls_after "$mark" | grep -q '^approute set' && pass || fail "login: an old kernel: no rule: $(show)"
ctl stop >/dev/null; wait_for 10 daemon_gone; rm -f "$STUB_STATE/approute.old"

# --- a phone without the login app ----------------------------------------------------------
mv "$TMP/userdata/10/com.android.captiveportallogin" "$TMP/gone"; mark="$(calls_mark)"
UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present; passes
nothing && ! calls_after "$mark" | grep '^approute' | grep -qv '^approute linklocal' && pass || fail "login: no login app: nothing even asked of the kernel: $(show)"
ctl stop >/dev/null; wait_for 10 daemon_gone

done_testing
