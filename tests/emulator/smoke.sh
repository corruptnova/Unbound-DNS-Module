#!/usr/bin/env bash
# Install the module zip on a running, rootable emulator (adb root) and check
# it end to end with real Android networking.
#
#   tests/emulator/smoke.sh dist/unbound-dns-*.zip
#
# Emulates KernelSU: busybox at /data/adb/ksu/bin/busybox, module in
# /data/adb/modules/unbound-dns, SELinux permissive like KernelSU's root
# domain. Needs a static x86_64 busybox on the host (BUSYBOX, default
# /bin/busybox from Ubuntu's busybox-static).
set -uo pipefail

ZIP="$1"
BUSYBOX="${BUSYBOX:-/bin/busybox}"
MOD=/data/adb/modules/unbound-dns
FAILS=0

# What only one section uses begins with letters for it: ln_ local names, ll_
# servers with a link-local address, hs_ the hotspot, lnp_ Android 17's local
# network protection, home_ a server at home, tab_ sign-in pages in the browser,
# cut_ Unbound cut off from DNS servers, nd_ the network's DNS servers, fc_ fail
# closed, ho_ the hot install.
say() { printf '\n== %s\n' "$*"; }
ok() { echo "ok   $*"; }
FAILED=""
bad() { echo "FAIL $*"; FAILS=$((FAILS + 1)); FAILED="$FAILED
  - $*"; }
sh_dev() { adb shell "$@" | tr -d '\r'; }
# has GREP-OPTIONS PATTERN: is it in what is piped in? All of that is read:
# "grep -q" stops at the first match, and what still writes to it then fails,
# and under pipefail the check with it. (Ubuntu 26.04's tr passes each piece
# on at once: any output that came in two pieces could do it.)
has() { grep "$@" | cat > /dev/null; }
# dev_prop NAME: a system property, read until the device answers. Just
# after boot a shell there can fail to start ("fork failed: Out of
# memory"), and an empty answer must not pick another ABI's binaries.
dev_prop() {
    local value="" tries=0
    while [ -z "$value" ] && [ "$tries" -lt 30 ]; do
        value="$(sh_dev getprop "$1")"; [ -n "$value" ] || sleep 1; tries=$((tries + 1))
    done
    printf '%s' "$value"
}
ctl() { sh_dev "/data/adb/ksu/bin/busybox sh $MOD/ctl.sh $*"; }

# wait_until SECONDS DESCRIPTION CMD...: records a failure but keeps going,
# so one run reports everything. Use `|| fatal` where nothing after can work.
wait_until() {
    local limit="$1" what="$2" start=$SECONDS; shift 2
    while [ $((SECONDS - start)) -lt "$limit" ]; do
        if "$@" >/dev/null 2>&1; then ok "$what"; return 0; fi
        sleep 1
    done
    bad "$what (after ${limit}s)"; return 1
}
# wait_quietly SECONDS CMD...: like wait_until, but a timeout is not a failure.
wait_quietly() {
    local limit="$1" start=$SECONDS; shift
    while [ $((SECONDS - start)) -lt "$limit" ]; do
        "$@" >/dev/null 2>&1 && return 0
        sleep 1
    done
    return 1
}
fatal() { dump_logs; echo "emulator smoke test: stopping, nothing after this can pass"; exit 1; }

net_diag() {
    say "network diagnostics"
    sh_dev "ping -c 1 -W 2 www.google.com 2>&1; echo exit=\$?" || true
    sh_dev "getprop | grep -iE 'dns|net\\.' | head -20" || true
    sh_dev "ip addr; ip route; ip rule" || true
    sh_dev "dumpsys connectivity | grep -iE 'NetworkAgentInfo|DnsAddresses|Dns ' | head -20" || true
    sh_dev "settings get global private_dns_mode" || true
}

# ping is only used to resolve a name the way apps do (getaddrinfo via netd).
# The emulator cannot ping out, so ping always "fails"; "; true" keeps that
# exit status from failing the pipeline under pipefail.
# ping prints the canonical name, e.g. "PING dyna.wikimedia.org (1.2.3.4)"
# for www.wikipedia.org, so accept any name followed by an address.
resolves() { sh_dev "ping -c 1 -W 2 $1 2>&1; true" | has -E '^PING [^ ]+ \([0-9a-fA-F.:]+\)'; }
unresolvable() { sh_dev "ping -c 1 -W 2 $1 2>&1; true" | has -iE "unknown host|no address|name or service"; }
# The phone's busybox, and a copy that others than root can run (its name must
# begin with "busybox").
hs_bb=/data/adb/ksu/bin/busybox
any_bb=/data/local/tmp/busybox

# A question over TCP, which no nslookup on the phone can: it is sent as it
# is, and the answer read for its result (3: no such name). nc has a time limit
# of its own: where the answer never comes, it would go on for minutes.
# tcp_gets blocked|answered SERVER PORT NAME [phone]: by the hotspot's device,
# or by the phone itself.
push_dnstcp() {
    sh_dev "cat > /data/local/tmp/dnstcp <<'X'
{ $hs_bb printf \"\$3\"; sleep 2; } | $hs_bb timeout 7 $hs_bb nc -w 5 \$1 \$2 | $hs_bb xxd -p | tr -d '\\n'
X"
}
tcp_query() {
    local IFS=. l name=""
    for l in $1; do name+="$(printf '\\%03o' "${#l}")$l"; done
    printf '\\000\\%03o\\022\\064\\001\\000\\000\\001\\000\\000\\000\\000\\000\\000%s\\000\\000\\001\\000\\001' $((${#1} + 18)) "$name"
}
tcp_ask() {
    local cmd
    cmd="$hs_bb timeout 8 $hs_bb sh /data/local/tmp/dnstcp $1 $2 '$(tcp_query "$3")'"
    if [ "${4:-}" = phone ]; then sh_dev "$cmd"; else hs_in "$cmd"; fi
}
hs_out=""
tcp_gets() {
    hs_out="$(tcp_ask "$2" "$3" "$4" "${5:-}")"
    case "$1/${hs_out:11:1}/${hs_out:16:4}" in blocked/3/*) ;; answered/0/0000 | answered/0/) return 1 ;; answered/0/*) ;; *) return 1 ;; esac
}

# Android 17's packet filter lets only those onto a local network that hold a
# permission, and has exceptions: this user may reach this address. All of it is
# in tables: the networks, who holds the permission, and the exceptions. Android
# 16 can have the same tables, but keeps no user below 10000 off.
lnp_on() { [ "$api" -ge 37 ]; }
lnp_dir=/sys/fs/bpf/netd_shared
lnp_has() { [ "$(sh_dev "ls $lnp_dir/map_netd_$1_map 2>/dev/null")" = "$lnp_dir/map_netd_$1_map" ]; }
lnp_diag() {
    sh_dev "ls -lZ $lnp_dir | grep -E 'local_net|permission|migration'; ls -l /system/bin/bpftool
        for m in permission_propagation_enabled uid_migration_enabled; do bpftool map dump pinned $lnp_dir/map_netd_\${m}_map; done
        bpftool map show pinned $lnp_dir/map_netd_uid_permission_chunk_map
        for c in 0 1 2; do echo \"block \$c\"; bpftool map lookup pinned $lnp_dir/map_netd_uid_permission_chunk_map key hex 0\$c 00 00 00; done
        ip addr show wlan0; bpftool map dump pinned $lnp_dir/map_netd_local_net_access_map | tr -d ' \n'" 2>&1 | cut -c1-6000 | sed 's/^/     /'
    echo "     exceptions: $(lnp_open)"
    ctl diag | grep 'local networks' | sed 's/^/     /'
}

# The tables read, and one written, by this test itself (tests/stubs/bpftable.c).
lnp_table=$lnp_dir/map_netd_uid_permission_chunk_map
lnp_tool=/data/local/tmp/bpftable
push_bpftable() {
    local dir; dir="$(mktemp -d)"
    cc -O2 -static -o "$dir/bpftable" "$(dirname "$0")/../stubs/bpftable.c" && adb push "$dir/bpftable" $lnp_tool >/dev/null \
        || bad "bpftable, for the test itself: not built or not sent"
    sh_dev "chmod 0755 $lnp_tool"; rm -rf "$dir"
}
# lnp_open: the exceptions there are, "UID INTERFACE ADDRESS|all VALUE" each.
lnp_open() { sh_dev "$lnp_tool hosts $lnp_dir/map_netd_local_net_uid_host_allowlist_map 2>&1"; }
# leaves_alone WHEN: before Android 17 the module does and says nothing about all
# that, whatever tables there are.
leaves_alone() {
    local open=""
    echo "     tables for it here: $(sh_dev "ls $lnp_dir" | grep -E 'local_net|permission' | tr '\n' ' ')"
    ! lnp_has local_net_uid_host_allowlist || open="$(lnp_open)"
    [ -z "$open" ] && ok "$1: no exception, as this Android needs none" || bad "$1: exceptions on this Android: $open"
    ctl diag | has -F "Unbound on local networks: this Android keeps nobody off them" && ok "$1: the diagnostics say so" \
        || bad "$1: diagnostics: $(ctl diag | grep 'local networks')"
    open="$(sh_dev "grep 'local networks:' /data/adb/unbound/log/module.log")"
    [ -z "$open" ] && ok "$1: nothing of it in the log" || bad "$1: in the log: $open"
}
# kept_off UID ADDRESS: Android's filter keeps UID from it.
kept_off() {
    ln_out="$(sh_dev "su $1 ping -c 1 -W 2 $2 2>&1")"
    case "$ln_out" in *"not permitted"*) ;; *) return 1 ;; esac
}
# Who holds the permission: Unbound's user, 3003, is in block 2, of users Android
# gives nothing: it has no such block itself. Prints "none", or what is there
# ("BLOCK WORD VALUE").
lnp_block2() {
    local list; list="$(sh_dev "$lnp_tool list $lnp_table 2>&1")"
    case "$list" in "0 "*) ;; *) echo "not read: $list"; return ;; esac
    printf '%s\n' "$list" | awk '$1 == 2 { print; found = 1 } END { if (!found) print "none" }'
}

# throwaway_app DIR: DIR/app.apk, an app with nothing in it, made with the
# Android tools that this computer has for the emulator.
throwaway_app() {
    local tools platform sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
    tools="$(find "$sdk/build-tools" -name aapt2 | sort -V | tail -n 1)"; tools="${tools%/*}"
    platform="$(find "$sdk/platforms" -name android.jar | sort -V | tail -n 1)"
    cat > "$1/AndroidManifest.xml" <<'X'
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="example.unbound.throwaway" android:versionCode="1" android:versionName="1">
  <uses-sdk android:minSdkVersion="26" android:targetSdkVersion="34" />
  <uses-permission android:name="android.permission.INTERNET" />
  <application android:hasCode="false" />
</manifest>
X
    "$tools/aapt2" link --manifest "$1/AndroidManifest.xml" -I "$platform" -o "$1/plain.apk" \
        && "$tools/zipalign" -f 4 "$1/plain.apk" "$1/app.apk" \
        && keytool -genkeypair -keystore "$1/key" -storepass throwaway -alias app -dname CN=test -keyalg RSA -keysize 2048 2>/dev/null \
        && "$tools/apksigner" sign --ks "$1/key" --ks-pass pass:throwaway "$1/app.apk"
}
app_dir=""
app_in() {
    if [ -z "$app_dir" ]; then
        app_dir="$(mktemp -d)"; app_out="$(throwaway_app "$app_dir" 2>&1)" || return 1
    fi
    app_out="$(timeout 120 adb install -r "$app_dir/app.apk" 2>&1)"
}
app_gone() { app_out="$(timeout 60 adb uninstall example.unbound.throwaway 2>&1 | tr '\n' ' ')"; }
server_pid() { sh_dev pidof system_server; }
# What brought Android's system process down since the last "logcat -c".
server_trace() { sh_dev "logcat -b crash -d" | grep -a -A 24 'FATAL EXCEPTION IN SYSTEM PROCESS' | cut -c1-220; }
server_up() { [ "$(sh_dev "pm path android 2>/dev/null" | head -n 1 | cut -c1-8)" = package: ]; }
# server_back PID: Android runs again, with another system process than PID.
server_back() {
    local now; now="$(server_pid)"
    [ -n "$now" ] && [ "$now" != "$1" ] && server_up
}
# app_removed WHEN: an app is installed and removed, and Android's system
# process lives through it. On Android 17 it walks the table of permissions
# then, and dies of a block that it did not make itself (shown at the very end).
app_removed() {
    local server trace
    sh_dev "logcat -b crash -c"; server="$(server_pid)"
    app_in || { bad "$1: the test's own app: $app_out"; return; }
    app_gone; sleep 20                  # it happens a moment later
    trace="$(server_trace)"
    if [ "$(server_pid)" = "$server" ] && [ -z "$trace" ]; then
        case "$app_out" in
            *Success*) ok "$1: an app removed, and Android's system process (pid $server) lives on" ;;
            *) bad "$1: the test's own app was not removed: $app_out" ;;
        esac
        return
    fi
    bad "$1: Android's system process crashed as an app was removed (pid $server, now $(server_pid))"
    printf '%s\n' "$trace" | sed 's/^/     /'
    ! lnp_has uid_permission_chunk || echo "     block 2 of its table of permissions now: $(lnp_block2)"
    wait_quietly 180 server_up; sleep 20; sh_dev "svc wifi enable" || true
}

# A server at home is this computer: the emulated phone's Wi-Fi has it at
# 10.0.2.2, beside the DNS server that this Wi-Fi announces (10.0.2.3).
home=10.0.2.2
# home_dns_for ZONE...: Unbound asks the DNS server there (home_dns.py) about
# these, as custom.conf says.
home_dns_for() {
    local zone conf='server:
    domain-insecure: "at-home.example"'
    for zone in "$@"; do conf+="
forward-zone:
    name: \"$zone\"
    forward-addr: $home@15353"; done
    out="$(ctl custom-set "$(printf '%s\n' "$conf" | base64 | tr -d '\n')")"
    case "$out" in *'"applied":true'*) ;; *) bad "custom.conf with a DNS server at home for $*: $out" ;; esac
}
home_answers() { tcp_gets answered 127.0.0.1 5335 "r$RANDOM$RANDOM.at-home.example" phone; }
# Is it set up (dns_at_home)? Not where the emulator did not get on its Wi-Fi.
home_set() { [ -n "${home_dns_pid:-}" ]; }
# A name that only the internet's servers know about: did that server pass it on?
home_gets_all() {
    local name="r$RANDOM$RANDOM.wikipedia.org"
    hs_out="$(tcp_ask 127.0.0.1 5335 "$name" phone)"
    case "${hs_out:11:1}" in 0 | 3) grep -qx "$name" "$home_asked" ;; *) return 1 ;; esac
}
# The exceptions there are: for Unbound's user and that server on the Wi-Fi, and
# no other; or none. The emulator's mobile data, eth0, has the same addresses as
# its Wi-Fi: Android keeps users off them there, too, and there is one more.
home_open() {
    lnp_open | awk -v home="$home" '$1 " " $3 " " $4 != "3003 " home " 1" { other = 1 } $2 == "wlan0" { found = 1 }
        END { exit !found || other }'
}
home_closed() { [ -z "$(lnp_open)" ]; }
home_off_wifi() { lnp_open | awk -v mobile="3003 eth0 $home 1" '$0 != mobile { found = 1 } END { exit found }'; }
# home_exceptions WHEN: on Android 17, they are as they should be, or are soon:
# that server may answer over mobile data before the Wi-Fi is there.
home_exceptions() {
    lnp_on || return 0
    wait_until 60 "$1: an exception for Unbound's user and that server alone" home_open || echo "     there are: $(lnp_open)"
    [ "$(lnp_block2)" = none ] && ok "$1: nothing of the module's in Android's table of permissions" \
        || bad "$1: Android's table of permissions has an entry it did not make: $(lnp_block2)"
}

# dns_at_home: a DNS server at home answers Unbound; on Android 17 by an
# exception for its user and that server. It stays in custom.conf for the rest of
# this test.
dns_at_home() {
    local server dump
    home_asked="$(mktemp)"
    python3 "$(dirname "$0")/home_dns.py" 15353 "$home_asked" & home_dns_pid=$!
    trap 'kill "$home_dns_pid" 2>/dev/null' EXIT
    wait_until 20 "the test's own DNS server answers the phone" tcp_gets answered $home 15353 x.at-home.example phone \
        || { echo "     answer: $hs_out"; return; }
    home_dns_for at-home.example
    wait_until 20 "a DNS server at home answers Unbound" home_answers || { echo "     answer: $hs_out"; lnp_diag; }
    if ! lnp_on; then leaves_alone "a DNS server at home"; return; fi
    home_exceptions "a DNS server at home"
    kept_off 9999 $home && ok "another user is kept off it as ever" || bad "another user, to $home: $ln_out"
    kept_off 3003 10.0.2.9 && ok "and Unbound's off others there" || bad "Unbound's user, to 10.0.2.9: $ln_out"
    home_logged() { [ "$(sh_dev "grep -cE 'local networks: Unbound may reach ($home on eth0, )?$home on wlan0[, ]' /data/adb/unbound/log/module.log")" = 1 ]; }
    wait_until 10 "the log says so, once" home_logged || sh_dev "grep 'local networks' /data/adb/unbound/log/module.log"
    ctl diag | has -E "^Unbound on local networks: may reach ($home on eth0, )?$home on wlan0(, $home on eth0)?\$" \
        && ok "and the diagnostics" || bad "diagnostics: $(ctl diag | grep 'local networks')"
    # Android reads the table itself for a bug report. It gets what an entry
    # says from a copy of its own, which has none of ours, and says that.
    server="$(server_pid)"
    dump="$(sh_dev "dumpsys connectivity trafficcontroller" | grep -A 3 sLocalNetUidHostAllowlistMap)"
    case "$dump" in *"$home"*true* | *"deleted while dumping"*) ok "Android's own dump goes over it" ;; *) bad "Android's own dump: $dump" ;; esac
    [ "$(server_pid)" = "$server" ] && ok "and its system process lives on" || bad "Android's system process died of reading it"
}

# lists_at_home: a blocklist on a server at home, with a certificate of its own.
lists_at_home() {
    local dir server id out ca=/data/local/tmp/home-ca.pem at=https://$home:18443
    dir="$(mktemp -d)"
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 -subj /CN=home \
        -addext subjectAltName=IP:$home -keyout "$dir/key.pem" -out "$dir/cert.pem" 2>/dev/null
    cat > "$dir/server.py" <<'X'
import http.server, ssl, sys
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_GET(self):
        body = b'0.0.0.0 list-at-home.example\n'
        self.send_response(200)
        # Python ends a TLS connection without saying so: without the length,
        # curl takes the answer for one cut short.
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)
server = http.server.ThreadingHTTPServer(('127.0.0.1', 18443), Handler)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(sys.argv[1] + '/cert.pem', sys.argv[1] + '/key.pem')
server.socket = context.wrap_socket(server.socket, server_side=True)
server.serve_forever()
X
    python3 "$dir/server.py" "$dir" & server=$!
    adb push "$dir/cert.pem" "$ca" >/dev/null; sh_dev "chmod 0644 $ca"
    gets_list() { [ "$(sh_dev "$1 $MOD/bin/curl -q -sS --cacert /proc/self/fd/3 --connect-timeout 5 $at/list 3< $ca")" = "0.0.0.0 list-at-home.example" ]; }
    update_home() { sh_dev "UNBOUND_CA_BUNDLE=$ca $hs_bb sh $MOD/ctl.sh update-lists --force >/dev/null 2>&1; echo rc=\$?"; }
    if wait_until 20 "the test's own list server answers the phone" gets_list ""; then
        # Android 17 keeps downloads' own user off it but for the download.
        off_limits() {
            lnp_on || return 0
            if gets_list "$MOD/bin/dropexec run 9999 9999 3003"; then bad "$1: downloads' own user may go there"
            else ok "$1: Android keeps downloads' own user off that server"; fi
        }
        off_limits "before the download"
        id="$(ctl list-add $at/list home)"
        out="$(update_home)"
        [ "$out" = rc=0 ] && ok "a blocklist from a server at home" || bad "a blocklist from a server at home: $out: $(ctl lists)"
        sh_dev "cat /data/adb/unbound/blocklist.conf" | has -F '"list-at-home.example."' && ok "and it is applied" || bad "that list is not applied"
        off_limits "after the download"
        home_exceptions "after the download"
        ctl list-remove "$id" >/dev/null
    fi
    kill "$server" 2>/dev/null; wait "$server" 2>/dev/null
    sh_dev "rm -f $ca"; rm -rf "$dir"
}

# why_unresolved NAME: what Unbound knows of NAME: the servers it would ask and
# how they answered so far, what it is working on, and its counters.
why_unresolved() {
    sh_dev "ping -c 1 -W 2 $1 2>&1
        for c in 'lookup $1' dump_requestlist stats_noreset; do
            echo \"--- unbound-control \$c\"; $MOD/bin/unbound-control -c /data/adb/unbound/control.conf \$c 2>&1
        done" | grep -vE '^(histogram|thread[0-9]+|time|mem|num\.query\.(type|class|opcode|flags|edns)|key|msg|rrset|infra)\.' || true
}
# A function, as wait_until cannot run `ctl` inside `sh -c`.
blocked_has() { ctl blocked | has "\"name\":\"$1\""; }
status_has() { ctl status | has "$1"; }
nothing_reported() { status_has '"network_dns":""' && status_has '"health_error":""'; }
redirect_active() { sh_dev "iptables -w -t nat -C OUTPUT -j UNBOUND_DNS && echo yes" | has yes; }
redirect_inactive() { ! redirect_active; }
# What the root manager's module list shows: the supervisor puts the status
# in front of module.prop's description.
prop_desc() { sh_dev "sed -n 's/^description=//p' $MOD/module.prop"; }
desc_has() { prop_desc | has -F -- "$1"; }
desc_plain() { prop_desc | has '^Private, DNSSEC-validating'; }

dump_logs() {
    say "logs"
    ctl status || true
    sh_dev "cat /data/adb/unbound/log/module.log; echo ---; tail -n 60 /data/adb/unbound/log/unbound.log; echo ---; ls -la /data/adb/unbound/var" || true
    sh_dev "iptables -w -t nat -S; ip6tables -w -t nat -S" || true
}

say "prepare device"
adb wait-for-device
adb root >/dev/null; sleep 3; adb wait-for-device
until [ "$(sh_dev getprop sys.boot_completed)" = 1 ]; do sleep 2; done
sh_dev setenforce 0
sh_dev "settings put global private_dns_mode opportunistic"
sh_dev "mkdir -p /data/adb/ksu/bin /data/adb/modules"
adb push "$BUSYBOX" /data/adb/ksu/bin/busybox >/dev/null
sh_dev "chmod 0755 /data/adb/ksu/bin/busybox; cp /data/adb/ksu/bin/busybox $any_bb; chmod 0755 $any_bb"
push_dnstcp
push_bpftable
echo "     Android $(dev_prop ro.build.version.release), SDK $(sh_dev "getprop ro.build.version.sdk; getprop ro.build.version.sdk_full" | tr '\n' ' '), kernel $(sh_dev uname -r)"

say "install like the KernelSU installer"
work="$(mktemp -d)"
unzip -q "$ZIP" -d "$work/unbound-dns"
sh_dev "rm -rf $MOD"
adb push "$work/unbound-dns" /data/adb/modules/ >/dev/null
abi="$(dev_prop ro.product.cpu.abi)"
case "$abi" in
    x86_64) arch=x64 ;; arm64-v8a) arch=arm64 ;; armeabi-v7a) arch=arm ;;
    *) bad "the emulator's CPU ABI is known (got '$abi')"; fatal ;;
esac
api="$(dev_prop ro.build.version.sdk)"
[ -n "$api" ] || { bad "the emulator's Android version is known"; fatal; }
sh_dev "cd $MOD && ARCH=$arch API=$api MODPATH=$MOD ASH_STANDALONE=1 /data/adb/ksu/bin/busybox sh -c '
    ui_print() { echo \"\$1\"; }
    abort() { echo \"\$1\"; exit 1; }
    set_perm() { chown \$2:\$3 \"\$1\"; chmod \$4 \"\$1\"; }
    set_perm_recursive() { find \"\$1\" -type d -exec chmod \$4 {} +; find \"\$1\" -type f -exec chmod \$5 {} +; }
    . ./customize.sh'"
sh_dev "test -x $MOD/bin/unbound" && ok "binaries for $abi installed" || bad "binaries installed"

say "baseline: emulator DNS works before the module starts"
wait_until 120 "resolves www.google.com without the module" resolves www.google.com || net_diag

# "Sign in to network" in the browser, as if Google had turned it on. (Play
# services put their own values back after a minute or so.)
tab_flag="captive_portal_login captive_portal_custom_tabs"
sh_dev "device_config put $tab_flag 1" >/dev/null
tab_is() { tab_now="$(sh_dev "device_config get $tab_flag" | tail -n 1)"; [ "$tab_now" = "$1" ]; }
tab_is 1 && ok "sign-in pages may open in the browser" || bad "the flag for sign-in pages: $tab_now"
echo "note: with custom tabs here: $(sh_dev "cmd package query-services --brief -a android.support.customtabs.action.CustomTabsService" | grep / | tr -d ' ' | tr '\n' ' ')"

say "start (service.sh)"
sh_dev "ASH_STANDALONE=1 /data/adb/ksu/bin/busybox sh $MOD/service.sh"
wait_until 90 "unbound running" status_has '"running":true' || fatal
wait_until 20 "redirect active" redirect_active
wait_until 20 "private dns switched off" sh -c "[ \"\$(adb shell settings get global private_dns_mode | tr -d '\r')\" = off ]"
# Android has "override" since 15.
tab_on=1; [ "$api" -lt 35 ] || tab_on=-1
wait_until 20 "sign-in pages: Android's flag is $tab_on" tab_is "$tab_on" || sh_dev "device_config list_local_overrides"
wait_until 20 "module list shows the status" desc_has "[Running · Recursive (on this phone) · "
desc_has "] Private, DNSSEC-validating" && ok "the description follows the status" || bad "description: $(prop_desc)"
[ "$(sh_dev "grep -c -e '^id=unbound-dns\$' -e '^versionCode=[0-9]*\$' -e '^updateJson=https://' $MOD/module.prop")" = 3 ] \
    && ok "module.prop keeps id, versionCode and updateJson" || bad "module.prop: $(sh_dev "cat $MOD/module.prop")"

# TEMPORARY: facts for the listener design; all the rest is left out.
adb push "$(dirname "$0")/facts.sh" /data/local/tmp/facts.sh >/dev/null
facts() { sh_dev "sh /data/local/tmp/facts.sh $1 2>&1" | sed 's/^/     /'; }
eval "$(sed -n '/^android_wifi() {/,/^}/p' "$0")"
wait_quietly 60 android_wifi || echo "note: not on Wi-Fi"
for part in idle wifi settings audit servfail; do say "facts: $part"; facts $part; done
say "facts: apps"
facts apps
for turn in 1 2; do
    sh_dev "date +%H:%M:%S.%N" | cut -c1-12 | sed 's/$/ an app is being installed/; s/^/     /'; app_in; sleep 3
    sh_dev "date +%H:%M:%S.%N" | cut -c1-12 | sed 's/$/ and removed/; s/^/     /'; app_gone; sleep 12
done
facts apps-end
exit 0

say "privileges"
pid="$(ctl status | sed -n 's/.*"pid":\([0-9]*\).*/\1/p')"
[ -n "$pid" ] && [ "$pid" != 0 ] || fatal
uid="$(sh_dev "grep ^Uid: /proc/$pid/status" | awk '{print $2}')"
[ "$uid" = 3003 ] && ok "unbound runs as uid 3003" || bad "unbound uid is $uid"
root="$(sh_dev "readlink /proc/$pid/root")"
[ "$root" = /data/adb/unbound ] && ok "unbound is chrooted" || bad "unbound root is $root"
# The Unbound user can write only var/, and nothing there but root.key.
in_var="$(sh_dev "ls -A /data/adb/unbound/var" | grep -v '^root\.key\.')"
[ "$in_var" = root.key ] && ok "var/ holds only root.key" || bad "var/ holds: $in_var"
sh_dev "[ -S /data/adb/unbound/run/unbound.sock ] && echo yes" | has yes \
    && ok "control socket in the root-only run/ folder" || bad "no control socket in run/"
sh_dev "grep -q 'start of service' /data/adb/unbound/log/unbound.log && echo yes" | has yes \
    && ok "Unbound's log saved in log/" || bad "Unbound's log missing from log/"

say "resolution goes through Unbound"
queries_before="$(ctl status | sed -n 's/.*"queries":\([0-9]*\).*/\1/p')"
wait_until 30 "apps resolve www.wikipedia.org through the redirect" resolves www.wikipedia.org
echo "     lookup: $(sh_dev "ping -c 1 -W 2 www.wikipedia.org 2>&1; true" | head -n 1)"
queries_after="$(ctl status | sed -n 's/.*"queries":\([0-9]*\).*/\1/p')"
[ "$queries_after" -gt "$queries_before" ] && ok "Unbound counted the queries ($queries_before -> $queries_after)" || bad "query count did not grow ($queries_before -> $queries_after)"
ctl status | has '"ipv6":"ok"' && ok "IPv6 DNS redirected" || echo "note: IPv6 NAT not available on this image"

say "apps' own encrypted DNS (on by default): known DNS-over-HTTPS servers do not exist"
wait_until 20 "dns.google answers no such domain" unresolvable dns.google
wait_until 20 "cloudflare-dns.com answers no such domain" unresolvable cloudflare-dns.com
wait_until 20 "a name next to them still resolves (www.cloudflare.com)" resolves www.cloudflare.com

say "DNS cache"
answers() { ctl status | sed -n 's/.*"cache_answers":\([0-9]*\).*/\1/p'; }
before="$(answers)"
[ "${before:-0}" -gt 0 ] && ok "cache holds answers ($before)" || bad "no cached answers: $(ctl status)"
out="$(ctl cache-clear)"
echo "$out" | has '"ok":true' && ok "cache cleared" || bad "cache-clear: $out"
after="$(answers)"
[ "${after:-0}" -lt "${before:-0}" ] && ok "fewer cached answers after clearing ($after)" || bad "cache after clearing: $after (was $before)"
wait_until 30 "resolves after clearing the cache" resolves www.wikipedia.org

say "NAT64 discovery bypass (ipv4only.arpa goes to the network's DNS64)"
if ctl status | has '"nat64_bypass_v4":"ok"'; then
    ok "bypass rule installed on this kernel"
    nat64_count() { sh_dev "iptables -w -t nat -L UNBOUND_DNS -v -n -x" | awk '/STRING|ipv4only/ { print $1; exit }'; }
    c0="$(nat64_count)"
    sh_dev "ping -c 1 -W 2 ipv4only.arpa >/dev/null 2>&1; true"
    c1="$(nat64_count)"
    [ "${c1:-0}" -gt "${c0:-0}" ] && ok "ipv4only.arpa lookups bypass Unbound ($c0 -> $c1 packets)" \
        || bad "ipv4only.arpa lookups did not hit the bypass ($c0 -> $c1)"
    # The same bytes anywhere else in a query must not skip Unbound.
    sh_dev "ping -c 1 -W 2 x.ipv4only.arpa >/dev/null 2>&1; true"
    c2="$(nat64_count)"
    [ "${c2:-0}" = "${c1:-0}" ] && ok "a longer name ending in ipv4only.arpa goes to Unbound" \
        || bad "x.ipv4only.arpa hit the bypass ($c1 -> $c2)"
else
    bad "bypass rule not installed: $(ctl status | grep -o '"nat64_bypass_v4":"[a-z]*"')"
fi

say "lookups from a real app's uid (apps, not root, are what users run)"
# Run curl as an installed app's uid: getaddrinfo then goes through netd
# exactly as for that app (permission checks, socket owned by the app uid).
# pm lists every package whose name contains this one, so match it whole.
app_uid="$(sh_dev "pm list packages -U com.google.android.gms" | sed -n 's/^package:com\.google\.android\.gms uid:\([0-9]*\).*/\1/p' | head -n 1)"
sh_dev "cp $MOD/bin/curl /data/local/tmp/ubcurl && chmod 0755 /data/local/tmp/ubcurl"
# uid_lookup UID NAME: does NAME resolve for the app with that uid?
uid_lookup() {
    # curl exit 6 = could not resolve; anything else means the name resolved.
    rc="$(sh_dev "su $1 /data/local/tmp/ubcurl -sS -m 10 -o /dev/null http://$2/ 2>&1; echo rc=\$?" | sed -n 's/^rc=//p')"
    echo "     app uid $1 lookup $2: curl exit $rc"
    [ -n "$rc" ] && [ "$rc" != 6 ]
}
if [ -n "$app_uid" ]; then
    app_lookup() { uid_lookup "$app_uid" "$1"; }
    q0="$(ctl status | sed -n 's/.*"queries":\([0-9]*\).*/\1/p')"
    wait_until 30 "app resolves www.example.com through Unbound" app_lookup www.example.com
    wait_until 30 "app resolves a CNAME (www.wikipedia.org)" app_lookup www.wikipedia.org
    q1="$(ctl status | sed -n 's/.*"queries":\([0-9]*\).*/\1/p')"
    [ "$queries_after" -gt "$queries_before" ] && ok "Unbound counted the app's queries ($queries_before -> $queries_after)" || bad "app queries did not reach Unbound ($queries_before -> $queries_after)"
else
    bad "no app uid found to test with"
fi
say "diagnostics while running"
ctl diag

say "local names follow Wi-Fi (the supervisor applies it on its next pass)"
# The emulator's default network is Wi-Fi (wlan0). Whatever happens here,
# Wi-Fi is turned back on at the end: later stages need the network.
ln_line() { ctl diag | grep '^local names:'; }
ln_asking() { ln_line | has '^local names: asking [^ ]'; }
ln_off() { ln_line | has '^local names: off ('; }
# android_wifi: Android itself (not the module) says the default network
# is Wi-Fi: the "Active default network" and that network's transports.
android_wifi() {
    local connectivity network
    connectivity="$(sh_dev "dumpsys connectivity")"
    network="$(printf '%s\n' "$connectivity" | sed -n 's/^[[:space:]]*Active default network:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n 1)"
    [ -n "$network" ] || return 1
    case "$(printf '%s\n' "$connectivity" | grep -F "NetworkAgentInfo{network{$network}")" in
        *"Transports: WIFI"*) return 0 ;;
    esac
    return 1
}
# asks_again [WHEN]: Wi-Fi was turned on again, and the module asks its server
# again. If it does not: whether Android itself uses that Wi-Fi yet.
asks_again() {
    wait_until 60 "local names: asking again once Wi-Fi is back${1:+ ($1)}" ln_asking && return 0
    if android_wifi; then echo "     Android itself is back on Wi-Fi"; else echo "     Android itself is not back on Wi-Fi"; fi
}
# android_mobile: Android itself says mobile data is connected.
android_mobile() {
    case "$(sh_dev "dumpsys connectivity" | grep -o 'ni{MOBILE[^}]*}')" in *" CONNECTED "*) return 0 ;; esac
    return 1
}
# need_mobile: with Wi-Fi off, mobile data is the only network left. A few
# boots come up without it, eth0 never up: then no lookup can work, whatever
# the module does. Airplane mode on and off restarts the emulated modem; if
# that does not help either, the failure says so.
need_mobile() {
    wait_quietly 30 android_mobile && return 0
    echo "note: this emulator came up without mobile data; restarting its modem"
    sh_dev "svc data enable; cmd connectivity airplane-mode enable; sleep 5; cmd connectivity airplane-mode disable; svc wifi enable" || true
    if wait_until 60 "the emulator has mobile data, after a restart of its modem" android_mobile; then
        wait_until 60 "local names: asking the Wi-Fi's DNS server again" ln_asking
        return 0
    fi
    sh_dev "ip addr show eth0; settings get global mobile_data; getprop | grep -iE 'gsm|ril\.'; dumpsys telephony.registry | grep -E 'mServiceState|mDataConnectionState' | cut -c1-300; logcat -d -b radio | tail -n 40" || true
    return 1
}
# Some boots come up on the emulated mobile network with Wi-Fi not yet
# connected, or with one that Android found no internet on; that is the runner,
# not the module. Turn Wi-Fi on and give it a minute, then off and on, and
# another. Still not on Wi-Fi by Android's own account then: skip this stage
# with a note. Android on Wi-Fi but the module not asking its server (also
# when the module calls it mobile data): a failure.
on_wifi() { wait_quietly 60 ln_asking || android_wifi; }
sh_dev "svc wifi enable" || true
if ! on_wifi; then
    echo "note: Android's default network is mobile data, not Wi-Fi; turning Wi-Fi off and on"
    net_diag
    sh_dev "svc wifi disable; sleep 5; svc wifi enable" || true
fi
if ! on_wifi; then
    echo "note: it stayed mobile data; skipped the local names checks, and all with a DNS server at home"
    ln_line
    net_diag
elif wait_until 60 "local names: asking the Wi-Fi's DNS server" ln_asking; then
    ln_line
    # Really asked, and by Unbound's user.
    ln_srv="$(ln_line | sed -n 's/^local names: asking \([0-9.]*\).*/\1/p')"
    user_reaches() {
        ln_out="$(sh_dev "su 3003 $any_bb timeout 8 $any_bb nslookup www.google.com $ln_srv 2>&1")"
        case "$ln_out" in *Name:*www.google.com*) ;; *) return 1 ;; esac
    }
    wait_until 20 "Unbound's user reaches the network's own DNS server ($ln_srv)" user_reaches || { echo "     lookup: $ln_out"; lnp_diag; }
    # Android 17 opens a network's own DNS servers to everyone, but nothing
    # else there.
    if lnp_on; then
        lnp_has local_net_access || bad "Android's list of local networks not found"
        wait_until 20 "Android keeps Unbound's user off others on that network ($home)" kept_off 3003 $home || { echo "     ping: $ln_out"; lnp_diag; }
        home_closed && ok "no exception while Unbound has no server there" || bad "exceptions: $(lnp_open)"
    fi
    dns_at_home
    lists_at_home
    wait_until 20 "a local name: that server is asked, and has none" tcp_gets blocked 127.0.0.1 5335 "r$RANDOM.lan" phone \
        || echo "     answer: $hs_out"
    mobile=1; need_mobile || mobile=0
    sh_dev "svc wifi disable"
    wait_until 60 "local names: off once Wi-Fi is off" ln_off
    ln_line
    status_has '"running":true' && ok "Unbound still running with Wi-Fi off" || bad "Unbound not running with Wi-Fi off: $(ctl status)"
    [ "$mobile" = 0 ] || wait_until 30 "ordinary lookups still resolve with Wi-Fi off" resolves www.google.com
    ! lnp_on || wait_until 20 "no exception on that Wi-Fi once it is off" home_off_wifi || lnp_diag
    sh_dev "svc wifi enable"
    asks_again
    ln_line
    home_since=$SECONDS
    wait_until 40 "the DNS server at home answers again, too" home_answers || { echo "     answer: $hs_out"; lnp_diag; }
    echo "     $((SECONDS - home_since)) s after that"
    home_exceptions "Wi-Fi back"
    wait_until 60 "ordinary lookups resolve with Wi-Fi back" resolves www.google.com
    home_dns_for .
    wait_until 40 "a DNS server at home for all lookups" home_gets_all || { echo "     answer: $hs_out; it was asked:"; tail -n 5 "$home_asked"; ctl status; }
    wait_until 20 "and apps resolve" resolves www.apache.org
    home_dns_for at-home.example
else
    echo "the emulator is not on Wi-Fi, or local names do not follow it:"
    ln_line
    net_diag
fi
sh_dev "svc wifi enable" || true

say "DNS servers with a link-local IPv6 address: ::1 from an interface"
# Without IPv6 NAT (this emulator) no lookup is redirected to ::1; what the
# redirect relies on is checked by itself (lookups: test_apps_kernel.sh).
ll_if="$(sh_dev "cat /proc/net/if_inet6" | awk '$4 == "20" && $6 ~ /^(wlan|eth)/ { print $6; exit }')"
ll_way() { sh_dev "ip -6 route get ::1 oif $ll_if 2>&1" | head -n 1; }
if [ -n "$ll_if" ]; then
    echo "     $ll_if, as Android has it: $(ll_way)"
    out="$(sh_dev "$MOD/bin/approute linklocal on 2>&1; echo rc=\$?")"
    [ "$out" = "rc=0" ] && ok "approute linklocal on" || bad "approute linklocal on: $out"
    case "$(ll_way)" in "local ::1 "*) ok "::1 is the phone itself from $ll_if" ;; *) bad "::1 from $ll_if: $(ll_way)" ;; esac
    sh_dev "ip -6 route del local ::1 dev $ll_if table local"
    case "$(ll_way)" in *unreachable*) ok "without the route, nothing for ::1 leaves the phone" ;; *) bad "::1 from $ll_if without the route: $(ll_way)" ;; esac
    out="$(sh_dev "$MOD/bin/approute linklocal on; $MOD/bin/approute linklocal off 2>&1; echo rc=\$?; ip -6 rule | grep 5338; ip -6 route show table local | grep '::1 dev $ll_if'")"
    [ "$out" = "rc=0" ] && ok "approute linklocal off: nothing left" || bad "approute linklocal off: $out"
    # The Wi-Fi login app's IPv6 lookups (login.sh asks for this with IPv6 NAT
    # only): they fail at once, its other traffic does not. As a uid no app has;
    # this Android's ip cannot be asked for a route by port.
    login6_out() { sh_dev "su 99999 $any_bb nc -w 1 2001:4860:4860::8888 $1 2>&1 </dev/null" | tr '\n' ' '; }
    out="$(login6_out 53)"
    case "$out" in
        *unreachable*) echo "note: no way out over IPv6 here ($out); login6 not tried" ;;
        *)
            sh_dev "$MOD/bin/approute set login6 99999"
            out="$(login6_out 53)"
            case "$out" in *"Network is unreachable"*) ok "approute login6: port 53 fails at once" ;; *) bad "approute login6: port 53: '$out': $(sh_dev "ip -6 rule | grep 5336")" ;; esac
            out="$(login6_out 443)"
            case "$out" in *unreachable*) bad "approute login6: port 443 too: $out" ;; *) ok "approute login6: other ports do not ($out)" ;; esac
            sh_dev "$MOD/bin/approute set login6"
            [ -z "$(sh_dev "ip -6 rule | grep '^5336:'")" ] && ok "approute login6: nothing left" || bad "approute login6: left: $(sh_dev "ip -6 rule | grep '^5336:'")" ;;
    esac
