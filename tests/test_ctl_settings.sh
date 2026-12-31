#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): settings, the trust anchor, Unbound's var/.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

# --- settings: validation (nothing written on bad input) ----------------------------
json="$(ctl settings)"
assert_json "settings json" "$json"
assert_contains "default resolver" '"RESOLVER":"recursive"' "$json"
assert_contains "server name sent by default" '"HIDE_SNI":"0"' "$json"
assert_contains "anchor keys listed" '"id":20326' "$json"
before_settings="$(cat "$DATA/settings.conf")"
for bad in "RESOLVER=mullvad" "CACHE_SIZE=huge" "THREADS=9" "THREADS=1;id" "CACHE_MIN_TTL=-1" \
           "LOG_LEVEL=" "NOPE=1" "DNSSEC=yes" "RESOLVER=custom" "FORWARDERS=1.2.3.4" \
           "FORWARDERS=1.2.3.4#a b" 'FORWARDERS=$(id)#x.com' "FORWARDERS=1.2.3.4#x.com;reboot" \
           "FORWARDERS=256.1.1.1#dns.example" "FORWARDERS=1.1.1.01#dns.example" \
           "FORWARDERS=1.1.1.1@0#dns.example" "FORWARDERS=1.1.1.1@65536#dns.example" \
           "PREFETCH"; do
    assert_fails "reject setting: $bad" ctl settings-apply "$bad"
done
assert_fails "min ttl above max rejected" ctl settings-apply CACHE_MIN_TTL=600 CACHE_MAX_TTL=300
assert_fails "one bad value rejects all" ctl settings-apply CACHE_SIZE=large THREADS=99
assert_eq "settings untouched by bad input" "$before_settings" "$(cat "$DATA/settings.conf")"
[ -f "$DATA/forwarders.list" ] && fail "no forwarders written on bad input" || pass

# --- settings: rendering without a running Unbound (installer path) ------------------
assert_contains "apply without daemon only saves" '"applied":false' "$(ctl settings-apply RESOLVER=quad9)"
opts="$(cat "$DATA/options.conf")"
assert_contains "quad9 forward zone" 'forward-tls-upstream: yes' "$opts"
assert_contains "quad9 server" 'forward-addr: 9.9.9.9@853#dns.quad9.net' "$opts"
assert_contains "quad9 ipv6 server" 'forward-addr: 2620:fe::fe@853#dns.quad9.net' "$opts"
assert_not_contains "encrypted DNS: its IPv4 and IPv6 servers alike" 'prefer-ip4' "$opts"
assert_contains "ca bundle in chroot" "tls-cert-bundle: \"$DATA/ca.pem\"" "$opts"
[ -s "$DATA/ca.pem" ] && pass || fail "ca.pem installed"
assert_contains "status shows resolver" '"resolver":"quad9"' "$(ctl status)"
assert_not_contains "server name sent by default" 'tls-use-sni' "$opts"
assert_contains "hide server name: saved" '"applied":false' "$(ctl settings-apply HIDE_SNI=1)"
assert_contains "hide server name: not sent" 'tls-use-sni: no' "$(cat "$DATA/options.conf")"
assert_contains "hide server name: the certificate is still checked" 'forward-addr: 9.9.9.9@853#dns.quad9.net' "$(cat "$DATA/options.conf")"
ctl settings-apply RESOLVER=recursive >/dev/null
assert_not_contains "hide server name: nothing to hide when recursive" 'tls-use-sni' "$(cat "$DATA/options.conf")"
ctl settings-apply RESOLVER=quad9 HIDE_SNI=0 >/dev/null
assert_not_contains "hide server name off: sent again" 'tls-use-sni' "$(cat "$DATA/options.conf")"
assert_fails "hide server name: only 0 or 1" ctl settings-apply HIDE_SNI=yes
ctl settings-apply RESOLVER=controld >/dev/null
assert_contains "controld server" 'forward-addr: 76.76.2.0@853#p0.freedns.controld.com' "$(cat "$DATA/options.conf")"
ctl settings-apply RESOLVER=cloudflare >/dev/null
assert_contains "cloudflare server" 'forward-addr: 1.1.1.1@853#cloudflare-dns.com' "$(cat "$DATA/options.conf")"
assert_contains "server: highest port, one-letter name" '"ok":true' \
    "$(ctl settings-apply "RESOLVER=custom" "FORWARDERS=192.0.2.255@65535#a")"
ctl settings-apply "RESOLVER=custom" "FORWARDERS=192.0.2.1#dns.example,2001:db8::1@8853#dns.example" >/dev/null
assert_eq "custom servers stored" "192.0.2.1#dns.example
2001:db8::1@8853#dns.example" "$(cat "$DATA/forwarders.list")"
assert_contains "custom server rendered" 'forward-addr: 2001:db8::1@8853#dns.example' "$(cat "$DATA/options.conf")"
ctl settings-apply RESOLVER=recursive >/dev/null
assert_not_contains "recursive has no forward zone" 'forward-zone' "$(cat "$DATA/options.conf")"
assert_contains "recursive: a site's server is asked over IPv4 first" "prefer-ip4: yes" "$(cat "$DATA/options.conf")"

