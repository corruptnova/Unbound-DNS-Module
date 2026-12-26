#!/bin/sh
# The Network card: "ctl.sh netcheck" and "ctl.sh network", against fake
# curl (tests/stubs/bin/curl: $STUB_STATE/tls/HOST) and dumpsys.
. "${TESTS_DIR:-$(dirname "$0")}/lib.sh"

MOD="$TMP/module"
cp -R "$REPO_DIR/module" "$MOD"
mkdir -p "$MOD/bin"
cp "$TESTS_DIR"/stubs/bin/* "$MOD/bin/"
printf 'abi=x86_64\nunbound=1.26.2 openssl=3.5.9\n' > "$MOD/bin/BUILDINFO"
printf 'id=unbound-dns\nversion=v1.26.2-r1\ndescription=x\n' > "$MOD/module.prop"

export STUB_STATE="$TMP/state"
export UNBOUND_MODDIR="$MOD" UNBOUND_DATA="$TMP/data" UNBOUND_APPDATA="$TMP/appdata" UNBOUND_USERDATA="$TMP/userdata"
export UNBOUND_NO_BUSYBOX_REEXEC=1 UNBOUND_CA_BUNDLE="$TMP/ca.pem"
export PATH="$TESTS_DIR/stubs:$PATH"
mkdir -p "$STUB_STATE/tls" "$STUB_STATE/settings" "$TMP/data/run" "$TMP/data/log"
echo off > "$STUB_STATE/settings/private_dns_mode"
echo fake > "$TMP/ca.pem"
echo ' /192.0.2.53 ' > "$STUB_STATE/dns-servers"
D="$UNBOUND_DATA"
ctl() { sh "$MOD/ctl.sh" "$@"; }
tls() { echo "$2" > "$STUB_STATE/tls/$1"; }
reset_tls() { rm -f "$STUB_STATE/tls/"*; }

# A fake running Unbound: a process whose command line names it.
sh -c 'sleep 300; :' unbound >/dev/null 2>&1 &
UBP=$!
trap 'kill $UBP 2>/dev/null; rm -rf "$TMP"' EXIT
echo "$UBP" > "$D/run/unbound.pid"

# --- the check -----------------------------------------------------------------------
ctl settings-apply RESOLVER=quad9 >/dev/null
j="$(ctl netcheck)"
assert_json "netcheck json" "$j"
assert_contains "gets through" '"verdict":"ok"' "$j"
assert_contains "one server per name, IPv4 first" '"servers":[{"addr":"9.9.9.9","port":853,"name":"dns.quad9.net","named":"ok","bare":"-"}]' "$j"
assert_contains "with the name, at its address" "curl --connect-to dns.quad9.net:853:9.9.9.9:853" "$(cat "$STUB_STATE/calls.log")"
assert_contains "as Unbound's user, the CA bundle on fd 3" "dropexec run 3003 3003 3003 $MOD/bin/curl -q -s --connect-timeout 4 --max-time 5 -o /dev/null --cacert /proc/self/fd/3" \
    "$(cat "$STUB_STATE/calls.log")"
assert_contains "no ALPN, as a DNS-over-TLS client" "curl --no-alpn" "$(cat "$STUB_STATE/calls.log")"
# The Date header is stamped a moment before the phone's clock is read: a
# second may turn in between.
case "$j" in *'"clock":0,'*|*'"clock":1,'*) pass ;; *) fail "clock right: $j" ;; esac
assert_contains "certificates checked" '"certs":true' "$j"
assert_contains "said in a sentence" "Encrypted DNS gets through on this network." "$j"
assert_contains "logged" "network check: ok" "$(cat "$D/log/module.log")"

tls dns.quad9.net cut
j="$(ctl netcheck)"
assert_contains "cut by name" '"verdict":"sni"' "$j"
assert_contains "tried without the name" '"named":"cut","bare":"ok"' "$j"
assert_contains "suggests hiding the name" "Hide server name should get through." "$j"
ctl settings-apply HIDE_SNI=1 >/dev/null
j="$(ctl netcheck)"
assert_contains "name hidden: Unbound's way gets through" '"verdict":"ok"' "$j"

tls dns.quad9.net port; tls 9.9.9.9 port; tls 1.1.1.1 port
assert_contains "nothing connects" '"verdict":"port"' "$(ctl netcheck)"
tls dns.quad9.net cert; tls 9.9.9.9 cut; tls cloudflare-dns.com cert
ctl settings-apply HIDE_SNI=0 >/dev/null
j="$(ctl netcheck)"
assert_contains "certificate not valid" '"verdict":"intercept"' "$j"
assert_contains "intercepted: said" "intercepts encrypted connections" "$j"
reset_tls

# Servers of one provider only: that they do not answer may be their fault.
# Cloudflare's 1.1.1.1 tells: where it works, the network does not block.
tls dns.quad9.net port; tls 9.9.9.9 port
: > "$STUB_STATE/calls.log"
j="$(ctl netcheck)"
assert_contains "one provider, down: not the network's doing" '"verdict":"servers"' "$j"
assert_contains "one provider, down: said" "Encrypted DNS gets through on this network, but the servers you chose do not answer" "$j"
assert_contains "one provider, down: 1.1.1.1 tried, with its name" "curl --connect-to cloudflare-dns.com:853:1.1.1.1:853" "$(cat "$STUB_STATE/calls.log")"
assert_not_contains "one provider, down: 1.1.1.1 is not listed as a server" "cloudflare" "$j"
tls dns.quad9.net cut; tls 9.9.9.9 cut
assert_contains "one provider, handshake fails: the same" '"verdict":"servers"' "$(ctl netcheck)"
tls dns.quad9.net cert; tls 9.9.9.9 ok
assert_contains "one provider, its certificate not valid: the same" '"verdict":"servers"' "$(ctl netcheck)"
tls cloudflare-dns.com cert
assert_contains "certificates not valid here for others either: the name may do it" '"verdict":"sni"' "$(ctl netcheck)"
tls cloudflare-dns.com ok; tls dns.quad9.net cut
assert_contains "cut by name, not without it: the network's doing" '"verdict":"sni"' "$(ctl netcheck)"
reset_tls
: > "$STUB_STATE/calls.log"
ctl netcheck >/dev/null
assert_not_contains "works: 1.1.1.1 not tried" "cloudflare-dns.com" "$(cat "$STUB_STATE/calls.log")"
ctl settings-apply RESOLVER=cloudflare >/dev/null
tls cloudflare-dns.com port; tls 1.1.1.1 port
: > "$STUB_STATE/calls.log"
assert_contains "Cloudflare itself does not connect: blocked" '"verdict":"port"' "$(ctl netcheck)"
assert_eq "Cloudflare itself: tried once" 1 "$(grep -c '^curl --connect-to cloudflare-dns.com:853' "$STUB_STATE/calls.log")"
ctl settings-apply RESOLVER=quad9 >/dev/null
reset_tls

# What the supervisor starts tells it once it has ended, and logs only what
# changed: it runs at each look while Unbound cannot resolve.
rm -f "$D/run/netcheck.new"
ctl netcheck >/dev/null
[ -e "$D/run/netcheck.new" ] && pass || fail "a check that ended is marked for the supervisor"
_n="$(grep -c 'network check: ok' "$D/log/module.log")"
ctl netcheck auto >/dev/null
assert_eq "the supervisor's, nothing new: not logged" "$_n" "$(grep -c 'network check: ok' "$D/log/module.log")"
tls dns.quad9.net cut
_n="$(grep -c 'network check: sni' "$D/log/module.log")"
ctl netcheck auto >/dev/null; ctl netcheck auto >/dev/null
assert_eq "the supervisor's, another answer: logged once" $((_n + 1)) "$(grep -c 'network check: sni' "$D/log/module.log")"

# Hidden on this network by the module itself: Unbound's way is without it.
echo "100 on" > "$D/run/hidename"
j="$(ctl netcheck)"
assert_contains "hidden here: Unbound's way gets through" '"verdict":"ok"' "$j"
assert_contains "hidden here: said" "This network blocks encrypted DNS by the server's name, so the module hides the name here. Encrypted DNS gets through." "$j"
echo "100 blocked" > "$D/run/hidename"
j="$(ctl netcheck)"
assert_contains "did not help: said" "This network blocks encrypted DNS, and hiding the server's name did not help." "$j"
assert_not_contains "did not help: not suggested" "should get through" "$j"
rm -f "$D/run/hidename"; reset_tls

date -u -d @$(( $(date +%s) - 3600 )) '+%a, %d %b %Y %H:%M:%S GMT' > "$STUB_STATE/http-date" 2>/dev/null \
    || busybox date -u -d @$(( $(date +%s) - 3600 )) '+%a, %d %b %Y %H:%M:%S GMT' > "$STUB_STATE/http-date"
j="$(ctl netcheck)"
assert_contains "clock an hour ahead" '"verdict":"clock"' "$j"
assert_contains "clock: by how much" '"clock":36' "$j"
rm -f "$STUB_STATE/http-date"

# No certificate bundle (no trust store found): the name is still sent, but
# no certificate can be checked, which says nothing about the network.
mv "$TMP/ca.pem" "$TMP/ca.pem.away"
: > "$STUB_STATE/calls.log"
j="$(ctl netcheck)"
assert_contains "no bundle: gets through" '"verdict":"ok"' "$j"
assert_contains "no bundle: the name still sent" "curl --connect-to dns.quad9.net:853:9.9.9.9:853" "$(cat "$STUB_STATE/calls.log")"
assert_contains "no bundle: not checked" '"certs":false' "$j"
assert_contains "no bundle: said" "The certificates could not be checked: there is no certificate bundle." "$j"
tls dns.quad9.net cut
assert_contains "no bundle: cut by name all the same" '"verdict":"sni"' "$(ctl netcheck)"
reset_tls
mv "$TMP/ca.pem.away" "$TMP/ca.pem"
assert_contains "a bundle again: checked" '"certs":true' "$(ctl netcheck)"

ctl settings-apply "RESOLVER=custom" "FORWARDERS=2001:db8::1@8853#a.example,192.0.2.1@8853#a.example,192.0.2.2#b.example,192.0.2.3#c.example" >/dev/null
j="$(ctl netcheck)"
assert_contains "custom: first IPv4 of the first name, its port" '{"addr":"192.0.2.1","port":8853,"name":"a.example"' "$j"
assert_contains "custom: the second name" '{"addr":"192.0.2.2","port":853,"name":"b.example"' "$j"
assert_not_contains "custom: two servers at most" "c.example" "$j"
ctl settings-apply "FORWARDERS=45.90.28.0#one.dns.nextdns.io,45.90.30.0#two.dns.nextdns.io,9.9.9.11#dns11.quad9.net,1.1.1.1#cloudflare-dns.com" >/dev/null
j="$(ctl netcheck)"
assert_contains "two of one provider: the first of them" '"name":"one.dns.nextdns.io"' "$j"
assert_not_contains "two of one provider: not both" "two.dns.nextdns.io" "$j"
assert_contains "two of one provider: and another provider's" '"name":"dns11.quad9.net"' "$j"
assert_not_contains "still two at most" '"cloudflare-dns.com"' "$j"
# NextDNS answers nobody without the name; Quad9 does.
tls one.dns.nextdns.io cut; tls 45.90.28.0 cut; tls dns11.quad9.net cut
assert_contains "one of them gets through without the name: by name" '"verdict":"sni"' "$(ctl netcheck)"
reset_tls
ctl settings-apply "FORWARDERS=192.0.2.1@8853#a.example,192.0.2.2#b.example,192.0.2.3#c.example" >/dev/null
tls a.example cut; tls b.example ok
assert_contains "one server gets through: ok" '"verdict":"ok"' "$(ctl netcheck)"
reset_tls

ctl settings-apply RESOLVER=recursive >/dev/null
j="$(ctl netcheck)"
assert_contains "recursive: nothing to try" '"verdict":"recursive","text":"Recursive: there are no encrypted servers to check.","servers":[]' "$j"

# --- the card ------------------------------------------------------------------------
# What the supervisor logs when it applies settings (not running here).
printf '%s settings: applied (RESOLVER=recursive PREFETCH=0)\n%s settings: applied (PREFETCH=1)\n' \
    "$(date '+%Y-%m-%d %H:%M:%S')" "$(date '+%Y-%m-%d %H:%M:%S')" >> "$D/log/module.log"
j="$(ctl network)"
assert_json "network json" "$j"
assert_contains "all good" '"summary":{"level":"ok","text":"Wi-Fi · all good"}' "$j"
assert_contains "the network's DNS" '"dns":"192.0.2.53"' "$j"
assert_contains "what Unbound asks" '"upstream":{"now":"own","since":0,"want":"Recursive"' "$j"
assert_contains "the check is shown" '"check":{"time":' "$j"
assert_contains "events, newest first" '"events":[{"time":' "$j"
assert_contains "events: the newest first" "settings: applied (RESOLVER=recursive PREFETCH=0)" "$(printf '%s' "$j" | sed 's/.*"events":\[{[^}]*"text":"\([^"]*\)".*/\1/')"
assert_not_contains "events: other settings left out" "applied (PREFETCH=1)" "$j"
assert_contains "events: checks" "network check: recursive" "$j"

