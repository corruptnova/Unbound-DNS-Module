#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): the server's name hidden by itself
# where a network cuts encrypted DNS by it (lib/hidename.sh), and the warning
# where that does not help.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

# The network check is started by the supervisor when Unbound cannot resolve;
# checks after the first are 30 s apart, so what happens at once here comes
# from the check's end alone. $STUB_STATE/name-cut: Unbound and the test
# Unbound resolve only without the name; tls/HOST: what the check sees.
export UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=30
OPTIONS="$DATA/options.conf"
tls() { mkdir -p "$STUB_STATE/tls"; echo "$2" > "$STUB_STATE/tls/$1"; }
hidden() { [ "$(cat "$DATA/run/hidename" 2>/dev/null)" = "${1:-100} on" ] && grep -q 'tls-use-sni: no' "$OPTIONS" && [ -f "$STUB_STATE/ub.nosni" ]; }
sent() { [ ! -f "$DATA/run/hidename" ] && ! grep -q tls-use-sni "$OPTIONS" && [ ! -f "$STUB_STATE/ub.nosni" ]; }
blocked() { [ "$(cat "$DATA/run/hidename" 2>/dev/null)" = "${1:-100} blocked" ] && ! grep -q tls-use-sni "$OPTIONS"; }
posts() { grep -c '^cmd \[notification\] \[post\]' "$STUB_STATE/calls.log"; }
last_post() { grep '^cmd \[notification\] \[post\]' "$STUB_STATE/calls.log" | tail -n 1; }
# says WHAT TEXT: the status says TEXT, once the look that found it is over.
says() { _expected_text="$2"; wait_for 20 said && pass || fail "$1: missing '$2' in: $(health_error)"; }
said() { case "$(health_error)" in *"$_expected_text"*) ;; *) return 1 ;; esac; }
health_error() { ctl status | sed -n 's/.*"health_error":"\([^"]*\)".*/\1/p'; }
# by_name: a network that cuts connections by the server's name, on Quad9.
by_name() { open_net; tls dns.quad9.net cut; : > "$STUB_STATE/name-cut"; }
# no_way: one that lets encrypted DNS through neither with it nor without.
no_way() { open_net; tls dns.quad9.net port; tls 9.9.9.9 port; tls cloudflare-dns.com port; echo none > "$STUB_STATE/probe"; }
# open_net: one that blocks nothing, with DNS servers of its own.
open_net() {
    rm -rf "$STUB_STATE/tls"
    rm -f "$STUB_STATE/name-cut" "$STUB_STATE/name-cut-main" "$STUB_STATE/http-date" "$STUB_STATE/caps" "$STUB_STATE/default-network"
    echo 3 > "$STUB_STATE/probe"; echo 3 > "$STUB_STATE/probe-network"
    printf ' /10.0.2.3,/10.0.2.4 ' > "$STUB_STATE/dns-servers"
}
# fails: what the supervisor looks for, failing lookups. Set once, so it has to
# be done with the look before: that ends with a count of what failed so far.
fails() { _hid="$(times_hidden)"; counts 10 10; }
times_hidden() { grep -c 'with the name hidden, Unbound resolves again' "$DATA/log/module.log"; }
# hides [NET]: hidden on that network since "fails", and done with it.
hides() { wait_for 20 hidden "${1:-100}" && wait_for 10 done_hiding; }
done_hiding() { [ "$(times_hidden)" -gt "$_hid" ]; }
open_net
ctl settings-apply RESOLVER=quad9 >/dev/null

# --- hidden where that is what it takes ----------------------------------------------
health_daemon
old_unbound="$(cat "$STUB_STATE/unbound.pid")"; mark="$(calls_mark)"; posts_before="$(posts)"
by_name; fails
hides 100 && pass || fail "by name: hidden on this network"
wait_for 10 not_bypassed && pass || fail "by name: nothing to report"
assert_eq "by name: Unbound's own servers, not the network's" "" "$(netdns)"
jump_present && pass || fail "by name: the redirect stays"
assert_eq "by name: the same Unbound, not restarted" "$old_unbound" "$(cat "$STUB_STATE/unbound.pid")"
assert_eq "by name: one reload, emptying the network's answers" 1 "$(calls_after "$mark" | grep -c '^unbound-control reload$')"
calls_after "$mark" | grep -q '^dropexec probe .* 5336 ' && pass || fail "by name: tried with the test Unbound first"
wait_for 5 new_log_has "health: this network blocks encrypted DNS by the server's name; with the name hidden, Unbound resolves again" && pass \
    || fail "by name: logged"
