#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): networks that cut encrypted DNS by the
# server's name are remembered (lib/hidename.sh), and the name is hidden there from
# the start.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture
export UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=30 UNBOUND_HIDENAME_CHECK=1
KNOWN="$DATA/hidename.known"
names() { cut -f2- "$KNOWN" 2>/dev/null | tr '\n' '|'; }
knows() { names | grep -qF -- "$1|"; }
forgot() { ! knows "$1"; }
# addresses: the phone gets others, as on every new connection.
address_n=100
addresses() { address_n=$((address_n + 1)); printf 'fe80000000000000021122fffe33%04d 0c 40 20 80    wlan0\n' "$address_n" >> "$TMP/if_inet6"; }
# on NET NAME: the phone is on that Wi-Fi now, with a new connection.
on() { printf '%s\n' "$2" > "$STUB_STATE/wifi-name"; echo "$1" > "$STUB_STATE/default-network"; addresses; }
# open_here, cut_here, dead_here: the network the phone is on lets encrypted DNS
# through, cuts it by the server's name, or lets none through at all.
open_here() { rm -f "$STUB_STATE/name-cut"; rm -rf "$STUB_STATE/tls"; echo 3 > "$STUB_STATE/probe"; }
cut_here() { open_here; : > "$STUB_STATE/name-cut"; tls dns.quad9.net cut; }
dead_here() {
    open_here; echo none > "$STUB_STATE/probe"
    for server in dns.quad9.net 9.9.9.9 cloudflare-dns.com; do tls "$server" port; done
}
since() { log_mark="$(wc -l < "$DATA/log/module.log")"; mark="$(calls_mark)"; }
checks() { calls_after "$mark" | grep -c '^curl --no-alpn'; }
# looked: how often Android was asked about the network; went: how many passes there were.
looked() { calls_after "$mark" | grep -c '^dumpsys connectivity'; }
went() { calls_after "$mark" | grep -c '^iptables-save -t nat'; }

open_net
ctl settings-apply RESOLVER=quad9 >/dev/null

# --- learned, and hidden from the start next time -------------------------------------
health_daemon
on 100 "Work"; cut_here; fails
hides 100 && pass || fail "found out as ever"
wait_for 5 knows "wifi Work" && pass || fail "and remembered by its name: $(names)"
assert_eq "for root alone" 600 "$(stat -c %a "$KNOWN")"
since; passes 4; assert_eq "no check so soon after it was found out" 0 "$(checks)"

since; on 101 "Home"; open_here
wait_for 10 sent && pass || fail "elsewhere: the name is sent again"
knows "wifi Work" && ! knows "wifi Home" && pass || fail "elsewhere: Work stays remembered, Home is not: $(names)"

since; on 102 "Work"; cut_here
wait_for 6 hidden 102 && pass || fail "back there: hidden from the start"
wait_for 5 new_log_has "health: this network blocked encrypted DNS by the server's name before, so the name is hidden from the start" && pass || fail "logged"
assert_eq "without a look by the health check first" 0 "$(calls_after "$mark" | grep -c '^dropexec probe')"
assert_eq "nor the test Unbound" 0 "$(calls_after "$mark" | grep -c 'test.conf')"
assert_eq "by one reload that keeps the cache" "unbound-control reload_keep_cache" "$(calls_after "$mark" | grep '^unbound-control reload')"
calls_after "$mark" | grep -qx 'unbound-control flush_infra all' && calls_after "$mark" | grep -qx 'unbound-control flush_requestlist' && pass \
    || fail "what it tried with the name before is forgotten"
new_log_has "health: Unbound cannot resolve" && fail "no lookup had to fail for it" || pass
# Is it still so? Asked once.
wait_for 10 eval '[ "$(checks)" -gt 0 ]' && pass || fail "then the network is checked"
wait_for 10 eval '[ ! -e "$DATA/run/netcheck.new" ]' || fail "the check is over"
passes 3; hidden 102 && knows "wifi Work" && pass || fail "it still cuts by name: hidden and remembered"
checked="$(checks)"; passes 4; assert_eq "one check for a connection" "$checked" "$(checks)"
since; passes 5; assert_eq "in use, and hidden: it is not looked at on every pass" 0 "$(looked)"