echo CELLULAR > "$STUB_STATE/transport"
assert_contains "mobile data" '"text":"Mobile data · all good"' "$(ctl network)"
echo "WIFI|VPN" > "$STUB_STATE/transport"
j="$(ctl network)"
assert_contains "a VPN" '"type":"Wi-Fi (VPN)"' "$j"
assert_contains "a VPN: flagged" '"vpn":true' "$j"
echo WIFI > "$STUB_STATE/transport"

echo 'NOT_METERED&INTERNET&CAPTIVE_PORTAL' > "$STUB_STATE/caps"
j="$(ctl network)"
assert_contains "sign-in page" '"summary":{"level":"warn","text":"Wi-Fi · sign in to this network"}' "$j"
assert_contains "not validated" '"captive":true,"validated":false' "$j"
echo 'NOT_METERED&INTERNET&VALIDATED' > "$STUB_STATE/caps"
assert_contains "validated" '"captive":false,"validated":true' "$(ctl network)"

echo 2001:db8:64::/96 > "$STUB_STATE/nat64"
assert_contains "IPv6-only with NAT64" '"nat64":true' "$(ctl network)"
rm -f "$STUB_STATE/nat64"

echo hostname > "$STUB_STATE/settings/private_dns_mode"
assert_contains "Private DNS left on" '"text":"Wi-Fi · Private DNS is on and bypasses Unbound"' "$(ctl network)"
echo off > "$STUB_STATE/settings/private_dns_mode"