# --- settings: apps' own encrypted DNS (BLOCK_DOH) -----------------------------------
# Known DNS-over-HTTPS servers' names, and Firefox's signal name, answer "no
# such domain", so browsers and apps fall back to Unbound. Your allowlist wins.
# In the view the phone's own port has; hotspot devices' port has none of them.
doh_zone() { awk '/^[a-z]/ { v = 0 } /^view:/ { v = 1 } v' "$DATA/options.conf" | grep -qxF "    local-zone: \"$1.\" $2"; }
# doh_covered NAME: NAME or a parent of it answers "no such domain".
doh_covered() {
    _name="$1"
    while :; do
        doh_zone "$_name" always_nxdomain && return 0
        case "$_name" in *.*) _name="${_name#*.}" ;; *) return 1 ;; esac
    done
}
assert_contains "doh: on by default" '"BLOCK_DOH":"1"' "$(ctl settings)"
ctl settings-apply PREFETCH=1 >/dev/null              # options.conf written, key absent
doh_zone dns.google always_nxdomain && pass || fail "doh: a listed name blocked by default"
doh_zone use-application-dns.net always_nxdomain && pass || fail "doh: Firefox's signal name blocked"
# Chrome's built-in providers (net/dns/public/doh_provider_entry.cc), the
# ones its automatic mode switches to by itself.
for _h in dns.google dns64.dns.google chrome.cloudflare-dns.com doh.cleanbrowsing.org doh.xfinity.com \
        doh.cox.net odvr.nic.cz protective.joindns4.eu doh.dns.sb public.dns.iij.jp dns.levonet.sk \
        chromium.dns.nextdns.io doh.opendns.com doh.familyshield.opendns.com dns11.quad9.net \
        dns10.quad9.net dns.quad9.net doh.quickline.ch doh-01.spectrum.com doh-02.spectrum.com; do
    doh_covered "$_h" && pass || fail "doh: Chrome's built-in provider $_h blocked"
done
# Never a name used for something else: the 1.1.1.1 site and its check page,
# nor a company's DNS that has no fallback (Cisco Umbrella).
doh_covered one.one.one.one && fail "doh: the 1.1.1.1 website not blocked" || pass
doh_covered doh.umbrella.com && fail "doh: Cisco Umbrella's company DNS not blocked" || pass
ctl settings-apply BLOCK_ANSWER=null >/dev/null
doh_zone dns.google always_nxdomain && pass || fail "doh: no such domain with blocked names answering 0.0.0.0"
ctl allow-add opendns.com >/dev/null                   # a parent allowed
doh_zone doh.opendns.com always_nxdomain && fail "doh: a name under an allowed one not blocked" || pass
doh_zone dns.google always_nxdomain && pass || fail "doh: the other names still blocked"
ctl allow-add chrome.cloudflare-dns.com >/dev/null     # under a listed name
doh_zone chrome.cloudflare-dns.com transparent && pass || fail "doh: an allowed name under a listed one let through"
doh_zone cloudflare-dns.com always_nxdomain && pass || fail "doh: the listed name around it still blocked"
# "Always block" wins over "Never block", under a listed name too.
ctl block-add x.chrome.cloudflare-dns.com >/dev/null
doh_zone x.chrome.cloudflare-dns.com always_null && pass || fail "doh: a name you block under one you allow stays blocked"
ctl settings-apply BLOCK_ANSWER=nxdomain >/dev/null
doh_zone x.chrome.cloudflare-dns.com always_nxdomain && pass || fail "doh: answered as other blocked names are"
ctl block-remove x.chrome.cloudflare-dns.com >/dev/null
grep -q 'x\.chrome' "$DATA/options.conf" && fail "doh: and gone with your list's entry" || pass
ctl settings-apply BLOCK_ANSWER=null >/dev/null
ctl allow-remove opendns.com >/dev/null; ctl allow-remove chrome.cloudflare-dns.com >/dev/null
doh_zone doh.opendns.com always_nxdomain && pass || fail "doh: blocked again once no longer allowed"
doh_zone chrome.cloudflare-dns.com transparent && fail "doh: no longer let through once not allowed" || pass
ctl settings-apply BLOCK_DOH=0 >/dev/null
grep -q 'dns.google' "$DATA/options.conf" && fail "doh: off, no zones" || pass
assert_fails "doh: only 0 or 1" ctl settings-apply BLOCK_DOH=yes
ctl settings-apply BLOCK_DOH=1 >/dev/null
_diag="$(ctl diag)"
assert_contains "doh: diag counts the names" "options.conf: blocks" "$_diag"
assert_not_contains "doh: diag does not list each zone" 'local-zone: "dns.google."' "$_diag"
ctl settings-apply BLOCK_DOH=0 BLOCK_ANSWER=nxdomain >/dev/null; ctl settings-reset >/dev/null
doh_zone dns.google always_nxdomain && pass || fail "doh: on again after Restore all defaults"
# options.conf is written through a temporary file of the writer's own: an
# allowlist edit (update lock) and a settings change (apply lock) may write
# it at once. A leftover of the shared name must not stop a write.
mkdir "$DATA/options.conf.tmp"
ctl settings-apply BLOCK_DOH=0 >/dev/null
grep -q 'dns.google' "$DATA/options.conf" && fail "doh: options.conf written past a leftover temporary file" || pass
rmdir "$DATA/options.conf.tmp"; ctl settings-apply BLOCK_DOH=1 >/dev/null

ctl settings-apply CACHE_SIZE=large THREADS=3 DNSSEC=0 REBIND_PROTECT=1 QNAME_MIN=0 LOG_LEVEL=2 \
    CACHE_MIN_TTL=60 CACHE_MAX_TTL=3600 PREFETCH=0 SERVE_EXPIRED=0 UPSTREAM_IPV6=0 >/dev/null
opts="$(cat "$DATA/options.conf")"
for want in "msg-cache-size: 32m" "rrset-cache-size: 64m" "num-threads: 3" "msg-cache-slabs: 4" \
            'module-config: "iterator"' "private-address: 192.168.0.0/16" "qname-minimisation: no" \
            "verbosity: 2" "cache-min-ttl: 60" "cache-max-ttl: 3600" "prefetch: no" "serve-expired: no" \
            "private-address: 127.0.0.0/8" "private-address: 0.0.0.0/8" \
            "private-address: ::1/128" "private-address: ::/128"; do
    assert_contains "renders $want" "$want" "$opts"