else
    echo "note: no Wi-Fi or Ethernet interface with a link-local address here; skipped"
fi

say "blocklist download over TLS on the device"
ctl list-add https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts "StevenBlack" >/dev/null
ctl update-lists && ok "list downloaded and applied" || bad "update-lists failed"
blocked="$(ctl status | sed -n 's/.*"blocked":\([0-9]*\).*/\1/p')"
[ "${blocked:-0}" -gt 10000 ] && ok "$blocked domains blocked" || bad "blocked count $blocked"
wait_until 15 "listed domain is blocked (doubleclick.net)" unresolvable doubleclick.net
ctl allow-add doubleclick.net >/dev/null
wait_until 15 "allowlisted domain resolves again" resolves doubleclick.net
wait_until 15 "unlisted domain still resolves" resolves www.wikipedia.org

# Compressed, with Android's own zlib; and only what has changed.
sh_dev "$MOD/bin/curl -V" | has '^Features:.* libz' && ok "curl can take compressed downloads" \
    || bad "curl without zlib: $(sh_dev "$MOD/bin/curl -V 2>&1")"
ctl update-lists --force >/dev/null 2>&1
sh_dev "tail -n 3 /data/adb/unbound/log/module.log" | has 'StevenBlack/hosts/master/hosts has not changed' \
    && ok "a second update fetches nothing that is the same" || bad "a second update: $(sh_dev "tail -n 5 /data/adb/unbound/log/module.log")"