# A flood of forged replies (unwanted-reply-threshold): a sign of cache poisoning.
_t=$(( $(date +%s) - 600 ))
echo "$_t" > "$D/run/unwanted.last"
printf '%s unbound: emptied its cache after a flood of unwanted replies, a sign of a spoofing attempt; the saved copy is deleted too\n' \
    "$(date '+%Y-%m-%d %H:%M:%S')" >> "$D/log/module.log"
j="$(ctl network)"
assert_contains "poisoning attempt: in the line" '"summary":{"level":"warn","text":"Wi-Fi · possible cache poisoning attempt: cache emptied"}' "$j"
assert_contains "poisoning attempt: when" "\"spoof_last\":$_t," "$j"
assert_contains "poisoning attempt: an event" "emptied its cache after a flood of unwanted replies" "$j"
echo $(( $(date +%s) - 90000 )) > "$D/run/unwanted.last"
assert_contains "poisoning attempt over a day ago: all good again" '"text":"Wi-Fi · all good"' "$(ctl network)"
rm -f "$D/run/unwanted.last"
assert_contains "no poisoning attempt seen" '"spoof_last":0,' "$(ctl network)"

# In the network DNS fallback, with an encrypted resolver cut by name.
ctl settings-apply RESOLVER=quad9 >/dev/null
tls dns.quad9.net cut
ctl netcheck >/dev/null
echo "$UBP 192.0.2.53" > "$D/run/netdns"
j="$(ctl network)"
assert_contains "fallback: why, in a few words" '"summary":{"level":"warn","text":"Wi-Fi · network'"'"'s DNS: encrypted DNS blocked by name"}' "$j"
assert_contains "fallback: since when" '"now":"network","since":' "$j"
assert_contains "fallback: the servers it asks" '"network_dns":"192.0.2.53"' "$j"
assert_contains "fallback: the check is for this network" '"check_current":true' "$j"
echo 101 > "$STUB_STATE/default-network"
j="$(ctl network)"
assert_contains "another network: the check is not for it" '"check_current":false' "$j"
assert_contains "another network: no reason given" '"text":"Wi-Fi · network'"'"'s DNS"}' "$j"
echo 100 > "$STUB_STATE/default-network"
: > "$D/run/bypass"
assert_contains "held off" '"summary":{"level":"bad","text":"Wi-Fi · not blocking: Unbound cannot resolve here"}' "$(ctl network)"
rm -f "$D/run/bypass" "$D/run/netdns"