assert_eq "by name: no notification" "$posts_before" "$(posts)"
wait_desc 5 "Running · Quad9 (encrypted) · $(blocked_now)" "by name: the module list says nothing is wrong"
assert_contains "by name: the setting itself stays off" '"HIDE_SNI":"0"' "$(ctl settings)"
grep -q '^HIDE_SNI' "$DATA/settings.conf" && fail "by name: nothing saved to the settings" || pass

# Other settings meanwhile leave it hidden.
ctl settings-apply PREFETCH=0 >/dev/null
passes 2; hidden 100 && pass || fail "hidden: kept through a settings change"

# Another network: sent again, by a reload that keeps the cache.
mark="$(calls_mark)"; log_mark="$(wc -l < "$DATA/log/module.log")"
open_net; echo 101 > "$STUB_STATE/default-network"
printf 'fe80000000000000021122fffe334455 0c 40 20 80    wlan0\n' >> "$TMP/if_inet6"
wait_for 10 sent && pass || fail "another network: the name is sent again"
wait_for 5 new_log_has "health: another network; the server's name is sent again" && pass || fail "another network: logged"
assert_eq "another network: the cache is kept" 1 "$(calls_after "$mark" | grep -c '^unbound-control reload_keep_cache$')"
assert_eq "another network: still the same Unbound" "$old_unbound" "$(cat "$STUB_STATE/unbound.pid")"

# Between two networks nothing is known: it stays as it is. The default
# network can change with every address the same: seen on a maintenance pass.
export UNBOUND_MAINT=2
health_daemon
by_name; fails
hides 100 || fail "hidden again (maintenance)"
echo none > "$STUB_STATE/default-network"; sleep 3; passes 1
hidden 100 && pass || fail "no network for a moment: still hidden"
echo 102 > "$STUB_STATE/default-network"; rm -f "$STUB_STATE/name-cut"
wait_for 10 sent && pass || fail "another network, the same addresses: sent again"
unset UNBOUND_MAINT

# The new network's addresses come first, and Android makes it the default one
# once it has checked it: looked for until a pass would have come by itself,
# however many come meanwhile (here, one when woken).
export UNBOUND_POLL=60 UNBOUND_MAINT=600
health_daemon
by_name; fails; wake
hides 100 || fail "hidden again (checked first)"
printf 'fe80000000000000021122fffe334466 0d 40 20 80    wlan0\n' >> "$TMP/if_inet6"; passes 4
hidden 100 && pass || fail "another network, checked first: still hidden meanwhile"
echo 104 > "$STUB_STATE/default-network"; rm -f "$STUB_STATE/name-cut"; passes 1
sent && pass || fail "another network, checked first: sent again once it is the default one"
export UNBOUND_POLL=1; unset UNBOUND_MAINT

# Turned on in Settings, or Recursive chosen: the setting is what counts.
health_daemon
by_name; fails
hides 100 || fail "hidden again (settings)"
ctl settings-apply HIDE_SNI=1 >/dev/null
wait_for 10 eval '[ ! -f "$DATA/run/hidename" ]' && grep -q 'tls-use-sni: no' "$OPTIONS" && pass || fail "Hide server name on: hidden by the setting"
echo 103 > "$STUB_STATE/default-network"; passes 2
grep -q 'tls-use-sni: no' "$OPTIONS" && pass || fail "Hide server name on: on every network"
ctl settings-apply HIDE_SNI=0 >/dev/null
fails; hides 103 && pass || fail "Hide server name off again: hidden on this network only"
rm -f "$STUB_STATE/name-cut"
ctl settings-apply RESOLVER=recursive >/dev/null
wait_for 10 sent && pass || fail "Recursive: nothing to hide"
ctl settings-apply RESOLVER=quad9 >/dev/null
passes 1; sent && pass || fail "encrypted again: sent"

# A list update or a settings change is under way: hidden once it is done.
health_daemon
lock_holder apply || fail "a holder of the apply lock"
by_name; fails
wait_for 20 eval '[ "$(calls_after 0 | grep -c "^dropexec probe .* 5336 ")" -gt 0 ] && in_fallback' || fail "busy: into the fallback"
sleep 3; [ ! -f "$DATA/run/hidename" ] && in_fallback && pass || fail "busy: nothing half done meanwhile"
release_holder apply
hides 100 && pass || fail "busy: hidden once it is done"

