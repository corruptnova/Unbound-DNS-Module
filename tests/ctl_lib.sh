# shellcheck shell=sh
# Shared by tests/test_ctl*.sh: ctl.sh against fake iptables / settings /
# unbound / curl (tests/stubs), and the helpers more than one of them uses.
. "${TESTS_DIR:-$(dirname "$0")}/lib.sh"

MOD="$TMP/module"
cp -R "$REPO_DIR/module" "$MOD"
mkdir -p "$MOD/bin"
cp "$TESTS_DIR"/stubs/bin/* "$MOD/bin/"
printf 'abi=x86_64\nunbound=1.26.2 openssl=3.5.9\n' > "$MOD/bin/BUILDINFO"
BASE="Private resolver. Open the WebUI."
printf 'id=unbound-dns\nversion=v1.26.2-r1\ndescription=%s\nupdateJson=https://example.org/u.json\n' \
    "$BASE" > "$MOD/module.prop"

export STUB_STATE="$TMP/state"
export UNBOUND_MODDIR="$MOD" UNBOUND_DATA="$TMP/data" UNBOUND_APPDATA="$TMP/appdata" UNBOUND_USERDATA="$TMP/userdata" UNBOUND_USERDE="$TMP/userde"
export UNBOUND_NO_BUSYBOX_REEXEC=1 UNBOUND_POLL=1 UNBOUND_START_TIMEOUT=5 UNBOUND_APPLY_TIMEOUT=10
# Where nobody answers, the redirect is held off at the first look, not the
# third (test_ctl_silence.sh has that).
export UNBOUND_HEALTH_LOOKS=1
export UNBOUND_IF_INET6="$TMP/if_inet6" UNBOUND_CA_BUNDLE="$TMP/ca.pem"
export UNBOUND_FIB_TRIE="$TMP/fib_trie"
export UNBOUND_IP=false                 # never this machine's own routing rules
# The phone forwards for nobody (no hotspot), whatever this machine does.
export UNBOUND_SYSNET="$TMP/sysnet"; mkdir -p "$UNBOUND_SYSNET/ipv4"; echo 0 > "$UNBOUND_SYSNET/ipv4/ip_forward"
export UNBOUND_PROC_NET_UDP="$STUB_STATE/proc_net_udp"
export UNBOUND_PIDOF="$TESTS_DIR/stubs/pidof"  # by path: busybox has its own
export UNBOUND_RT_TABLES="$TMP/rt_tables"
mkdir -p "$TMP/cg/v2" "$TMP/cg/acct"; : > "$TMP/cg/v2/cgroup.procs"; : > "$TMP/cg/acct/cgroup.procs"
export UNBOUND_CGROUPS="$TMP/cg/v2 $TMP/cg/acct $TMP/cg/missing"
export PATH="$TESTS_DIR/stubs:$PATH"
mkdir -p "$STUB_STATE/www" "$STUB_STATE/settings" "$TMP/appdata/com.android.captiveportallogin"
# The same app for a second user on the phone (its own uid).
mkdir -p "$TMP/userdata/10/com.android.captiveportallogin"; chown 1010099 "$TMP/userdata/10/com.android.captiveportallogin"
echo hostname > "$STUB_STATE/settings/private_dns_mode"
echo dns.example.net > "$STUB_STATE/settings/private_dns_specifier"
echo "fake" > "$TMP/ca.pem"
printf '00000000000000000000000000000001 01 80 10 80       lo\n' > "$TMP/if_inet6"
cat > "$TMP/fib_trie" <<'EOF'
Main:
  +-- 0.0.0.0/0 3 0 5
     +-- 192.168.1.0/24 2 0 2
        |-- 192.168.1.0
           /32 link BROADCAST
           /24 link UNICAST
        |-- 192.168.1.23
           /32 host LOCAL
        |-- 192.168.1.255
           /32 link BROADCAST
EOF

ctl() { sh "$MOD/ctl.sh" "$@"; }
# wake: what ctl.sh does after a change: the supervisor looks at once.
wake() { ( . "$MOD/lib/common.sh"; wake_daemon ); }
# supervisors: how many supervisors (ctl.sh daemon) of this test run. Their
# forks (Unbound's keeper; with busybox, a sleep) keep their command line:
# one whose parent is a supervisor is not counted, nor one gone meanwhile.
supervisors() {
    local cmdline pids=" " pid parent count=0
    for cmdline in /proc/[0-9]*/cmdline; do
        case "$(tr '\0' ' ' 2>/dev/null < "$cmdline")" in
            *"$MOD/ctl.sh daemon "*) pid="${cmdline#/proc/}"; pids="$pids${pid%/cmdline} " ;;
        esac
    done
    for pid in $pids; do
        parent="$(awk '{ sub(/.*\) /, ""); print $2 }' "/proc/$pid/stat" 2>/dev/null)"
        [ -n "$parent" ] || continue                # ended meanwhile
        case "$pids" in *" $parent "*) ;; *) count=$((count + 1)) ;; esac
    done
    echo "$count"
}
DATA="$UNBOUND_DATA"
nat() { cat "$STUB_STATE/$1/nat/$2" 2>/dev/null; }

