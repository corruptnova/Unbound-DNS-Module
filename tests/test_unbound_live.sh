#!/bin/sh
# The shipped unbound.conf + a generated blocklist, served by a real Unbound
# on the build host. Skipped when unbound/dig are not installed.
. "${TESTS_DIR:-$(dirname "$0")}/lib.sh"
. "$LIB_DIR/lists.sh"

UNBOUND="${UNBOUND_BIN:-$(command -v unbound || ls /usr/sbin/unbound 2>/dev/null)}"
UCTL="${UNBOUND_CONTROL_BIN:-$(command -v unbound-control || ls /usr/sbin/unbound-control 2>/dev/null)}"
CHECK="$(command -v unbound-checkconf || ls /usr/sbin/unbound-checkconf 2>/dev/null)"
if [ -z "$UNBOUND" ] || [ -z "$UCTL" ] || ! command -v dig >/dev/null 2>&1; then
    echo "test_unbound_live.sh: skipped (needs unbound, unbound-control, dig)"
    exit 0
fi
[ "$(id -u)" = 0 ] || { echo "test_unbound_live.sh: skipped (needs root for privileged paths)"; exit 0; }

# Ubuntu confines /usr/sbin/unbound with AppArmor (only /etc/unbound etc.);
# profiles attach by path, so run copies from the temp dir.
cp "$UNBOUND" "$TMP/unbound" && UNBOUND="$TMP/unbound"
cp "$UCTL" "$TMP/unbound-control" && UCTL="$TMP/unbound-control"

DATA="$TMP/data"
PORT=53535
mkdir -p "$DATA/var" "$DATA/run"
# Like on the phone, Unbound starts as root and switches to an unprivileged
# user ("nobody" here, "inet" there): the control socket in the root-only
# run/ folder and reloads must keep working after the switch.
UB_USER=""
if id nobody >/dev/null 2>&1; then UB_USER=nobody; UB_GROUP="$(id -gn nobody)"; fi
# Same files the module installs, with the chroot off and paths moved to a
# temp dir.
for f in unbound.conf control.conf custom.conf; do
    sed -e "s|/data/adb/unbound|$DATA|g" -e "s|^\\( *username:\\).*|\\1 \"$UB_USER\"|" \
        -e 's|^\( *chroot:\).*|\1 ""|' -e "s|5335|$PORT|g" \
        "$REPO_DIR/module/conf/$f" > "$DATA/$f"
done
for_host_unbound "$DATA/unbound.conf"
cp "$REPO_DIR/module/conf/root.key" "$DATA/var/root.key"
printf 'server:\n    interface: 127.0.0.1@%s\n' "$PORT" > "$DATA/runtime.conf"
cat >> "$DATA/custom.conf" <<'EOF'
server:
    local-data: "ok.ads.example.com. A 192.0.2.1"
    local-data: "ads.example.com. A 192.0.2.2"
    # The network's DNS server in this test runs on 127.0.0.1.
    do-not-query-localhost: no
EOF
printf 'B ads.example.com\nA ok.ads.example.com\nB other.test\n' | lists_merge "$DATA/blocklist.conf" "$DATA/count"

# Render options.conf exactly as the module does, for every resolver and a
# spread of settings, and let real Unbound check each result.
export UNBOUND_DATA="$DATA" UNBOUND_MODDIR="$REPO_DIR/module"
. "$LIB_DIR/common.sh"
. "$LIB_DIR/settings.sh"
. "$LIB_DIR/hidename.sh"
. "$LIB_DIR/apps.sh"
. "$LIB_DIR/localnames.sh"                  # options.conf names the announced domains forwarded
for b in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt; do
    [ -s "$b" ] && cp "$b" "$DATA/ca.pem" && break
done
render() { : > "$SETTINGS"; for kv in "$@"; do echo "$kv" >> "$SETTINGS"; done; write_options_conf; }
if [ -n "$CHECK" ]; then
    printf '192.0.2.53#dns.example\n2001:db8::53@8853#dns.example\n' > "$DATA/forwarders.list"
    for r in cloudflare quad9 controld custom; do
        render "RESOLVER=$r"
        assert_ok "unbound-checkconf with resolver $r" "$CHECK" "$DATA/unbound.conf"
    done
    render CACHE_SIZE=large THREADS=4 DNSSEC=0 REBIND_PROTECT=1 QNAME_MIN=0 LOG_LEVEL=3 \
        CACHE_MIN_TTL=300 CACHE_MAX_TTL=7200 PREFETCH=0 SERVE_EXPIRED=0
    assert_ok "unbound-checkconf with many settings" "$CHECK" "$DATA/unbound.conf"
    render RESOLVER=quad9 HIDE_SNI=1
    assert_ok "unbound-checkconf with the server's name hidden" "$CHECK" "$DATA/unbound.conf"
    assert_eq "the server's name hidden, as Unbound reads it" no "$("$CHECK" -o tls-use-sni "$DATA/unbound.conf")"
    render DNSSEC_PERMISSIVE=1 CACHE_SIZE=small THREADS=2
    assert_ok "unbound-checkconf with permissive DNSSEC" "$CHECK" "$DATA/unbound.conf"
fi
render
if [ -n "$CHECK" ]; then
    assert_ok "unbound-checkconf" "$CHECK" "$DATA/unbound.conf"
    assert_eq "live: spoofing defence on" 10000000 "$("$CHECK" -o unwanted-reply-threshold "$DATA/unbound.conf")"
    # The settings at the end of unbound.conf win over custom.conf, so even a
    # custom.conf the module's check missed cannot undo where Unbound runs.
    cp "$DATA/custom.conf" "$DATA/custom.conf.keep"
    printf 'server:\n    username: "root"\n    pidfile: "%s/x.pid"\n    do-daemonize: yes\n    port: 53\n' "$DATA" >> "$DATA/custom.conf"
    assert_eq "user kept over custom.conf" "$UB_USER" "$("$CHECK" -o username "$DATA/unbound.conf")"
    assert_eq "no pidfile over custom.conf" "" "$("$CHECK" -o pidfile "$DATA/unbound.conf")"
    assert_eq "no daemonizing over custom.conf" "no" "$("$CHECK" -o do-daemonize "$DATA/unbound.conf")"
    assert_eq "port kept over custom.conf" "$PORT" "$("$CHECK" -o port "$DATA/unbound.conf")"
    mv -f "$DATA/custom.conf.keep" "$DATA/custom.conf"