# --- it no longer blocks ----------------------------------------------------------------
since; on 103 "Home"; open_here; wait_for 10 sent || fail "elsewhere again"
since; on 104 "Work"
wait_for 6 hidden 104 && pass || fail "back there: hidden, as far as is known"
wait_for 20 sent && pass || fail "a server gets through with its name: it is sent again"
wait_for 5 forgot "wifi Work" && pass || fail "and the network forgotten: $(names)"
wait_for 5 new_log_has "health: this network no longer blocks encrypted DNS by the server's name; it is sent again" && pass || fail "no longer: logged"
passes 3; sent && pass || fail "and it stays so"

# --- names of all sorts -------------------------------------------------------------------
for name in 'A "quoted" \ name $(touch x) `y` & more' '  spaces  ' 'nc{ lp{ network{7}' "It's" '*' '-n' 'Ünï·çødé'; do
    since; on 200 "$name"; cut_here; fails
    hides 200 || fail "found out: $name"
    wait_for 5 knows "wifi $name" && pass || fail "remembered: $name: $(names)"
    since; on 201 "Home"; open_here; wait_for 10 sent || fail "elsewhere: $name"
    since; on 202 "$name"; cut_here
    wait_for 6 hidden 202 && pass || fail "known again: $name"
    on 203 "Home"; open_here; wait_for 10 sent || fail "elsewhere after: $name"
done
# One that reads like the list itself: known by what follows, each time the same.
since; on 204 'My SSID: "Other'; cut_here; fails
hides 204 && wait_for 5 knows "wifi Other" && pass || fail "remembered: one with SSID in it: $(names)"
since; on 205 "Home"; open_here; wait_for 10 sent || fail "elsewhere: one with SSID in it"
since; on 206 'My SSID: "Other'; cut_here
wait_for 6 hidden 206 && pass || fail "known again: one with SSID in it"
since; on 207 "Home"; open_here; wait_for 10 sent || fail "elsewhere after: one with SSID in it"
# None of them anywhere but in that file.
for name in Work Home quoted Other; do
    grep -rq "$name" "$DATA/log" && fail "in the log: $name" || pass
    ctl diag | grep -q "$name" && fail "in the diagnostics: $name" || pass
done
mkdir -p "$TMP/Download"; UNBOUND_DOWNLOAD="$TMP/Download" ctl backup-save >/dev/null
[ -n "$(ls "$TMP/Download")" ] && ! grep -rqE "Work|Home|quoted|Other|wifi" "$TMP/Download" && pass || fail "a network's name in the backup"
ctl diag | grep -q '^networks remembered for blocking by name: [1-9]' && pass || fail "the diagnostics say how many: $(ctl diag | grep remembered)"
# Android does not say its name: found out each time, as before.
rm -f "$KNOWN"; since; echo 210 > "$STUB_STATE/default-network"; rm -f "$STUB_STATE/wifi-name"; addresses; cut_here; fails
hides 210 && pass || fail "a Wi-Fi without a name: found out"
[ ! -s "$KNOWN" ] && pass || fail "but not remembered: $(names)"
# Mobile data: by its access point.
since; on 211 x; open_here; wait_for 10 sent || fail "elsewhere, before mobile data"
since; rm -f "$STUB_STATE/wifi-name"; echo CELLULAR > "$STUB_STATE/transport"; echo epc.example.com > "$STUB_STATE/apn"; echo 212 > "$STUB_STATE/default-network"; addresses; cut_here; fails
hides 212 && wait_for 5 knows "mobile epc.example.com" && pass || fail "mobile data: remembered: $(names)"
# A VPN is not the network under it.
echo 'CELLULAR|VPN' > "$STUB_STATE/transport"; echo 213 > "$STUB_STATE/default-network"; addresses
wait_for 10 sent && pass || fail "a VPN over it: the name is sent"
rm -f "$STUB_STATE/transport" "$STUB_STATE/apn"

