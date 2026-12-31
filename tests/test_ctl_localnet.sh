#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): Android 17 keeps Unbound's user off
# local networks, but for the servers there that its configuration names.
# What localnet does for that: test_localnet_kernel.sh, and on Android itself
# tests/emulator/smoke.sh. A hotspot's devices: test_ctl_hotspot.sh.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

GUARDED="$STUB_STATE/localnet.guarded"; OPEN="$STUB_STATE/localnet.open"
HOME_ZONE='forward-zone:
    name: "home.example"
    forward-addr: 192.168.1.10@5353'
custom() { ctl custom-set "$(printf '%s\n' "$1" | base64 | tr -d '\n')"; }
servers() { cat "$DATA/run/localnet.servers"; }
# home: the phone is on the Wi-Fi at home, where Android has these off limits;
# away: that network ends, and Android takes away what it had for it.
home() { printf '%s\n' 192.168.1.10%wlan0 192.168.1.77%wlan0 fd00::7%wlan0 %wlan0 > "$GUARDED.new"; mv "$GUARDED.new" "$GUARDED"; }
away() { : > "$GUARDED"; : > "$OPEN.3003"; : > "$OPEN.9999"; }
open_is() { [ "$(cat "$OPEN.3003" 2>/dev/null)" = "$1" ]; }
SERVER="192.168.1.10%wlan0"
asked() { calls_after "$1" | grep -c '^localnet open 3003'; }
diag_says() { assert_contains "$1" "Unbound on local networks: $2" "$(ctl diag)"; }
is_off() { ctl status | grep -q '"localnet_off":true'; }
start() { log_mark="$(wc -l < "$DATA/log/module.log")"; mark="$(calls_mark)"; sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 & wait_for 10 jump_present || fail "$1: the supervisor started"; }
stop() { ctl stop >/dev/null; wait_for 10 daemon_gone; }

# --- which servers: the settings' own, and custom.conf's while it is in use -----------
ctl setup; assert_eq "servers: Recursive has none" "" "$(servers)"
ctl settings-apply RESOLVER=quad9 >/dev/null; ctl setup
assert_eq "servers: a provider's are on the internet" "" "$(servers)"
ctl settings-apply RESOLVER=custom 'FORWARDERS=192.168.1.11@853#dns.home.example,1.1.1.1#cloudflare-dns.com,fd00::7#dns.home.example' >/dev/null; ctl setup
assert_eq "servers: your own, but those that cannot be on a local network" "192.168.1.11 fd00::7" "$(servers)"
cat > "$DATA/custom.conf" <<'X'
server:
    # forward-addr: 192.168.1.99
    domain-insecure: "home.example"
forward-zone:
    name: "home.example"
    forward-addr: 192.168.1.10@5353
    forward-addr: 9.9.9.9
    forward-addr: "fd00::7@853#dns.home.example"
    forward-addr:fd00::8@853#dns.home.example
    forward-addr: fd00:1::
    forward-host: nas.home.example
stub-zone:
    name: "lab.example"
    stub-addr:10.1.2.3 # the lab
    stub-addr: 172.32.0.1
    stub-addr: fe80::1%wlan0@5353
auth-zone:
    name: "corp.example"
    primary: 172.16.5.5
    master: 100.64.9.9@53
    primary: ns.corp.example
    url: "https://192.168.1.98/zone"
    allow-notify: 192.168.1.97
X
ctl setup
assert_eq "servers: custom.conf's too, each once" "192.168.1.11 fd00::7 192.168.1.10 fd00::8 fd00:1:: 10.1.2.3 fe80::1%wlan0 172.16.5.5 100.64.9.9" "$(servers)"
printf 'server:\n    chroot: ""\n' >> "$DATA/custom.conf"; ctl setup
assert_eq "servers: not those of a custom.conf that is refused" "192.168.1.11 fd00::7" "$(servers)"
ctl settings-apply RESOLVER=recursive >/dev/null; printf '%s\n' "$HOME_ZONE" > "$DATA/custom.conf"; ctl setup
assert_eq "servers: one at home" "192.168.1.10" "$(servers)"