fi

# The network DNS fallback's test Unbound: the module's own rules applied
# to this config, on another port, with the shipped trust anchor.
. "$LIB_DIR/daemon.sh"
. "$LIB_DIR/fallback.sh"
ub_read() { cat "$VAR/$1"; }                # root here; the Unbound user on the phone
# The main Unbound here runs with IPv6 to DNS servers off: where loopback
# has ::1, it still listens there (the phone's IPv6 DNS is redirected to
# it), and it sends from IPv4 alone.
LO6=0; grep -Eq '^0{31}1 .* lo$' /proc/net/if_inet6 2>/dev/null && LO6=1
HOT_PORT=$((PORT + 4))                      # hotspot devices' port, on the phone 5339
render UPSTREAM_IPV6=0; write_runtime_conf "$PORT" "$DATA/runtime.conf"; render
if [ "$LO6" = 1 ]; then
    assert_contains "IPv6 to servers off: IPv4 out only" "outgoing-interface: 0.0.0.0" "$(cat "$DATA/runtime.conf")"
    [ -z "$CHECK" ] || assert_ok "unbound-checkconf with IPv6 to servers off" "$CHECK" "$DATA/unbound.conf"
fi
TEST_PORT=$((PORT + 2))
write_test_conf

if [ -n "$UB_USER" ]; then
    chmod 0711 "$TMP"
    chown -R "root:$UB_GROUP" "$DATA"; chmod -R g+rX,o-rwx "$DATA"
    chown -R "$UB_USER:$UB_GROUP" "$DATA/var"
    chown root:root "$DATA/run"; chmod 0700 "$DATA/run"
else
    echo "note: no 'nobody' user; Unbound keeps running as root in this test"
fi
"$UNBOUND" -d -c "$DATA/test.conf" > "$TMP/test-unbound.out" 2>&1 &
TEST_UNBOUND_PID=$!
tries=0
until [ "$(dig +time=1 +tries=1 @127.0.0.1 -p "$TEST_PORT" +short localhost. A 2>/dev/null)" = 127.0.0.1 ]; do
    tries=$((tries + 1)); [ $tries -gt 50 ] && break
    sleep 0.2
done
# custom.conf's answer for a name the blocklist blocks: no blocklist here.
alive "$TEST_UNBOUND_PID" && [ ! -e "$DATA/run/unbound.sock" ] \
    && [ "$(dig +time=3 +tries=1 @127.0.0.1 -p "$TEST_PORT" +short ads.example.com A)" = 192.0.2.2 ] && pass \
    || fail "live: test config starts without control or blocklist: $(cat "$TMP/test-unbound.out")"
assert_eq "live: test config answers" "127.0.0.1" "$(dig +time=3 +tries=1 @127.0.0.1 -p "$TEST_PORT" +short localhost. A)"
kill "$TEST_UNBOUND_PID"; wait "$TEST_UNBOUND_PID" 2>/dev/null

"$UNBOUND" -d -c "$DATA/unbound.conf" > "$TMP/unbound.out" 2>&1 &
UNBOUND_PID=$!
trap 'kill $UNBOUND_PID 2>/dev/null; rm -rf "$TMP"' EXIT
tries=0
until "$UCTL" -c "$DATA/control.conf" status >/dev/null 2>&1; do
    tries=$((tries + 1))
    if [ $tries -gt 50 ]; then cat "$TMP/unbound.out" 2>/dev/null; fail "unbound did not start"; done_testing; exit 1; fi
    sleep 0.2
done
pass

q() { dig +time=3 +tries=1 @127.0.0.1 -p "$PORT" "$@"; }
if [ -n "$UB_USER" ]; then
    assert_eq "unbound switched to $UB_USER" "$(id -u "$UB_USER")" \
        "$(awk '/^Uid:/ { print $2 }' "/proc/$UNBOUND_PID/status")"
fi
assert_contains "blocked name is NXDOMAIN" "status: NXDOMAIN" "$(q ads.example.com A)"
assert_contains "blocked subdomain is NXDOMAIN" "status: NXDOMAIN" "$(q x.y.ads.example.com A)"
assert_contains "other blocked zone" "status: NXDOMAIN" "$(q other.test AAAA)"
assert_eq "allowlisted name under blocked parent resolves" "192.0.2.1" "$(q +short ok.ads.example.com A)"
# The phone's redirect only rewrites the destination, so queries arrive from
# the device's own Wi-Fi/mobile address, not 127.0.0.1. They must be served.
SRC="$({ ip -4 addr show 2>/dev/null || busybox ip -4 addr show 2>/dev/null; } | awk '$1 == "inet" && $2 !~ /^127\./ { sub(/\/.*/, "", $2); print $2; exit }')"
if [ -n "$SRC" ]; then
    assert_eq "query from a non-loopback source ($SRC) is answered" "192.0.2.1" \
        "$(q -b "$SRC" +short ok.ads.example.com A)"
else
    echo "note: no global IPv4 address; skipped the non-loopback source check"
fi
assert_ok "reload_keep_cache over unix socket" "$UCTL" -c "$DATA/control.conf" reload_keep_cache
# What the status reads for the DNS cache tile.
stats="$("$UCTL" -c "$DATA/control.conf" stats_noreset)"
for k in mem.cache.message mem.cache.rrset msg.cache.count; do
    printf '%s\n' "$stats" | grep -q "^$k=[0-9]" && pass || fail "stats_noreset has no $k"
done
assert_eq "cache limit from Unbound" "8388608" "$("$UCTL" -c "$DATA/control.conf" get_option msg-cache-size)"
assert_ok "plain reload (Clear DNS cache) over unix socket" "$UCTL" -c "$DATA/control.conf" reload
assert_contains "still blocking after reload" "status: NXDOMAIN" "$(q ads.example.com A)"
assert_contains "identity hidden" "status: REFUSED" "$(q id.server CH TXT)"