done
# Exceptions from rebind protection: kept as one line, each domain once, as
# the lists have them; a private-domain line for each.
ctl settings-apply "REBIND_ALLOW=NAS.Example.com.,*.plex.direct, nas.example.com" >/dev/null
assert_eq "rebind exceptions: kept in one form, each once" "REBIND_ALLOW=nas.example.com,plex.direct" "$(grep '^REBIND_ALLOW' "$DATA/settings.conf")"
opts="$(cat "$DATA/options.conf")"
assert_eq "rebind exceptions: one line each" 1 "$(printf '%s\n' "$opts" | grep -cFx '    private-domain: "nas.example.com"')"
assert_contains "rebind exceptions: the second" 'private-domain: "plex.direct"' "$opts"
assert_contains "rebind exceptions: the rest still protected" "private-address: 192.168.0.0/16" "$opts"
assert_contains "rebind exceptions: in the JSON" '"REBIND_ALLOW":"nas.example.com,plex.direct"' "$(ctl settings)"
# What is no domain is refused by name, and nothing is changed; a whole
# top-level domain too.
settings="$(cat "$DATA/settings.conf")"
for wrong in 'com' '192.168.1.5' 'a b.example' 'x".example.com' 'http://nas.example.com'; do
    assert_contains "rebind exceptions: refused: $wrong" "not a domain" "$(ctl settings-apply PREFETCH=1 "REBIND_ALLOW=ok.example.com,$wrong" 2>&1)"
done
_many="$(i=0; while [ $i -le 20 ]; do printf 'd%s.example.com,' $i; i=$((i + 1)); done)"
assert_contains "rebind exceptions: 21 refused" "at most 20" "$(ctl settings-apply "REBIND_ALLOW=$_many" 2>&1)"
assert_eq "rebind exceptions: nothing changed" "$settings" "$(cat "$DATA/settings.conf")"
# One edited into settings.conf by hand must not break Unbound's config.
printf 'REBIND_ALLOW=x".example.com,fine.example.com\n' >> "$DATA/settings.conf"; ctl setup
assert_not_contains "rebind exceptions: edited by hand: a broken one left out" 'x"' "$(cat "$DATA/options.conf")"
assert_contains "rebind exceptions: edited by hand: the other used" 'private-domain: "fine.example.com"' "$(cat "$DATA/options.conf")"
# Named for custom.conf's own rebind protection too, as the local names are.
ctl settings-apply REBIND_ALLOW=nas.example.com REBIND_PROTECT=0 >/dev/null
assert_contains "rebind exceptions: named with the switch off" 'private-domain: "nas.example.com"' "$(cat "$DATA/options.conf")"
ctl settings-apply REBIND_ALLOW= REBIND_PROTECT=1 >/dev/null
assert_not_contains "rebind exceptions: emptied" "nas.example.com" "$(cat "$DATA/options.conf" "$DATA/settings.conf")"
# IPv6 to DNS servers off: Unbound still listens on ::1, where the phone's
# IPv6 DNS is redirected, and sends from IPv4 only.
runtime="$(cat "$DATA/runtime.conf")"
assert_contains "ipv6 upstream off: still listens on ::1" "interface: ::1@5335" "$runtime"
assert_contains "ipv6 upstream off: do-ip6 for ::1" "do-ip6: yes" "$runtime"
assert_contains "ipv6 upstream off: sends from IPv4 only" "outgoing-interface: 0.0.0.0" "$runtime"
: > "$TMP/if_inet6"; ctl setup
runtime="$(cat "$DATA/runtime.conf")"
assert_contains "ipv6 upstream off, no ::1: no IPv6" "do-ip6: no" "$runtime"
assert_not_contains "ipv6 upstream off, no ::1: no outgoing-interface" "outgoing-interface" "$runtime"
printf '00000000000000000000000000000001 01 80 10 80       lo\n' > "$TMP/if_inet6"; ctl setup
ctl settings-apply DNSSEC=1 DNSSEC_PERMISSIVE=1 >/dev/null
assert_contains "permissive dnssec" "val-permissive-mode: yes" "$(cat "$DATA/options.conf")"
ctl block-add null-answer.example >/dev/null
ctl settings-apply BLOCK_ANSWER=null >/dev/null
assert_contains "block answer 0.0.0.0" '"null-answer.example." always_null' "$(cat "$DATA/blocklist.conf")"
ctl block-remove null-answer.example >/dev/null
ctl settings-reset >/dev/null
assert_eq "reset restores defaults" "$(ctl settings | grep -o '"settings":{[^}]*}' | sed 's/"settings"//')" \
    "$(ctl settings | grep -o '"defaults":{[^}]*}' | sed 's/"defaults"//')"
[ -f "$DATA/forwarders.list" ] && fail "reset removes custom servers" || pass
assert_contains "reset rebuilds nxdomain blocks" "always_nxdomain" "$(cat "$DATA/blocklist.conf")"

# Settings are written one at a time (the settings lock): a write waits while
# another holds the lock, so two at once cannot lose either change.
lock_holder settings
ctl set refresh_hours 6 >/dev/null 2>&1 & _sw1=$!
ctl redirect off >/dev/null 2>&1 & _sw2=$!
sleep 2
settings="$(cat "$DATA/settings.conf" 2>/dev/null)"
assert_not_contains "settings lock: a setting not written while it is held" "REFRESH_HOURS=6" "$settings"
assert_not_contains "settings lock: the redirect not written while it is held" "REDIRECT=0" "$settings"
release_holder settings
wait "$_sw1" "$_sw2"
settings="$(cat "$DATA/settings.conf" 2>/dev/null)"
assert_contains "settings lock: the setting written once it is free" "REFRESH_HOURS=6" "$settings"
assert_contains "settings lock: the redirect written once it is free" "REDIRECT=0" "$settings"
ctl set refresh_hours 12 >/dev/null; ctl redirect on >/dev/null