# --- before Android 17 nobody is kept off --------------------------------------------------
# Whatever tables there are: Android 16 has one of them from the start (localnet
# says that this is not what it knows), and all once Google Play has updated that
# part of it.
keeps_nobody_off() {
    diag_says "$1: diag" "this Android keeps nobody off them"
    new_log_has 'local networks:' && fail "$1: logged" || pass
}
older() {
    echo "$1" > "$STUB_STATE/sdk"; start "$2"; passes 2
    assert_eq "$2: nothing is run for it" "" "$(calls_after "$mark" | grep '^localnet')"
    keeps_nobody_off "$2"
    [ ! -s "$OPEN.3003" ] && pass || fail "$2: an exception that nobody needs: $(cat "$OPEN.3003")"
    sh "$MOD/lib/notify.sh" w /data/misc/net/rt_tables; passes 2
    [ ! -e "$DATA/run/localnet.look" ] && pass || fail "$2: a look that is asked for is not left lying"
    mark="$(calls_mark)"; stop
    assert_eq "$2: nothing to take away" "" "$(calls_after "$mark" | grep '^localnet')"
}
android_starts
older 34 "Android 14"
: > "$STUB_STATE/localnet.odd"; older 36 "Android 16"; rm -f "$STUB_STATE/localnet.odd"
home; older 36 "Android 16, updated by Play"; rm -f "$GUARDED"
# From Android 17 on they say it, if they are there.
echo 37 > "$STUB_STATE/sdk"; start "Android 17 without tables"; passes 2
assert_eq "Android 17 without tables: asked once, as the supervisor starts" "localnet clear 3003" "$(calls_after "$mark" | grep '^localnet')"
keeps_nobody_off "Android 17 without tables"
mark="$(calls_mark)"; stop
assert_eq "Android 17 without tables: nothing to take away" "" "$(calls_after "$mark" | grep '^localnet')"

# --- a server at home ----------------------------------------------------------------------
# What an earlier run left, or r7, goes first; and Unbound may reach its server
# before it starts.
home; android_starts; echo 192.168.1.77%wlan0 > "$OPEN.3003"; echo 192.168.1.77%wlan0 > "$OPEN.9999"
start "at home"; passes
assert_eq "at home: leftovers of both users go first" "localnet clear 3003
localnet clear 9999" "$(calls_after "$mark" | grep '^localnet' | head -n 2)"
[ ! -s "$OPEN.9999" ] && pass || fail "at home: a leftover of the downloads' user is gone"
assert_eq "at home: open before Unbound starts" "localnet open 3003 192.168.1.10" \
    "$(calls_after "$mark" | grep -E '^(localnet open|unbound started)' | head -n 1)"
open_is "$SERVER" && pass || fail "at home: that server alone: $(cat "$OPEN.3003")"
SAID="local networks: Unbound may reach 192.168.1.10 on wlan0 (Android keeps it off them otherwise)"
logged "$SAID" && pass || fail "at home: logged"
diag_says "at home: diag" "may reach 192.168.1.10 on wlan0"
mark="$(calls_mark)"; passes 2
[ "$(asked "$mark")" -ge 2 ] && pass || fail "at home: looked at on each pass"
calls_after "$mark" | grep -q 'flush_infra' && fail "at home: nothing new, and Unbound told to forget its servers" || pass

# The Wi-Fi goes, and comes back.
away; passes 1
open_is "" && pass || fail "away: nothing is open: $(cat "$OPEN.3003")"
diag_says "away: diag" "none of its servers there is on this network (192.168.1.10)"
home; mark="$(calls_mark)"; passes 1
open_is "$SERVER" && pass || fail "back home: open again: $(cat "$OPEN.3003")"
calls_after "$mark" | grep -q '^unbound-control .*flush_infra all' && pass || fail "back home: Unbound asks a server at once that it could not reach"
assert_eq "back home: said once" 1 "$(new_log_count "$SAID")"

# Another server, and none any more: with the settings, not a restart.
assert_contains "another server: applied" '"applied":true' "$(custom "$HOME_ZONE
    forward-addr: 192.168.1.77")"
wait_for 10 open_is "$SERVER
192.168.1.77%wlan0" && pass || fail "another server: open: $(cat "$OPEN.3003")"
logged "local networks: Unbound may reach 192.168.1.10 on wlan0, 192.168.1.77 on wlan0 (" && pass || fail "another server: logged"
custom "# nothing" >/dev/null
wait_for 10 open_is "" && pass || fail "no server there any more: nothing is open: $(cat "$OPEN.3003")"
diag_says "no server there any more: diag" "no server there in the settings"
passes 1; mark="$(calls_mark)"; passes 2
assert_eq "no server there: nothing is run for it" "" "$(calls_after "$mark" | grep '^localnet')"
custom "$HOME_ZONE" >/dev/null; wait_for 10 open_is "$SERVER" || fail "at home again"