# --- two of them in a row; a new supervisor -------------------------------------------------
now="$(date +%s)"
printf '%s\twifi Work\n%s\twifi Library\n' "$now" "$now" > "$KNOWN"
since; on 220 "Work"; cut_here; wait_for 6 hidden 220 || fail "on the first"
since; on 221 "Library"
wait_for 6 hidden 221 && pass || fail "on the second: hidden there"
assert_eq "without a reload in between" 0 "$(reloads_since "$mark")"
ctl stop >/dev/null; health_daemon
wait_for 6 hidden 221 && pass || fail "a new supervisor on such a network: hidden from the start"

# --- the phone moves on just as the name is being hidden -----------------------------------------
# The look said "Library"; by the time Unbound has loaded that, it is at home. From
# its addresses alone that is not seen again, if they are taken for the ones looked at.
since; on 222 "Home"; open_here; wait_for 10 sent && passes 4 || fail "elsewhere, before moving on"
cat > "$STUB_STATE/after-223" <<X
echo Home > "$STUB_STATE/wifi-name"; echo 224 > "$STUB_STATE/default-network"
printf 'fe80000000000000021122fffe334999 0c 40 20 80    wlan0\n' >> "$TMP/if_inet6"
X
since; on 223 "Library"
wait_for 10 new_log_has "so the name is hidden from the start" || fail "moving on: hidden on the network that was looked at"
wait_for 10 sent && pass || fail "moving on: the name is sent where the phone is now: $(cat "$DATA/run/hidename")"
on 225 "Library"; cut_here; wait_for 6 hidden 225 || fail "back, after moving on"

# --- in use only once it is signed in to -----------------------------------------------------
# Android stays on mobile data until then, and nothing changes but which network is
# the default one.
since; on 230 "Home"; open_here; wait_for 10 sent || fail "elsewhere, before the sign-in"
echo "Work" > "$STUB_STATE/other-wifi"; addresses
sleep 4; sent && pass || fail "connected, not in use yet: the name is sent"
since; passes 5; [ "$(looked)" -ge 4 ] && pass || fail "connected, not in use yet: looked at on every pass: $(looked)"
since; rm -f "$STUB_STATE/other-wifi"; echo "Work" > "$STUB_STATE/wifi-name"; echo 231 > "$STUB_STATE/default-network"; cut_here
wait_for 12 hidden 231 && pass || fail "signed in: hidden soon after"
# Mobile data that is remembered, in the background while the phone is on Wi-Fi (as
# Android can keep it for a quick change): nothing to look at again and again. When
# the Wi-Fi goes, the phone's addresses change.
printf '%s\twifi Work\n%s\tmobile epc.example.com\n' "$now" "$now" > "$KNOWN"
since; on 241 "Home"; open_here; echo epc.example.com > "$STUB_STATE/other-apn"
wait_for 10 sent && passes 4 || fail "elsewhere, before the look at mobile data"
since; passes 5; assert_eq "mobile data in the background: not looked at on every pass" 0 "$(looked)"
since; rm -f "$STUB_STATE/wifi-name" "$STUB_STATE/other-apn"; echo CELLULAR > "$STUB_STATE/transport"
echo epc.example.com > "$STUB_STATE/apn"; echo 242 > "$STUB_STATE/default-network"; addresses; cut_here
wait_for 6 hidden 242 && pass || fail "the Wi-Fi goes, mobile data is in use: hidden from the start"
rm -f "$STUB_STATE/transport" "$STUB_STATE/apn"
# A sign-in page on the network in use: no check until then, as it would tell nothing.
since; on 232 "Home"; open_here; wait_for 10 sent || fail "elsewhere, before the page"
since; echo 'NOT_METERED&INTERNET&CAPTIVE_PORTAL' > "$STUB_STATE/caps"; on 233 "Work"; cut_here
wait_for 6 hidden 233 && pass || fail "a sign-in page: hidden all the same"
sleep 3; passes 2; assert_eq "but not checked" 0 "$(checks)"
echo 'NOT_METERED&INTERNET&VALIDATED' > "$STUB_STATE/caps"
wait_for 15 eval '[ "$(checks)" -gt 0 ]' && pass || fail "checked once signed in"
rm -f "$STUB_STATE/caps"