# The lock itself. One still being taken (made, its pid not written yet) is
# not broken; one whose holder died before writing its pid is, once it has
# had no pid for 10 s. Takers that all find a dead holder's lock at once get
# it one at a time (each waits up to 60 s, so none goes ahead without it).
printf '. "$UNBOUND_MODDIR/lib/common.sh"\nlock "$1" && echo got || echo busy\n' > "$TMP/lock1.sh"
mkdir "$DATA/run/fresh.lock"
assert_eq "lock: one being taken (no pid yet) is not broken" "busy" "$(sh "$TMP/lock1.sh" fresh ctl.sh)"
[ -d "$DATA/run/fresh.lock" ] && [ ! -e "$DATA/run/fresh.lock/pid" ] && pass || fail "lock: one being taken is left as it is"
touch -d "@$(( $(date +%s) - 20 ))" "$DATA/run/fresh.lock"
assert_eq "lock: one with no pid for 10 s is taken" "got" "$(sh "$TMP/lock1.sh" fresh ctl.sh)"
rm -rf "$DATA/run/fresh.lock"
# Each taker notes the pid in the lock as it gets it and as it lets go:
# printed when two held it at once.
printf '%s\n' '. "$UNBOUND_MODDIR/lib/common.sh"' 'lock_wait "$1" 60 || exit 1' \
    'echo "in $$ holder=$(cat "$RUN/$1.lock/pid" 2>/dev/null)" >> "$2"; sleep 0.1' \
    'echo "out $$ holder=$(cat "$RUN/$1.lock/pid" 2>/dev/null)" >> "$2"' 'unlock "$1"' > "$TMP/lockone.sh"
sh -c ':' & _dead=$!; wait "$_dead"
# lock_stress WHAT: eight takers at once after a dead holder, three times.
lock_stress() {
    _both=0; _miss=0; _died=0; round=0; wrong=""
    while [ "$round" -lt 3 ]; do
        mkdir -p "$DATA/run/stress.lock"; echo "$_dead" > "$DATA/run/stress.lock/pid"; : > "$TMP/lock.trace"
        taker=0; takers=""
        while [ "$taker" -lt 8 ]; do
            sh "$TMP/lockone.sh" stress "$TMP/lock.trace" ctl.sh 2>/dev/null & takers="$takers $!"; taker=$((taker + 1))
        done
        exits=""
        for pid in $takers; do wait "$pid"; status=$?; exits="$exits $pid:$status"; [ "$status" = 0 ] || _died=$((_died + 1)); done
        if awk '/^in/ { n++; if (n > 1) o = 1 } /^out/ { n-- } END { exit !o }' "$TMP/lock.trace"; then
            _both=$((_both + 1))
            [ -n "$wrong" ] || wrong="exits:$exits
$(cat "$TMP/lock.trace")"
        fi
        [ "$(grep -c '^in' "$TMP/lock.trace")" = 8 ] || _miss=$((_miss + 1))
        round=$((round + 1))
    done
    assert_eq "lock: eight takers at once after a dead holder ($1): runs where two held it" 0 "$_both"
    [ -z "$wrong" ] || printf '%s\n' "$wrong" | sed 's/^/    lock | /' >&2
    assert_eq "lock: eight takers at once ($1): runs where one never got it" 0 "$_miss"
    assert_eq "lock: eight takers at once ($1): takers that did not finish" 0 "$_died"
    [ ! -e "$DATA/run/stress.lock" ] && [ ! -e "$DATA/run/stress.lock.break" ] && pass || fail "lock: eight takers leave no lock ($1)"
}
lock_stress "this system's mkdir"
# The same with a mkdir that, like the uutils mkdir before 0.11 (Ubuntu
# 26.04), refuses a folder that is there but says it made one that another
# made at the same moment: the lock must not rest on mkdir failing.
mkdir -p "$TMP/racymkdir"
printf '#!/bin/sh\n[ "$1" = -p ] && exec %s "$@"\neval "_d=\\${$#}"\n[ -e "$_d" ] && { echo "mkdir: $_d: File exists" >&2; exit 1; }\n%s "$@" 2>/dev/null || [ -d "$_d" ]\n' \
    "$(command -v mkdir)" "$(command -v mkdir)" > "$TMP/racymkdir/mkdir"
chmod 755 "$TMP/racymkdir/mkdir"
_path="$PATH"; PATH="$TMP/racymkdir:$PATH"
lock_stress "a mkdir that says it made a folder another made"
PATH="$_path"

# --- settings: applied to a running Unbound, rolled back when it fails ------------
echo 'cache-max-ttl: 999' > "$STUB_STATE/fail-if"
snapshots_before="$(snapshots)"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
# Its first statistics snapshot (the fake's read-then-zero is not atomic,
# so one beside a settings change's could count twice): after it.
wait_for 10 sh -c "[ \$(grep -c '^unbound-control stats\$' '$STUB_STATE/calls.log') -gt $snapshots_before ]" \
    || fail "settings: first statistics snapshot"
reloads() { calls_after "$mark" | grep '^unbound-control \(reload\|reload_keep_cache\|stop\)$'; }
# A settings change reloads Unbound, keeping its cache, counters and redirect.
old_unbound="$(cat "$STUB_STATE/unbound.pid")"; echo 7 > "$STUB_STATE/ub.cached"; echo 5 > "$STUB_STATE/ub.queries"
_q0="$(queries_now)"; log_mark="$(wc -l < "$DATA/log/module.log")"; mark="$(calls_mark)"
assert_contains "settings reload: applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
[ ! -f "$DATA/run/cache.max" ] && pass || fail "settings reload: the cache's limit is read again"   # before any status call
assert_eq "settings reload: keeps the cache" "unbound-control reload_keep_cache" "$(reloads)"
assert_eq "settings reload: same Unbound" "$old_unbound" "$(cat "$STUB_STATE/unbound.pid")"
assert_eq "settings reload: cached answers kept" 7 "$(cat "$STUB_STATE/ub.cached")"
assert_eq "settings reload: counters kept" "$_q0" "$(queries_now)"
new_log_has "redirect: removed" && fail "settings reload: the redirect stays on" || pass
# Rebind protection turned on (with another setting): a plain reload.
mark="$(calls_mark)"; ctl settings-apply REBIND_PROTECT=1 PREFETCH=1 >/dev/null
assert_eq "rebind on: a plain reload" "unbound-control reload" "$(reloads)"
assert_eq "rebind on: cache emptied" 0 "$(cat "$STUB_STATE/ub.cached")"
# Its exceptions: one taken away must not be answered from the cache, and one
# added must not be answered with what was left of it before.
for _v in nas.example.com,plex.direct nas.example.com ""; do
    echo 7 > "$STUB_STATE/ub.cached"; mark="$(calls_mark)"; ctl settings-apply "REBIND_ALLOW=$_v" >/dev/null
    assert_eq "rebind exceptions '$_v': a plain reload" "unbound-control reload" "$(reloads)"
    assert_eq "rebind exceptions '$_v': cache emptied" 0 "$(cat "$STUB_STATE/ub.cached")"