# A stop takes it away.
mark="$(calls_mark)"; stop
open_is "" && pass || fail "stopped: nothing is open"
assert_eq "stopped: taken away once" "localnet clear 3003" "$(calls_after "$mark" | grep '^localnet clear')"

# --- Unbound cannot resolve without that server: asked again as soon as it may reach it ---
away; UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=600 health_daemon
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 15 eval '[ -s "$DATA/run/health.error" ]' && pass || fail "cannot resolve: noticed"
echo 3 > "$STUB_STATE/probe"; home; passes 2
[ ! -s "$DATA/run/health.error" ] && pass || fail "cannot resolve: looked at again at once: $(cat "$DATA/run/health.error")"
stop; rm -f "$STUB_STATE/probe"

# --- a network that comes up is seen at once: netd writes rt_tables ------------------------------
if command -v toybox >/dev/null 2>&1; then
    away; echo 1000 lo > "$UNBOUND_RT_TABLES"
    start "rt_tables, away"; passes; mark="$(calls_mark)"; passes 3
    assert_eq "rt_tables: away from home, not asked on every pass" "" "$(calls_after "$mark" | grep '^localnet')"
    stop; UNBOUND_POLL=60; start "rt_tables"; passes; UNBOUND_POLL=1
    echo "1047 wlan0" > "$UNBOUND_RT_TABLES"; sleep 3; home     # Android says a moment later what is off limits
    wait_for 8 open_is "$SERVER" && pass || fail "rt_tables: open within seconds: $(cat "$OPEN.3003")"
    stop
else
    echo "note: toybox not installed; skipped the watch on rt_tables"
fi
sh "$MOD/lib/notify.sh" w /data/misc/net/rt_tables
[ -e "$DATA/run/localnet.look" ] && pass || fail "rt_tables: with a server at home, a look is asked for"
rm -f "$DATA/run/localnet.look"; printf '# nothing\n' > "$DATA/custom.conf"; ctl setup
sh "$MOD/lib/notify.sh" w /data/misc/net/rt_tables
[ ! -e "$DATA/run/localnet.look" ] && pass || fail "rt_tables: without one, none is"
printf '%s\n' "$HOME_ZONE" > "$DATA/custom.conf"; ctl setup

# --- tables of another form: hands off, said once -------------------------------------------------
: > "$STUB_STATE/localnet.odd"; start "another form"; passes 3
assert_eq "another form: logged once" 1 "$(new_log_count "local networks: Unbound cannot be let past Android's filter.*another form")"
ctl status | grep -q '"running":true' && pass || fail "another form: Unbound runs"
diag_says "another form: diag" "unknown (localnet: Android's table has another form (a test))"
stop; rm -f "$STUB_STATE/localnet.odd"

# --- Android's system process ends while something is open -----------------------------------------
# ends WHAT: it does, having logged WHAT (its pid for PID); a pass later:
ends() {
    printf '%s\n' "12-30 10:00:01.000  4242  4243 E AndroidRuntime: FATAL EXCEPTION: main" "$1" \
        | sed "s/PID/$(cat "$STUB_STATE/android.pid")/" > "$STUB_STATE/logcat"
    mark="$(calls_mark)"; android_ends; passes 1
}
# back: there is one again, and with it the network; a pass later:
back() { android_starts; home; passes 1; }
start "Android restarts"; passes; open_is "$SERVER" || fail "Android restarts: open before it"
ends "12-30 10:00:02.000  PID  5001 I SystemServer: a line of its own"
open_is "" && pass || fail "Android restarts: closed at once: $(cat "$OPEN.3003")"
passes 1; open_is "" && pass || fail "Android restarts: nothing goes in while it is not there"
back; is_off && fail "Android restarts: no crash, and yet off" || pass
open_is "$SERVER" && pass || fail "Android restarts: open again once it is back"

# The phone shuts down: that process ends, and soon after there is no log to
# read any more. No crash; the supervisor just does not live to see it back.
: > "$STUB_STATE/logcat-fails"; ends "no matter"; passes 2
is_off && fail "shutting down: taken for a crash" || pass
open_is "" && pass || fail "shutting down: closed"
rm -f "$STUB_STATE/logcat-fails"; back
open_is "$SERVER" && pass || fail "shutting down: or not: open again once it is back"