# The network DNS fallback switches the upstream while Unbound runs, and
# back, with the module's own calls. The network's DNS server here knows one
# name and nothing of DNSSEC, like many routers: Unbound, which has the root
# trust anchor, cannot validate through it.
# (Going back to DNS-over-TLS, "forward_add +t", needs Unbound 1.20 or later.)
ubctl() { "$UCTL" -c "$DATA/control.conf" "$@"; }
cat > "$TMP/net.conf" <<EOF
server:
    interface: 127.0.0.1@$((PORT + 1))
    username: ""
    chroot: ""
    directory: "$TMP"
    pidfile: ""
    do-daemonize: no
    use-syslog: no
    module-config: "iterator"
    local-zone: "." static
    local-data: "net.example.com. A 192.0.2.7"
    local-data: "short.example.com. 100 IN A 192.0.2.8"
    local-data: "shop.ads.example.com. A 192.0.2.9"
    local-data: "dns.google. A 192.0.2.10"
    local-data: "printer.lan. A 192.168.1.50"
    local-data: "printer.corp. A 192.168.1.51"
    local-data: "50.1.168.192.in-addr.arpa. PTR printer.lan."
    local-data: "printer.loop. A 127.0.0.1"
    local-data: "printer.zero. A 0.0.0.0"
    local-data: "printer.loop6. AAAA ::1"
    local-data: "printer.zero6. AAAA ::"
    local-data: "one.dual1.example. A 192.0.2.11"
    local-data: "one.dual2.example. CNAME two.dual3.example."
    local-data: "two.dual3.example. CNAME three.dual4.example."
    local-data: "three.dual4.example. CNAME four.dual5.example."
    local-data: "four.dual5.example. A 192.0.2.12"
EOF
"$UNBOUND" -d -c "$TMP/net.conf" > "$TMP/net.out" 2>&1 &
NET=$!
trap 'kill $UNBOUND_PID $NET 2>/dev/null; rm -rf "$TMP"' EXIT
tries=0
until [ "$(dig +time=1 +tries=1 @127.0.0.1 -p "$((PORT + 1))" +short net.example.com A 2>/dev/null)" = 192.0.2.7 ]; do
    tries=$((tries + 1)); [ $tries -gt 50 ] && { fail "the network's DNS server did not start: $(cat "$TMP/net.out")"; break; }
    sleep 0.2
done
upstream_network "127.0.0.1@$((PORT + 1))" && pass || fail "live: switched to the network's DNS server"
ubctl list_forwards | grep -q '^\. IN forward .*127\.0\.0\.1' && pass || fail "live: forwarding"
assert_eq "live: answers through a network DNS server without DNSSEC" 192.0.2.7 "$(q +short net.example.com A)"
assert_contains "live: still blocking through the network's DNS server" "status: NXDOMAIN" "$(q ads.example.com A)"
# Apps without blocking: their lookups reach the same port from an address of
# their own (apps.sh), which Unbound answers from a view without the lists.
qa() { q -b "$APP_SRC4" "$@"; }
ubctl set_option log-local-actions: yes >/dev/null
log_mark="$(wc -l < "$TMP/unbound.out")"
assert_eq "live: chosen app: a blocked name resolves" 192.0.2.9 "$(qa +short shop.ads.example.com A)"
assert_eq "live: chosen app: a DNS-over-HTTPS server's name resolves" 192.0.2.10 "$(qa +short dns.google A)"
assert_eq "live: chosen app: localhost still answered here" 127.0.0.1 "$(qa +short localhost. A)"
assert_eq "live: chosen app: over TCP" 192.0.2.9 "$(qa +tcp +short shop.ads.example.com A)"
assert_eq "live: chosen app: nothing counted as blocked" "" "$(tail -n "+$((log_mark + 1))" "$TMP/unbound.out" | grep always_n)"
[ "$LO6" = 0 ] || assert_eq "live: chosen app: over IPv6" 192.0.2.9 \
    "$(dig +time=3 +tries=1 @::1 -p "$PORT" +short shop.ads.example.com A)"
assert_contains "live: the same name still blocked for others" "status: NXDOMAIN" "$(q shop.ads.example.com A)"
assert_contains "live: DNS-over-HTTPS name still blocked for others" "status: NXDOMAIN" "$(q dns.google A)"
[ -z "$SRC" ] || assert_contains "live: and from the phone's own network address" "status: NXDOMAIN" "$(q -b "$SRC" shop.ads.example.com A)"
# Hotspot devices: a port of their own, with the lists but without the zones
# for encrypted DNS servers, so that their own encrypted DNS works. By the port
# alone: a device's address can be any.
if [ -n "$SRC" ]; then
    qh() { dig +time=3 +tries=1 @127.0.0.1 -b "$SRC" -p "$HOT_PORT" "$@"; }
    assert_contains "live: DNS-over-HTTPS name blocked, from the phone's own network address" "status: NXDOMAIN" \
        "$(q -b "$SRC" dns.google A)"
    assert_contains "live: the same over TCP" "status: NXDOMAIN" "$(q -b "$SRC" +tcp dns.google A)"
    assert_eq "live: hotspot device: its encrypted DNS server's name resolves" 192.0.2.10 "$(qh +short dns.google A)"
    assert_eq "live: hotspot device: over TCP" 192.0.2.10 "$(qh +tcp +short dns.google A)"
    assert_eq "live: hotspot device: other names resolve" 192.0.2.7 "$(qh +short net.example.com A)"
    log_mark="$(wc -l < "$TMP/unbound.out")"
    assert_contains "live: hotspot device: a name on a list blocked" "status: NXDOMAIN" "$(qh shop.ads.example.com A)"
    assert_contains "live: hotspot device: over TCP" "status: NXDOMAIN" "$(qh +tcp shop.ads.example.com A)"
    sleep 0.5
    tail -n "+$((log_mark + 1))" "$TMP/unbound.out" | LC_ALL=C awk -v tally=/dev/null -v now=0 -f "$LIB_DIR/blocked.awk" \
        | grep -q 'shop\.ads\.example\.com' && pass || fail "live: hotspot device: a blocked name is recorded"