done
mark="$(calls_mark)"; ctl settings-apply PREFETCH=0 >/dev/null; ctl settings-apply PREFETCH=1 >/dev/null
reloads | grep -qx "unbound-control reload" && fail "rebind on, another setting: keeps the cache" || pass
mark="$(calls_mark)"; ctl settings-apply REBIND_PROTECT=0 >/dev/null
assert_eq "rebind off: keeps the cache" "unbound-control reload_keep_cache" "$(reloads)"
mark="$(calls_mark)"; ctl settings-apply REBIND_ALLOW=nas.example.com >/dev/null; ctl settings-apply REBIND_ALLOW= >/dev/null
reloads | grep -qx "unbound-control reload" && fail "rebind off, exceptions changed: keeps the cache" || pass
# A new block answer: the blocklist just loaded is the last good one.
ctl settings-apply BLOCK_ANSWER=null >/dev/null
assert_eq "block answer: last good blocklist" "$(stat -c %i "$DATA/blocklist.conf")" "$(stat -c %i "$DATA/run/blocklist.good")"
ctl settings-apply BLOCK_ANSWER=nxdomain >/dev/null
# Unbound dies during the reload without a word: rolled back.
touch "$STUB_STATE/reload-dies"
out="$(ctl settings-apply PREFETCH=0)"
assert_contains "died in the reload: not applied" '"ok":false' "$out"
assert_not_contains "died in the reload: rolled back" "PREFETCH=0" "$(cat "$DATA/settings.conf")"
wait_for 10 jump_present && pass || fail "died in the reload: Unbound and the redirect back"
# Unbound still starting: restarted with the new settings, as before.
dies_and_starts 3
mark="$(calls_mark)"
assert_contains "still starting: applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
calls_after "$mark" | grep -q '^unbound-control reload' && fail "still starting: no reload" || pass
rm -f "$STUB_STATE/start-delay"; ctl settings-apply PREFETCH=1 >/dev/null
# New listening addresses (::1 gone from loopback): a restart.
: > "$TMP/if_inet6"; old_unbound="$(cat "$STUB_STATE/unbound.pid")"; mark="$(calls_mark)"
assert_contains "new addresses: applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
calls_after "$mark" | grep -q '^unbound-control reload' && fail "new addresses: no reload" || pass
[ "$(cat "$STUB_STATE/unbound.pid")" != "$old_unbound" ] && pass || fail "new addresses: Unbound restarted"
printf '00000000000000000000000000000001 01 80 10 80       lo\n' > "$TMP/if_inet6"
ctl settings-apply PREFETCH=1 >/dev/null
# IPv6 to DNS servers off or on: only a start takes where Unbound sends
# from. A restart, listening on ::1 either way.
for _v in 0 1; do
    old_unbound="$(cat "$STUB_STATE/unbound.pid")"; mark="$(calls_mark)"
    assert_contains "ipv6 upstream $_v: applied" '"applied":true' "$(ctl settings-apply UPSTREAM_IPV6=$_v)"
    calls_after "$mark" | grep -q '^unbound-control reload' && fail "ipv6 upstream $_v: no reload" || pass
    [ "$(cat "$STUB_STATE/unbound.pid")" != "$old_unbound" ] && pass || fail "ipv6 upstream $_v: Unbound restarted"
    assert_contains "ipv6 upstream $_v: listens on ::1" "interface: ::1@5335" "$(cat "$DATA/runtime.conf")"
done
assert_not_contains "ipv6 upstream on: sends from IPv6 too" "outgoing-interface" "$(cat "$DATA/runtime.conf")"
# A list update under way (it reloads Unbound itself): a restart, which its
# reload takes for "stopped on purpose", as before.
sh -c 'mkdir -p "$1/run/update.lock"; echo $$ > "$1/run/update.lock/pid"; sleep 30; :' ctl.sh "$DATA" & _holder=$!
for _i in 1 2 3 4 5; do [ -f "$DATA/run/update.lock/pid" ] && break; sleep 1; done
mark="$(calls_mark)"
assert_contains "list update under way: applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
calls_after "$mark" | grep -q '^unbound-control reload' && fail "list update under way: no reload" || pass
kill "$_holder" 2>/dev/null; wait "$_holder" 2>/dev/null; rm -rf "$DATA/run/update.lock"
mark="$(calls_mark)"; ctl settings-apply PREFETCH=1 >/dev/null
assert_eq "update lock released after a settings reload" "unbound-control reload_keep_cache" "$(reloads)"
[ ! -e "$DATA/run/update.lock" ] && pass || fail "settings reload leaves no update lock"
# A new block answer while a list update runs (the blocklist is rebuilt
# under the same lock): given up after UNBOUND_UPDATE_WAIT seconds, with the
# previous settings kept and Unbound untouched.
sh -c 'mkdir -p "$1/run/update.lock"; echo $$ > "$1/run/update.lock/pid"; sleep 30; :' ctl.sh "$DATA" & _holder=$!
for _i in 1 2 3 4 5; do [ -f "$DATA/run/update.lock/pid" ] && break; sleep 1; done
old_unbound="$(cat "$STUB_STATE/unbound.pid")"; blocklist_before="$(cat "$DATA/blocklist.conf")"
out="$(export UNBOUND_UPDATE_WAIT=2; ctl settings-apply BLOCK_ANSWER=null 2>&1)"
kill "$_holder" 2>/dev/null; wait "$_holder" 2>/dev/null; rm -rf "$DATA/run/update.lock"
assert_contains "block answer during a list update: not applied" '"ok":false' "$out"
assert_contains "block answer during a list update: says why" "list update" "$out"
assert_not_contains "block answer during a list update: setting kept" "BLOCK_ANSWER=null" "$(cat "$DATA/settings.conf")"
assert_eq "block answer during a list update: blocklist kept" "$blocklist_before" "$(cat "$DATA/blocklist.conf")"
assert_eq "block answer during a list update: same Unbound" "$old_unbound" "$(cat "$STUB_STATE/unbound.pid")"
[ ! -e "$DATA/run/backup" ] && pass || fail "block answer during a list update: no backup left"
[ ! -e "$DATA/run/apply.lock" ] && pass || fail "block answer during a list update: no apply lock left"
# custom.conf replaced by hand, root-only: a reload reads it as the Unbound
# user, so it is made readable to it again, as at a start.
chmod 0600 "$DATA/custom.conf"
assert_contains "root-only custom.conf: applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
assert_eq "custom.conf readable by Unbound again" "640 3003" "$(stat -c '%a %g' "$DATA/custom.conf")"
assert_eq "settings reload: config files Unbound's to read" "640 3003 640 3003" \
    "$(stat -c '%a %g' "$DATA/unbound.conf" "$DATA/runtime.conf" | tr '\n' ' ' | sed 's/ $//')"