# A crash: perhaps over what is open, so none of that again.
for _line in "12-30 10:00:02.000  PID  5001 E AndroidRuntime: *** FATAL EXCEPTION IN SYSTEM PROCESS: ConnectivityServiceThread" \
        "12-30 10:00:02.000  PID  PID F libc    : Fatal signal 11 (SIGSEGV), code 1 (SEGV_MAPERR), fault addr 0x0 in tid PID (system_server)" \
        "12-30 10:00:02.000  PID  5002 W Watchdog: *** WATCHDOG KILLING SYSTEM PROCESS: Blocked in handler on main thread"; do
    ends "$_line"
    open_is "" && pass || fail "a crash: closed at once: $_line"
    back; is_off && pass || fail "a crash turns it off: $_line"
    mark="$(calls_mark)"; passes 2
    assert_eq "a crash: off stays off: $_line" 0 "$(asked "$mark")"
    [ "$_line" = "${_line#*WATCHDOG}" ] || break
    assert_contains "allowed again: answers" '"ok":true' "$(ctl localnet-allow)"
    is_off && fail "allowed again: still off" || pass
    wait_for 10 open_is "$SERVER" && pass || fail "allowed again: open"
done
logged "local networks: Android's system process crashed" && pass || fail "a crash: logged"
diag_says "a crash: diag" "off since "
assert_contains "a crash: diag names it" "WATCHDOG KILLING SYSTEM PROCESS" "$(ctl diag | grep '^Unbound on local networks')"
assert_json "a crash: status" "$(ctl status)"
# Where in Android it was is kept, for a bug report.
ctl localnet-allow >/dev/null; wait_for 10 open_is "$SERVER" || fail "a crash's trace: open before it"
ends "$(printf '12-30 10:00:0%s.000  PID  5001 E AndroidRuntime: %s\n' 2 "*** FATAL EXCEPTION IN SYSTEM PROCESS: main" \
    3 "java.lang.NullPointerException: a test" 4 "	at com.android.server.BpfNetMaps.aTest(BpfNetMaps.java:1)")"
back
assert_contains "a crash's trace: diag" "BpfNetMaps.aTest" "$(ctl diag)"
new_log_has "NullPointerException" && fail "a crash's trace: in the log, too" || pass
# For good: also after a restart of the module, and for the lists.
stop; start "off"; passes
is_off && open_is "" && [ "$(asked "$mark")" = 0 ] && pass || fail "off: after a restart too"
ctl localnet-allow >/dev/null; wait_for 10 open_is "$SERVER" && pass || fail "allowed again after a restart"
logged "local networks: allowed again" && pass || fail "allowed again: logged"
# Android is back, but its log cannot be read: taken for a crash.
: > "$STUB_STATE/logcat-fails"; ends "no matter"; back; rm -f "$STUB_STATE/logcat-fails"
is_off && pass || fail "no log to read: off"
ctl localnet-allow >/dev/null; stop
# Nothing was open: whatever Android does has other reasons.
away; android_starts; start "away"; passes
ends "12-30 10:00:02.000  PID  5001 E AndroidRuntime: *** FATAL EXCEPTION IN SYSTEM PROCESS: main"; back
is_off && fail "nothing open: a crash is not for us" || pass
stop

# --- a blocklist on a server at home --------------------------------------------------------------
# Downloads run as "nobody", who may reach that server for as long as one runs.
android_starts; home; printf '# nothing\n' > "$DATA/custom.conf"; ctl setup
mkdir -p "$STUB_STATE/home"; echo 192.168.1.10 > "$STUB_STATE/home/nas.test"; echo fd00::7 > "$STUB_STATE/home/nas6.test"; echo 10.8.0.5 > "$STUB_STATE/home/vpn.test"
for _n in far near port six vpn; do echo "0.0.0.0 $_n.example.com" > "$STUB_STATE/www/$_n.txt"; done
for _u in lists.example/far.txt nas.test/near.txt nas.test:8443/port.txt nas6.test/six.txt vpn.test/vpn.txt; do
    ctl list-add "https://$_u" "${_u##*/}" >/dev/null