fi
ubctl set_option log-local-actions: no >/dev/null
if [ "$LO6" = 1 ]; then
    assert_eq "live: answers on ::1 with IPv6 to servers off" 192.0.2.7 \
        "$(dig +time=3 +tries=1 @::1 -p "$PORT" +short net.example.com A)"
else
    echo "note: no ::1 on loopback; skipped the IPv6 listening check"
fi
# Settings apply with a reload that keeps the cache (ctl.sh apply_reload);
# Unbound itself empties it when the cache size changes.
echo "$UNBOUND_PID" > "$RUN/unbound.pid"
cnt() { ubctl stats_noreset | sed -n 's/^msg\.cache\.count=//p'; }
# options.conf as the module writes it (group 3003, the phone's Unbound
# user), readable by this test's Unbound user.
render_live() { render "$@"; [ -z "$UB_USER" ] || chgrp "$UB_GROUP" "$OPTIONS_CONF"; }
c0="$(cnt)"
[ "${c0:-0}" -gt 0 ] && pass || fail "live: an answer cached before the reload"
# A known answer, not the counts: with a network (CI), Unbound fetches the
# root's DNSSEC keys on its own meanwhile.
cached_net() { ubctl dump_cache | grep -q '^net\.example\.com\.'; }
render_live PREFETCH=0; reload_unbound
cached_net && pass || fail "live: a settings reload keeps the cache"
render_live CACHE_SIZE=small; reload_unbound
cached_net && fail "live: a new cache size empties it" || pass
assert_contains "live: Unbound says why" "cannot reuse caches" "$(cat "$TMP/unbound.out")"
render_live; reload_unbound
upstream_network "127.0.0.1@$((PORT + 1))"  # the reloads dropped the switch the next test undoes
# The cache saved, aged and loaded back, as cachesave.sh does around a
# start: what ran out stays out, the rest comes back with less time left.
# example.com insecure here: this network server signs nothing, so its
# answers would otherwise be bogus, which Unbound caches for 60 s only.
# (Not DNSSEC off: changing the module list on a reload kills Unbound
# 1.24.2, as on CI; 1.26.2 has the fix.)
cp "$DATA/custom.conf" "$TMP/custom.keep"
printf 'server:\n    domain-insecure: "example.com"\n' >> "$DATA/custom.conf"
reload_unbound; upstream_network "127.0.0.1@$((PORT + 1))"
q +short short.example.com A >/dev/null; q +short net.example.com A >/dev/null
ubctl dump_cache > "$TMP/cache.dump"
assert_eq "live: the dump ends with EOF" EOF "$(tail -n 1 "$TMP/cache.dump")"
LC_ALL=C awk -v age=200 -f "$LIB_DIR/cacheage.awk" "$TMP/cache.dump" > "$TMP/aged.dump"
reload_unbound fresh                        # an empty cache, as at a start
assert_eq "live: the aged cache loads" ok "$(ubctl load_cache < "$TMP/aged.dump")"
dump="$(ubctl dump_cache)"
ttl="$(printf '%s\n' "$dump" | awk '$1 == "net.example.com." && $4 == "A" { print $2; exit }')"
[ -n "$ttl" ] && [ "$ttl" -le 3400 ] && pass || fail "live: net.example.com back with 200 s less (${ttl:-not there})"
printf '%s\n' "$dump" | grep -q '^short\.example\.com\.' && fail "live: short.example.com ran out, not loaded" || pass
assert_eq "live: answered from the loaded cache" 192.0.2.7 "$(q +short net.example.com A)"
cp "$TMP/custom.keep" "$DATA/custom.conf"; reload_unbound
upstream_network "127.0.0.1@$((PORT + 1))"  # the reloads dropped the switch the next test undoes
upstream_restore && pass || fail "live: switched back"
[ -z "$(ubctl list_forwards)" ] && pass || fail "live: recursive again"
assert_eq "live: DNSSEC enforced again" no "$(ubctl get_option val-permissive-mode)"
# Local network names: the module forwards lan. and the private reverse zones
# to the network's DNS server at run time with these exact calls.
# Before: Unbound's built-in zone answers a private reverse lookup itself.
assert_eq "live: private reverse answered by Unbound itself" "" "$(q +short -x 192.168.1.50)"
ubctl local_zone_remove 168.192.in-addr.arpa. >/dev/null
# Without internet an answer that leaked would be empty too: the zone list
# shows the built-in zone gone, and back below.
ubctl list_local_zones | grep -qFx '168.192.in-addr.arpa. static' && fail "live: the built-in private reverse zone lifted" || pass
ubctl forward_add +i 168.192.in-addr.arpa. "127.0.0.1@$((PORT + 1))" >/dev/null
ubctl forward_add +i lan. "127.0.0.1@$((PORT + 1))" >/dev/null
assert_eq "live: local name through the router" 192.168.1.50 "$(q +short printer.lan A)"
assert_eq "live: private reverse through the router" printer.lan. "$(q +short -x 192.168.1.50)"
assert_eq "live: chosen app: local name through the router" 192.168.1.50 "$(qa +short printer.lan A)"
assert_eq "live: chosen app: private reverse through the router" printer.lan. "$(qa +short -x 192.168.1.50)"
# Back: the same calls the module makes when it stops forwarding.
ubctl forward_remove +i lan. >/dev/null
ubctl forward_remove +i 168.192.in-addr.arpa. >/dev/null
ubctl local_zone 168.192.in-addr.arpa. static >/dev/null
ubctl flush_zone lan. >/dev/null
ubctl flush_zone 168.192.in-addr.arpa. >/dev/null
assert_eq "live: private reverse answered by Unbound again" "" "$(q +short -x 192.168.1.50)"
ubctl list_local_zones | grep -qFx '168.192.in-addr.arpa. static' && pass || fail "live: the built-in private reverse zone back"
# Rebind protection strips a private address from an answer, unless the zone
# is a private-domain. Unbound 1.19.2: "set_option private-domain: corp" says
# ok but changes nothing at run time (the answer stays stripped), so the
# module must put private-domain in options.conf. Printed below, not asserted
# (other versions may differ). corp is a name the module does not name; it
# always names lan and the other fixed zones (settings.sh). Localhost and
# unspecified addresses (127.0.0.0/8, 0.0.0.0/8, ::1, ::) are stripped too:
# a public name pointing at them reaches what listens on the phone itself.
ub_ask() {      # ZONE [TYPE]: forwarded to the network's server, printer.ZONE asked
    ubctl forward_add +i "$1." "127.0.0.1@$((PORT + 1))" >/dev/null
    ubctl flush_zone "$1." >/dev/null
    q +short "printer.$1" "${2:-A}"
}
assert_eq "live: without rebind protection, 127.0.0.1 gets through" 127.0.0.1 "$(ub_ask loop)"
render_live REBIND_PROTECT=1; reload_unbound
assert_eq "live: rebind protection strips a private answer" "" "$(ub_ask corp)"
assert_eq "live: the module's options.conf lets the local names through" 192.168.1.50 "$(ub_ask lan)"
assert_eq "live: rebind protection strips 127.0.0.1" "" "$(ub_ask loop)"
assert_eq "live: rebind protection strips 0.0.0.0" "" "$(ub_ask zero)"
assert_eq "live: rebind protection strips ::1" "" "$(ub_ask loop6 AAAA)"
assert_eq "live: rebind protection strips ::" "" "$(ub_ask zero6 AAAA)"
for z in loop. zero. loop6. zero6.; do ubctl forward_remove +i "$z" >/dev/null; ubctl flush_zone "$z" >/dev/null; done
# An exception chosen in Settings. A private address answered while it was one
# is still in the cache once it is taken away: ctl.sh has the reload empty it.
corp() { q +short printer.corp A; }
upd() { render_live "$@"; reload_unbound "${_fresh:-}"; ubctl forward_add +i corp. "127.0.0.1@$((PORT + 1))" >/dev/null; }
_fresh=fresh upd REBIND_PROTECT=1 REBIND_ALLOW=printer.corp,other.example
assert_eq "live: an exception from rebind protection answers with its local address" 192.168.1.51 "$(corp)"
assert_eq "live: the others are still stripped" "" "$(ub_ask loop)"
_fresh="" upd REBIND_PROTECT=1
assert_eq "live: the exception taken away, cache kept: still answered" 192.168.1.51 "$(corp)"
_fresh=fresh upd REBIND_PROTECT=1
assert_eq "live: the exception taken away, cache emptied: stripped again" "" "$(corp)"
for z in loop. corp.; do ubctl forward_remove +i "$z" >/dev/null; ubctl flush_zone "$z" >/dev/null; done
cp "$DATA/custom.conf" "$TMP/custom.keep"
printf 'server:\n    private-domain: "corp"\n' >> "$DATA/custom.conf"
reload_unbound
assert_eq "live: private-domain in the config lets it through" 192.168.1.51 "$(ub_ask corp)"
ubctl forward_remove +i corp. >/dev/null
cp "$TMP/custom.keep" "$DATA/custom.conf"; reload_unbound
said="$(ubctl set_option private-domain: corp 2>&1)"
echo "note: set_option private-domain: corp said '$said'; the answer is then '$(ub_ask corp)' (empty: no effect)"
for z in corp. lan.; do ubctl forward_remove +i "$z" >/dev/null; ubctl flush_zone "$z" >/dev/null; done
render_live; reload_unbound
[ -z "$(ubctl list_forwards)" ] && pass || fail "live: no forwards left after the local-names checks"