# A new supervisor (a reboot) knows no network: sent again from the start.
ctl stop >/dev/null
grep -q 'tls-use-sni: no' "$OPTIONS" || fail "stopped while hidden"
rm -f "$STUB_STATE/name-cut"
health_daemon
sent && pass || fail "a new supervisor: the name is sent"

# The test Unbound cannot start: Unbound itself is asked.
: > "$STUB_STATE/test-start-fails"
by_name; fails
hides 100 && pass || fail "the test Unbound does not start: hidden all the same"
rm -f "$STUB_STATE/test-start-fails"

# --- it stops helping -------------------------------------------------------------------
log_mark="$(wc -l < "$DATA/log/module.log")"; posts_before="$(posts)"
no_way; fails
wait_for 30 blocked 100 && pass || fail "it stops helping: the name is sent again, and the network blocks"
wait_for 10 in_net && pass || fail "it stops helping: the network's servers answer"
says "it stops helping: said" "This network blocks encrypted DNS, and hiding the server's name did not help, so the network's DNS servers answer. Blocking still works, but DNSSEC is off and the network sees your lookups."
wait_for 10 eval '[ "$(posts)" = '$((posts_before + 1))' ]' && pass || fail "it stops helping: one notification, at once ($(posts), was $posts_before)"
assert_contains "the notification" "[-t] [This network blocks encrypted DNS] [unbound-dns] [Hiding the server's name did not help. The network's own DNS answers for now: your blocklists still work, but the network can see your lookups.]" "$(last_post)"
wait_desc 5 "⚠ Network DNS fallback · This network blocks encrypted DNS · $(blocked_now | sed 's/ blocked$/ still blocked/')" "module list: this network blocks encrypted DNS"
wait_for 5 new_log_has "health: This network blocks encrypted DNS, and hiding the server's name did not help" && pass || fail "it stops helping: logged"
# More looks find the same: said once.
logged_before="$(new_log_count 'health: ')"; ctl redirect on >/dev/null; sleep 2; passes 2
assert_eq "more looks: nothing said again" "$logged_before" "$(new_log_count 'health: ')"
assert_eq "more looks: no other notification" $((posts_before + 1)) "$(posts)"
# It lets encrypted DNS through again without the name.
by_name; ctl redirect on >/dev/null
wait_for 30 hidden 100 && not_bypassed && pass || fail "blocked, then by name only: hidden after the next check"

# Another network that blocks nothing: the warning does not outlive its own.
no_way; fails
wait_for 30 blocked 100 || fail "blocked again"
open_net; echo 104 > "$STUB_STATE/default-network"
wait_for 10 not_bypassed && sent && pass || fail "another network: no longer said to block"
assert_eq "no second notification within 6 hours" $((posts_before + 1)) "$(posts)"

# --- it never helps ----------------------------------------------------------------------
# The check says "by name", but no server takes a connection without it
# (NextDNS): found with the test Unbound, Unbound itself is not touched.
health_daemon; mark="$(calls_mark)"
open_net; tls dns.quad9.net cut; echo none > "$STUB_STATE/probe"; fails
wait_for 30 blocked 100 && pass || fail "no server without the name: blocks"
assert_eq "no server without the name: Unbound not reloaded" 0 "$(reloads_since "$mark")"
in_fallback && pass || fail "no server without the name: the network's servers answer"
# The test Unbound resolves, Unbound itself does not: undone, and back in the
# fallback at once.
health_daemon
by_name; : > "$STUB_STATE/name-cut-main"; fails
wait_for 30 blocked 100 && pass || fail "Unbound itself does not: undone"
[ ! -f "$STUB_STATE/ub.nosni" ] && wait_for 5 in_net && in_fallback && pass || fail "Unbound itself does not: back in the fallback"

# Held off: the network's DNS does not answer either. HTTPS to 1.1.1.1 does,
# so it is not the internet that is down.
health_daemon
no_way; echo none > "$STUB_STATE/probe-network"; fails
wait_for 30 blocked 100 && pass || fail "held off: blocks"
says "held off: said" "This network blocks encrypted DNS, and hiding the server's name did not help, so apps use the network's DNS, without blocking, until Unbound can resolve again."
wait_desc 5 "⚠ Not blocking · This network blocks encrypted DNS, so apps use the network's DNS" "module list: held off, blocked"