# A check that ends while the answer is put together: the check and whether
# it is for this network come from one reading, the older one or the newer.
# meanwhile NET VERDICT: the answer, with a check of this network ending at
# its last step before the check (localnames_info); NET empty: the first one.
meanwhile() {
    rm -f "$D/run/netcheck"
    [ -z "$1" ] || printf 'time=1\nnet=%s\nresolver=quad9\nca=1\nverdict=%s\n' "$1" "$2" > "$D/run/netcheck"
    # shellcheck disable=SC1090  # the module's own
    ( for l in common settings hidename daemon fallback localnames netcheck; do . "$MOD/lib/$l.sh"; done
      localnames_info() {
          printf 'time=2\nnet=100\nresolver=quad9\nca=1\nverdict=sni\n' > "$NETCHECK"
          echo "local names: off"
      }
      network_json )
}
j="$(meanwhile "" "")"
assert_json "a check ends meanwhile: network json" "$j"
assert_contains "the first check ends meanwhile: not half of it" '"check":null,"check_current":false' "$j"
j="$(meanwhile 99 port)"
assert_contains "another network's before it: that one, whole" '"net":"99","resolver":"quad9","clock":null,"certs":true,"verdict":"port"' "$j"
assert_contains "another network's before it: not for this network" '"check_current":false' "$j"
assert_contains "the next answer has the new one" '"verdict":"sni"' "$(ctl network)"
assert_contains "the next answer: for this network" '"check_current":true' "$(ctl network)"
rm -f "$D/run/netcheck"