# --- hiding the name does not help there any more --------------------------------------------
passes 2; dead_here; fails
wait_for 30 blocked 233 && pass || fail "nothing gets through: blocked"
knows "wifi Work" && fail "forgotten: $(names)" || pass
sent_options() { ! grep -q tls-use-sni "$OPTIONS"; }
passes 3; sent_options && pass || fail "and not hidden again from memory"

# --- there from a network where nothing gets through ----------------------------------------------
printf '%s\twifi Work\n' "$now" > "$KNOWN"
since; on 234 "Cafe"; fails
wait_for 30 blocked 234 && wait_for 10 in_fallback || fail "in the fallback on another network"
since; on 235 "Work"; cut_here
wait_for 6 hidden 235 && pass || fail "from the fallback elsewhere: hidden"
wait_for 5 not_bypassed && pass || fail "from the fallback elsewhere: and Unbound itself answers at once"
assert_eq "from the fallback elsewhere: by its own servers" "" "$(netdns)"
wait_for 10 eval '[ "$(checks)" -gt 0 ]' && passes 3 || fail "from the fallback elsewhere: checked"
hidden 235 && knows "wifi Work" && pass || fail "from the fallback elsewhere: still so"

# --- the user's own check shows that it blocks no more ---------------------------------------------
since; open_here; ctl netcheck >/dev/null
wait_for 10 sent && pass || fail "Check now: a server gets through with its name: it is sent again"
wait_for 5 forgot "wifi Work" && pass || fail "Check now: and the network forgotten"

# --- a VPN: the check may have gone through that ----------------------------------------------------
printf '%s\twifi Work\n' "$now" > "$KNOWN"; : > "$STUB_STATE/vpn"
since; on 236 "Work"
wait_for 6 hidden 236 && pass || fail "a VPN: hidden, as far as is known"
wait_for 20 sent && pass || fail "a VPN: sent again, as that works"
passes 3; sent && knows "wifi Work" && pass || fail "a VPN: which says nothing about the Wi-Fi: still remembered"
rm -f "$STUB_STATE/vpn"

# --- servers that need the name, and a network that blocks no more ----------------------------------
# Unbound cannot resolve before the check has come to it.
ctl stop >/dev/null; on 237 "Work"; : > "$STUB_STATE/name-needed"
UNBOUND_HIDENAME_CHECK=3600; health_daemon; UNBOUND_HIDENAME_CHECK=1
wait_for 6 hidden 237 || fail "the name is needed: hidden, as far as is known"
passes 2; fails                 # once that reload is through, which zeroes the counts
wait_for 20 sent && pass || fail "the name is needed: sent again"
wait_for 20 forgot "wifi Work" && pass || fail "the name is needed: and the network forgotten"
wait_for 45 not_bypassed && pass || fail "the name is needed: Unbound resolves again"
rm -f "$STUB_STATE/name-needed"; ctl stop >/dev/null; health_daemon

# --- Forget -------------------------------------------------------------------------------------
printf '%s\twifi Work\n%s\twifi Library\n' "$now" "$now" > "$KNOWN"
open_net; since; on 240 "Work"; cut_here
wait_for 10 hidden 240 || fail "hidden, before Forget"
assert_contains "the network page knows" '"remembered":true' "$(ctl network)"
since; open_here; ctl network-forget >/dev/null
wait_for 10 sent && pass || fail "Forget: the name is sent again"
[ "$(names)" = "wifi Library|" ] && pass || fail "Forget: that one alone: $(names)"
assert_contains "Forget: the network page" '"remembered":false' "$(ctl network)"
passes 3; sent && pass || fail "Forget: it stays so"