# HaGeZi's lists: from GitHub, or from the mirrors he names while GitHub does not
# have them. Where none of them has it, that is not the module: a note.
hagezi_id="$(ctl list-add https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/light.txt HaGeZi)"
ctl update-lists >/dev/null 2>&1 || true
hagezi="$(ctl lists | tr '{' '\n' | grep '"name":"HaGeZi"')"
hagezi_count="$(printf '%s' "$hagezi" | sed -n 's/.*"count":\([0-9]*\).*/\1/p')"
hagezi_from="$(printf '%s' "$hagezi" | sed -n 's/.*"from":"\([^"]*\)".*/\1/p')"
if [ "${hagezi_count:-0}" -gt 10000 ]; then ok "HaGeZi's list downloads ($hagezi_count domains, from ${hagezi_from:-GitHub})"
else echo "note: HaGeZi's list does not download from anywhere now: $hagezi"; fi
ctl list-remove "$hagezi_id" >/dev/null

say "a certificate authority turned off in Android settings"
# The root of the chain raw.githubusercontent.com sends: its store file, as
# Android keeps it when a user turns the certificate off (DER, in
# /data/misc/user/<n>/cacerts-removed/). Downloads must then fail: of a list that has
# no mirror, as StevenBlack's then comes from another server.
root_pem="$(mktemp)"
echo | openssl s_client -connect raw.githubusercontent.com:443 -servername raw.githubusercontent.com -showcerts 2>/dev/null \
    | awk '/BEGIN CERTIFICATE/ { c = "" } { c = c $0 "\n" } /END CERTIFICATE/ { last = c } END { printf "%s", last }' > "$root_pem"
root_hash="$(openssl x509 -noout -issuer_hash_old -in "$root_pem" 2>/dev/null)"
store_file=""
for d in /apex/com.android.conscrypt/cacerts /system/etc/security/cacerts; do
    if [ -n "$root_hash" ] && [ -n "$(sh_dev "ls $d/$root_hash.0 2>/dev/null")" ]; then store_file="$d/$root_hash.0"; break; fi
done
if [ -n "$store_file" ]; then
    adaway_id="$(ctl list-add https://raw.githubusercontent.com/AdAway/adaway.github.io/master/hosts.txt AdAway)"
    ctl update-lists >/dev/null 2>&1 && ok "a list without a mirror downloads" || bad "AdAway's list: $(ctl lists)"
    sh_dev "cat $store_file" | openssl x509 -outform DER > "$root_pem.der"
    sh_dev "mkdir -p /data/misc/user/0/cacerts-removed"
    adb push "$root_pem.der" "/data/misc/user/0/cacerts-removed/$root_hash.0" >/dev/null
    ctl update-lists --force >/dev/null 2>&1 && bad "list download still works with its root turned off" || ok "list download fails with its root turned off"
    ctl lists | has -i certificate && ok "the lists page names the certificate" || bad "no message about the certificate in: $(ctl lists)"
    ctl lists | has '"status":"ok".*"from":"cdn.jsdelivr.net"' && ok "StevenBlack's list comes from its mirror meanwhile" \
        || echo "note: StevenBlack's mirror does not have it now, or has the same root: $(ctl lists)"
    sh_dev "rm -f /data/misc/user/0/cacerts-removed/$root_hash.0"
    ctl update-lists --force >/dev/null 2>&1 && ok "list download works again once it is turned on" || bad "update-lists still fails after turning it on"
    ctl list-remove "$adaway_id" >/dev/null
else
    bad "the store file for the root ($root_hash) was not found on the device"
fi
rm -f "$root_pem" "$root_pem.der"

say "own blocklist"
ctl block-add '*.example.org' >/dev/null
wait_until 15 "own block applies (example.org)" unresolvable example.org
ctl block-remove example.org >/dev/null
wait_until 20 "removing it unblocks" resolves example.org

say "hotspot devices (one behind the phone, asking 8.8.8.8 and the phone)"
# Android's own tethering needs hardware the emulator lacks: a network of its
# own at the end of a cable stands for the device, and what Android would set
# (routing rule, route, forwarding) is set by hand. No IPv6 NAT here: IPv4
# only; the rest: test_hotspot_kernel.sh.
sh_dev "nohup $hs_bb unshare -n sleep 900 >/dev/null 2>&1 & echo \$! > /data/local/tmp/hs.pid"
hs_pid="$(sh_dev "cat /data/local/tmp/hs.pid")"
hs_in() { sh_dev "$hs_bb nsenter -t $hs_pid -n $* 2>&1"; }
hs_apart() { [ -n "$hs_pid" ] && [ "$(sh_dev "readlink /proc/$hs_pid/ns/net")" != "$(sh_dev "readlink /proc/1/ns/net")" ]; }
wait_quietly 10 hs_apart
out="$(sh_dev "ip link add hs0 type veth peer name hs1 2>&1 && ip link set hs1 netns $hs_pid 2>&1 && echo made")"
if hs_apart && [ "$out" = made ]; then
    hs_in ip addr add 192.168.77.17/24 dev hs1; hs_in ip link set hs1 up; hs_in ip route add default via 192.168.77.1
    ctl block-add hotspot.example.com >/dev/null
    # hs_gets blocked|answered SERVER NAME: what the device gets. All of an
    # output is read before looking (grep -q would cut adb off, see below).
    hs_out=""
    hs_gets() {
        hs_out="$(hs_in "$hs_bb timeout 8 $hs_bb nslookup $3 $2")"
        case "$1/$hs_out" in blocked/*NXDOMAIN*) ;; answered/*NXDOMAIN*) return 1 ;; answered/*Name:*"$3"*) ;; *) return 1 ;; esac
    }
    # tcp_trace SERVER NAME: a lookup over TCP on its way.
    tcp_trace() {
        local uc="$MOD/bin/unbound-control -c /data/adb/unbound/control.conf"
        sh_dev "$uc verbosity 5; iptables -w -Z; iptables -w -t mangle -Z
            command -v tcpdump && { $hs_bb timeout 6 tcpdump -i any -nn -v 'tcp port 53 or tcp port 5339' > /data/local/tmp/hs.cap 2>&1 & sleep 1; }
            $hs_bb nsenter -t $hs_pid -n $hs_bb timeout 8 $hs_bb sh /data/local/tmp/dnstcp $1 53 '$(tcp_query "$2")' & sleep 1
            grep -hE ':14DB ' /proc/net/tcp; grep -E 'tcp.*dport=(53|5339) ' /proc/net/nf_conntrack; wait
            cat /data/local/tmp/hs.cap; $uc verbosity 1; $uc stats_noreset | grep -i tcp" | sed 's/^/     in flight: /'
        sh_dev "tail -n 60 /data/adb/unbound/log/unbound.log" | sed 's/^/     log: /'
        sh_dev "iptables-save -c -t filter; iptables-save -c -t mangle" | grep -v '\[0:0\]' | sed 's/^/     /'
        sh_dev "ip rule; for u in 0 3003; do ip route get 192.168.77.17 from 127.0.0.1 uid \$u; done; p=\$(cat /data/adb/unbound/run/unbound.pid); grep -E 'Uid|Seccomp' /proc/\$p/status; ls -l /proc/\$p/fd | tail -n 40; cat /proc/\$p/attr/current; uname -r; getenforce; logcat -d | grep -iE 'avc.*unbound|netd' | tail -n 20; dmesg | grep -i avc | tail" | sed 's/^/     /'
    }
    hs_rules() { case "$(ctl diag)" in *"hotspot: on, rules for hs0"*) ;; *) return 1 ;; esac; }
    hs_norules() {
        hs_saved="$(sh_dev "iptables-save")"
        case "$hs_saved" in *HOTSPOT*) return 1 ;; *UNBOUND_DNS*) ;; *) return 1 ;; esac
    }
    hs_norules && ok "no hotspot: no rule" || bad "hotspot rules without a hotspot"
    # Android 17 has every hotspot's network in its list of local networks: this one too.
    if lnp_on; then
        out="$(sh_dev "i=\$(cat /sys/class/net/hs0/ifindex); bpftool map update pinned $lnp_dir/map_netd_local_net_access_map \\
            key hex 98 00 00 00 \$(printf '%02x %02x 00 00' \$((i % 256)) \$((i / 256))) 00 00 00 00 00 00 00 00 00 00 ff ff c0 a8 4d 00 00 00 00 00 value hex 00 2>&1; echo rc=\$?")"
        [ "$out" = rc=0 ] && ok "the hotspot's network is in Android's list of local networks" || bad "the hotspot's network not listed: $out"
    fi
    # Its routes are in table 97, and since Android 17 in one of its own.
    hs_table=97
    [ "$api" -lt 37 ] || hs_table=$((1000 + $(sh_dev "cat /sys/class/net/hs0/ifindex")))
    sh_dev "ip addr add 192.168.77.1/24 dev hs0; ip link set hs0 up; ip route add 192.168.77.0/24 dev hs0 table $hs_table; ip rule add pref 17000 iif lo oif hs0 lookup $hs_table
        [ $hs_table = 97 ] || ip rule add pref 20000 fwmark 0x0/0x10000 lookup $hs_table; ip rule add pref 21000 iif hs0 lookup $hs_table; echo 1 > /proc/sys/net/ipv4/ip_forward"
    wait_until 15 "a hotspot appears: its rules are there well before the next poll" hs_rules
    hs_back() { out="$(sh_dev "ip rule show" | grep '^5339:')"; case "$hs_table/$out/" in "97/"*"from 127.0.0.1 lookup local_network"*/ | "$hs_table/"*"from 127.0.0.1 lookup $hs_table"[\ /]*) ;; *) return 1 ;; esac; }
    wait_until 15 "the answers go back by the hotspot's own routes (table $hs_table)" hs_back || echo "     $out"
    # IPv6 lookups need IPv6 NAT. What Android's firewall does to their answers,
    # and that it takes our rule, can be seen without it.
    out="$(sh_dev "$hs_bb ash -c 'UNBOUND_MODDIR=$MOD; for l in common redirect hotspot; do . $MOD/lib/\$l.sh; done; _hot_out hs0; echo rc=\$?; ip6tables -w -S; _hot_v6_del; echo gone; ip6tables -w -S' 2>&1")"
    case "$out" in *"-A fw_OUTPUT -s ::1/128 ! -o lo -j DROP"*) ok "Android's firewall drops what leaves from ::1 (as test_hotspot_kernel.sh has it)" ;; *) bad "Android's rule for ::1 is another one: $out" ;; esac
    case "$out" in
        rc=0*"-A OUTPUT -j UNBOUND_HOTSPOT"*"-A OUTPUT -j fw_OUTPUT"*"-A UNBOUND_HOTSPOT -s ::1/128 -o hs0 "*"--sport 5339 "*gone*HOTSPOT*) bad "ip6tables: our rule for IPv6 answers stays: $out" ;;
        rc=0*"-A OUTPUT -j UNBOUND_HOTSPOT"*"-A OUTPUT -j fw_OUTPUT"*"-A UNBOUND_HOTSPOT -s ::1/128 -o hs0 "*"--sport 5339 "*gone*) ok "ip6tables: our rule lets IPv6 answers out before that" ;;
        *) bad "ip6tables: our rule for IPv6 answers: $out" ;;
    esac
    wait_until 20 "its device resolves www.example.com" hs_gets answered 8.8.8.8 www.example.com
    wait_until 20 "its device, asking 8.8.8.8: a blocked name is blocked" hs_gets blocked 8.8.8.8 hotspot.example.com
    wait_until 20 "its device, asking the phone: blocked" hs_gets blocked 192.168.77.1 hotspot.example.com
    wait_until 20 "its device: a DNS-over-HTTPS server's name resolves (dns.google)" hs_gets answered 8.8.8.8 dns.google
    wait_until 20 "over TCP, the phone itself, asking Unbound: answered" tcp_gets answered 127.0.0.1 5335 www.example.com phone
    wait_until 20 "over TCP, the phone itself, asking 8.8.8.8: blocked" tcp_gets blocked 8.8.8.8 53 hotspot.example.com phone
    # A TCP connection belongs to Unbound's user, whom Android 17 keeps off the
    # hotspot's network but for the module's exception (UDP's socket is root's);
    # and to root until Unbound accepts it (src/localnet.c).
    hs_open() { [ "$(lnp_open | grep ' hs0 ' | sort | tr '\n' ';')" = "0 hs0 all 1;3003 hs0 all 1;" ]; }
    if lnp_on; then wait_until 15 "Unbound's user may reach the hotspot's devices" hs_open || lnp_diag
    else leaves_alone "a hotspot"; fi
    for hs_s in 8.8.8.8 192.168.77.1; do
        wait_until 20 "over TCP, its device, asking $hs_s: a blocked name is blocked" tcp_gets blocked "$hs_s" 53 hotspot.example.com || tcp_trace "$hs_s" hotspot.example.com
        wait_until 20 "over TCP, its device, asking $hs_s: another name resolves" tcp_gets answered "$hs_s" 53 www.example.com
    done
    # Each at the first try. On Android 17 it was a race between the question
    # and Unbound, who had to accept the connection first: most of them hung.
    hs_count=0
    for _ in 1 2 3 4 5; do ! tcp_gets blocked 8.8.8.8 53 hotspot.example.com || hs_count=$((hs_count + 1)); done
    [ "$hs_count" = 5 ] && ok "over TCP, its device: five in a row, all answered" || bad "over TCP, its device: $hs_count of five in a row answered"
    [ "$FAILS" = 0 ] || { echo "$hs_out"; ctl diag | sed -n '/hotspot/,/networks and/p'; sh_dev "ip rule; iptables -w -t nat -vnL PREROUTING; iptables -w -t mangle -vnL PREROUTING"; }
    ctl settings-apply HOTSPOT=0 >/dev/null
    wait_until 15 "turned off: no rule left" hs_norules
    ! lnp_on || wait_until 15 "turned off: Unbound's user may not reach its devices any more" home_open || lnp_diag
    ctl settings-apply HOTSPOT=1 >/dev/null
    wait_until 15 "and on again" hs_rules
    sh_dev "ip rule del pref 21000; ip rule del pref 17000 iif lo oif hs0; [ $hs_table = 97 ] || ip rule del pref 20000 lookup $hs_table; echo 0 > /proc/sys/net/ipv4/ip_forward"
    wait_until 15 "the hotspot is over: no rule left" hs_norules
    [ "$(sh_dev "cat /proc/sys/net/ipv4/conf/hs0/route_localnet")" = 0 ] && ok "route_localnet off again" || bad "route_localnet still on"
    sh_dev "ip link del hs0; ip route flush 192.168.77.0/24 table $hs_table" >/dev/null 2>&1
    ctl block-remove hotspot.example.com >/dev/null