# What the supervisor did about the server's name (hidename.sh), on this
# network only.
echo "100 blocked" > "$D/run/hidename"; echo "$UBP 192.0.2.53" > "$D/run/netdns"
tls 9.9.9.9 cut; ctl netcheck >/dev/null
j="$(ctl network)"
assert_json "blocks: network json" "$j"
assert_contains "blocks: the network's DNS" '"summary":{"level":"warn","text":"Wi-Fi · network'"'"'s DNS: encrypted DNS blocked"}' "$j"
assert_contains "blocks: flagged" '"name_hidden":false,"dot_blocked":true,' "$j"
rm -f "$D/run/netdns"; : > "$D/run/bypass"
assert_contains "blocks: held off" '"summary":{"level":"bad","text":"Wi-Fi · not blocking: encrypted DNS blocked"}' "$(ctl network)"
rm -f "$D/run/bypass"; echo "DNS fails" > "$D/run/health.error"
assert_contains "blocks, falling back off" '"summary":{"level":"bad","text":"Wi-Fi · lookups fail: encrypted DNS blocked"}' "$(ctl network)"
echo "101 blocked" > "$D/run/hidename"
j="$(ctl network)"
assert_contains "another network blocks: not said of this one" '"text":"Wi-Fi · lookups fail: Unbound cannot resolve here"' "$j"
assert_contains "another network blocks: not flagged" '"name_hidden":false,"dot_blocked":false,' "$j"
rm -f "$D/run/health.error"; echo "100 on" > "$D/run/hidename"
j="$(ctl network)"
assert_contains "hidden here: the line" '"summary":{"level":"ok","text":"Wi-Fi · server name hidden on this network"}' "$j"
assert_contains "hidden here: flagged, the setting off" '"name_hidden":true,"dot_blocked":false,"hide_sni":false' "$j"
assert_contains "diagnostics: hidden here" "server name: hidden on network 100" "$(ctl diag 2>/dev/null)"
rm -f "$D/run/hidename"; reset_tls
assert_contains "diagnostics: sent" "server name: sent" "$(ctl diag 2>/dev/null)"

echo none > "$STUB_STATE/default-network"
assert_contains "no network" '"text":"No network"' "$(ctl network)"
echo 100 > "$STUB_STATE/default-network"

kill "$UBP" 2>/dev/null; wait "$UBP" 2>/dev/null
assert_contains "Unbound down" '"summary":{"level":"bad","text":"Wi-Fi · Unbound is not running"}' "$(ctl network)"

done_testing
