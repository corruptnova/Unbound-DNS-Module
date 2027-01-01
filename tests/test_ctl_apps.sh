#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): apps without blocking.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

LIST="$DATA/lists/apps.list"
# The routing rules, as the fake approute has them (what they do on a real
# kernel: test_apps_kernel.sh), and the firewall's, which stay as they are.
A4="$STUB_STATE/approute.4"; A6="$STUB_STATE/approute.6"
R4="$STUB_STATE/iptables/nat/UNBOUND_DNS"
# has_app UID / no_app UID: a rule for the app in both families, or in none.
has_app() { grep -qsx "$1" "$A4" && grep -qsx "$1" "$A6"; }
no_app() { ! cat "$A4" "$A6" 2>/dev/null | grep -qx "$1"; }
# app NAME UID...: installed, one folder per user as Android has them.
app() {
    _app="$1"; shift
    for _app_uid in "$@"; do
        mkdir -p "$TMP/userde/$((_app_uid / 100000))/$_app"; chown "$_app_uid" "$TMP/userde/$((_app_uid / 100000))/$_app"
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
grep -q '^approute set [46]' "$STUB_STATE/calls.log" && fail "apps: no rule even tried without apps" || pass
assert_contains "apps: none in settings" '"apps":0' "$(ctl settings)"
_before="$(cat "$R4")"

# --- added: each user's uid, both families, over live rules -------------------------
mark="$(calls_mark)"; log_mark="$(wc -l < "$DATA/log/module.log")"
assert_eq "apps: added at once" '{"ok":true,"applied":true}' "$(ctl app-add com.bank.app)"
has_app 10200 && pass || fail "apps: added: rules there when the command returns: $(cat "$A4" "$A6")"
has_app 1010200 && pass || fail "apps: added: the second user's too"
assert_eq "apps: added: the firewall left alone" "" "$(calls_after "$mark" | grep '^ip6\{0,1\}tables ')"
assert_eq "apps: the firewall's rules as before" "$_before" "$(cat "$R4")"
logged 'apps: com.bank.app added to the apps without blocking' && pass || fail "apps: logged"
assert_contains "apps: port 853 still blocked for it" "$(cat "$STUB_STATE/iptables/filter/UNBOUND_DOT" | grep -c 10200)" 0
ctl app-add com.bank.app >/dev/null
assert_eq "apps: added twice: listed once" com.bank.app "$(cat "$LIST")"
assert_contains "apps: one in settings" '"apps":1' "$(ctl settings)"
ctl app-add com.game.fun >/dev/null
has_app 10201 && has_app 10200 && pass || fail "apps: a second one beside the first"

# --- refused ------------------------------------------------------------------------
listed_before="$(cat "$LIST")"
for _b in '' com 'com.a;id' '../x.y' '.a.b' 'com.a b' '1com.a' "$(printf 'com.a\ncom.b')"; do
    assert_fails "apps: refused: '$_b'" ctl app-add "$_b"
done
assert_contains "apps: not installed: says so" "is not installed" "$(ctl app-add com.none.here 2>&1)"
assert_contains "apps: part of Android: says why" "runs as part of Android" "$(ctl app-add com.android.settings 2>&1)"
assert_eq "apps: refused ones not listed" "$listed_before" "$(cat "$LIST")"

# --- what the page reads ------------------------------------------------------------
json="$(ctl apps)"
assert_json "apps: json" "$json"
assert_contains "apps: json: a chosen one" '{"package":"com.bank.app","system":false,"on":true,"installed":true}' "$json"
assert_contains "apps: json: a system app, not chosen" '{"package":"com.android.browser","system":true,"on":false,"installed":true}' "$json"
assert_not_contains "apps: json: none that cannot be chosen" 'com.android.settings' "$json"
assert_contains "apps: json: the Android version" '"sdk":34' "$json"
assert_contains "apps: json: this kernel can" '"supported":true' "$json"

# --- removed ------------------------------------------------------------------------
assert_eq "apps: removed at once" '{"ok":true,"applied":true}' "$(ctl app-remove com.game.fun)"
no_app 10201 && has_app 10200 && pass || fail "apps: removed: its rules only"
ctl app-remove com.bank.app >/dev/null
[ ! -e "$A4" ] && [ ! -e "$A6" ] && pass || fail "apps: all removed: no rule left"

# --- redirect off, supervisor stopped: kept for later ---------------------------------
# Before the redirect: a rule without it leaves the app without an answer.
clear_first() {
    calls_after "$1" | awk '/^approute set 4$/ && !a { a = NR } /^iptables .*-D OUTPUT -j UNBOUND_DNS$/ && !d { d = NR }
        END { exit !(a && d && a < d) }'
}
ctl app-add com.bank.app >/dev/null; mark="$(calls_mark)"
ctl redirect off >/dev/null
no_app 10200 && pass || fail "apps: redirect off: no rule left"
clear_first "$mark" && pass || fail "apps: redirect off: the apps' rules go first: $(calls_after "$mark" | grep 'approute\|OUTPUT')"
ctl app-remove com.bank.app >/dev/null
assert_eq "apps: redirect off: saved" '{"ok":true,"applied":false}' "$(ctl app-add com.bank.app)"
ctl redirect on >/dev/null; has_app 10200 && pass || fail "apps: there once the redirect is on"
mark="$(calls_mark)"; ctl stop >/dev/null; wait_for 10 daemon_gone
no_app 10200 && clear_first "$mark" && pass || fail "apps: stopped: no rule left, gone before the redirect"
assert_eq "apps: stopped: saved" '{"ok":true,"applied":false}' "$(ctl app-add com.game.fun)"

# --- no redirect, no rule: whatever fails on the way -----------------------------------
# A rule without the redirect leaves the app without any DNS.
one_pass() { passes 0; }                # one that began after this
UNBOUND_POLL=60 UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 has_app 10200 || fail "apps: setup: started for the failures"; one_pass
# Another app removed our jump, and iptables fails as we put it back; then
# the owner turns the redirect off.
: > "$STUB_STATE/iptables.noadd"; : > "$STUB_STATE/iptables/nat/OUTPUT"; one_pass
no_app 10200 && pass || fail "apps: the redirect cannot be put back: no rule left"
rm -f "$STUB_STATE/iptables.noadd"; ctl redirect off >/dev/null
no_app 10200 && [ ! -e "$STUB_STATE/approute.login" ] && pass || fail "apps: then turned off: no rule left"
assert_eq "apps: then turned off: nothing in the firewall either" "" "$(live_jumps)"
ctl redirect on >/dev/null; has_app 10200 && pass || fail "apps: on again: the rules are back"
# approute fails as the redirect goes: done again on a later pass.
: > "$STUB_STATE/approute.fail"; ctl redirect off >/dev/null
has_app 10200 || fail "apps: setup: a rule could not be removed"
rm -f "$STUB_STATE/approute.fail"; one_pass
no_app 10200 && [ ! -e "$STUB_STATE/approute.login" ] && pass || fail "apps: approute failed at first: no rule left a pass later"
ctl redirect on >/dev/null
# With an app chosen, the IPv6 redirect counts as much as the IPv4 one:
# looked at on every pass, not only at maintenance.
: > "$STUB_STATE/ip6tables/nat/OUTPUT"; one_pass
grep -qx -- '-j UNBOUND_DNS' "$STUB_STATE/ip6tables/nat/OUTPUT" && pass || fail "apps: the IPv6 redirect something else removed: back at the next pass"
ctl stop >/dev/null; wait_for 10 daemon_gone

# --- followed: reinstalled with another uid, uninstalled ------------------------------
UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 has_app 10201 && has_app 10200 && pass || fail "apps: there from the start"
# Android's network service restarted: it empties the routing rules.
rm -f "$A4" "$A6"; wait_for 10 has_app 10200 && pass || fail "apps: rules something else removed: back"
rm -rf "$TMP/userde/0/com.game.fun"; app com.game.fun 10333
wait_for 10 has_app 10333 && no_app 10201 && pass || fail "apps: reinstalled: the new uid followed"
rm -rf "$TMP/userde/0/com.game.fun"; sed -i '/com.game.fun/d' "$STUB_STATE/packages"
wait_for 10 no_app 10333 && pass || fail "apps: uninstalled: no rule for its uid"
assert_contains "apps: json: uninstalled, still listed" '{"package":"com.game.fun","system":false,"on":true,"installed":false}' "$(ctl apps)"
assert_eq "apps: an uninstalled one can be removed" '{"ok":true,"applied":true}' "$(ctl app-remove com.game.fun)"
# A list edited by hand: only what is a package name, never a system uid.
printf '%s\n' 'com.bank.app' '../..' 'com.android.settings' '; reboot' > "$LIST"; : > "$DATA/run/apps.changed"; passes
has_app 10200 && no_app 1000 && pass || fail "apps: edited by hand: only valid names, no system uid"

# --- IPv6 switched off by sysctl (no ::1), and rules that cannot be set ------------------
ctl stop >/dev/null; wait_for 10 daemon_gone; ctl app-remove com.bank.app >/dev/null
cp "$TMP/if_inet6" "$TMP/if_inet6.keep"
printf 'fe800000000000000000000000000001 02 40 20 80   dummy0\n' > "$TMP/if_inet6"; log_mark="$(wc -l < "$DATA/log/module.log")"
UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
assert_eq "apps: IPv6 off: added at once" '{"ok":true,"applied":true}' "$(ctl app-add com.bank.app)"
grep -qsx 10200 "$A4" && [ ! -e "$A6" ] && pass || fail "apps: IPv6 off: a rule for IPv4 alone"
sleep 5
assert_eq "apps: IPv6 off: nothing to complain about" "" "$(tail -n "+$((log_mark + 1))" "$DATA/log/module.log" | grep 'not every rule')"
mv "$TMP/if_inet6.keep" "$TMP/if_inet6"
: > "$STUB_STATE/approute.fail"; log_mark="$(wc -l < "$DATA/log/module.log")"
logged 'not every rule could be set' && pass || fail "apps: a rule that cannot be set: logged"
sleep 5
assert_eq "apps: a rule that cannot be set: logged once" 1 "$(tail -n "+$((log_mark + 1))" "$DATA/log/module.log" | grep -c 'not every rule')"
rm -f "$STUB_STATE/approute.fail"

# --- without IPv6 redirect, and a kernel that cannot do it ------------------------------
ctl stop >/dev/null; wait_for 10 daemon_gone
: > "$STUB_STATE/ip6tables.nonat"
UNBOUND_MAINT=600 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 grep -qsx 10200 "$A4" && [ ! -e "$A6" ] && pass || fail "apps: IPv6 not redirected: a rule for IPv4 alone"
ctl stop >/dev/null; wait_for 10 daemon_gone; rm -f "$STUB_STATE/ip6tables.nonat"

: > "$STUB_STATE/approute.old"; log_mark="$(wc -l < "$DATA/log/module.log")"
UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present; wait_for 10 new_log_has 'cannot tell apps. lookups apart' && pass || fail "apps: old kernel: logged"
sleep 5
no_app 10200 && pass || fail "apps: old kernel: no rule"
assert_eq "apps: old kernel: logged once" 1 "$(tail -n "+$((log_mark + 1))" "$DATA/log/module.log" | grep -c 'lookups apart')"
# A marker that cannot be written (storage full, say) must not end the
# supervisor: a shell ends when ":" cannot open the file it should write to.
ctl stop >/dev/null; wait_for 10 daemon_gone; rm -f "$DATA/run/apps.old"; mkdir "$DATA/run/apps.old"
UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present; sleep 5
passes 0 && pass || fail "apps: a marker that cannot be written: the supervisor goes on"
rmdir "$DATA/run/apps.old" 2>/dev/null
assert_eq "no ':' writes a file in the module" "" "$(grep -nE '(^|[;{(]|then|else|do|if|\|\||&&) *: *>' "$REPO_DIR"/module/*.sh "$REPO_DIR"/module/lib/*.sh)"
assert_contains "apps: old kernel: the page is told" '"supported":false' "$(ctl apps)"
assert_contains "apps: old kernel: refused, says why" "can't tell which app a lookup comes from" "$(ctl app-add com.android.browser 2>&1)"
assert_eq "apps: old kernel: can be taken off" '{"ok":true,"applied":true}' "$(ctl app-remove com.bank.app)"
rm -f "$STUB_STATE/approute.old"
ctl stop >/dev/null; wait_for 10 daemon_gone

# --- the storage full: a list is changed whole, or left as it is ---------------------------
SMALL="$TMP/small"; mkdir "$SMALL"
# wanted COMMAND ARGUMENT: what the list has to be after that, from what it $was.
wanted() {
    case "$1" in
        list-add) printf '%s\n%s\t1\t%s\t%s\n' "$was" "$(printf %s "$2" | md5sum | cut -c1-12)" new.example "$2" ;;
        list-remove) echo "$was" | grep -v "^$2" ;;
        list-enable) echo "$was" | sed "s/^\($2.\)1/\10/" ;;
        *add) printf '%s\n%s\n' "$was" "$2" | sort ;;
        *) echo "$was" | grep -vxF "$2" ;;
    esac
}
if mount -t tmpfs -o size=8m none "$SMALL" 2>/dev/null; then
    printf '%s\n' com.bank.app com.game.fun > "$LIST"
    printf '%s\n' a.example.org b.example.org > "$DATA/lists/allow.list"; cp "$DATA/lists/allow.list" "$DATA/lists/block.list"
    for n in 1 2 3; do printf 'aaaaaaaaaa0%d\t1\tList %d\thttps://example.com/%d.txt\n' $n $n $n; done > "$DATA/lists/sources.list"
    wrong=""; refused=0; accepted=0
    for free in 4 8 12 16 24 48 96 400; do
        for command in "apps app-add com.android.browser" "apps app-remove com.bank.app" "allow allow-add new.example.org" \
                "block block-remove a.example.org" "sources list-add https://new.example/l.txt" "sources list-remove aaaaaaaaaa01" \
                "sources list-enable aaaaaaaaaa02 0"; do
            # shellcheck disable=SC2086
            set -- $command; list="$SMALL/lists/$1.list"; shift
            rm -rf "${SMALL:?}"/*; cp -a "$DATA/." "$SMALL/"; was="$(cat "$list")"; want="$(wanted "$1" "$2")"
            available="$(df -k "$SMALL" | awk 'END { print $(NF - 2) }')"
            dd if=/dev/zero of="$SMALL/filler" bs=1024 count=$((available - free)) 2>/dev/null
            said="$(UNBOUND_DATA="$SMALL" sh "$MOD/ctl.sh" "$@" 2>&1)"; status=$?; is_now="$(cat "$list")"
            if [ "$status" = 0 ]; then
                accepted=$((accepted + 1)); [ "$is_now" = "$want" ] || wrong="$wrong [$free KB, $1: said yes: $is_now]"
            else
                refused=$((refused + 1)); [ "$is_now" = "$was" ] || wrong="$wrong [$free KB, $1: said no ($said): $is_now]"
                case "$said" in *"storage is full"*|*busy*) ;; *) wrong="$wrong [$free KB, $1: did not say why: $said]" ;; esac
            fi
            [ ! -e "$list.tmp" ] || wrong="$wrong [$free KB, $1: left its temporary file]"
        done
    done
    umount "$SMALL"
    assert_eq "storage full: a list is changed whole or not at all" "" "$wrong"
    [ "$refused" -gt 0 ] && [ "$accepted" -gt 0 ] && pass || fail "storage full: the test had both: $refused refused, $accepted done"
else
    [ "${CI:-}" != true ] || fail "storage full: no tmpfs could be mounted here"
fi

done_testing