# --- nothing to hide ---------------------------------------------------------------------------
printf '%s\twifi Work\n' "$now" > "$KNOWN"
ctl settings-apply RESOLVER=recursive >/dev/null; since; on 250 "Work"; passes 3
sent && pass || fail "Recursive: nothing is hidden"
ctl settings-apply RESOLVER=quad9 HIDE_SNI=1 >/dev/null; since; on 251 "Work"; passes 3
[ ! -f "$DATA/run/hidename" ] && pass || fail "Hide server name on: nothing of its own"
knows "wifi Work" && pass || fail "and nothing is forgotten"
ctl settings-apply HIDE_SNI=0 >/dev/null; cut_here
wait_for 10 hidden 251 && pass || fail "off again: hidden there from memory"

# --- how many, and how long ----------------------------------------------------------------------
ctl stop >/dev/null
{ i=0; while [ "$i" -lt 25 ]; do echo "$now	wifi n$i"; i=$((i + 1)); done; } > "$KNOWN"
known() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/netcheck.sh"; . "$MOD/lib/hidename.sh"; net_name="$2"; "$1" ); }
known hidename_note "wifi new"
assert_eq "at most 20" 20 "$(grep -c . "$KNOWN")"
assert_eq "the one met last is first" "wifi new" "$(head -n 1 "$KNOWN" | cut -f2)"
printf '%s\twifi old\n%s\twifi recent\n' "$((now - 31536100))" "$((now - 31535000))" > "$KNOWN"
known hidename_note "wifi new"; assert_eq "one not met for a year goes" "wifi new|wifi recent|" "$(names)"

# --- told of a network that comes up: netd writes rt_tables ----------------------------------------
sh "$MOD/lib/notify.sh" w /data/misc/net/rt_tables
[ -e "$DATA/run/hidename.look" ] && pass || fail "rt_tables: a look is asked for"
rm -f "$DATA/run/hidename.look" "$KNOWN"
sh "$MOD/lib/notify.sh" w /data/misc/net/rt_tables
[ ! -e "$DATA/run/hidename.look" ] && pass || fail "rt_tables: not when no network is remembered"
# A supervisor that sleeps for a minute is woken, and looks a few times more, as
# Android makes the network the default one a moment later.
printf '%s\twifi Work\n' "$now" > "$KNOWN"; open_net; on 260 "Home"
UNBOUND_POLL=60 UNBOUND_HIDENAME_CHECK=14; health_daemon; passes 2; UNBOUND_POLL=1 UNBOUND_HIDENAME_CHECK=1
echo "Work" > "$STUB_STATE/wifi-name"
sh "$MOD/lib/notify.sh" w /data/misc/net/rt_tables; sleep 3
echo 261 > "$STUB_STATE/default-network"; cut_here
wait_for 8 hidden 261 && pass || fail "rt_tables: hidden within seconds"
# Forgotten while some of these looks are still to come: with no network left to
# look for, it sleeps as long as ever.
open_here; ctl network-forget >/dev/null; [ ! -s "$KNOWN" ] || fail "rt_tables: forgotten"
sleep 3; since; sleep 7
[ "$(went)" -le 1 ] && pass || fail "rt_tables: forgotten: $(went) passes in 7 seconds, one a minute wanted"
# The check is due 14 seconds after the name was hidden, once those looks are over.
# It is made then, not with the next pass, and what it found acted on at once.
printf '%s\twifi Work\n' "$now" > "$KNOWN"; echo 262 > "$STUB_STATE/default-network"
sh "$MOD/lib/notify.sh" w /data/misc/net/rt_tables
wait_for 8 hidden 262 || fail "the check on time: hidden first"
since; wait_for 24 sent && pass || fail "the check on time: a server gets through with its name: it is sent again within seconds"
sleep 3; since; sleep 7
[ "$(went)" -le 1 ] && pass || fail "the check on time: then it sleeps again: $(went) passes in 7 seconds"
# Left before the check: nothing is due any more.
printf '%s\twifi Work\n' "$now" > "$KNOWN"; echo 263 > "$STUB_STATE/default-network"
sh "$MOD/lib/notify.sh" w /data/misc/net/rt_tables
wait_for 8 hidden 263 || fail "left before the check: hidden first"
echo "Home" > "$STUB_STATE/wifi-name"; echo 264 > "$STUB_STATE/default-network"
wait_for 8 sent || fail "left before the check: sent again"
sleep 14; since; sleep 7
[ "$(went)" -le 1 ] && pass || fail "left before the check: $(went) passes in 7 seconds"
assert_eq "left before the check: none is made" 0 "$(checks)"