# Servers with IPv6 addresses, on a network without IPv6 (or with IPv6 to DNS
# servers off). Resolving by itself, Unbound asks the IPv4 address first.
cp "$DATA/custom.conf" "$TMP/custom.keep"
{
    printf 'server:\n    do-ip6: yes\n    domain-insecure: "example."\n'
    for n in 1 2 3 4 5; do
        printf 'forward-zone:\n    name: "dual%s.example."\n    forward-addr: 127.0.0.1@%s\n' "$n" $((PORT + 1))
        for digit in 1 2 3 4 5 6 7 8 9 a b c d; do echo "    forward-addr: 2001:db8::$digit"; done
    done
} >> "$DATA/custom.conf"
reload_unbound
for n in 1 2 3 4 5; do q "first.dual$n.example" A >/dev/null; done
assert_eq "live: servers with both: asked over IPv4 first, and that is all" "127.0.0.1 127.0.0.1 127.0.0.1 127.0.0.1 127.0.0.1" \
    "$(ubctl dump_infra | awk '$2 ~ /^dual/ { sub(/@.*/, "", $1); print $1 }' | tr '\n' ' ' | sed 's/ $//')"

# A packet that cannot be sent, Unbound does not hold against the server. After
# a dead spot the IPv4 address seems slower than all the IPv6 ones, so Unbound
# tries them first, five times each: more often than it lets a lookup try by
# default (32 times), and every lookup failed until the supervisor made it
# forget. A name that leads on to others in three more such zones takes more
# than it allows a lookup in all by default (200).
# seem_slow: for how many of the five zones that server seems slower than one
# never asked (376 ms) by more than Unbound puts up with (400 ms).
seem_slow() { ubctl dump_infra | awk '$1 ~ /^127\./ && $2 ~ /^dual/ { for (i = 3; i < NF; i++) if ($i == "rto" && $(i + 1) > 1000) slow++ } END { print slow + 0 }'; }
kill -STOP "$NET"
tries=0
until [ "$(seem_slow)" = 5 ] || [ "$tries" -ge 20 ]; do
    for n in 1 2 3 4 5; do dig +time=1 +tries=1 @127.0.0.1 -p "$PORT" "down$tries.dual$n.example" A >/dev/null 2>&1 & asked="${asked:-} $!"; done
    # shellcheck disable=SC2086  # one pid per word
    wait $asked; asked=""; tries=$((tries + 1))