else
    bad "hotspot: no device could be set up: $out, pid '$hs_pid'"
fi
[ -z "$hs_pid" ] || sh_dev "kill $hs_pid"

say "apps without blocking (one app's lookups skip the lists, told apart by the kernel)"
if [ -n "$app_uid" ]; then
    # app_lookup leaves curl's exit code in $rc; 6 = could not resolve.
    app_blocked() { app_lookup "$1"; [ "$rc" = 6 ]; }
    app_rules() {
        for f in 4 6; do sh_dev "$MOD/bin/approute list $f" | sed "s/^/     approute $f: /"; done
        sh_dev "uname -r; ip rule; ip -6 rule" | sed 's/^/     /'
    }
    # app_trace NAME: the app's lookup of NAME on its way, held up by an
    # Unbound that is stopped for a moment: who owns the socket, the address
    # it sends from, and whom Unbound then thinks it is talking to.
    app_trace() {
        sh_dev "ip route show table 533753; ip route show table all | grep 127.53; cat /proc/sys/net/ipv4/conf/{all,lo,wlan0}/{rp_filter,route_localnet} | tr '\\n' ' '" | sed 's/^/     route: /'
        sh_dev "$MOD/bin/unbound-control -c /data/adb/unbound/control.conf set_option log-queries: yes; $MOD/bin/unbound-control -c /data/adb/unbound/control.conf set_option log-replies: yes" | sed 's/^/     log: /'
        sh_dev "logcat -c; kill -STOP \$(cat /data/adb/unbound/run/unbound.pid); su $app_uid /data/local/tmp/ubcurl -sS -m 4 -o /dev/null http://$1/ >/dev/null 2>&1 & sleep 1
            grep -E ':0035 |:14D7 ' /proc/net/udp /proc/net/udp6; grep -E 'dport=(53|5335) ' /proc/net/nf_conntrack | tail -n 6
            kill -CONT \$(cat /data/adb/unbound/run/unbound.pid); wait" | sed 's/^/     in flight: /'
        app_lookup "$1"
        sh_dev "grep -h '$1' /data/adb/unbound/log/*.log | tail -n 8; iptables -t nat -vnL UNBOUND_DNS; logcat -d | grep -iE 'resolv|netd|chown' | tail -n 12; dumpsys dnsresolver | grep -iE 'uid|server|10[.]0[.]2' | head -n 20" | sed 's/^/     /'
        sh_dev "$MOD/bin/unbound-control -c /data/adb/unbound/control.conf set_option log-queries: no; $MOD/bin/unbound-control -c /data/adb/unbound/control.conf set_option log-replies: no" >/dev/null
    }
    ctl block-add '*.iana.org' >/dev/null
    wait_until 15 "blocked for the app (www.iana.org)" app_blocked www.iana.org
    ctl apps | has '"package":"com.google.android.gms",[^}]*"installed":true' && ok "the app is listed" \
        || bad "com.google.android.gms not in the app list: $(ctl apps | head -c 300)"
    ctl apps | has '"supported":true' && ok "this kernel can tell apps apart" || bad "apps: not supported on this kernel"
    out="$(ctl app-add com.google.android.gms)"
    case "$out" in *'"applied":true'*) ok "the app left out of the blocking" ;; *) bad "app-add: $out" ;; esac
    app_rules
    [ "$(sh_dev "$MOD/bin/approute list 4")" = "$app_uid" ] && ok "the rule is for the app's own uid" \
        || bad "the rule is not for uid $app_uid: $(sh_dev "$MOD/bin/approute list 4")"
    wait_until 15 "the chosen app resolves the blocked name" app_lookup www.iana.org || app_trace www.iana.org
    # Android now has that answer for every app, so a name nobody asked for.
    wait_until 10 "still blocked for everything else (data.iana.org)" unresolvable data.iana.org
    ctl app-remove com.google.android.gms >/dev/null
    [ -z "$(sh_dev "$MOD/bin/approute list 4; $MOD/bin/approute list 6")" ] && ok "no rule left behind" || bad "rules left after app-remove"
    # What the module does when approute is gone or fails (approute_none).
    out="$(sh_dev "$MOD/bin/approute set 4 4242424; $MOD/bin/approute list 4; /system/bin/ip -4 rule del pref 5337 table 533753; $MOD/bin/approute list 4; $MOD/bin/approute set 4" | tr '\n' ' ')"
    [ "$out" = "4242424 " ] && ok "Android's own ip can remove such a rule" || bad "Android's ip did not remove a rule of ours: $out"
    wait_until 15 "taken back: blocked for the app again (rdap.iana.org)" app_blocked rdap.iana.org
    ctl block-remove iana.org >/dev/null
    # Blocked above, not missing.
    wait_until 20 "unblocked: data.iana.org resolves" resolves data.iana.org
    wait_until 20 "unblocked: rdap.iana.org resolves for the app" app_lookup rdap.iana.org