# wait_for SECONDS CMD...: poll until CMD succeeds.
wait_for() {
    local tries_left=$(($1 * 5))
    shift
    while [ "$tries_left" -gt 0 ]; do "$@" && return 0; sleep 0.2; tries_left=$((tries_left - 1)); done
    return 1
}
# passes [N]: N whole passes of the supervisor (1) since now, so a check that
# something never happens has given it the chance, however slow the machine.
# It asks as "ctl.sh redirect" does, and wakes it (a section may poll only
# every 60 s): a pass takes run/redirect.asked up as it begins and drops
# run/redirect.seen once its redirect is set; one asked for after the last
# ended begins after it. Fails after 30 s without one.
passes() {
    local passes_left=$(( ${1:-1} + 1 ))
    while [ "$passes_left" -gt 0 ]; do
        : > "$DATA/run/redirect.asked"; wake
        wait_for 30 eval '[ ! -e "$DATA/run/redirect.asked" ] && [ ! -e "$DATA/run/redirect.seen" ]' \
            || { fail "a pass of the supervisor within 30 s"; return 1; }
        passes_left=$((passes_left - 1))
    done
}
# dies_and_starts SECONDS: Unbound dies; returns once the next one has been
# started, which answers only after that long.
dies_and_starts() {
    local pid_before
    pid_before="$(cat "$DATA/run/unbound.pid")"
    echo "$1" > "$STUB_STATE/start-delay"; kill "$pid_before"
    wait_for 10 eval '[ -s "$DATA/run/unbound.pid" ] && [ "$(cat "$DATA/run/unbound.pid")" != "'"$pid_before"'" ]' \
        || fail "Unbound died: the next one is started"
}
# live_jumps: our jumps in OUTPUT now, as FAMILY/CHAIN words.
live_jumps() {
    local family
    for family in iptables ip6tables; do
        cat "$STUB_STATE/$family/nat/OUTPUT" "$STUB_STATE/$family/filter/OUTPUT" 2>/dev/null \
            | sed -n "s|^-j \(UNBOUND_[A-Z0-9]*\)$|$family/\1|p"
    done | tr '\n' ' '
}
# flushed_live MARK LIVE: the calls after MARK that emptied one of our
# chains while OUTPUT still jumped to it. LIVE: live_jumps at MARK.
flushed_live() {
    calls_after "$1" | awk -v live="$2" '
        BEGIN { count = split(live, jump, " "); for (i = 1; i <= count; i++) in_use[jump[i]] = 1 }
        $1 == "iptables" || $1 == "ip6tables" {
            action = ""; chain = ""; target = ""
            for (i = 2; i < NF; i++) {
                if ($i ~ /^-[ADFI]$/) { action = $i; chain = $(i + 1) }
                if ($i == "-j") target = $(i + 1)
            }
            if (chain == "OUTPUT" && target ~ /^UNBOUND_/) {
                if (action == "-D") delete in_use[$1 "/" target]
                else if (action == "-I" || action == "-A") in_use[$1 "/" target] = 1
            } else if (action == "-F" && (($1 "/" chain) in in_use)) print
        }'
}
jump_present() { grep -qx -- '-j UNBOUND_DNS' "$STUB_STATE/iptables/nat/OUTPUT" 2>/dev/null; }
jump_absent() { ! jump_present; }
# lock_holder NAME: a live holder of run/NAME.lock until release_holder (at
# most 120 s): a test releases it when it has seen what it waits for, never
# on a timer. It takes the lock as the module does (mkdir, never -p: the
# daemon may hold it for a moment, and must not lose it; then the pid file
# with noclobber, as some mkdirs say they made a folder another just made),
# and is the holder once its pid is in the lock.
lock_holder() {
    rm -f "$DATA/run/$1.release"
    sh -c 'lock="$1/run/$2.lock"; tries=0
           until mkdir "$lock" 2>/dev/null && ( set -C; echo $$ > "$lock/pid" ) 2>/dev/null; do
               holder="$(cat "$lock/pid" 2>/dev/null)"
               [ -z "$holder" ] || [ -d "/proc/$holder" ] || rm -rf "$lock"
               sleep 0.1; tries=$((tries + 1)); [ $tries -lt 300 ] || exit 1
           done
           waits=0
           while [ ! -f "$1/run/$2.release" ] && [ $waits -lt 600 ]; do sleep 0.2; waits=$((waits + 1)); done
           rm -rf "$lock" "$1/run/$2.release"' ctl.sh "$DATA" "$1" & _holder=$!
    wait_for 35 holds_lock "$1"
}
holds_lock() { [ "$(cat "$DATA/run/$1.lock/pid" 2>/dev/null)" = "$_holder" ]; }
release_holder() { touch "$DATA/run/$1.release"; wait "$_holder"; }
# fail_context: printed after each of the first failures (lib.sh's fail):
# the module log's last lines and the last calls the stubs saw.
fail_context() {
    [ -s "$DATA/log/module.log" ] && tail -n 12 "$DATA/log/module.log" | sed 's/^/    log  | /'
    [ -s "$STUB_STATE/calls.log" ] && tail -n 8 "$STUB_STATE/calls.log" | sed 's/^/    call | /'
    return 0
}
# What the root manager's module list shows: module.prop's description.
desc() { sed -n 's/^description=//p' "$MOD/module.prop"; }
desc_is() { [ "$(desc)" = "$1" ]; }
# wait_desc SECONDS TEXT DESCRIPTION: the status in front of the description.
wait_desc() {
    wait_for "$1" desc_is "[$2] $BASE" && pass || fail "$3 (module list shows: $(desc))"
}
# blocked_now: what the status says about the blocklist (small counts).
blocked_now() {
    case "$(cat "$DATA/blocklist.count")" in
        0) echo "No blocklist" ;; 1) echo "1 domain blocked" ;; *) echo "$(cat "$DATA/blocklist.count") domains blocked" ;;
    esac
}
RUNNING="Running · Recursive (on this phone)"