done
assert_eq "live: a dead spot: the server seems slow for all five zones" 5 "$(seem_slow)"
# Those lookups end here: an answer to one of them would show that it is back.
ubctl flush_requestlist >/dev/null
kill -CONT "$NET"
assert_eq "live: it is back, its IPv6 addresses out of reach: looked up" 192.0.2.11 "$(q +short one.dual1.example A)"
assert_eq "live: a name that leads on through four such zones, too" 192.0.2.12 "$(q +short one.dual2.example A | tail -n 1)"
cp "$TMP/custom.keep" "$DATA/custom.conf"; reload_unbound
kill "$NET"; wait "$NET" 2>/dev/null

# The trust store design (trust.sh) restarts Unbound for a changed bundle:
# Unbound reads tls-cert-bundle only when it starts (a reload keeps the TLS
# context it has). A second Unbound serves DNS-over-TLS with a certificate
# of a CA made here; the module's Unbound is made to forward tls.example to
# it, and its bundle is swapped, with a restart each time.
if command -v openssl >/dev/null 2>&1; then
    TLS="$TMP/tls"; mkdir -p "$TLS"
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$TLS/ca.key" \
        -subj "/CN=Test CA" -days 30 -out "$TLS/ca.pem" 2>/dev/null
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$TLS/other.key" \
        -subj "/CN=Unrelated CA" -days 30 -out "$TLS/other.pem" 2>/dev/null
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$TLS/srv.key" \
        -subj "/CN=tls.example" -out "$TLS/srv.csr" 2>/dev/null
    printf 'subjectAltName=DNS:tls.example\n' > "$TLS/srv.ext"
    openssl x509 -req -in "$TLS/srv.csr" -CA "$TLS/ca.pem" -CAkey "$TLS/ca.key" -CAcreateserial \
        -days 30 -extfile "$TLS/srv.ext" -out "$TLS/srv.pem" 2>/dev/null
    cat > "$TMP/tls.conf" <<EOT
server:
    interface: 127.0.0.1@$((PORT + 3))
    username: ""
    chroot: ""
    directory: "$TMP"
    pidfile: ""
    do-daemonize: no
    use-syslog: no
    tls-port: $((PORT + 3))
    tls-service-key: "$TLS/srv.key"
    tls-service-pem: "$TLS/srv.pem"
    local-zone: "tls.example." redirect
    local-data: "tls.example. A 192.0.2.80"
EOT
    "$UNBOUND" -d -c "$TMP/tls.conf" > "$TMP/tls.out" 2>&1 &
    TLSU=$!
    trap 'kill $UNBOUND_PID $NET $TLSU 2>/dev/null; rm -rf "$TMP"' EXIT
    sleep 1
    alive "$TLSU" || fail "the DNS-over-TLS server did not start: $(cat "$TMP/tls.out")"
    restart_ub() {      # the module's Unbound stopped and started again
        kill "$UNBOUND_PID"; wait "$UNBOUND_PID" 2>/dev/null
        "$UNBOUND" -d -c "$DATA/unbound.conf" >> "$TMP/unbound.out" 2>&1 &
        UNBOUND_PID=$!
        trap 'kill $UNBOUND_PID $NET $TLSU 2>/dev/null; rm -rf "$TMP"' EXIT
        tries=0
        until "$UCTL" -c "$DATA/control.conf" status >/dev/null 2>&1; do
            tries=$((tries + 1)); [ "$tries" -gt 50 ] && { fail "live: Unbound did not start again"; break; }
            sleep 0.2
        done
    }
    cp "$DATA/custom.conf" "$TMP/custom.keep"
    cp "$TLS/ca.pem" "$DATA/tls-ca.pem"; chmod 0644 "$DATA/tls-ca.pem"
    cat >> "$DATA/custom.conf" <<EOT
server:
    tls-cert-bundle: "$DATA/tls-ca.pem"
    domain-insecure: "tls.example."
forward-zone:
    name: "tls.example."
    forward-tls-upstream: yes
    forward-addr: 127.0.0.1@$((PORT + 3))#tls.example
EOT
    restart_ub
    assert_eq "live: DNS-over-TLS with the right bundle" 192.0.2.80 "$(q +short a.tls.example A)"
    cp "$TLS/other.pem" "$DATA/tls-ca.pem"
    restart_ub
    assert_contains "live: after a restart an unrelated bundle fails" "status: SERVFAIL" "$(q b.tls.example A)"
    cp "$TLS/ca.pem" "$DATA/tls-ca.pem"
    restart_ub
    assert_eq "live: the right bundle again, after a restart" 192.0.2.80 "$(q +short c.tls.example A)"
    cp "$TMP/custom.keep" "$DATA/custom.conf"

    # From here on that server is the custom resolver, with the module's own
    # options.conf.
    cat >> "$DATA/custom.conf" <<EOT
server:
    tls-cert-bundle: "$DATA/tls-ca.pem"
    domain-insecure: "tls.example."