else
    bad "no app uid found to test with"
fi

say "Wi-Fi login app (its lookups go to the network's own DNS server, past Unbound)"
login_uid="$(sh_dev "$MOD/bin/approute list login" | head -n 1)"
# Since Android 15 an app that is not open has no network, and Android's
# resolver refuses its lookups before any packet is sent. The login app is open
# when it asks; here it never was, so Android is told to let it.
login_net() { sh_dev "cmd connectivity $1-background-networking-enabled-for-uid $login_uid ${2:-} 2>&1" | head -n 1; }
login_lookup() { login_net set true; uid_lookup "$login_uid" "$1"; }
login_rules() {
    echo "     network for the login app: $(login_net get)"
    sh_dev "logcat -d | grep -i 'network access blocked' | tail -n 3; ip rule | head -n 5; ip route show table 533754; ip route show table local | grep 203.0.113
        iptables -t mangle -vnL UNBOUND_LOGIN; iptables -t nat -vnL UNBOUND_LOGIN; iptables -t nat -vnL UNBOUND_DNS" | sed 's/^/     /'
}
if [ -n "$login_uid" ]; then
    [ "$login_uid" -ge 10000 ] && ok "a rule for the login app (uid $login_uid)" || bad "the login app's rule is for uid $login_uid"
    [ "$api" -lt 35 ] || echo "     network while it is not open: $(login_net get)"
    ctl block-add '*.icann.org' >/dev/null
    # A name Unbound blocks: only the network's server gives its address.
    wait_until 15 "blocked for other apps (www.icann.org)" unresolvable www.icann.org
    wait_until 15 "the login app resolves it" login_lookup www.icann.org || login_rules
    # Android now has that answer for every app, so a name nobody asked for.
    wait_until 10 "still blocked for other apps (lookup.icann.org)" unresolvable lookup.icann.org
    for table in mangle nat; do
        packets="$(sh_dev "iptables -t $table -vnxL UNBOUND_LOGIN" | awk '$1 ~ /^[0-9]+$/ { sum += $1 } END { print sum + 0 }')"
        [ "$packets" -gt 0 ] && ok "$table UNBOUND_LOGIN: $packets packets" || { bad "$table UNBOUND_LOGIN matched nothing"; login_rules; }
    done
    ctl block-remove icann.org >/dev/null
else
    bad "no rule for the login app: $(sh_dev "pm list packages -U captiveportallogin; ls -ld /data/user_de/0/*captiveportallogin")"
fi

say "blocked lookups"
# Fresh names throughout: Android caches answers, and a name it has seen never
# reaches Unbound. The block comes first, so that recording is switched on
# while Unbound runs: that proves set_option works on this Unbound (a reload
# would read the new options.conf and prove nothing).
ctl block-add example.org >/dev/null
n1="r$RANDOM$RANDOM.example.org"
wait_until 15 "blocked (example.org, $n1)" unresolvable "$n1"
out="$(ctl settings-apply LOG_BLOCKED=1)"
case "$out" in *'"applied":true'*) ok "recording turned on, no reload" ;; *) bad "LOG_BLOCKED=1: $out" ;; esac
n2="r$RANDOM$RANDOM.example.org"
unresolvable "$n2" || true   # the lookup is what counts
wait_until 40 "blocked lookup recorded ($n2)" blocked_has "$n2"
ctl block-remove example.org >/dev/null
ctl blocked-clear >/dev/null
out="$(ctl settings-apply LOG_BLOCKED=0)"
case "$out" in *'"applied":true'*) ok "recording turned off" ;; *) bad "LOG_BLOCKED=0: $out" ;; esac
# www.example.org was not looked up while blocked, so nothing caches it as missing.
wait_until 20 "unblocked again (www.example.org)" resolves www.example.org

say "backup and restore (a file in Download, read back as Android's media user)"
ctl settings-apply CACHE_MIN_TTL=77 >/dev/null
ctl allow-add kept.example.net >/dev/null
out="$(ctl backup-save)"
backup="$(echo "$out" | sed -n 's/.*"name":"\([^"]*\)".*/\1/p')"
[ -n "$backup" ] && ok "saved ($backup)" || bad "backup-save: $out"
# As an app sees it: through shared storage, not root's view of /data.
wait_until 10 "readable in the phone's Download folder" eval \
    'sh_dev "su shell cat /sdcard/Download/$backup" | has -x "CACHE_MIN_TTL=77"'
ctl settings-apply CACHE_MIN_TTL=0 >/dev/null
ctl allow-remove kept.example.net >/dev/null
ctl backups | has "\"$backup\"" && ok "listed" || bad "not listed: $(ctl backups)"
out="$(ctl backup-show "$backup")"
case "$out" in *'"ok":true'*'"notes":[]'*) ok "shown, all of it usable" ;; *) bad "backup-show: $out" ;; esac
out="$(ctl backup-restore "$backup")"
case "$out" in *'"applied":true'*) ok "restored" ;; *) bad "backup-restore: $out" ;; esac
ctl settings | has '"CACHE_MIN_TTL":"77"' && ok "the setting is back" || bad "setting not restored"
ctl lists | has '"kept.example.net"' && ok "the allowlist is back" || bad "allowlist not restored"
wait_until 20 "still resolving" resolves www.wikipedia.org
ctl allow-remove kept.example.net >/dev/null
ctl settings-apply CACHE_MIN_TTL=0 >/dev/null
sh_dev "rm -f /data/media/0/Download/$backup"

say "encrypted forwarding (Quad9, DNS-over-TLS) and back"
queries_before="$(ctl status | sed -n 's/.*"queries":\([0-9]*\).*/\1/p')"
out="$(ctl settings-apply RESOLVER=quad9)"
queries_after="$(ctl status | sed -n 's/.*"queries":\([0-9]*\).*/\1/p')"
[ "${queries_after:-0}" -ge "${queries_before:-1}" ] && [ "${queries_before:-0}" -gt 0 ] && ok "query totals survive the change ($queries_before -> $queries_after)" \
    || bad "query totals dropped on the change ($queries_before -> $queries_after)"
echo "$out" | has '"applied":true' && ok "switched to Quad9" || bad "switch to Quad9: $out"
queries_before="$(ctl status | sed -n 's/.*"queries":\([0-9]*\).*/\1/p')"
wait_until 30 "resolves through Quad9 over TLS" resolves www.wikimedia.org
queries_after="$(ctl status | sed -n 's/.*"queries":\([0-9]*\).*/\1/p')"
[ "${queries_after:-0}" -gt "${queries_before:-0}" ] && ok "Unbound answered ($queries_before -> $queries_after)" || bad "no queries counted ($queries_before -> $queries_after)"
dot="$(sh_dev "cat /proc/net/tcp /proc/net/tcp6" | awk '$3 ~ /:0355$/ && $8 == 3003' | wc -l)"
[ "$dot" -gt 0 ] && ok "Unbound has TLS connections to port 853" || bad "no connection to port 853 from Unbound"
# The kernel's last packets of a closed connection have no socket and pass
# the port-853 block; else the server sends again and wakes the phone.
for tables in iptables ip6tables; do
    # Built for both families, also without IPv6 NAT (as on this emulator):
    # it is a filter-table rule.
    if ! sh_dev "test -f /data/adb/unbound/run/dot.$tables && $tables -w -C OUTPUT -j UNBOUND_DOT && echo yes" | has yes; then
        bad "$tables: no DNS-over-TLS block"
        continue
    fi
    rules="$(sh_dev "$tables -w -S UNBOUND_DOT 2>&1")"
    case "$rules" in
        *"socket-exists -j RETURN"*) ok "$tables: packets without a socket pass the DNS-over-TLS block" ;;
        *) bad "$tables: the DNS-over-TLS block has no rule for packets without a socket: $rules" ;;
    esac
done
out="$(ctl settings-apply RESOLVER=recursive)"
echo "$out" | has '"applied":true' && ok "back to recursive" || bad "back to recursive: $out"
wait_until 30 "resolves recursively again" resolves www.mozilla.org

say "DNSSEC off and on again (a settings reload that changes Unbound's modules)"
pid0="$(ctl status | sed -n 's/.*"pid":\([0-9]*\).*/\1/p')"
out="$(ctl settings-apply DNSSEC=0)"
echo "$out" | has '"applied":true' && ok "DNSSEC off" || bad "DNSSEC off: $out"
wait_until 30 "resolves with DNSSEC off" resolves www.mozilla.org
out="$(ctl settings-apply DNSSEC=1)"
echo "$out" | has '"applied":true' && ok "DNSSEC on again" || bad "DNSSEC on again: $out"
wait_until 30 "resolves with DNSSEC on again" resolves www.wikimedia.org
pid1="$(ctl status | sed -n 's/.*"pid":\([0-9]*\).*/\1/p')"
[ -n "$pid0" ] && [ "$pid1" = "$pid0" ] && ok "the same Unbound throughout: reloaded, not restarted" \
    || bad "Unbound restarted for DNSSEC ($pid0 -> $pid1)"

say "the cache kept across a restart"
# The lookups just above are in the cache: saved at the stop, loaded at the
# start (the bundled Unbound's own dump format, aged and loaded back).
n0="$(sh_dev "wc -l < /data/adb/unbound/log/module.log" | tr -dc 0-9)"
ctl restart >/dev/null
# Only what this restart logged counts.
cache_kept() { sh_dev "tail -n +$(( ${n0:-0} + 1 )) /data/adb/unbound/log/module.log" | has 'cache: [1-9][0-9]* answers kept from '; }
wait_until 30 "saved cache loaded at the start" cache_kept
wait_until 30 "redirect back after the restart" redirect_active

say "four threads and back (Unbound built with libevent: no file descriptor limit)"
# After the cache test: a reload that changes the thread count empties the
# cache (reload_keep_cache refuses it).
sh_dev "$MOD/bin/unbound -V" | has 'libevent' && ok "Unbound is linked with libevent" \
    || bad "Unbound not linked with libevent: $(sh_dev "$MOD/bin/unbound -V" | grep -i 'linked')"
u0="$(sh_dev "wc -l < /data/adb/unbound/log/unbound.log" | tr -dc 0-9)"
m0="$(sh_dev "wc -l < /data/adb/unbound/log/module.log" | tr -dc 0-9)"
since() { sh_dev "tail -n +$(( ${2:-0} + 1 )) /data/adb/unbound/log/$1.log"; }
pid0="$(ctl status | sed -n 's/.*"pid":\([0-9]*\).*/\1/p')"
out="$(ctl settings-apply THREADS=4)"
echo "$out" | has '"applied":true' && ok "four threads" || bad "four threads: $out"
wait_until 30 "resolves with four threads" resolves www.debian.org
since unbound "$u0" | has 'too many file descriptors' \
    && bad "Unbound still warns about file descriptors" || ok "no file descriptor warning with four threads"
pid1="$(ctl status | sed -n 's/.*"pid":\([0-9]*\).*/\1/p')"
out="$(ctl settings-apply THREADS=1)"
echo "$out" | has '"applied":true' && ok "back to one thread" || bad "back to one thread: $out"
wait_until 30 "resolves with one thread again" resolves www.kernel.org
pid2="$(ctl status | sed -n 's/.*"pid":\([0-9]*\).*/\1/p')"
if [ -n "$pid0" ] && [ "$pid1" = "$pid0" ] && [ "$pid2" = "$pid0" ]; then
    ok "the same Unbound throughout: reloaded, not restarted"
else
    bad "Unbound restarted while changing threads ($pid0 -> $pid1 -> $pid2)"
    echo "--- module log since"; since module "$m0"
    echo "--- unbound log since"; since unbound "$u0" | grep -v 'server stats\|histogram\|lower(secs)\|^.*info:  *[0-9]'
    sh_dev "logcat -d -b crash 2>/dev/null | tail -n 60" || true
fi

say "IPv6 to DNS servers off: Unbound still listens on ::1"
# The phone's IPv6 DNS is redirected to [::1]:5335 (ip6tables), with IPv6
# to servers off too. Port 5335 is 14D7; ::1 as /proc/net/udp6 shows it.
listens_v6() { sh_dev "cat /proc/net/udp6" | awk '$2 == "00000000000000000000000001000000:14D7"' | has .; }
if sh_dev "grep -q '^0*1 .* lo\$' /proc/net/if_inet6 && echo yes" | has yes; then
    out="$(ctl settings-apply UPSTREAM_IPV6=0)"
    echo "$out" | has '"applied":true' && ok "IPv6 to servers off" || bad "IPv6 to servers off: $out"
    wait_until 30 "listens on [::1]:5335 with IPv6 to servers off" listens_v6
    wait_until 30 "resolves with IPv6 to servers off" resolves www.mozilla.org
    out="$(ctl settings-apply UPSTREAM_IPV6=1)"
    echo "$out" | has '"applied":true' && ok "IPv6 to servers on again" || bad "IPv6 to servers on again: $out"
    wait_until 30 "listens on [::1]:5335 again" listens_v6
    wait_until 30 "redirect back after the IPv6 changes" redirect_active