# android_starts, android_ends: Android's system process, which the module
# keeps an eye on while Unbound has an exception for local networks.
android_starts() { android_ends; sleep 600 & echo $! > "$STUB_STATE/android.pid"; }
android_ends() {
    [ -s "$STUB_STATE/android.pid" ] || return 0
    { kill "$(cat "$STUB_STATE/android.pid")"; wait "$(cat "$STUB_STATE/android.pid")"; } 2>/dev/null
    rm -f "$STUB_STATE/android.pid"
}

# A supervisor, Unbound or test Unbound a file leaves running is stopped when
# it ends, before its folder goes, and a lock holder (lock_holder) a check
# that ended early left is let go.
_holder_end() {
    [ -n "${_holder:-}" ] && tr '\0' ' ' 2>/dev/null < "/proc/$_holder/cmdline" | grep -qF -- "$DATA" \
        && kill "$_holder" 2>/dev/null
    return 0
}
trap '_holder_end; ctl stop >/dev/null 2>&1; android_ends; rm -rf "$TMP"' EXIT

# ctl_fixture: what test_ctl.sh's first sections leave for the sections in
# the other files: the module set up, and a blocklist downloaded and loaded
# (one list, as the lists section leaves it, and a local file).
ctl_fixture() {
    ctl setup >/dev/null 2>&1 || fail "fixture: setup"
    printf '||example.org^\n@@||safe.example.org^\n' > "$STUB_STATE/www/abp.txt"
    ctl list-add "https://lists.example/abp.txt" >/dev/null || fail "fixture: a list added"
    ctl update-lists >/dev/null 2>&1 || fail "fixture: the list downloaded"
    mkdir -p "$DATA/lists/local"; printf 'local-block.example\n' > "$DATA/lists/local/mine.txt"
    ctl rebuild >/dev/null 2>&1 || fail "fixture: the blocklist built"
}