done
# ran FILE: the user, group and pin (if any) of FILE's download.
ran() { calls_after "$mark" | sed -n "s|^dropexec run \([0-9]*\) \([0-9]*\) 3003 $MOD/bin/curl .*/$1\$|\1 \2 &|p" | sed 's/^\([0-9]* [0-9]*\) .*\( --connect-to [^ ]*\).*/\1\2/; s/ dropexec .*//'; }
# around FILE: what was opened just before FILE's download, and closed after.
around() { calls_after "$mark" | grep -E '^localnet open|/bin/curl ' | sed 's|^dropexec .*/|curl |' | grep -B 1 -A 1 "^curl $1\$" | grep -v '^curl ' | tr '\n' ';'; }
looked() { calls_after "$mark" | grep -c '^dropexec local 9999 9999 3003 '; }
mark="$(calls_mark)"
assert_ok "lists at home: update" ctl update-lists --force
assert_eq "lists at home: one on the internet: as ever" "9999 9999" "$(ran far.txt)"
assert_eq "lists at home: one at home: that server, by the address that is open" "9999 9999 --connect-to nas.test::192.168.1.10:" "$(ran near.txt)"
assert_eq "lists at home: with a port" "9999 9999 --connect-to nas.test::192.168.1.10:" "$(ran port.txt)"
assert_eq "lists at home: over IPv6" "9999 9999 --connect-to nas6.test::[fd00::7]:" "$(ran six.txt)"
assert_eq "lists at home: open for the download alone" "localnet open 9999 192.168.1.10;localnet open 9999;" "$(around near.txt)"
assert_eq "lists at home: a private address that is not off limits: as ever" "9999 9999" "$(ran vpn.txt)"
[ ! -s "$OPEN.9999" ] && pass || fail "lists at home: nothing stays open: $(cat "$OPEN.9999")"
assert_eq "lists at home: every server is looked up as nobody" "$(calls_after "$mark" | grep -c "^dropexec run .* $MOD/bin/curl ")" "$(looked)"
for _n in far near port six vpn; do
    grep -q "\"$_n.example.com\.\"" "$DATA/blocklist.conf" && pass || fail "lists at home: $_n is in the blocklist"
done
# Android crashes during such a download: off, as with Unbound's servers.
echo near.txt > "$STUB_STATE/curl.hold"; mark="$(calls_mark)"; ctl update-lists --force >/dev/null 2>&1 &
_update=$!; wait_for 20 [ -s "$OPEN.9999" ] || fail "lists at home: a download under way"
echo "12-30 10:00:02.000  $(cat "$STUB_STATE/android.pid")  5001 E AndroidRuntime: *** FATAL EXCEPTION IN SYSTEM PROCESS: main" > "$STUB_STATE/logcat"
android_ends; rm -f "$STUB_STATE/curl.hold"
wait_for 10 [ ! -s "$OPEN.9999" ] && sleep 2 && ! is_off && pass || fail "lists at home: a crash meanwhile: closed, and nothing decided until Android is back"
android_starts; wait "$_update"
is_off && [ ! -s "$OPEN.9999" ] && pass || fail "lists at home: a crash meanwhile: off from then on"
assert_eq "lists at home: a crash meanwhile: the next one is not let past" "9999 9999" "$(ran port.txt)"
mark="$(calls_mark)"; ctl update-lists --force >/dev/null 2>&1
assert_eq "lists at home: off: as ever" "9999 9999 0" "$(ran near.txt) $(looked)"
ctl localnet-allow >/dev/null
# An update that is killed while something is open: that goes at the supervisor's maintenance.
UNBOUND_MAINT=2 start "a killed update"; passes
echo near.txt > "$STUB_STATE/curl.hold"; ctl update-lists --force >/dev/null 2>&1 &
wait_for 20 [ -s "$OPEN.9999" ] || fail "a killed update: a download under way"
sleep 3; [ -s "$OPEN.9999" ] && pass || fail "a killed update: not while it runs"
kill -9 "$(cat "$DATA/run/update.lock/pid")"; rm -f "$STUB_STATE/curl.hold"
wait_for 10 [ ! -s "$OPEN.9999" ] && pass || fail "a killed update: what it left open goes"
mark="$(calls_mark)"; sleep 3
assert_eq "a killed update: once" "" "$(calls_after "$mark" | grep '^localnet clear 9999')"
stop
# An older Android lets "nobody" there too, whatever tables it has.
echo 36 > "$STUB_STATE/sdk"; mark="$(calls_mark)"; ctl update-lists --force >/dev/null 2>&1
assert_eq "lists at home: Android 16: as ever, not looked up" "9999 9999 0" "$(ran near.txt) $(looked)"
rm -f "$GUARDED"; echo 37 > "$STUB_STATE/sdk"; mark="$(calls_mark)"; ctl update-lists --force >/dev/null 2>&1
assert_eq "lists at home: Android 17 without tables: as ever, not looked up" "9999 9999 0" "$(ran near.txt) $(looked)"

done_testing