ctl settings-apply PREFETCH=1 >/dev/null
assert_contains "apply reaches unbound" '"applied":true' "$(ctl settings-apply CACHE_SIZE=small)"
out="$(ctl settings-apply CACHE_MAX_TTL=999)"
assert_contains "bad apply reported" '"ok":false' "$out"
assert_contains "bad apply shows unbound's error" "value out of range" "$out"
assert_not_contains "setting rolled back" "CACHE_MAX_TTL=999" "$(cat "$DATA/settings.conf")"
assert_contains "earlier setting kept" "CACHE_SIZE=small" "$(cat "$DATA/settings.conf")"
wait_for 10 jump_present && pass || fail "unbound and redirect back after rollback"
rm -f "$STUB_STATE/fail-if"

printf 'server:\n    # my addition\n' > "$TMP/custom.txt"
assert_contains "custom-set applies" '"applied":true' "$(ctl custom-set "$(base64 < "$TMP/custom.txt" | tr -d '\n')")"
assert_eq "custom-get returns it" "$(cat "$TMP/custom.txt")" "$(ctl custom-get)"
printf 'server:\n    BROKEN: yes\n' > "$TMP/broken.txt"
out="$(ctl custom-set "$(base64 < "$TMP/broken.txt" | tr -d '\n')")"
assert_contains "broken custom.conf rejected" '"ok":false' "$out"
assert_eq "custom.conf restored" "$(cat "$TMP/custom.txt")" "$(cat "$DATA/custom.conf")"
assert_fails "custom-set rejects bad encoding" ctl custom-set 'not base64!'

# custom.conf may not undo where Unbound runs: refused on save, with the
# options named; comments and quoted text do not count.
b64() { printf '%s' "$1" | base64 | tr -d '\n'; }
for bad in 'server:\n    username: ""\n' 'server: chroot: ""\n' 'server:\n    PIDFILE : "/data/x"\n' \
        'server:interface:0.0.0.0\n' 'include: "/data/adb/x.conf"\n' 'remote-control:\n    control-interface: 0.0.0.0\n'; do
    _txt="$(printf "$bad")"
    out="$(ctl custom-set "$(b64 "$_txt")" 2>&1)"
    assert_contains "refused: $(printf '%s' "$_txt" | tr '\n' ' ')" "may not set" "$out"