# --- how each Android prints the names ---------------------------------------------------------------
# called LINE: what the default network on that line of "dumpsys connectivity" is called.
called() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/fallback.sh"; net_id=100; net_name=""; net_others=""; _net_read_names "nai $1"; printf '%s\n' "$net_name" ); }
link='lp{{InterfaceName: wlan0 LinkAddresses: [ 10.0.2.16/24 ] DnsAddresses: [ /10.0.2.3 ] Domains: null}}'
old() { printf '  NetworkAgentInfo{ ni{[type: %s, state: CONNECTED/CONNECTED, reason: connected, extra: %s, failover: false, available: true, roaming: false]}  network{100}  nethandle{429516308494}  %s  nc{[ Transports: %s]}  Score{60}' "$1" "$2" "$link" "$3"; }
new() { printf '  NetworkAgentInfo{network{100}  handle{429516308494}  ni{%s CONNECTED extra: %s}  created=1s Score(60)  %s  nc{[ Transports: %s]}}' "$1" "$2" "$link" "$3"; }
rest='Capabilities: NOT_METERED&INTERNET&VALIDATED LinkUpBandwidth>=1048576Kbps SignalStrength: -50'
assert_eq "Android 8: a Wi-Fi" 'wifi My "own", Wi-Fi' "$(called "$(old 'WIFI[]' '"My "own", Wi-Fi"' "WIFI $rest")")"
assert_eq "Android 9 and 10: a Wi-Fi" 'wifi My "own", Wi-Fi' "$(called "$(old 'WIFI[]' '"My "own", Wi-Fi"' "WIFI $rest SSID: \"My \"own\", Wi-Fi\"")")"
assert_eq "Android 11: a Wi-Fi" 'wifi My "own", Wi-Fi' "$(called "$(new WIFI '"My "own", Wi-Fi"' "WIFI $rest SSID: \"My \"own\", Wi-Fi\"")")"
assert_eq "Android 12 and later: a Wi-Fi" 'wifi My "own", Wi-Fi' \
    "$(called "$(new WIFI '' "WIFI $rest TransportInfo: <SSID: \"My \"own\", Wi-Fi\", BSSID: 02:00:00:00:00:00, IsPrimary: 1> SSID: \"My \"own\", Wi-Fi\" UnderlyingNetworks: Null")")"
assert_eq "a Wi-Fi whose name is not to be had" "" "$(called "$(old 'WIFI[]' '<unknown ssid>' "WIFI $rest SSID: <unknown ssid>")")"
assert_eq "Android 8: mobile data" "mobile epc.example.com" "$(called "$(old 'MOBILE[LTE]' epc.example.com "CELLULAR $rest")")"
assert_eq "Android 12 and later: mobile data" "mobile epc.example.com" "$(called "$(new 'MOBILE[LTE]' epc.example.com "CELLULAR $rest")")"
assert_eq "mobile data without an access point" "" "$(called "$(old 'MOBILE[LTE]' '(none)' "CELLULAR $rest")")"
done_testing