# new_log_has TEXT / new_log_count TEXT: in the module log since line $log_mark.
# logged TEXT: is, or is in a moment: what a check waited for may come before
# the line about it.
new_log_has() { tail -n +"$((log_mark + 1))" "$DATA/log/module.log" | grep -q "$1"; }
logged() { wait_for 10 new_log_has "$1"; }
new_log_count() { tail -n +"$((log_mark + 1))" "$DATA/log/module.log" | grep -c "$1"; }
# calls_mark: where the stubs' call log is now; calls_after MARK: the calls since.
calls_mark() { wc -l < "$STUB_STATE/calls.log"; }
calls_after() { tail -n "+$(( $1 + 1 ))" "$STUB_STATE/calls.log"; }
# reloads_since MARK: Unbound's reloads and restarts since MARK.
reloads_since() { calls_after "$1" | grep -c '^unbound-control \(reload\|reload_keep_cache\|stop\)$'; }
# daemon_gone: the supervisor has ended (its pid file gone).
daemon_gone() { ! [ -f "$DATA/run/daemon.pid" ]; }
# socketless_ok FILE: in our chain FILE, packets without a socket (the
# kernel's last ACK or reset of a connection already closed: no uid to
# match) are let through after the exempt uids and before any reject. Else
# the server never hears them, sends again for minutes, and each one can
# wake the phone (seen: Unbound's closed DNS-over-TLS connections).
socketless_ok() {
    awk '/--uid-owner/ { last_uid = NR }
        $0 == "-m owner ! --socket-exists -j RETURN" { socketless = NR }
        /REJECT/ && !first_reject { first_reject = NR }
        END {
            if (last_uid && socketless > last_uid && socketless < first_reject) print "ok"
            else print "uids to " last_uid ", socketless at " socketless ", rejects from " first_reject
        }' "$1"
}
# stub_counts QUERIES HITS: the statistics the fake Unbound reports.
stub_counts() { echo "$1" > "$STUB_STATE/ub.queries"; echo "$2" > "$STUB_STATE/ub.hits"; }
# test_ub: the test Unbound (port 5336, no control or blocklist) runs.
test_ub() { pgrep -f "unbound -d -c $DATA/test\\.conf" >/dev/null; }

# The health check (UNBOUND_HEALTH=1). counts MISS SERVFAIL [REPLIES [RECORDS
# [EXPIRED]]] sets Unbound's (cumulative) counts, all at once: lookups that
# needed the network, SERVFAIL answers, those lookups that got a reply of any
# kind (default: all), new records in the cache, and answers from expired ones
# (0). The probe's answer is in $STUB_STATE/probe ("none": no answer).
counts() {
    printf '%s %s %s %s %s\n' "$1" "$2" "${3:-$1}" "${4:-0}" "${5:-0}" > "$STUB_STATE/ub.health.new"
    mv -f "$STUB_STATE/ub.health.new" "$STUB_STATE/ub.health"
}
probes() { grep -c '^dropexec probe ' "$STUB_STATE/calls.log"; }
bypassed() { ctl status | grep -q '"bypassed":true'; }
# bypassed_and_said: and the supervisor is through with saying so.
bypassed_and_said() { bypassed && [ -s "$DATA/run/health.error" ]; }
not_bypassed() { ctl status | grep -q '"bypassed":false,"health_error":""'; }
snapshots() { grep -c '^unbound-control stats$' "$STUB_STATE/calls.log"; }
health_daemon() {
    local before
    ctl stop >/dev/null
    log_mark="$(wc -l < "$DATA/log/module.log")"
    before="$(snapshots)"
    sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
    wait_for 10 jump_present || fail "redirect after starting the supervisor"
    # Its first statistics snapshot zeroes the counters: set them after it.
    wait_for 10 sh -c "[ \$(grep -c '^unbound-control stats\$' '$STUB_STATE/calls.log') -gt $before ]" \
        || fail "first statistics snapshot"
}