else
    echo "note: no ::1 on the emulator's loopback; skipped"
fi

say "trust anchor"
out="$(ctl anchor-update)"
echo "     $out"
echo "$out" | has '"ok":true' && ok "trust anchor checked with IANA" || bad "trust anchor update: $out"

say "settings rollback"
b64="$(printf 'server:\n    this-is-not-an-option: yes\n' | base64 | tr -d '\n')"
out="$(ctl custom-set "$b64")"
echo "$out" | has '"ok":false' && ok "bad custom.conf refused" || bad "bad custom.conf: $out"
wait_until 30 "Unbound running again after rollback" status_has '"running":true'
sh_dev "grep -q this-is-not-an-option /data/adb/unbound/custom.conf" && bad "custom.conf not restored" || ok "custom.conf restored"
wait_until 20 "redirect back after rollback" redirect_active

say "fail-safe"
sh_dev "kill -9 $pid"
wait_until 30 "Unbound restarted after being killed" sh -c "ctl_pid=\$(adb shell /data/adb/ksu/bin/busybox sh $MOD/ctl.sh status | tr -d '\r' | sed -n 's/.*\"pid\":\([0-9]*\).*/\1/p'); [ -n \"\$ctl_pid\" ] && [ \"\$ctl_pid\" != 0 ] && [ \"\$ctl_pid\" != $pid ]"
wait_until 20 "redirect back after restart" redirect_active
sh_dev "echo 'server:' >> /data/adb/unbound/custom.conf; echo '    this-is-not-an-option: yes' >> /data/adb/unbound/custom.conf"
ctl restart >/dev/null
wait_until 30 "redirect removed while Unbound cannot start" redirect_inactive
wait_until 30 "DNS keeps working with a broken config" resolves www.google.com
# The error is recorded when the next start attempt fails, a moment after
# the redirect is removed.
status_has_error() { ctl status | has '"error":"[^"]'; }
wait_until 20 "status reports the start error" status_has_error
sh_dev "sed -i '/this-is-not-an-option/d' /data/adb/unbound/custom.conf"
ctl restart >/dev/null
wait_until 60 "recovers once the config is fixed" redirect_active

say "fail closed (falling back off: DNS fails while Unbound is not running)"
# The emulator has no IPv6 NAT, so IPv6 DNS is rejected instead.
fc_pid() { ctl status | sed -n 's/.*"pid":\([0-9]*\).*/\1/p'; }
fc_down() { local pid; pid="$(fc_pid)"; [ -z "$pid" ] || [ "$pid" = 0 ]; }
fc_up() { ! fc_down; }
# The kept lines logged since $fc_t0 (the emulator's clock, as the module
# log has it), in module.log and module.log.1: past 512 KB the supervisor
# moves module.log there, which a count of module.log alone would miss.
fc_kept() {
    sh_dev "cat /data/adb/unbound/log/module.log.1 /data/adb/unbound/log/module.log 2>/dev/null" \
        | awk -v since="$fc_t0" 'substr($0, 1, 19) >= since && /redirect: kept while Unbound is not running \(falling back is off\)/ { n++ }
            END { print n + 0 }'
}
# A function, as wait_until cannot run sh_dev inside `sh -c`.
fc_kept_more() { [ "$(fc_kept)" -gt 0 ]; }
v6_off=0
status_has '"ipv6":"unsupported"' || v6_off=1
out="$(ctl settings-apply NETWORK_FALLBACK=0)"
echo "$out" | has '"applied":true' && ok "falling back off" || bad "falling back off: $out"
if [ "$v6_off" = 0 ]; then
    wait_until 30 "IPv6 DNS blocked where there is no IPv6 NAT" status_has '"ipv6":"blocked"'
    [ "$(sh_dev "cat /data/adb/unbound/run/redirect.v6")" = blocked ] && ok "run/redirect.v6 says blocked" \
        || bad "run/redirect.v6: $(sh_dev "cat /data/adb/unbound/run/redirect.v6")"
    # The kernel's last packets of Unbound's closed connections pass it.
    rules="$(sh_dev "ip6tables -w -S UNBOUND_DNS6 2>&1")"
    case "$rules" in
        *"socket-exists -j RETURN"*) ok "ip6tables: packets without a socket pass the IPv6 DNS reject" ;;
        *) bad "ip6tables: the IPv6 DNS reject has no rule for packets without a socket: $rules" ;;
    esac
else
    echo "note: this kernel has IPv6 NAT; the IPv6 block is not checked"
fi
fc_t0="$(sh_dev "date '+%Y-%m-%d %H:%M:%S'")"
fc_old="$(fc_pid)"
# A config Unbound cannot load keeps it down: the supervisor's restarts fail.
sh_dev "echo 'server:' >> /data/adb/unbound/custom.conf; echo '    this-is-not-an-option: yes' >> /data/adb/unbound/custom.conf"
if [ -n "$fc_old" ] && [ "$fc_old" != 0 ]; then
    sh_dev "kill -9 $fc_old"
else
    bad "fail closed: no pid of Unbound to kill (status: $(ctl status))"
fi
wait_until 30 "Unbound is down" fc_down
wait_until 30 "the kept redirect is logged" fc_kept_more
redirect_active && ok "the redirect stays while Unbound is down" || bad "redirect removed while Unbound is down"
# A real name, which the network's DNS would answer if the lookup leaked,
# and which no earlier stage looked up, so Android has no answer cached.
wait_until 60 "lookups fail instead of going to the network" unresolvable www.openbsd.org
[ -z "$login_uid" ] || wait_until 15 "the Wi-Fi login app reaches the network's DNS all the same" login_lookup www.freebsd.org || login_rules
redirect_active && ok "the redirect is still there after the lookup" || bad "redirect removed after the lookup"
kept="$(fc_kept)"; [ "$kept" = 1 ] && ok "the kept redirect is logged once for the outage" || bad "the kept redirect logged $kept times for one outage"
wait_until 10 "module list says DNS is blocked" desc_has "DNS is blocked until Unbound runs (falling back is off)"
sh_dev "sed -i '/this-is-not-an-option/d' /data/adb/unbound/custom.conf"
ctl restart >/dev/null
wait_until 60 "Unbound runs again" fc_up
# Another name looked up nowhere before, so the answer is Unbound's. It has to
# come from the domain's own servers: if it does not, what Unbound knows of
# them is printed, and a second such name (in .org too) decides.
fc_name=www.netbsd.org
if ! wait_quietly 30 resolves "$fc_name"; then
    echo "note: $fc_name does not resolve; what Unbound knows of it:"
    why_unresolved "$fc_name"
    fc_name=www.postgresql.org
fi
wait_until 30 "resolves through Unbound again ($fc_name)" resolves "$fc_name"
redirect_active && ok "the redirect is on" || bad "redirect gone after Unbound came back"
out="$(ctl settings-apply NETWORK_FALLBACK=1)"
echo "$out" | has '"applied":true' && ok "falling back on again" || bad "falling back on again: $out"
if [ "$v6_off" = 0 ]; then
    wait_until 30 "IPv6 DNS no longer blocked" status_has '"ipv6":"unsupported"'
fi
wait_until 30 "resolves with falling back on" resolves www.kernel.org
wait_until 20 "redirect on after the stage" redirect_active

say "Unbound running but unable to resolve (health check)"
# Android's network stays fine; only Unbound's own lookups are cut off, as
# on Wi-Fi that lets DNS through to its own servers only. DROP makes
# Unbound's sends fail at once instead of timing out.
default_network="$(sh_dev "dumpsys connectivity | grep -m 1 'Active default network'")"
case "$default_network" in
    *"network: "[0-9]*) ok "dumpsys names the default network ($default_network)" ;;
    *) echo "note: no 'Active default network' line in dumpsys; the fallback cannot tell whether there is a network" ;;
esac
cut_unbound() {
    for tables in iptables ip6tables; do
        for protocol in udp tcp; do
            for port in 53 853; do
                sh_dev "$tables -w $1 OUTPUT -m owner --uid-owner 3003 -p $protocol --dport $port -j DROP" >/dev/null 2>&1
            done
        done
    done
}

say "Unbound unable to resolve, the network's DNS servers answer (network DNS fallback)"
# The network's DNS servers, read from dumpsys by the module's own function.
nd_servers="$(sh_dev "UNBOUND_MODDIR=$MOD /data/adb/ksu/bin/busybox sh -c '. $MOD/lib/common.sh && . $MOD/lib/settings.sh \
    && . $MOD/lib/daemon.sh && . $MOD/lib/fallback.sh && netdns_read && echo \$net_dns'")"
case " $nd_servers " in
    *" 10.0.2.3 "*) ok "the network's DNS servers read from dumpsys ($nd_servers)" ;;
    *) bad "network DNS servers from dumpsys: '$nd_servers'"
       sh_dev "dumpsys connectivity | grep -E 'Active default network|DnsAddresses' | head -10" || true ;;
esac
# Unbound may reach only those, as on Wi-Fi that lets DNS through to its
# own servers only.
cut_unbound_except() {
    [ "$1" = -I ] && cut_unbound -I
    for server in $nd_servers; do
        case "$server" in *:*) tables=ip6tables ;; *) tables=iptables ;; esac
        for protocol in udp tcp; do
            sh_dev "$tables -w $1 OUTPUT -m owner --uid-owner 3003 -p $protocol -d $server --dport 53 -j ACCEPT" >/dev/null 2>&1
        done
    done
    [ "$1" = -D ] && cut_unbound -D
}
cut_unbound_except -I
in_netdns() { status_has '"network_dns":"10.0.2.3'; }
netdns_lookups() {
    for n in 1 2 3 4 5 6; do sh_dev "ping -c 1 -W 1 n$RANDOM$n.example.com >/dev/null 2>&1; true"; done
    in_netdns
}
# How long until Unbound's trouble is noticed at the latest: the supervisor
# looks once a minute, and the first look may come too soon to see it. Where
# nobody answers at all, it takes three looks in a row (_health_confirm in
# daemon.sh).
noticed=420
wait_until $noticed "network DNS fallback: switched" netdns_lookups
redirect_active && ok "network DNS fallback: the redirect stays" || bad "network DNS fallback: redirect removed"
status_has '"bypassed":false' && ok "network DNS fallback: not held off" || bad "held off: $(ctl status)"
wait_until 10 "module list says network DNS fallback" desc_has "[⚠ Network DNS fallback · Unbound cannot resolve here · "
# Names never looked up before in this test, so no cache answers for Unbound.
ctl block-add example.net >/dev/null
wait_until 30 "a blocked name stays blocked (example.net)" unresolvable example.net
ctl block-remove example.net >/dev/null
wait_until 30 "it resolves once unblocked (example.net)" resolves example.net
wait_until 30 "ordinary names resolve through the network's DNS" resolves www.python.org
# Each block edit reloaded Unbound, which drops the switch: made again.
redirect_active && in_netdns && ok "network DNS fallback: kept through reloads" \
    || bad "network DNS fallback after reloads: $(ctl status)"
cut_unbound_except -D
# Checks wait longer each time (up to 5 minutes); "redirect on" asks at once.
ctl redirect on >/dev/null
wait_until 60 "back to normal once Unbound resolves again" status_has '"network_dns":""'
wait_until 10 "nothing reported afterwards" nothing_reported || ctl status
wait_until 10 "module list says running again" desc_has "[Running · "

say "the same on a network that swallows lookups without a word"
# swallow_answers -I|-D: what other DNS servers send is dropped on the way in, so
# that nothing fails and no answer comes. (Dropped on the way out, as above,
# sends fail at once, and the lookups with them.) The redirect's own answers
# come from port 53 too, but through lo.
swallow_answers() {
    for tables in iptables ip6tables; do
        for protocol in udp tcp; do
            sh_dev "$tables -w $1 INPUT ! -i lo -p $protocol --sport 53 -j DROP" >/dev/null 2>&1
        done
    done
    for server in $nd_servers; do
        case "$server" in *:*) tables=ip6tables ;; *) tables=iptables ;; esac
        for protocol in udp tcp; do
            sh_dev "$tables -w $1 INPUT ! -i lo -p $protocol -s $server --sport 53 -j ACCEPT" >/dev/null 2>&1
        done
    done
}
# All at once: each waits for its answer in vain.
swallowed_lookups() {
    sh_dev 'for n in 1 2 3 4 5 6; do ping -c 1 -W 1 q$RANDOM$n.example.com >/dev/null 2>&1 & done; wait'
    in_netdns
}
swallow_answers -I
# Without a look at lookups that get no answer, this took over 10 minutes.
wait_until 240 "answers swallowed: switched to the network's DNS" swallowed_lookups
redirect_active && status_has '"bypassed":false' && ok "answers swallowed: the redirect stays" \
    || bad "answers swallowed: $(ctl status)"
wait_until 30 "answers swallowed: names resolve through the network's DNS" resolves www.ietf.org
swallow_answers -D
ctl redirect on >/dev/null
wait_until 60 "answers no longer swallowed: back to normal" status_has '"network_dns":""'

say "Unbound unable to resolve, and the network's DNS does not answer it either (held off)"
cut_unbound -I
held_off() { status_has '"bypassed":true'; }
# Lookups fail now; the supervisor reads Unbound's counters once a minute.
failing_lookups() {
    for n in 1 2 3 4 5 6; do sh_dev "ping -c 1 -W 1 h$RANDOM$n.example.com >/dev/null 2>&1; true"; done
    held_off
}
wait_until $noticed "redirect held off while Unbound cannot resolve" failing_lookups
# The status says so a moment before the rules go.
wait_until 10 "redirect rules removed meanwhile" redirect_inactive
ctl status | has '"health_error":"Unbound cannot resolve' && ok "status says why" || bad "status: $(ctl status)"
wait_until 10 "module list says Unbound cannot resolve" desc_has "[⚠ Not blocking · Unbound cannot resolve on this network, so apps use the network's DNS] "
wait_until 30 "apps resolve through the network's DNS meanwhile" resolves www.debian.org
cut_unbound -D
# Not at the next look, which may be minutes away: every 30 s the supervisor
# asks the network's servers whether that is over. Right after the cut, Unbound
# takes about 2 s to resolve the probe (it fetches the root's servers and keys
# again), and drops that reply (discard-timeout): the probe asks again, as a
# DNS client does.
wait_until 90 "redirect back once Unbound resolves again" redirect_active
status_has '"health_error":""' && ok "nothing reported once it resolves" || bad "still reported: $(ctl status)"
wait_until 30 "resolves through Unbound again" resolves www.kernel.org

say "network DNS fallback from DNS-over-TLS, and back (forward_add +t)"
ubdev() { sh_dev "$MOD/bin/unbound-control -c /data/adb/unbound/control.conf $*"; }
out="$(ctl settings-apply RESOLVER=quad9)"
echo "$out" | has '"applied":true' && ok "Quad9 set" || bad "Quad9: $out"
wait_until 30 "resolves over DNS-over-TLS" resolves www.gnu.org
ub_pid() { ctl status | sed -n 's/.*"pid":\([0-9]*\).*/\1/p'; }
pid_dot="$(ub_pid)"
cut_unbound_except -I
wait_until $noticed "network DNS fallback from DNS-over-TLS: switched" netdns_lookups
cut_unbound_except -D
ctl redirect on >/dev/null
wait_until 60 "back to DNS-over-TLS once Unbound resolves again" status_has '"network_dns":""'
ubdev list_forwards | has '9\.9\.9\.9' && ok "forwarding to Quad9 again" \
    || bad "forwards after the fallback: $(ubdev list_forwards)"