EOT
    # to_server PORT NAME: Unbound's server is the one on PORT, its certificate
    # checked against NAME.
    to_server() { echo "127.0.0.1@$1#$2" > "$DATA/forwarders.list"; render RESOLVER=custom; chmod 0644 "$DATA/options.conf"; }

    # The server does not answer for a while (as in a dead spot), then it is
    # back. Unbound waits twice as long for it each time, then does not ask it
    # any more: with its own limits, lookups go on failing long after that.
    to_server $((PORT + 3)) tls.example; restart_ub
    assert_eq "live: the server answers" 192.0.2.80 "$(q +short up.tls.example A)"
    # six NAME: six lookups at once, a second each, and what the supervisor's
    # look makes of them (health_suspect): "fine", "silence" or "failing".
    six() {
        ub_counters && health_mark
        for n in 1 2 3 4 5 6; do dig +time=1 +tries=1 @127.0.0.1 -p "$PORT" "$1$n.tls.example" A >/dev/null 2>&1 & asked="${asked:-} $!"; done
        # shellcheck disable=SC2086  # one pid per word
        wait $asked; asked=""
        if ! health_suspect; then echo fine
        elif [ "${health_failing:-0}" = 1 ]; then echo failing
        else echo silence; fi
    }
    assert_eq "live: lookups answered: nothing to look into" fine "$(six fine)"
    kill -STOP "$TLSU"
    assert_eq "live: lookups without an answer: noticed before any of them fails" silence "$(six silent)"
    tries=0; wait_ms=0
    until [ "${wait_ms:-0}" -ge 12000 ] || [ "$tries" -gt 60 ]; do
        dig +time=1 +tries=1 @127.0.0.1 -p "$PORT" "down$tries.tls.example" A >/dev/null 2>&1
        sleep 0.2; tries=$((tries + 1))
        wait_ms="$(ubctl dump_infra | sed -n 's/.* rto \([0-9]*\) .*/\1/p')"
    done
    assert_eq "live: a server that does not answer: Unbound waits 12 s for it at most" 12000 "$wait_ms"
    kill -CONT "$TLSU"
    tries=0
    until [ "$(q +short "back$tries.tls.example" A)" = 192.0.2.80 ] || [ "$tries" -ge 20 ]; do
        sleep 1; tries=$((tries + 1))
    done
    [ "$tries" -lt 20 ] && pass || fail "live: the server is back, and Unbound does not ask it: $(ubctl dump_infra)"
    assert_eq "live: the server is back: nothing to look into any more" fine "$(six over)"

    # A network that cuts connections by the server's name (snicut.py), and
    # the name hidden there (hidename.sh): the same server, behind the filter.
    if command -v python3 >/dev/null 2>&1; then
        python3 "$TESTS_DIR/snicut.py" $((PORT + 6)) $((PORT + 3)) tls.example "$TMP/snicut.log" &
        CUTP=$!
        trap 'kill $UNBOUND_PID $NET $TLSU $CUTP 2>/dev/null; rm -rf "$TMP"' EXIT
        to() { to_server $((PORT + 6)) "$1"; }
        # A reload that keeps the cache also keeps which servers did not
        # answer, and asks them nothing: forgotten first, as health_probe does.
        again() { : > "$TMP/snicut.log"; ubctl reload_keep_cache >/dev/null || fail "live: a reload"; ubctl flush_infra all >/dev/null; }
        to tls.example; restart_ub; again
        trap 'kill $UNBOUND_PID $NET $TLSU $CUTP 2>/dev/null; rm -rf "$TMP"' EXIT
        assert_contains "live: a network that cuts by name: nothing resolves" "status: SERVFAIL" "$(q d.tls.example A)"
        assert_eq "live: with the name, every connection cut" cut "$(sort -u "$TMP/snicut.log")"
        # The test Unbound tries it without the name, while the main one goes on.
        # test_q CONF-ARG NAME: what it answers.
        # shellcheck disable=SC2086  # none, or one word
        test_q() {
            write_test_conf $1; chmod 0644 "$DATA"/test*.conf "$DATA/test-root.key"
            "$UNBOUND" -d -c "$DATA/test.conf" > "$TMP/test-unbound.out" 2>&1 &
            TEST_UNBOUND_PID=$!; tries=0
            until dig +time=1 +tries=1 @127.0.0.1 -p "$TEST_PORT" +short localhost. A 2>/dev/null | grep -q 127.0.0.1; do
                tries=$((tries + 1)); [ $tries -gt 50 ] && break; sleep 0.2
            done
            dig +time=3 +tries=1 @127.0.0.1 -p "$TEST_PORT" "$2" A
            kill "$TEST_UNBOUND_PID"; wait "$TEST_UNBOUND_PID" 2>/dev/null
        }
        assert_contains "live: the test Unbound, as the main one: cut too" "status: SERVFAIL" "$(test_q "" e.tls.example)"
        assert_contains "live: the test Unbound without the name: resolves" 192.0.2.80 "$(test_q hide e.tls.example)"
        assert_eq "live: the main one still sends it" "" "$(grep tls-use-sni "$DATA/options.conf")"
        # Hidden on this network: a reload is enough, with the cache kept.
        echo "100 on" > "$HIDENAME"; to tls.example; again
        assert_eq "live: the name hidden: resolves" 192.0.2.80 "$(q +short f.tls.example A)"
        assert_eq "live: the name in no hello" passed "$(sort -u "$TMP/snicut.log")"
        # The certificate is checked all the same.
        to other.example; again
        assert_contains "live: the name hidden, another server's certificate: refused" "status: SERVFAIL" "$(q g.tls.example A)"
        assert_eq "live: refused by Unbound, not by the filter" passed "$(sort -u "$TMP/snicut.log")"
        # Another network: sent again.
        rm -f "$HIDENAME"; to tls.example; again
        assert_contains "live: sent again: cut again" "status: SERVFAIL" "$(q h.tls.example A)"
        assert_eq "live: sent again" cut "$(sort -u "$TMP/snicut.log")"
        kill "$CUTP"; wait "$CUTP" 2>/dev/null
    else
        echo "note: no python3; the network that cuts by the server's name is skipped"
    fi
    cp "$TMP/custom.keep" "$DATA/custom.conf"; rm -f "$DATA/forwarders.list"; render; chmod 0644 "$DATA/options.conf"
    restart_ub
    kill "$TLSU"; wait "$TLSU" 2>/dev/null
else
    echo "note: no openssl; the DNS-over-TLS bundle check (read at a restart) is skipped"
fi