# The network DNS fallback: netdns, the network's servers Unbound forwards to.
netdns() { ctl status | sed -n 's/.*"network_dns":"\([^"]*\)".*/\1/p'; }
# In it once Unbound answered through the network's servers (run/netdns is
# written just before the switch).
in_fallback() { ctl status | grep -q '"health_error":"[^"]*so the network.s DNS servers answer[^"]*","network_dns":"[^"]'; }
# in_net: Unbound forwards the root to the network's servers.
in_net() { [ "$(cat "$STUB_STATE/ub.forward" 2>/dev/null)" = "+i . 10.0.2.3 10.0.2.4" ]; }
# into_fallback: a new supervisor; Unbound fails, the network's servers answer.
into_fallback() {
    printf ' /10.0.2.3,/10.0.2.4 ' > "$STUB_STATE/dns-servers"
    health_daemon
    echo none > "$STUB_STATE/probe"; counts 10 10
    wait_for 10 in_fallback || fail "into the fallback (log: $(tail -n 3 "$DATA/log/module.log"))"
}
# queries_now: the lookups the status counts.
queries_now() { ctl status | sed -n 's/.*"queries":\([0-9]*\).*/\1/p'; }
# new_ub: Unbound started again since $old_unbound (its pid then, set by the caller).
new_ub() {
    local pid
    pid="$(cat "$STUB_STATE/unbound.pid" 2>/dev/null)"
    # shellcheck disable=SC2154
    [ -n "$pid" ] && [ "$pid" != "$old_unbound" ]
}

# --- a network that cuts encrypted DNS by the server's name -----------------------
# For test_ctl_hidename.sh and test_ctl_known.sh. $STUB_STATE/name-cut: Unbound and
# the test Unbound resolve only without the name; tls/HOST: what the check sees.
OPTIONS="$DATA/options.conf"
tls() { mkdir -p "$STUB_STATE/tls"; echo "$2" > "$STUB_STATE/tls/$1"; }
hidden() { [ "$(cat "$DATA/run/hidename" 2>/dev/null)" = "${1:-100} on" ] && grep -q 'tls-use-sni: no' "$OPTIONS" && [ -f "$STUB_STATE/ub.nosni" ]; }
sent() { [ ! -f "$DATA/run/hidename" ] && ! grep -q tls-use-sni "$OPTIONS" && [ ! -f "$STUB_STATE/ub.nosni" ]; }
blocked() { [ "$(cat "$DATA/run/hidename" 2>/dev/null)" = "${1:-100} blocked" ] && ! grep -q tls-use-sni "$OPTIONS"; }
# by_name: a network that cuts connections by the server's name, on Quad9.
by_name() { open_net; tls dns.quad9.net cut; : > "$STUB_STATE/name-cut"; }
# open_net: one that blocks nothing, with DNS servers of its own.
open_net() {
    rm -rf "$STUB_STATE/tls"
    rm -f "$STUB_STATE/name-cut" "$STUB_STATE/name-cut-main" "$STUB_STATE/http-date" "$STUB_STATE/caps" "$STUB_STATE/default-network" \
        "$STUB_STATE/wifi-name" "$STUB_STATE/other-wifi" "$STUB_STATE/other-apn" "$STUB_STATE/apn" "$STUB_STATE/transport" "$STUB_STATE/vpn" "$STUB_STATE/name-needed"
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