[ "$(ubdev get_option val-permissive-mode)" = no ] && ok "DNSSEC failures no longer let through" \
    || bad "val-permissive-mode: $(ubdev get_option val-permissive-mode)"
# grep -c exits 1 when it counts none, which pipefail would take for a failure.
[ "$(sh_dev "grep -c 'did not switch back from the network' /data/adb/unbound/log/module.log")" = 0 ] \
    && [ "$(ub_pid)" = "$pid_dot" ] && ok "switched back without a restart" \
    || bad "Unbound did not take forward_add +t and was restarted (pid $pid_dot -> $(ub_pid))"
wait_until 30 "resolves over DNS-over-TLS after the fallback" resolves www.fsf.org || why_unresolved www.fsf.org
out="$(ctl settings-apply RESOLVER=recursive)"
echo "$out" | has '"applied":true' && ok "back to recursive" || bad "back to recursive: $out"
wait_until 30 "resolves recursively again" resolves www.kernel.org

say "the server's name hidden by itself where the network cuts connections by it, and a warning where that does not help"
# cut_name -I|-D: Unbound's connections to port 853 with Quad9's name in the
# TLS hello are reset, as some firewalls do. On the Wi-Fi alone, if the phone is on
# it: mobile data is another network, which Android goes on using until it has
# checked the Wi-Fi, with lookups that Unbound answers. The stage before can have sent
# Android to mobile data for a moment: it gets a minute to come back.
cut_on=""; ! wait_quietly 60 android_wifi || cut_on="-o wlan0"
cut_name() {
    for tables in iptables ip6tables; do
        sh_dev "$tables -w $1 OUTPUT $cut_on -m owner --uid-owner 3003 -p tcp --dport 853 -m string --string quad9.net --algo kmp \
            -j REJECT --reject-with tcp-reset 2>&1 && echo done"
    done
}
# cut_dot -I|-D: nothing reaches port 853.
cut_dot() {
    for tables in iptables ip6tables; do
        sh_dev "$tables -w $1 OUTPUT -m owner --uid-owner 3003 -p tcp --dport 853 -j DROP" >/dev/null 2>&1
    done
}
failing_dot() {
    for n in 1 2 3 4 5 6; do sh_dev "ping -c 1 -W 1 s$RANDOM$n.example.com >/dev/null 2>&1; true"; done
}
network_has() { case "$(ctl network)" in *"$1"*) return 0 ;; esac; return 1; }
name_hidden() { failing_dot; network_has '"name_hidden":true'; }
dot_blocked() { failing_dot; network_has '"dot_blocked":true'; }
# The dump is large: read all of it before looking (see posted, below).
notified_blocked() {
    case "$(sh_dev "dumpsys notification --noredact")" in *"This network blocks encrypted DNS"*) return 0 ;; esac
    return 1
}
# Android lets no script take a notification back, and the stage before cuts
# all of port 853: long enough for the module to say so, sometimes.
said_blocked() { sh_dev "grep -cE \"notify: This network blocks|hiding the server's name did not help\" /data/adb/unbound/log/module.log"; }
# Networks remembered (hidename.known), and how often the name was hidden from
# memory and because lookups had failed.
known_networks() { sh_dev "cut -f2- /data/adb/unbound/hidename.known 2>/dev/null; true"; }
remembered() { [ -n "$known" ] && known_networks | has -xF -- "$known"; }
logged_times() { sh_dev "grep -c \"$1\" /data/adb/unbound/log/module.log"; }
from_memory() { logged_times "before, so the name is hidden from the start"; }
found_out() { logged_times "with the name hidden, Unbound resolves again"; }
recalled() { [ "$(from_memory)" -gt "$recalled_before" ]; }
no_longer() { [ "$(logged_times "no longer blocks encrypted DNS by the server's name")" -gt "$no_longer_before" ]; }
checked_again() { [ "$(logged_times "network check: ")" -gt "$checks_before" ]; }
# wifi_again WHAT [COMMAND]: the phone leaves the Wi-Fi and comes back: a new
# connection, with an id of its own. Meanwhile it is on mobile data, if this emulator
# has any, and COMMAND is run on it.
wifi_again() {
    local since
    recalled_before="$(from_memory)"; found_before="$(found_out)"; checks_before="$(logged_times "network check: ")"
    no_longer_before="$(logged_times "no longer blocks encrypted DNS by the server's name")"
    sh_dev "svc wifi disable"
    ! wait_quietly 30 android_mobile || wait_until 40 "$1: elsewhere the name is sent" network_has '"name_hidden":false'
    [ -z "${2:-}" ] || sh_dev "$2"
    sh_dev "svc wifi enable"
    wait_quietly 90 android_wifi || { echo "note: $1: Wi-Fi did not come back"; net_diag; }
    since=$SECONDS
    wait_until 35 "$1: hidden from the start" recalled || { known_networks; net_diag; }
    echo "     $((SECONDS - since)) s after Android used that Wi-Fi"
    [ "$(found_out)" = "$found_before" ] && ok "$1: no lookup had to fail for it" || bad "$1: found out anew"
}
out="$(cut_name -I)"
case "$out" in
    done*) ok "this kernel can cut connections by the server's name" ;;
    *) bad "iptables -m string: $out" ;;
esac
out="$(ctl settings-apply RESOLVER=quad9)"
echo "$out" | has '"applied":true' && ok "Quad9 set" || bad "Quad9: $out"
said0="$(said_blocked)"
wait_until $noticed "cut by name: the name is hidden by itself" name_hidden
wait_until 30 "cut by name: resolves over DNS-over-TLS" resolves www.gnu.org
# The name is hidden a moment before the rest is cleared.
wait_until 10 "cut by name: Unbound itself answers, nothing reported" nothing_reported || ctl status
wait_until 10 "cut by name: module list says running" desc_has "[Running · Quad9"
said1="$(said_blocked)"
[ "${said1:-0}" -le "${said0:-0}" ] && ok "cut by name: no warning" || bad "cut by name: a warning, though hiding helped ($said0 -> $said1 in the log)"
known="$(known_networks)"
echo "     remembered: $known"
if [ -z "$cut_on" ] || ! android_wifi; then
    echo "note: not on Wi-Fi; skipped leaving a remembered network and coming back"
elif [ "${known#wifi }" = "$known" ]; then
    bad "cut by name: the Wi-Fi is not remembered"; net_diag
else
    ok "cut by name: the Wi-Fi is remembered by its name"
    ctl diag | has -F "${known#wifi }" && bad "the diagnostics name the Wi-Fi" || ok "the diagnostics do not name it"
    wifi_again "back on a Wi-Fi that cuts by name"
    wait_until 30 "back on it: resolves over DNS-over-TLS" resolves www.debian.org
    wait_until 60 "back on it: the network is checked" checked_again
    sleep 3; network_has '"name_hidden":true' && ok "back on it: still so, still hidden" || bad "back on it: $(ctl network)"
fi
cut_dot -I
wait_until $noticed "port 853 blocked too: said to block encrypted DNS" dot_blocked
remembered && bad "port 853 blocked: still remembered" || ok "port 853 blocked: the network is forgotten"
wait_until 10 "port 853 blocked: module list says so" desc_has "[⚠ Network DNS fallback · This network blocks encrypted DNS · "
status_has "hiding the server's name did not help, so the network's DNS servers answer" && ok "port 853 blocked: status says why" \
    || bad "port 853 blocked: status: $(ctl status)"
wait_until 20 "port 853 blocked: a notification" notified_blocked
wait_until 30 "port 853 blocked: ordinary names resolve through the network's DNS" resolves www.python.org
cut_dot -D
cut_name -D >/dev/null
ctl redirect on >/dev/null
wait_until 60 "nothing cut: back to DNS-over-TLS" status_has '"network_dns":""'
wait_until 10 "nothing cut: the name is sent again, nothing said" network_has '"name_hidden":false,"dot_blocked":false' || ctl network
# A Wi-Fi that is remembered, but blocks nothing any more.
if [ "${known#wifi }" != "$known" ] && android_wifi; then
    wifi_again "back on a Wi-Fi that no longer cuts" \
        "printf '%s\t%s\n' \"\$(date +%s)\" '$known' > /data/adb/unbound/hidename.known"
    checked_since=$SECONDS
    wait_until 60 "no longer cut: the name is sent again" no_longer
    echo "     $((SECONDS - checked_since)) s later"
    network_has '"name_hidden":false' && ! remembered && ok "no longer cut: forgotten" || bad "no longer cut: $(known_networks); $(ctl network)"
fi
sh_dev "grep -E 'health:|network check:|notify:' /data/adb/unbound/log/module.log | tail -n 24" || true
out="$(ctl settings-apply RESOLVER=recursive)"
echo "$out" | has '"applied":true' && ok "back to recursive" || bad "back to recursive: $out"
wait_until 30 "resolves recursively again" resolves www.kernel.org

# The same with an Unbound just restarted (settings changes reload it).
ctl restart >/dev/null
wait_until 30 "redirect back after a restart" redirect_active
say "held off right after a restart, and Unbound itself once the cut is lifted"
cut_unbound -I
wait_until $noticed "redirect held off (just after a restart)" failing_lookups
cut_unbound -D
wait_until 90 "redirect back (just after a restart)" redirect_active
status_has '"health_error":""' && status_has '"network_dns":""' \
    && ok "Unbound itself resolves again, not the network's DNS" \
    || bad "after a restart, not back to Unbound itself: $(ctl status)"
wait_until 30 "resolves through Unbound again (just after a restart)" resolves www.kernel.org

say "redirect toggle (Action button)"
# What the Action button printed goes in the failure, so a CI log shows it.
action() { sh_dev "ASH_STANDALONE=1 /data/adb/ksu/bin/busybox sh $MOD/action.sh 2>&1; echo \"exit \$?\""; }
out="$(action)"
case "$out" in *"redirect: off"*) ok "action turns redirect off" ;; *) bad "action off: $out" ;; esac
redirect_inactive && ok "rules removed" || bad "rules still there"
wait_until 10 "module list says the redirect is off" desc_has "[Redirect off · "
out="$(action)"
case "$out" in *"redirect: on"*) ok "action turns redirect on" ;; *) bad "action on: $out" ;; esac
wait_until 10 "module list says running again" desc_has "[Running · "

say "notification (cmd notification post, as the shell user)"
# A problem has to last 10 minutes before it is posted; post one directly
# with the supervisor's own function, the way it does.
out="$(sh_dev "UNBOUND_MODDIR=$MOD /data/adb/ksu/bin/busybox sh -c '. $MOD/lib/common.sh && . $MOD/lib/daemon.sh \
    && android_sdk=\$(getprop ro.build.version.sdk) && notify_post \"Unbound DNS smoke test\" \"Posted by the emulator smoke test.\"; echo rc=\$?'")"
[ "$out" = "rc=0" ] && ok "posted" || bad "notify_post: $out"
# The dump is large: read all of it before looking. grep -q stops reading at
# the first match, and with pipefail the cut-off adb counts as a failure.
notif_dump() { sh_dev "dumpsys notification --noredact"; }
posted() { notif_dump | grep 'tag=unbound-dns' | has 'pkg=com.android.shell'; }
wait_until 10 "Android shows it, from the Shell app, with the module's tag" posted
notifications="$(notif_dump)"
case "$notifications" in
    *"Unbound DNS smoke test"*) ok "with its title" ;;
    *) bad "title not found in dumpsys notification:
$(printf '%s\n' "$notifications" | grep -A 40 'tag=unbound-dns' | head -n 60)" ;;
esac

say "rules removed by something else"
# The supervisor looks with iptables-save (no xtables lock); make sure that
# sees the jump on Android.
sh_dev "iptables-save -t nat" | has -x -- "-A OUTPUT -j UNBOUND_DNS" \
    && ok "iptables-save shows the redirect jump" || bad "iptables-save does not show the jump"
sh_dev "iptables -w -t nat -D OUTPUT -j UNBOUND_DNS"
redirect_inactive && ok "redirect jump deleted" || bad "could not delete the jump"
wait_until 40 "redirect put back within a poll" redirect_active
restore_logged() { sh_dev "grep -c 'put back our rules that were removed: iptables/UNBOUND_DNS' /data/adb/unbound/log/module.log" | has -v '^0'; }
wait_until 10 "restore logged" restore_logged

say "an app removed while the module runs, with a DNS server at home"
! home_set || wait_until 20 "the DNS server at home answers" home_answers
app_removed "the module running"
if home_set; then
    wait_until 20 "it still does" home_answers
    home_exceptions "an app removed"
fi

say "hot install (hotinstall.sh run as KernelSU runs it)"
# KernelSU runs hotinstall.sh like a boot script, through its busybox, with
# stdin /dev/null and SIGPIPE ignored, and waits at most 30 s. The supervisor
# that takes over must then work as one started at boot does: one of it,
# idle between passes, its passes going on (local names follow Wi-Fi), and
# SIGTERM stopping it cleanly.
adb push "$(dirname "$0")/procs.sh" /data/local/tmp/procs.sh >/dev/null
procs() { sh_dev "sh /data/local/tmp/procs.sh"; }
# The CPU ticks of every process running the supervisor's script.
daemon_cpu() { procs | awk '/ctl\.sh daemon/ { sub(/^cpu=/, "", $4); n += $4 } END { print n + 0 }'; }
ho_pid() { sh_dev "cat /data/adb/unbound/run/daemon.pid 2>/dev/null" | tr -dc 0-9; }
ho_new() { local pid; pid="$(ho_pid)"; [ -n "$pid" ] && [ "$pid" != "$ho_old" ] && sh_dev "test -d /proc/$pid"; }
ho_gone() { ! sh_dev "test -d /proc/$ho_sup"; }
ho_old="$(ho_pid)"
# What r7 left in Android's table if its supervisor was killed: Unbound's
# user, in a block Android does not know of.
if lnp_on; then
    sh_dev "$lnp_tool put $lnp_table 2 77 4398046511104"
    out="$(lnp_block2)"
    [ "$out" = "2 77 4398046511104" ] && ok "r7's entry is in Android's table" || bad "r7's entry could not be put in Android's table: $out"
fi
sh_dev "trap '' PIPE; cd $MOD && ASH_STANDALONE=1 timeout 30 /data/adb/ksu/bin/busybox sh $MOD/hotinstall.sh </dev/null >/dev/null 2>&1"
wait_until 90 "a new supervisor took over" ho_new
wait_until 90 "Unbound runs under it" fc_up
ho_sup="$(ho_pid)"
sleep 30                                    # its first passes
# Another supervisor: a process running its script whose parent does not (a
# fork of one, as Unbound's keeper, keeps its command line).
ho_others="$(procs | awk -v expected="$ho_sup" '/ctl\.sh daemon/ { found[$1] = 1; parent[$1] = substr($3, 6) }
    END { for (pid in found) if (pid != expected && !(parent[pid] in found)) print pid }')"
[ -z "$ho_others" ] && ok "one supervisor" || bad "another supervisor beside $ho_sup: $ho_others"
ho_c0="$(daemon_cpu)"; sleep 30; ho_c1="$(daemon_cpu)"
# 30 s at 100 ticks a second: 300 would be 10% of a core.
if [ "$((ho_c1 - ho_c0))" -lt 300 ]; then
    ok "the supervisor is idle between passes ($((ho_c1 - ho_c0)) ticks in 30 s)"