# The supervisor's health probe (dropexec probe) against a real Unbound.
CC="${CC:-$(command -v cc || command -v gcc || command -v clang)}"
if [ -n "$CC" ] && "$CC" -O2 -o "$TMP/dropexec" "$REPO_DIR/src/dropexec.c" 2>/dev/null; then
    assert_eq "probe: a blocked name is NXDOMAIN (3)" 3 "$("$TMP/dropexec" probe 9999 9999 3003 "$PORT" x.ads.example.com 5)"
    assert_eq "probe: a name with an answer is NOERROR (0)" 0 "$("$TMP/dropexec" probe 9999 9999 3003 "$PORT" ok.ads.example.com 5)"
    # prove: whether the resolver proves a name does not exist, with DNSSEC.
    # Needs the real internet's DNS (the root, "lan" and example.com signed
    # data); skipped with a note where that is filtered, but not on CI
    # (GitHub Actions sets CI=true), the one place this is checked.
    if [ "$("$TMP/dropexec" probe 9999 9999 3003 "$PORT" example.com 10 2>/dev/null)" = 0 ]; then
        assert_eq "prove: lan does not exist, proven (NXDOMAIN, AD)" "3 1" "$("$TMP/dropexec" prove 9999 9999 3003 "$PORT" lan 10)"
        assert_eq "prove: example.com exists, validated (NOERROR, AD)" "0 1" "$("$TMP/dropexec" prove 9999 9999 3003 "$PORT" example.com 10)"
    elif [ "${CI:-}" = true ]; then
        fail "prove: Unbound cannot resolve example.com on CI, so dropexec prove was not checked against it"
    else
        echo "note: no DNS to the internet from here; dropexec prove not checked against Unbound (on CI, a failure)"
    fi
else
    echo "note: no C compiler; dropexec probe and prove not checked against Unbound"
fi

# "Blocked names answer 0.0.0.0" setting.
printf 'U null.example\n' | lists_merge "$DATA/blocklist.conf" "$DATA/count" always_null
"$UCTL" -c "$DATA/control.conf" reload_keep_cache >/dev/null 2>&1
assert_eq "always_null answers 0.0.0.0" "0.0.0.0" "$(q +short null.example A)"
assert_eq "always_null answers ::" "::" "$(q +short null.example AAAA)"
# log-local-actions lines for blocked names: blocked.awk reads what Unbound writes.
ubctl set_option log-local-actions: yes >/dev/null
q null.example A >/dev/null
sleep 1
tail -n 5 "$TMP/unbound.out" | LC_ALL=C awk -v tally=/dev/null -v now=0 -f "$LIB_DIR/blocked.awk" > "$TMP/blocked.tally"
awk -F'\t' '$4 == "null.example" && $5 == "null.example" && $2 == 1' "$TMP/blocked.tally" | grep -q . \
    && pass || fail "live: blocked.awk reads Unbound's log-local-actions line ($(tail -n 3 "$TMP/unbound.out"))"
ubctl set_option log-local-actions: no >/dev/null
# Apps' own encrypted DNS: the listed names answer "no such domain", also
# with blocked names answering 0.0.0.0, and one a list blocks too still
# loads (Unbound warns of the duplicate) and stays blocked.
printf 'U null.example\nU dns.google\nU deep.chrome.cloudflare-dns.com\n' | lists_merge "$DATA/blocklist.conf" "$DATA/count" always_null
mkdir -p "$LISTS"
echo chrome.cloudflare-dns.com > "$ALLOW"; echo deep.chrome.cloudflare-dns.com > "$OWN_BLOCK"
render_live BLOCK_ANSWER=null; reload_unbound
assert_contains "live: a DoH server's name is no such domain" "status: NXDOMAIN" "$(q use-application-dns.net A)"
assert_contains "live: one under a listed name too" "status: NXDOMAIN" "$(q mozilla.cloudflare-dns.com A)"
assert_contains "live: a name a list blocks too stays blocked" "status: NXDOMAIN" "$(q dns.google A)"
[ -z "$SRC" ] || assert_eq "live: hotspot device: that name blocked, by the list" "0.0.0.0" "$(qh +short dns.google A)"
# Asked of the internet: an answer where there is one (CI), SERVFAIL where not.
answer="$(q chrome.cloudflare-dns.com A)"
case "$answer" in
    *"status: NXDOMAIN"*|*0.0.0.0*) fail "live: a name under a listed one that you allow: refused: $answer" ;;
    *"status: NOERROR"*|*"status: SERVFAIL"*) pass ;;
    *) fail "live: a name under a listed one that you allow: $answer" ;;
esac
assert_eq "live: one you block under that stays blocked" "0.0.0.0" "$(q +short x.deep.chrome.cloudflare-dns.com A)"
rm -f "$ALLOW" "$OWN_BLOCK"
[ -z "$CHECK" ] || assert_ok "live: unbound-checkconf with the DoH zones" "$CHECK" "$DATA/unbound.conf"
render_live; reload_unbound
assert_contains "logs to stderr (saved by the module)" "start of service" "$(cat "$TMP/unbound.out")"
others=""
for f in "$DATA"/var/* "$DATA"/var/.[!.]*; do
    [ -e "$f" ] || continue
    case "${f##*/}" in root.key|root.key.*) ;; *) others="$others ${f##*/}" ;; esac
done
assert_eq "var/ holds only root.key" "" "$others"

# reload_unbound waits until Unbound has loaded a new blocklist, and tells
# a blocklist it cannot load: "unbound-control reload" says "ok" first and
# Unbound exits afterwards. Last: that ends this Unbound.
. "$LIB_DIR/daemon.sh"
BIN="$TMP"                                  # the copied unbound-control
echo "$UNBOUND_PID" > "$RUN/unbound.pid"
printf 'U reloaded.example\n' | lists_merge "$DATA/blocklist.conf" "$DATA/count"
assert_ok "reload_unbound: a blocklist that loads" reload_unbound
assert_contains "reloaded blocklist served" "status: NXDOMAIN" "$(q reloaded.example A)"
# Big, so that Unbound is still reading it when the reload says "ok", as
# with a list too big for the phone; the error is at the very end.
LC_ALL=C awk 'BEGIN { print "server:"; for (i = 0; i < 200000; i++) printf "    local-zone: \"d%d.example.\" always_nxdomain\n", i
                      print "    local-zone: \"unloadable.example.\" no_such_type" }' > "$DATA/blocklist.conf"
reload_unbound >/dev/null 2>&1; status=$?
assert_eq "reload_unbound: a blocklist Unbound cannot load (1)" "1" "$status"
kill -0 "$UNBOUND_PID" 2>/dev/null && fail "Unbound still running after a failed load" || pass

# What Unbound said, when something failed (CI keeps nothing else).
[ "$FAILS" -eq 0 ] || { echo "--- unbound log (last 30 lines)"; tail -n 30 "$TMP/unbound.out" 2>/dev/null; } >&2
done_testing