done
assert_contains "refusal names the options" "may not set username, chroot:" \
    "$(ctl custom-set "$(b64 'server:
    username: ""
    chroot: ""')" 2>&1)"
# Words as Unbound itself splits them: a # inside one is no comment, and \"
# does not end quoted text.
printf '%s\n' 'server: identity: a#b interface: 0.0.0.0@5399' \
    'server: identity: "a\"" interface: 0.0.0.0@5399' \
    'server: identity: "a\\" interface: 0.0.0.0@5399' \
    "server: identity: 'a\\\\' interface: 0.0.0.0@5399" \
    'server: identity: "x"interface: 0.0.0.0@5399' \
    'server: identity: "a # b" interface: 0.0.0.0@5399' \
    'server: identity: a\\ interface: 0.0.0.0@5399' > "$TMP/hidden.txt"
while IFS= read -r _txt; do
    assert_contains "refused: $_txt" "may not set interface:" "$(ctl custom-set "$(b64 "$_txt")" 2>&1)"
done < "$TMP/hidden.txt"
out="$(ctl custom-set "$(b64 "server:
    # interface: 0.0.0.0
    identity: x   # port: 53
    local-data: \"a.example. TXT 'interface: \\\"x\\\" port: 5'\"
    version: 'chroot: \"\"'")" 2>&1)"
assert_not_contains "comments and quoted text still do not count" "may not set" "$out"
ctl custom-set "$(base64 < "$TMP/custom.txt" | tr -d '\n')" >/dev/null 2>&1
assert_eq "custom.conf unchanged after refusals" "$(cat "$TMP/custom.txt")" "$(cat "$DATA/custom.conf")"
# One custom-set waiting for its turn, another refused meanwhile: each keeps
# its own text, so the waiting one installs what it checked.
lock_holder apply
printf 'server:\n    # waited for its turn\n' > "$TMP/custom-wait.txt"
ctl custom-set "$(base64 < "$TMP/custom-wait.txt" | tr -d '\n')" > "$TMP/cs.out" 2>&1 & custom_set_pid=$!
wait_for 5 sh -c "ls '$DATA'/run/custom.new* >/dev/null 2>&1" || fail "custom-set waiting: staged"
ctl custom-set "$(b64 'server:
    username: ""')" >/dev/null 2>&1 && fail "custom-set meanwhile: refused" || pass
release_holder apply; wait "$custom_set_pid"
assert_eq "custom-set waiting: its own text installed" "$(cat "$TMP/custom-wait.txt")" "$(cat "$DATA/custom.conf")"
ls "$DATA"/run/custom.new* >/dev/null 2>&1 && fail "custom-set: nothing staged left" || pass
# A quoted heredoc keeps the text exactly as written.
cat > "$TMP/custom-ok.txt" <<'EOF'
# username: "" here is only a comment
server:
    local-data: "x.example. TXT 'include: y'"
    local-data: 'y.example. TXT "chroot: z"'
    private-address: 10.0.0.0/8   # pidfile: in a comment
EOF
assert_contains "comments and quoted text are fine" '"applied":true' \
    "$(ctl custom-set "$(base64 < "$TMP/custom-ok.txt" | tr -d '\n')")"
assert_eq "all of it saved, all five lines checked" "$(cat "$TMP/custom-ok.txt")" "$(cat "$DATA/custom.conf")"
# The module's own settings come after custom.conf in unbound.conf.
assert_eq "custom.conf read before where Unbound runs" \
    'include: "/data/adb/unbound/custom.conf"' \
    "$(grep -n 'custom.conf"$\|^    username: "inet"$' "$DATA/unbound.conf" | sort -n | head -n 1 | cut -d: -f2-)"
# Edited by hand to set one: not used at the next start, and status says so.
printf 'server:\n    username: ""\n' >> "$DATA/custom.conf"
ctl restart >/dev/null
custom_refused() { ctl status | grep -q '"custom_refused":"username"'; }
wait_for 15 custom_refused && pass || fail "hand-edited custom.conf refused: $(ctl status)"
assert_eq "hand-edited custom.conf left out" "" "$(grep '^include: .*custom\.conf"$' "$DATA/unbound.conf")"
assert_contains "refusal logged" "custom.conf: not used, it sets username" "$(cat "$DATA/log/module.log")"
wait_for 10 jump_present && pass || fail "Unbound runs without the refused custom.conf"
sed -i '/username: ""/d' "$DATA/custom.conf"
ctl restart >/dev/null
custom_used() { grep -q '^include: .*custom\.conf"$' "$DATA/unbound.conf" && ctl status | grep -q '"running":true,.*"custom_refused":""'; }
wait_for 15 custom_used && pass || fail "custom.conf used again once fixed"
wait_for 10 jump_present && pass || fail "redirect back after custom.conf fixed"
# Refused, then replaced through the WebUI: used at once, without a restart.
printf 'server:\n    username: ""\n' >> "$DATA/custom.conf"
ctl restart >/dev/null
wait_for 15 custom_refused || fail "refused again"
assert_contains "fixed custom.conf applied" '"applied":true' "$(ctl custom-set "$(base64 < "$TMP/custom-ok.txt" | tr -d '\n')")"
wait_for 5 custom_used && pass || fail "a fixed custom.conf is used after a reload"

# --- trust anchor -----------------------------------------------------------------------
assert_contains "anchor up to date" '"changed":false' "$(ctl anchor-update)"
touch "$STUB_STATE/anchor.fail"
assert_contains "anchor failure reported" "no address" "$(ctl anchor-update)"
rm -f "$STUB_STATE/anchor.fail"
echo 152 > "$STUB_STATE/anchor.exit"
assert_contains "anchor stopped by the CPU limit" "stopped: used too much CPU time" "$(ctl anchor-update)"
rm -f "$STUB_STATE/anchor.exit"
touch "$STUB_STATE/anchor.update"; mark="$(calls_mark)"
assert_contains "anchor updated" '"applied":true' "$(ctl anchor-update)"
calls_after "$mark" | grep -qx 'unbound-control reload_keep_cache' && pass || fail "anchor updated with a reload"
assert_contains "new anchor installed" "99999" "$(cat "$DATA/var/root.key")"
rm -f "$STUB_STATE/anchor.update"
# unbound-anchor runs unprivileged (nobody, inet group) in its own folder,
# reached through fd 3; root reads the result back with that user's rights.
assert_contains "unbound-anchor runs unprivileged" \
    "dropexec run 9999 9999 3003 $MOD/bin/unbound-anchor -v -a /proc/self/fd/3/anchor.key -C /proc/self/fd/3/anchor.conf" \
    "$(grep "^dropexec run" "$STUB_STATE/calls.log")"
assert_contains "new anchor read with that user's rights" "dropexec read 9999 9999 $DATA/run/anchor anchor.key" \
    "$(grep "^dropexec read" "$STUB_STATE/calls.log")"
[ ! -e "$DATA/run/anchor" ] && pass || fail "anchor work folder left behind"
assert_contains "work folder emptied as that user, not walked by root" "dropexec clear 9999 9999 $DATA/run/anchor" \
    "$(grep "^dropexec clear" "$STUB_STATE/calls.log")"
# A folder left by an earlier check, with a link swapped in: removed before
# the next check without following the link.
mkdir -p "$TMP/anchor-victim" "$DATA/run/anchor/sub"; echo keep > "$TMP/anchor-victim/file"
ln -s "$TMP/anchor-victim" "$DATA/run/anchor/sub/link"; ln -s "$TMP/anchor-victim" "$DATA/run/anchor/link"
assert_contains "check runs after a folder left behind" '"ok":true' "$(ctl anchor-update)"
assert_eq "links in the old folder not followed" "keep" "$(cat "$TMP/anchor-victim/file")"
[ ! -e "$DATA/run/anchor" ] && pass || fail "old anchor folder not removed"
# What it leaves is not trusted: a link instead of the anchor is refused.
echo "not an anchor" > "$STUB_STATE/anchor.victim"; touch "$STUB_STATE/anchor.link"
_before="$(cat "$DATA/var/root.key")"
assert_contains "linked anchor refused" "could not be read" "$(ctl anchor-update)"
assert_eq "installed anchor unchanged" "$_before" "$(cat "$DATA/var/root.key")"
assert_eq "link target untouched" "not an anchor" "$(cat "$STUB_STATE/anchor.victim")"
rm -f "$STUB_STATE/anchor.link" "$STUB_STATE/anchor.victim"
assert_contains "anchor reset" '"applied":true' "$(ctl anchor-reset)"
assert_eq "built-in anchor restored" "$(cat "$MOD/conf/root.key")" "$(cat "$DATA/var/root.key")"
# Once running, Unbound rewrites root.key in its own format: tab-separated
# fields and state comments. The status must read that too.
TAB="$(printf '\t')"
{
    echo "; autotrust trust anchor file"
    echo ";;id: . 1"
    echo ";;last_queried: 1795690000 ;;Wed Nov 26 10:00:00 2026"
    echo ";;last_success: 1795690000 ;;Wed Nov 26 10:00:00 2026"
    echo ";;query_failed: 0"
    echo ".${TAB}172800${TAB}IN${TAB}DNSKEY${TAB}257 3 8 AwEAAaz/tAm8 ;{id = 20326 (ksk), size = 2048b} ;;state=2 [  VALID  ] ;;count=0 ;;lastchange=1795600000 ;;Tue Nov 25 10:00:00 2026"
    echo ".${TAB}172800${TAB}IN${TAB}DNSKEY${TAB}257 3 8 AwEAAa96jeuk ;{id = 38696 (ksk), size = 2048b} ;;state=1 [ ADDPEND ] ;;count=2 ;;lastchange=1795600000 ;;Tue Nov 25 10:00:00 2026"
} > "$DATA/var/root.key"
json="$(ctl settings)"
assert_json "settings json with autotrust file" "$json"
assert_contains "autotrust key 20326 read" '{"id":20326,"state":"VALID"}' "$json"
assert_contains "autotrust key 38696 read" '{"id":38696,"state":"ADDPEND"}' "$json"
assert_contains "autotrust last success read" '"last_success":1795690000' "$json"
cp "$MOD/conf/root.key" "$DATA/var/root.key"
ctl stop >/dev/null
ctl settings-reset >/dev/null

# --- root never follows what the Unbound user leaves in var/ ----------------------
# A compromised Unbound owns var/ and could plant links there. Nothing root
# does may write, chown or read through them.
victim="$TMP/victim"; mkdir -p "$victim/dir"
echo precious > "$victim/file"; chmod 0600 "$victim/file"
victim_intact() {
    [ "$(cat "$victim/file")" = precious ] && [ "$(stat -c '%u:%g %a' "$victim/file")" = "0:0 600" ] \
        && [ -z "$(ls -A "$victim/dir")" ]
}
plant() {
    rm -rf "$DATA/var/root.key"
    ln -s "$victim/file" "$DATA/var/root.key"
    for n in module.log unbound.log unbound.stderr; do rm -f "$DATA/var/$n"; ln -s "$victim/file" "$DATA/var/$n"; done
    rm -f "$DATA/var/unbound.log.1" "$DATA/var/module.log.1"
    ln -s "$victim/dir" "$DATA/var/unbound.log.1"; ln -s "$victim/dir" "$DATA/var/module.log.1"
}
plain_root_key() { [ -f "$DATA/var/root.key" ] && [ ! -L "$DATA/var/root.key" ]; }
# root.key turned into a folder holding links: emptied as the Unbound user
# (never walked by root), then replaced by the anchor.
rm -rf "$DATA/var/root.key"; mkdir -p "$DATA/var/root.key/sub"
ln -s "$victim/dir" "$DATA/var/root.key/sub/link"; ln -s "$victim/file" "$DATA/var/root.key/file"
assert_contains "anchor reset over a planted folder" '"ok":true' "$(ctl anchor-reset)"
victim_intact && pass || fail "anchor reset followed a link in a planted folder"
plain_root_key && pass || fail "planted folder not replaced by root.key"
assert_contains "planted folder emptied as the Unbound user" "dropexec clear 3003 3003 $DATA/var/root.key" \
    "$(grep "^dropexec clear" "$STUB_STATE/calls.log")"
plant
ctl setup
victim_intact && pass || fail "setup left the planted links alone"
plain_root_key && pass || fail "setup replaced the planted root.key"
assert_eq "built-in anchor after a planted link" "$(cat "$MOD/conf/root.key")" "$(cat "$DATA/var/root.key")"
[ ! -e "$DATA/var/module.log" ] && [ ! -L "$DATA/var/unbound.stderr" ] && pass || fail "old log names removed from var/"
assert_eq "root.key owned by the Unbound user" "3003:3003" "$(stat -c '%u:%g' "$DATA/var/root.key")"
plant
assert_contains "anchor reset with a planted link" '"ok":true' "$(ctl anchor-reset)"
victim_intact && pass || fail "anchor reset did not follow the link"
plain_root_key && pass || fail "anchor reset replaced the link"
# anchor-update needs a running Unbound (planted after its start, which
# would replace them); with a newer anchor to install, both its read of the
# old anchor and its write of the new one meet the links.
ctl start >/dev/null; wait_for 10 jump_present || fail "anchor update with a planted link: Unbound running"
plant
touch "$STUB_STATE/anchor.update"
assert_contains "anchor update with a planted link" '"applied":true' "$(ctl anchor-update)"
rm -f "$STUB_STATE/anchor.update"
victim_intact && pass || fail "anchor update did not read or write through the link"
assert_eq "anchor update: unbound-anchor given the built-in anchor, not the link's target" \
    "$(cat "$MOD/conf/root.key")" "$(cat "$STUB_STATE/anchor.given")"
ctl stop >/dev/null
plant
ctl settings-apply CACHE_SIZE=small >/dev/null
victim_intact && pass || fail "settings apply (backup) did not follow the link"
echo BROKEN >> "$DATA/custom.conf"
plant
ctl settings-apply CACHE_SIZE=large >/dev/null
sed -i '/^BROKEN$/d' "$DATA/custom.conf"
victim_intact && pass || fail "rollback did not follow the link"
# A folder or a pipe in place of root.key is replaced too, and never blocks.
rm -rf "$DATA/var/root.key"; mkdir "$DATA/var/root.key"; ln -s "$victim/file" "$DATA/var/root.key/x"
ctl setup
plain_root_key && pass || fail "folder in place of root.key replaced"
victim_intact && pass || fail "folder contents not followed"
rm -f "$DATA/var/root.key"; mkfifo "$DATA/var/root.key"
json="$(timeout 10 sh "$MOD/ctl.sh" settings)"
assert_contains "settings readable with a pipe as root.key" '"keys":[]' "$json"
ctl setup
plain_root_key && pass || fail "pipe in place of root.key replaced"
ctl stop >/dev/null
ctl settings-reset >/dev/null

done_testing