# A check's result comes just as the network's DNS servers change (Android moves
# to another network). What it says is a look at the network as it is now: the
# module list says it in the same pass, not after one more look, which can take
# long (here the test Unbound starts slowly). The checks started here are kept
# from running, so that the result comes when the test writes it.
open_net; health_daemon
lock_holder netcheck || fail "a holder of the check's lock"
no_way; fails
wait_for 20 in_fallback || fail "result and other servers: into the fallback first"
passes 1
echo 8 > "$STUB_STATE/test-start-delay"
printf 'net=100\nclock=0\nverdict=port\nserver=9.9.9.9 853 dns.quad9.net port port\n' > "$DATA/run/netcheck"
printf ' /10.0.2.3 ' > "$STUB_STATE/dns-servers.new"
mv -f "$STUB_STATE/dns-servers.new" "$STUB_STATE/dns-servers"; : > "$DATA/run/netcheck.new"
wait_desc 5 "⚠ Network DNS fallback · This network blocks encrypted DNS · $(blocked_now | sed 's/ blocked$/ still blocked/')" "module list: a check's result and other servers at once"
blocked 100 && [ "$(netdns)" = 10.0.2.3 ] && pass || fail "result and other servers: said to block, and the new servers in use"
rm -f "$STUB_STATE/test-start-delay"
release_holder netcheck

# With Hide server name on already, there is nothing to try.
open_net; ctl settings-apply HIDE_SNI=1 >/dev/null
health_daemon
no_way; tls 1.1.1.1 port; fails
wait_for 30 eval '[ "$(cat "$DATA/run/hidename" 2>/dev/null)" = "100 blocked" ]' && pass || fail "Hide server name on: still said to block"
ctl settings-apply HIDE_SNI=0 >/dev/null; open_net

# --- no false alarm ------------------------------------------------------------------------
# quiet WHAT: after a check of this network, nothing is hidden or claimed.
quiet() {
    wait_for 20 eval '[ -s "$DATA/run/netcheck" ] && [ ! -e "$DATA/run/netcheck.new" ]' || fail "$1: a check acted on"
    passes 2
    [ ! -f "$DATA/run/hidename" ] && pass || fail "$1: neither hidden nor blamed on the network ($(cat "$DATA/run/hidename"))"
    says "$1: said as before" "Unbound cannot resolve names on this network ("
}
# The internet is down: nothing answers anywhere.
health_daemon; rm -f "$DATA/run/netcheck"
no_way; echo none > "$STUB_STATE/probe-network"; : > "$STUB_STATE/http-date"; fails
quiet "the internet is down"
# The user's own server is down, encrypted DNS works.
open_net; ctl settings-apply RESOLVER=custom "FORWARDERS=192.0.2.1#dns.home.example" >/dev/null
health_daemon; rm -f "$DATA/run/netcheck"
tls dns.home.example port; tls 192.0.2.1 port; echo none > "$STUB_STATE/probe"; fails
quiet "the server is down"
# A sign-in page: everything is blocked until then. Looked at within a pass
# once signed in.
open_net; ctl settings-apply RESOLVER=quad9 >/dev/null
health_daemon; rm -f "$DATA/run/netcheck"
by_name; echo 'NOT_METERED&INTERNET&CAPTIVE_PORTAL' > "$STUB_STATE/caps"; fails
quiet "a sign-in page"
echo 'NOT_METERED&INTERNET&VALIDATED' > "$STUB_STATE/caps"
hides 100 && pass || fail "signed in: hidden now"

# --- falling back off ------------------------------------------------------------------------
open_net; ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
health_daemon
by_name; fails
hides 100 && wait_for 5 not_bypassed && pass || fail "falling back off: hidden here too"
no_way; fails
wait_for 30 blocked 100 && pass || fail "falling back off: blocks"
says "falling back off: said" "This network blocks encrypted DNS, and hiding the server's name did not help. DNS fails until Unbound can resolve again, as falling back to the network's DNS is off in Settings."
wait_desc 5 "⚠ DNS lookups fail · This network blocks encrypted DNS" "module list: falling back off, blocked"
# A new network is looked at within a pass, not at the next check.
open_net; echo 105 > "$STUB_STATE/default-network"
wait_for 10 not_bypassed && pass || fail "falling back off: another network looked at at once"
done_testing