else
    bad "the supervisor used $((ho_c1 - ho_c0)) ticks in 30 s"
    procs
    echo "--- its system call now: $(sh_dev "cat /proc/$ho_sup/syscall")"
fi
# ctl.sh redirect waits for a pass: passes go on.
ctl redirect off >/dev/null
wait_until 40 "its passes go on (redirect off)" redirect_inactive
ctl redirect on >/dev/null
wait_until 40 "its passes go on (redirect on)" redirect_active
# Its passes read the network too: local names follow Wi-Fi going and coming.
if ln_asking; then
    sh_dev "svc wifi disable"
    wait_until 60 "local names: off once Wi-Fi is off (after the takeover)" ln_off
    sh_dev "svc wifi enable"
    asks_again "after the takeover"
else
    echo "note: local names not asking a Wi-Fi's server now; skipped that check after the takeover"
fi
if lnp_on; then
    out="$(lnp_block2)"
    [ "$out" = none ] && ok "r7's entry in Android's table is gone" || bad "r7's entry is still in Android's table: $out"
fi
if home_set; then
    wait_until 40 "the DNS server at home answers (after the takeover)" home_answers || { echo "     answer: $hs_out"; lnp_diag; }
    home_exceptions "after the takeover"
fi
app_removed "after a hot install"
sh_dev "svc wifi enable" || true
ho_t1="$(sh_dev "date '+%Y-%m-%d %H:%M:%S'")"    # the old supervisor logged its own stop
sh_dev "kill $ho_sup"
wait_until 30 "SIGTERM stops it" ho_gone
ho_stopped() { sh_dev "cat /data/adb/unbound/log/module.log" | awk -v since="$ho_t1" 'substr($0, 1, 19) >= since && /daemon: stopped/ { found = 1 } END { exit !found }'; }
ho_stopped && ok "it logs daemon: stopped" || bad "no daemon: stopped after SIGTERM"
fc_down && ok "no Unbound left behind" || bad "Unbound left running after SIGTERM (status: $(ctl status))"
if [ "$FAILS" -gt 0 ]; then echo "--- processes"; procs; fi
ho_gone || sh_dev "kill -9 $ho_sup"
ctl start >/dev/null
wait_until 60 "running again after the hot install stage" redirect_active

say "Private DNS turned on by hand while the module runs"
# With a server's name Android asks no other, and the module refuses port 853 to all
# but Unbound: lookups fail. Android 17 also finds the server's address for DNS over
# HTTP/3, if it has one (DDR): then they go there, around Unbound. Android's resolver
# looks into its own cache before all that: so each lookup is of another name.
private_dns() { sh_dev "settings put global private_dns_specifier one.one.one.one; settings put global private_dns_mode $1"; }
fresh="www.w3.org www.gnome.org www.kde.org www.perl.org www.php.net www.ruby-lang.org www.rust-lang.org www.haskell.org www.lua.org
www.nginx.org www.sqlite.org www.gimp.org www.blender.org www.videolan.org www.libreoffice.org www.eff.org"
looks_up() { local name; read -r name fresh <<<"$(echo $fresh)"; resolves "${name:-www.eff.org}"; }
all_fail() { for n in 1 2 3; do ! looks_up || return 1; done; }
dot_refused() { sh_dev "for t in iptables ip6tables; do \$t -w -L UNBOUND_DOT -v -n -x 2>/dev/null; done" | awk '/dpt:853/ { n += $1 } END { print n + 0 }'; }
refused_more() { [ "$(dot_refused)" -gt "$refused_before" ]; }
over_https() { sh_dev "dumpsys dnsresolver" | has "PrivateDns={[^}]*:443/one.one.one.one} state=success"; }
private_dns_does() { if over_https; then outcome="go around Unbound, over HTTPS"; elif all_fail; then outcome=fail; else return 1; fi; }
home_says() { ctl network | has 'Private DNS is on: set it to Off'; }
on_wifi_before=0; ! android_wifi || on_wifi_before=1
refused_before="$(dot_refused)"
private_dns hostname
wait_until 30 "a server's name: Android is refused port 853" refused_more
outcome="do neither"
wait_until 60 "a server's name: lookups fail, or go around Unbound" private_dns_does || sh_dev "dumpsys dnsresolver | grep -iE 'private|doh|valid' | head -n 30"
echo "     here they $outcome"
home_says && ok "a server's name: Home says to set it to Off" || bad "a server's name: $(ctl network)"
private_dns opportunistic
wait_until 60 "Automatic: names resolve" looks_up
wait_until 20 "Automatic: Unbound is asked (dns.google does not exist)" unresolvable dns.google
home_says && ok "Automatic: Home says to set it to Off" || bad "Automatic: $(ctl network)"
private_dns off
wait_until 60 "off again: names resolve" looks_up
sh_dev "settings delete global private_dns_specifier" >/dev/null
[ "$on_wifi_before" = 0 ] || wait_quietly 60 android_wifi || { echo "note: Android does not use the Wi-Fi again"; net_diag; }

say "disable in manager"
case "$(sh_dev "cat /data/adb/unbound/log/module.log")" in
    *"inotifyd not available"*) bad "inotifyd watcher did not start" ;;
    *) ok "inotifyd watcher running" ;;
esac
# Google turns it on just now: the module's value still counts, until it is gone.
sh_dev "device_config put $tab_flag 1" >/dev/null
tab_is "$tab_on" && ok "sign-in pages: $tab_on, whatever Google's value" || bad "the flag for sign-in pages: $tab_now, not $tab_on"
sh_dev "touch $MOD/disable"
wait_until 5 "redirect removed when disabled" redirect_inactive
wait_until 10 "module list shows the description alone once disabled" desc_plain
wait_until 10 "sign-in pages: Google's value counts again" tab_is 1 || { echo "     it is $tab_now; the phone's own:"; sh_dev "device_config list_local_overrides"; }
[ -z "$(sh_dev "grep LOGIN_TAB /data/adb/unbound/settings.conf")" ] && ok "sign-in pages: nothing left in the settings" || bad "LOGIN_TAB_OFF left in the settings"
wait_until 10 "private dns restored" sh -c "[ \"\$(adb shell settings get global private_dns_mode | tr -d '\r')\" = opportunistic ]"
resolves www.google.com && ok "DNS works after disable" || bad "DNS after disable"
! lnp_on || wait_until 10 "no exception left once disabled" home_closed || lnp_diag

if [ "$api" -ge 36 ]; then
    say "a Wi-Fi with a sign-in page: the login app or the browser"
    # The phone answers Android's check itself, like such a Wi-Fi's page would.
    sh_dev "cat > /data/local/tmp/portal.sh <<'X'
IFS= read -r req; ua=
while IFS= read -r h; do
    h=\"\${h%?}\"; [ -n \"\$h\" ] || break
    case \"\$h\" in [Uu]ser-[Aa]gent:*) ua=\"\$h\" ;; esac
done
echo \"\${req%?} | \$ua\" >> /data/local/tmp/portal.log
case \"\$req\" in
    *' /login '*) b='<html><title>Pretend page</title>Sign in here</html>'
        printf 'HTTP/1.1 200 OK\\r\\nContent-Type: text/html\\r\\nContent-Length: %s\\r\\nConnection: close\\r\\n\\r\\n%s' \${#b} \"\$b\" ;;
    *) printf 'HTTP/1.1 302 Found\\r\\nLocation: http://127.0.0.1:8765/login\\r\\nContent-Length: 0\\r\\nConnection: close\\r\\n\\r\\n' ;;
esac
X
        : > /data/local/tmp/portal.log
        $hs_bb setsid $hs_bb nc -ll -p 8765 -e $hs_bb sh /data/local/tmp/portal.sh >/dev/null 2>&1 </dev/null &
        settings put global captive_portal_http_url http://127.0.0.1:8765/generate_204
        settings put global captive_portal_https_url https://127.0.0.1:8766/generate_204"
    top_app() { sh_dev "dumpsys activity activities" | sed -n 's/.*topResumedActivity=[^ ]* [^ ]* \([^ ]*\).*/\1/p' | head -n 1; }
    # signin_open: the Wi-Fi anew, then what a tap on Android's "Sign in to
    # network" notification sends: a broadcast with a name of its own for each
    # network, both numbers in it sometimes negative. (Tapping itself did not
    # always arrive.) $on_top: what is on top some seconds later, as the login
    # app opens first in either case.
    signin_open() {
        local action=""
        on_top="nothing: Android sees no sign-in page"
        sh_dev "am force-stop com.android.chrome; am force-stop com.google.android.captiveportallogin
            input keyevent KEYCODE_WAKEUP; wm dismiss-keyguard; input keyevent KEYCODE_HOME
            svc wifi disable; sleep 3; : > /data/local/tmp/portal.log; logcat -c; svc wifi enable"
        for _ in $(seq 30); do
            sleep 1
            # Only what is listened for now ("Action:"): those of earlier
            # networks stay in the list of what was sent.
            action="$(sh_dev "dumpsys activity broadcasts" | sed -nE 's/^ *Action: "(android\.net\.netmon\.launchCaptivePortalApp_-?[0-9]+_-?[0-9]+)".*/\1/p' | tail -n 1)"
            [ -z "$action" ] || [ "$action" = "$signin_last" ] || break
        done
        [ -n "$action" ] && [ "$action" != "$signin_last" ] || return 1
        signin_last="$action"
        sleep 2
        signin_sent="$(sh_dev "am broadcast -a $action 2>&1" | tr '\n' ' ')"
        for _ in $(seq 20); do
            sleep 1; on_top="$(top_app)"
            case "$on_top" in *captiveportallogin*|*chrome*) sleep 8; on_top="$(top_app)"; return 0 ;; esac
        done
        return 1
    }
    signin_diag() {
        echo "     sent: ${signin_sent:-nothing}"
        sh_dev "dumpsys activity broadcasts" | grep -a 'netmon' | sort -u | head -n 4 | cut -c1-200 | sed 's/^/     /' || true
        sh_dev "cat /data/local/tmp/portal.log; device_config get $tab_flag; dumpsys connectivity | grep -oE 'ni\{WIFI[^}]*\}|CAPTIVE_PORTAL' | sort | uniq -c
            logcat -d | grep -iE 'captive|ActivityTaskManager: (START|Background)|AndroidRuntime' | grep -v 'adbd' | tail -n 40" | cut -c1-330 | sed 's/^/     /'
    }
    page_seen() { sh_dev "cat /data/local/tmp/portal.log" | has '^GET /login '; }
    signin_sent=""; signin_last=""
    # Without the module, to see that this Android does open the browser.
    sh_dev "device_config put $tab_flag 1" >/dev/null
    signin_open
    case "$on_top" in
        *chrome*) ok "without the module: the browser opens it" ;;
        *) echo "note: without the module the browser does not open it here either, so the next check says little: $on_top"; signin_diag ;;
    esac
    sh_dev "rm -f $MOD/disable; ASH_STANDALONE=1 /data/adb/ksu/bin/busybox sh $MOD/service.sh"
    wait_until 60 "the module on again, the flag at -1" tab_is -1
    sh_dev "device_config put $tab_flag 1" >/dev/null
    signin_open
    case "$on_top" in
        *captiveportallogin*)
            ok "with the module: the login app keeps it"
            wait_until 10 "and shows the page" page_seen || signin_diag ;;
        *)
            bad "with the module: on top: $on_top"; signin_diag
            sh_dev "touch $MOD/disable"; wait_quietly 20 tab_is 1
            signin_open; echo "note: without the module once more: $on_top"; signin_diag ;;
    esac
fi

dumped=0
dump_failed() { [ "$FAILS" = "$dumped" ] || { dumped=$FAILS; net_diag; dump_logs; }; }
dump_failed

# Last, as Android itself is not the same after it: its system process ends while
# the module has an exception in its table. Restarted on purpose, as root managers
# do for a "soft reboot": the exception comes back. After a crash it does not,
# until the owner allows it. The crash is r7's: an app removed while the table of
# permissions has an entry that Android did not make. (So this shows, too, that
# app_removed above would see one.)
if lnp_on && home_set; then
    say "Android's system process restarted, with a DNS server at home"
    sh_dev "settings delete global captive_portal_http_url; settings delete global captive_portal_https_url; svc wifi disable; sleep 3; svc wifi enable" >/dev/null
    wait_until 90 "the DNS server at home answers" home_answers || { echo "     answer: $hs_out"; lnp_diag; }
    home_exceptions "before it"
    m0="$(sh_dev "wc -l < /data/adb/unbound/log/module.log" | tr -dc 0-9)"
    home_said() { since module "$m0" | has "local networks: $1"; }
    server="$(server_pid)"
    sh_dev "setprop ctl.restart zygote"
    wait_until 240 "Android is back" server_back "$server"
    wait_until 60 "the module saw it restart" home_said "Android's system process was restarted"
    status_has '"localnet_off":false' && ok "and took it for no crash" || bad "taken for a crash: $(sh_dev "cat /data/adb/unbound/localnet.off")"
    sh_dev "svc wifi enable"
    wait_until 120 "the DNS server at home answers again" home_answers || { echo "     answer: $hs_out"; lnp_diag; }
    home_exceptions "after it"
    wait_until 60 "the redirect is there" redirect_active

    say "Android's system process crashes, with a DNS server at home"
    sleep 20                            # the package manager has more to do
    server="$(server_pid)"
    if app_in; then
        sh_dev "logcat -b crash -c; $lnp_tool put $lnp_table 2 77 4398046511104"
        app_gone
        server_died() { server_trace | has forEachUidPermission; }
        if wait_quietly 60 server_died; then
            sh_dev "$lnp_tool drop $lnp_table 2"
            ok "with r7's entry there, it crashes as an app is removed (pid $server)"
            server_trace | sed 's/^/     /'
            wait_until 60 "the exception goes at once" home_closed || echo "     open: $(lnp_open)"
            wait_until 240 "Android is back after the crash" server_back "$server"
            wait_until 60 "the module takes no chances: no exceptions any more" status_has '"localnet_off":true'
            sh_dev "cat /data/adb/unbound/localnet.off" | sed 's/^/     /'
            sh_dev "svc wifi enable"
            home_kept_off() { android_wifi && kept_off 3003 $home; }
            wait_until 120 "back on that Wi-Fi, Unbound's user is kept off" home_kept_off || { echo "     ping: $ln_out"; lnp_diag; }
            home_closed && ok "no exception there" || bad "exceptions after the crash: $(lnp_open)"
            home_answers && bad "the DNS server at home answers all the same" || ok "so the DNS server at home does not answer"
            ctl localnet-allow >/dev/null
            wait_until 60 "allowed again by the owner: it answers" home_answers || { echo "     answer: $hs_out"; lnp_diag; }
            home_exceptions "allowed again"
        else
            echo "note: this Android lives through r7's entry (pid $server, now $(server_pid)): $app_out"
        fi
    else
        bad "the test's own app: $app_out"
    fi
    since module "$m0" | grep 'local networks' | sed 's/^/     /'
    dump_failed
fi

if [ "$FAILS" -gt 0 ]; then
    echo "emulator smoke test: $FAILS failed:$FAILED"
    exit 1
fi
echo "emulator smoke test: all passed"
