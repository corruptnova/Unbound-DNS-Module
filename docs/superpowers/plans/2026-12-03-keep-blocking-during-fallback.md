# Keep Blocking During the Network Fallback Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When Unbound cannot resolve on a network, keep the redirect and blocking on by switching Unbound to the network's own DNS servers, check for normal resolving with a short-lived test Unbound, and say so loudly.

**Architecture:** A new `module/lib/fallback.sh` holds three parts: reading the network's DNS servers from `dumpsys connectivity`, switching the running Unbound's upstream with `unbound-control forward_add`/`forward_remove`, and the test Unbound (the shipped binary with a second config, port 5336, no blocklist, no control socket). The supervisor's health check in `module/lib/daemon.sh` gains a third state, recorded in `run/netdns`. Status strings, the notification, the WebUI and the emulator test follow.

**Tech Stack:** POSIX sh (busybox ash on the phone), Unbound 1.26.2 and `unbound-control`, the module's `dropexec`, shell tests with stubs (`tests/test_ctl.sh`), a real Unbound on the build host (`tests/test_unbound_live.sh`), Playwright (`tests/webui/webui.test.cjs`), the Android emulator (`tests/emulator/smoke.sh`, CI only).

**Spec:** `docs/superpowers/specs/2026-12-03-keep-blocking-during-fallback-design.md`

## Global Constraints

- Shell code runs under busybox ash and passes CI's shellcheck: `shellcheck -S warning -s dash -x module/ctl.sh module/lib/*.sh ...` (full command in `.github/workflows/build.yml`). Add any new stub to that list.
- No new binaries: the test Unbound is `$BIN/unbound` with another config.
- Test Unbound: port `5336` on `127.0.0.1` (and `::1` when the main one listens there); never writes `var/root.key`; never outlives a check.
- Unbound commands: to the network `forward_add +i . ADDR...`; back to recursive `forward_remove +i .`; back to DNS-over-TLS `forward_add +t . ADDR#NAME...` then `insecure_remove .`; then `flush_zone .`, `flush_bogus`, `flush_negative`.
- Never worse than today: anything unknown or failing ends in held off (today's behaviour).
- `NETWORK_FALLBACK=0`: no fallback of either kind, as today.
- User-visible strings are copied verbatim from the tasks below.
- Comments say why, in plain English, like the rest of the module. CHANGELOG entries are one or two lines.
- Commits end with the session's `Co-Authored-By` and `Claude-Session` lines.
- Run `sh tests/run.sh` (as root, like CI) before each commit; it takes about 5 minutes.

## Review Focus

1. **Settings applied during the fallback** (Unbound restarts): the new Unbound starts with its configured upstream; the check right after the start must switch it to the network again, and a resolver changed meanwhile must be what is restored later. Test in Task 4.
2. **Redirect or falling back turned off during the fallback**: Unbound must go back to its configured upstream, not keep forwarding to a network it no longer needs. Test in Task 4.
3. **The supervisor stopped mid-check, or a test Unbound left by a crash**: no second Unbound may stay running. Test in Task 3.
4. **A `dumpsys` format from another Android version**, or only link-local or IPv6 servers with IPv6 off: no servers, so held off, never a forward to garbage. Tests in Tasks 1 and 4.
5. **Moving from the failing network to a working one**: back to normal within one 30-second pass, not after a 5-minute backoff. Test in Task 4.

---

### Task 1: Read the network's DNS servers

**Files:**
- Create: `module/lib/fallback.sh`
- Modify: `module/ctl.sh:16-20` (source `fallback.sh` after `daemon.sh`)
- Modify: `module/lib/daemon.sh:7-23` (`write_runtime_conf` uses the new `ipv6_upstream`)
- Modify: `tests/stubs/dumpsys`
- Test: `tests/test_ctl.sh` (unit section, next to the `mstatus` tests)

**Interfaces:**
- Produces: `netdns_read` (no arguments): runs `dumpsys connectivity` once, sets `_nd_net` (default network id, empty if none) and `_nd_dns` (space-separated servers in dump order, at most 4), returns 0 when `_nd_dns` is not empty.
- Produces: `ipv6_upstream` in `daemon.sh`: returns 0 when Unbound may use IPv6 upstream (the current rule in `write_runtime_conf`: `/proc/net/if_inet6`, or `UNBOUND_IF_INET6`, exists and `UPSTREAM_IPV6=1`).
- Stub: `$STUB_STATE/dns-servers` holds the text inside the brackets; when present, `tests/stubs/dumpsys` prints the default network's `NetworkAgentInfo{network{N} ...}` line with `DnsAddresses: [<text>]`, and a second network (`network{N+1}`) line with `DnsAddresses: [ /192.0.2.99 ]`. The stub logs `dumpsys $*` to `calls.log`.

- [ ] **Step 1: Write the failing tests** (helper `nd() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/fallback.sh"; netdns_read; echo "rc=$? net=$_nd_net dns=$_nd_dns" ); }`)

```sh
printf ' /10.0.2.3,/10.0.2.4 ' > "$STUB_STATE/dns-servers"
assert_eq "network DNS: Android 14 format" "rc=0 net=100 dns=10.0.2.3 10.0.2.4" "$(nd)"
printf '10.0.2.3' > "$STUB_STATE/dns-servers"
assert_eq "network DNS: without slashes" "rc=0 net=100 dns=10.0.2.3" "$(nd)"
printf ' /10.0.0.1,/10.0.0.2,/10.0.0.3,/10.0.0.4,/10.0.0.5 ' > "$STUB_STATE/dns-servers"
assert_eq "network DNS: at most four" "rc=0 net=100 dns=10.0.0.1 10.0.0.2 10.0.0.3 10.0.0.4" "$(nd)"
printf ' /fe80::1%%wlan0,/2001:db8::53,/10.0.2.3 ' > "$STUB_STATE/dns-servers"
assert_eq "network DNS: IPv6 kept, link-local left out" "rc=0 net=100 dns=2001:db8::53 10.0.2.3" "$(nd)"   # test_ctl's UNBOUND_IF_INET6 file has IPv6
assert_eq "network DNS: IPv6 left out when IPv6 is off" "rc=0 net=100 dns=10.0.2.3" "$(UNBOUND_IF_INET6=/nonexistent nd)"
printf ' /fe80::1%%wlan0 ' > "$STUB_STATE/dns-servers"
assert_eq "network DNS: only link-local: none" "rc=1 net=100 dns=" "$(nd)"
printf 'garbage' > "$STUB_STATE/dns-servers"
assert_eq "network DNS: unknown format: none" "rc=1 net=100 dns=" "$(nd)"
rm -f "$STUB_STATE/dns-servers"
assert_eq "network DNS: no DnsAddresses: none" "rc=1 net=100 dns=" "$(nd)"
echo none > "$STUB_STATE/default-network"
assert_eq "network DNS: no default network" "rc=1 net= dns=" "$(nd)"
rm -f "$STUB_STATE/default-network"
```

The second network's `192.0.2.99` must never appear in any result.

- [ ] **Step 2: Run them to see them fail**

Run: `sh tests/run.sh test_ctl.sh 2>&1 | grep -E 'network DNS|passed'`
Expected: every "network DNS" check FAILs (`netdns_read` not found).

- [ ] **Step 3: Implement `netdns_read` in `module/lib/fallback.sh` and `ipv6_upstream` in `daemon.sh`**

Take the number after `Active default network:`, then the one line containing `network{N}` (the closing brace matters: `network{10}` must not match `network{100}`) and `DnsAddresses: [`; split what is between the brackets on commas, strip spaces and a leading `/`. Keep dotted IPv4; keep IPv6 (contains `:`) only if `ipv6_upstream`, and never `fe80:` addresses; drop anything else. Use one `dumpsys` call and builtins or one `sed` for the rest.

- [ ] **Step 4: Run the tests**

Run: `sh tests/run.sh test_ctl.sh 2>&1 | grep -E 'FAIL|passed'`
Expected: `test_ctl.sh: N passed, 0 failed`.

- [ ] **Step 5: shellcheck and commit**

Run the two CI shellcheck commands; expect no output. Commit: `Read the network's DNS servers from dumpsys`.

---

### Task 2: Switch Unbound's upstream while it runs

**Files:**
- Modify: `module/lib/fallback.sh`
- Modify: `module/lib/settings.sh:62-75,140-146` (new `configured_forwarders`, used by `write_options_conf`)
- Modify: `tests/stubs/bin/unbound-control`, `tests/stubs/bin/unbound`
- Test: `tests/test_ctl.sh` (unit section), `tests/test_unbound_live.sh`

**Interfaces:**
- Consumes: `ubctl` (`common.sh`), `opt`, `preset_forwarders`, `valid_forwarder` (`settings.sh`).
- Produces: `configured_forwarders`: prints the forward-addrs `write_options_conf` writes for the current `RESOLVER` (nothing for `recursive`).
- Produces: `upstream_network ADDR...`: `ubctl forward_add +i . ADDR...`; returns 0 only if that printed `ok`.
- Produces: `upstream_restore`: back to the configured upstream (recursive: `forward_remove +i .`; otherwise `forward_add +t . $(configured_forwarders)` then `insecure_remove .`), then `flush_zone .`, `flush_bogus`, `flush_negative` (their failures ignored). Returns 0 only if the restore commands printed `ok`.
- Stub: `unbound-control forward_add ...` writes its arguments to `$STUB_STATE/ub.forward` and prints `ok`; `forward_remove` deletes that file and prints `ok`; `insecure_remove`, `flush_zone`, `flush_negative` print `ok`. All need a running fake Unbound (`up`), like the other commands. The fake `unbound` deletes `ub.forward` when a main instance starts (a new Unbound has its configured upstream).

- [ ] **Step 1: Write the failing tests** (unit section; start the fake Unbound the way the surrounding unit tests do, or use a subshell with a `sleep` pid in `$STUB_STATE/unbound.pid`)

```sh
up_net() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/fallback.sh"; "$@" ); }
up_net upstream_network 10.0.2.3 10.0.2.4 && pass || fail "upstream to the network: ok"
assert_eq "forwarded with DNSSEC off" "+i . 10.0.2.3 10.0.2.4" "$(cat "$STUB_STATE/ub.forward")"
up_net upstream_restore && pass || fail "restore (recursive): ok"
[ ! -e "$STUB_STATE/ub.forward" ] && pass || fail "recursive again"
assert_eq "restore (recursive): commands" \
    "unbound-control forward_remove +i .|unbound-control flush_zone .|unbound-control flush_bogus|unbound-control flush_negative|" \
    "$(tail -n 4 "$STUB_STATE/calls.log" | tr '\n' '|')"
ctl settings-apply RESOLVER=quad9 >/dev/null
up_net upstream_network 10.0.2.3 && up_net upstream_restore
assert_contains "restore (DNS-over-TLS)" "unbound-control forward_add +t . 9.9.9.9@853#dns.quad9.net 149.112.112.112@853#dns.quad9.net 2620:fe::fe@853#dns.quad9.net 2620:fe::9@853#dns.quad9.net" "$(cat "$STUB_STATE/calls.log")"
assert_eq "DNSSEC on again (DNS-over-TLS)" "unbound-control insecure_remove ." "$(grep -A1 '^unbound-control forward_add +t' "$STUB_STATE/calls.log" | tail -n 1)"
ctl settings-apply RESOLVER=recursive >/dev/null
# Unbound not running: both fail.
up_net upstream_network 10.0.2.3 && fail "upstream without Unbound" || pass
```

In `tests/test_unbound_live.sh`, with the real Unbound already running there, add:

```sh
"$UCTL" -c "$T/control.conf" forward_add +i . 127.0.0.1@$PORT2 && pass || fail "live: forward_add +i ."
"$UCTL" -c "$T/control.conf" list_forwards | grep -q '^\. IN forward 127\.0\.0\.1' && pass || fail "live: forwarding"
"$UCTL" -c "$T/control.conf" forward_remove +i . && pass || fail "live: forward_remove +i ."
[ -z "$("$UCTL" -c "$T/control.conf" list_forwards)" ] && pass || fail "live: recursive again"
```

(Use the control config and a spare port the file already defines; `+t` is not testable there, as Ubuntu's 1.19.2 refuses it.)

- [ ] **Step 2: Run them to see them fail**

Run: `sh tests/run.sh test_ctl.sh 2>&1 | grep -E 'upstream|restore|forwarded|passed'` and `sh tests/run.sh test_unbound_live.sh`
Expected: the new test_ctl checks FAIL; the live checks pass already (they test Unbound itself) — they guard the commands this task relies on.

- [ ] **Step 3: Implement `configured_forwarders`, `upstream_network`, `upstream_restore`, and the stub commands**

`write_options_conf` must use `configured_forwarders` so the two can never differ.

- [ ] **Step 4: Run all tests**

Run: `sh tests/run.sh 2>&1 | grep -E 'FAIL|passed|skipped'`
Expected: 0 failed everywhere.

- [ ] **Step 5: shellcheck and commit**

Commit: `Switch Unbound to the network's DNS servers and back while it runs`.

---

### Task 3: The test Unbound

**Files:**
- Modify: `module/lib/common.sh` (add `TEST_PORT=5336`, `TEST_CONF="$DATA/test.conf"`)
- Modify: `module/lib/fallback.sh`
- Modify: `module/lib/daemon.sh` (`health_probe` takes a port; supervisor start and exit stop a test Unbound)
- Modify: `tests/stubs/bin/unbound`, `tests/stubs/bin/dropexec`
- Test: `tests/test_ctl.sh`, `tests/test_unbound_live.sh`

**Interfaces:**
- Consumes: `CONF` (the main generated config, which already left out a refused `custom.conf`), `ub_read root.key`, `write_runtime_conf`'s `::1` rule, `ipv6_upstream`.
- Produces: `health_probe [PORT]`: as today for `UB_PORT` (the default); for any other port it skips the `ubctl flush_*` calls (a fresh Unbound has nothing to forget).
- Produces: `write_test_conf`: writes `$DATA/test.conf` (from `$CONF`: the `control.conf` and `blocklist.conf` includes removed, `runtime.conf` replaced by `test-runtime.conf`, `auto-trust-anchor-file: ".../var/root.key"` replaced by `trust-anchor-file: ".../test-root.key"`), `$DATA/test-runtime.conf` (`interface: 127.0.0.1@5336`, `::1@5336` when the main one has `::1`, the same `do-ip6`), and `$DATA/test-root.key` (from `ub_read root.key`). All three `0640`, owner `0:$UB_UID`.
- Produces: `test_unbound_check`: writes the config, starts `"$BIN/unbound" -d -c "$TEST_CONF"` with its output in `$RUN/test-unbound.log` (replaced each time) and its pid in `$RUN/test-unbound.pid`, waits up to `UNBOUND_TEST_START_TIMEOUT` (10) seconds for `0100007F:14D8` in `${UNBOUND_PROC_NET_UDP:-/proc/net/udp}`, then `health_probe "$TEST_PORT" || health_probe "$TEST_PORT"`; always calls `test_unbound_stop`; returns 0 if it answered.
- Produces: `test_unbound_stop`: if `$RUN/test-unbound.pid` names a live process whose `/proc/PID/cmdline` contains `test.conf`, kills it and waits up to 5 s; removes the pid file.
- Stub: the fake `unbound` started with `-c .../test.conf` writes `$STUB_STATE/unbound-test.pid` and appends `0100007F:14D8` to `$STUB_STATE/proc_net_udp` (removed again on exit), and leaves counters, `unbound.pid` and `ub.forward` alone; `$STUB_STATE/test-start-delay` delays it. The fake `dropexec probe` answers by port: port 5336 answers from `$STUB_STATE/probe` (normal resolving) only while `unbound-test.pid` names a live process, otherwise "no answer"; port 5335 answers from `$STUB_STATE/probe-network` (default 3) when `ub.forward` starts with `+i`, otherwise from `$STUB_STATE/probe`. `tests/test_ctl.sh` exports `UNBOUND_PROC_NET_UDP="$STUB_STATE/proc_net_udp"`.

- [ ] **Step 1: Write the failing tests**

```sh
tu() { ( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/fallback.sh"; "$@" ); }
tu write_test_conf
grep -q 'control\.conf\|blocklist\.conf' "$D/test.conf" && fail "test config: no control or blocklist" || pass
grep -q 'include: ".*/test-runtime\.conf"' "$D/test.conf" && pass || fail "test config: its own interface"
grep -q 'trust-anchor-file: ".*/test-root\.key"' "$D/test.conf" && ! grep -q 'auto-trust-anchor-file' "$D/test.conf" && pass || fail "test config: read-only anchor"
grep -q '^    interface: 127\.0\.0\.1@5336$' "$D/test-runtime.conf" && pass || fail "test config: port 5336"
assert_eq "test config: anchor copied" "$(cat "$D/var/root.key")" "$(cat "$D/test-root.key")"
assert_eq "test config: modes" "640 640 640" "$(stat -c %a "$D/test.conf" "$D/test-runtime.conf" "$D/test-root.key" | tr '\n' ' ' | sed 's/ $//')"
grep -q 'custom\.conf' "$D/test.conf" && pass || fail "test config: custom.conf used, like the main one"
echo 3 > "$STUB_STATE/probe"
tu test_unbound_check && pass || fail "test Unbound answers"
grep -q '^dropexec probe .* 5336 ' "$STUB_STATE/calls.log" && pass || fail "asked on port 5336"
[ ! -e "$D/run/test-unbound.pid" ] && ! pgrep -f 'unbound -d -c .*/test\.conf' >/dev/null && pass || fail "test Unbound stopped after the check"
echo none > "$STUB_STATE/probe"
tu test_unbound_check && fail "test Unbound cannot resolve" || pass
echo 3 > "$STUB_STATE/probe"; echo 30 > "$STUB_STATE/test-start-delay"
start=$(date +%s); UNBOUND_TEST_START_TIMEOUT=2 tu test_unbound_check && fail "slow start counts as not resolving" || pass
[ $(( $(date +%s) - start )) -le 6 ] && pass || fail "slow start given up after the timeout"
! pgrep -f 'unbound -d -c .*/test\.conf' >/dev/null && pass || fail "slow test Unbound stopped"
rm -f "$STUB_STATE/test-start-delay"
# A test Unbound left by a crash is stopped when the supervisor starts.
sh "$MOD/bin/unbound" -d -c "$D/test.conf" & echo $! > "$D/run/test-unbound.pid"
ctl start >/dev/null; wait_for 10 jump_present
! pgrep -f 'unbound -d -c .*/test\.conf' >/dev/null && pass || fail "leftover test Unbound stopped at start"
# Stopped with the supervisor, mid-check.
```

For "stopped with the supervisor mid-check": with `test-start-delay` 30 and the daemon in a fallback state (set up as in Task 4), `ctl stop`, then expect no `test.conf` process within 10 s. Put this check in Task 4's section, where a fallback state exists.

In `tests/test_unbound_live.sh`: generate the same three files with `write_test_conf`'s rules applied to the live test's own config (paths as that test already moves them), using the shipped `module/conf/root.key`; start the real Unbound with it on a spare port and expect `dig @127.0.0.1 -p PORT` to get an answer from the local blocklist-free config (e.g. `localhost.` A), and that no control socket file appears. Assertion names: `live: test config starts without control or blocklist`, `live: test config answers`.

- [ ] **Step 2: Run them to see them fail**

Run: `sh tests/run.sh test_ctl.sh 2>&1 | grep -E 'test config|test Unbound|5336|leftover|passed'`
Expected: FAIL (`write_test_conf` not found).

- [ ] **Step 3: Implement `health_probe [PORT]`, `write_test_conf`, `test_unbound_check`, `test_unbound_stop`; call `test_unbound_stop` in `daemon_main` before `health_clear` at start and after the loop at exit; then the stub changes**

- [ ] **Step 4: Run all tests**

Run: `sh tests/run.sh 2>&1 | grep -E 'FAIL|passed|skipped'`
Expected: 0 failed everywhere.

- [ ] **Step 5: shellcheck and commit**

Commit: `A short-lived test Unbound to check normal resolving`.

---

### Task 4: The network DNS fallback in the health check

**Files:**
- Modify: `module/lib/daemon.sh:425-520` (`health_report`, `health_clear`, `health_tick`), `module/lib/daemon.sh:850-870` (supervisor loop, unchanged except as below)
- Modify: `module/ctl.sh:119-122` (status), `module/ctl.sh:495-520` (`cmd_redirect`)
- Test: `tests/test_ctl.sh` (new section `# --- daemon: network DNS fallback ---` right after the "unable to resolve" section, before `settled()`)

**Interfaces:**
- Consumes: `netdns_read`, `upstream_network`, `upstream_restore`, `test_unbound_check`, `health_probe` (Tasks 1–3).
- Produces: state file `$RUN/netdns` = `PID ADDR...` (the Unbound pid it was switched for, then the servers). Exists only in the network DNS fallback.
- Produces: `ctl.sh status` field `"network_dns":"ADDR ADDR"` (servers from `run/netdns`, empty otherwise), right after `"health_error"`.
- Produces: `cmd_redirect on` waits while `run/recheck` exists (within its existing timeout) and prints `redirect: on, network DNS fallback (Unbound cannot resolve here)` when the redirect is on and `run/netdns` exists.
- Produces: `health.error` text in the fallback (exact): `Unbound cannot resolve names on this network ($HEALTH_WHY), so the network's DNS servers answer. Blocking still works, but DNSSEC is off and the network sees your lookups.`
- Log lines (exact): `health: switched to the network's DNS servers (ADDR ADDR)`, `health: the network's DNS servers do not answer either; redirect held off`, `health: no DNS servers found for this network; redirect held off`, and today's `health: Unbound resolves again; all DNS goes to it`.

Behaviour (from the spec's "Design", decided here where it left a choice):

- `health_report` (called whenever normal resolving failed): with `NETWORK_FALLBACK=1`, `netdns_read`, remember `_h_netkey="$_nd_net $_nd_dns"`; if servers were found: if `run/netdns` is `"$_child $_nd_dns"` already, only probe the main Unbound; otherwise `upstream_network $_nd_dns` and probe it (twice, as today). Answered: write `run/netdns`, remove `run/bypass`, set the counter baselines to the current counts, write the fallback message. Otherwise (no servers, switch failed, no answer): `upstream_restore` if Unbound was switched, remove `run/netdns`, write `run/bypass` and today's held-off message. With `NETWORK_FALLBACK=0`: restore if switched, remove `run/netdns` and `run/bypass`, today's message.
- `health_tick` while down: the check asks `test_unbound_check` when `run/netdns` exists, otherwise `health_probe` as today. Answered: `upstream_restore` if `run/netdns` exists, then as today. Not answered: `health_report` (which also re-checks the network's servers), then today's backoff.
- The spec's "network DNS fails too" is found by that `health_report` call at each check (≤ 5 minutes, at once on a network change), not by the counters: one detection path instead of two.
- Network change: while down and `NETWORK_FALLBACK=1`, at most once per `UNBOUND_POLL` seconds, `netdns_read`; if `"$_nd_net $_nd_dns"` differs from `_h_netkey`, check at once (`_h_next=0`).
- `health_clear` restores the upstream if `run/netdns` exists and Unbound runs, then removes `run/netdns` along with today's files. This covers the redirect turned off and the supervisor's start.

- [ ] **Step 1: Write the failing tests** (reuse the section above's helpers `counts`, `bypassed`, `not_bypassed`, `health_daemon`; add `netdns() { ctl status | sed -n 's/.*"network_dns":"\([^"]*\)".*/\1/p'; }` and `fwd() { grep -c "^unbound-control forward_add +i \. $1\$" "$STUB_STATE/calls.log"; }`; `export UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=1`)

```sh
printf ' /10.0.2.3,/10.0.2.4 ' > "$STUB_STATE/dns-servers"
health_daemon
echo none > "$STUB_STATE/probe"; counts 10 10
wait_for 10 sh -c '[ "$(netdns)" = "10.0.2.3 10.0.2.4" ]' && pass || fail "fallback: switched to the network's DNS servers"
assert_eq "fallback: forwarded once, DNSSEC off" 1 "$(fwd '10.0.2.3 10.0.2.4')"
jump_present && pass || fail "fallback: the redirect stays"
assert_contains "fallback: not held off" '"bypassed":false' "$(ctl status)"
assert_contains "fallback: says why" "so the network's DNS servers answer. Blocking still works, but DNSSEC is off" "$(ctl status)"
new_log_has "health: switched to the network's DNS servers (10.0.2.3 10.0.2.4)" && pass || fail "fallback: logged"
sleep 3
grep -q '^dropexec probe .* 5336 ' "$STUB_STATE/calls.log" && pass || fail "fallback: checks ask the test Unbound"
assert_eq "fallback: the main Unbound left alone between checks" 1 "$(fwd '10.0.2.3 10.0.2.4')"
assert_eq "fallback: redirect on says so" "redirect: on, network DNS fallback (Unbound cannot resolve here)" "$(ctl redirect on)"
# The network's DNS fails too: held off, Unbound back to its own upstream.
echo none > "$STUB_STATE/probe-network"
wait_for 10 bypassed && pass || fail "fallback: held off when the network's DNS fails too"
grep -q '^unbound-control forward_remove +i \.$' "$STUB_STATE/calls.log" && pass || fail "fallback: switched back before holding off"
assert_eq "fallback: no servers in use while held off" "" "$(netdns)"
new_log_has "health: the network's DNS servers do not answer either; redirect held off" && pass || fail "held off logged"
echo 3 > "$STUB_STATE/probe-network"
wait_for 10 sh -c '[ -n "$(netdns)" ]' && pass || fail "fallback: back to the network's DNS once it answers"
# Normal resolving back: restored, cache flushed.
echo 3 > "$STUB_STATE/probe"
wait_for 10 not_bypassed && [ -z "$(netdns)" ] && pass || fail "fallback: over once Unbound resolves"
tail -n 20 "$STUB_STATE/calls.log" | grep -q '^unbound-control flush_zone \.$' && pass || fail "fallback: cache flushed on the way back"
jump_present && pass || fail "fallback: redirect still on afterwards"
```

Then, each starting from the fallback state (`echo none > probe; counts N N; wait for netdns`):

| Check name | Action | Expected |
|---|---|---|
| `fallback: no DNS servers found: held off` | `rm dns-servers` before the failure | `bypassed`, `netdns` empty, no `forward_add` call, log `no DNS servers found` |
| `fallback: new network's servers used` (`UNBOUND_HEALTH_RETRY=30`) | dns-servers → ` /192.168.1.1 ` | within 3 s `fwd 192.168.1.1` = 1, `netdns` = `192.168.1.1` |
| `fallback: a working network ends it within a pass` (`UNBOUND_HEALTH_RETRY=30`) | `echo 3 > probe`; dns-servers → ` /192.168.5.1 ` | within 3 s `netdns` empty and not bypassed |
| `fallback: switched again after a restart` | `ctl settings-apply PREFETCH=0` | `"applied":true`; within 10 s `fwd '10.0.2.3 10.0.2.4'` grew by 1, `netdns` set, jump present |
| `fallback: a resolver changed meanwhile is restored` | `ctl settings-apply RESOLVER=quad9`, then `echo 3 > probe` | `calls.log` has `forward_add +t . 9.9.9.9@853#dns.quad9.net` (and the other three) then `insecure_remove .` |
| `fallback: redirect off restores Unbound` | `ctl redirect off` | `forward_remove +i .` logged, `netdns` empty; `ctl redirect on` enters the fallback again |
| `fallback: falling back off restores Unbound` | `ctl settings-apply NETWORK_FALLBACK=0` | jump present, `netdns` empty, not bypassed, status has `DNS fails until it can again` |
| `fallback: no test Unbound left after a stop` | `echo 30 > test-start-delay`; `sleep 2` (with `UNBOUND_HEALTH_RETRY=1` a check is under way); `ctl stop` | within 10 s no `test.conf` process (`pgrep -f 'unbound -d -c .*/test\.conf'` finds nothing) |

Restore the settings each row changed (`RESOLVER=recursive`, `PREFETCH=1`, `NETWORK_FALLBACK=1`) and remove `dns-servers`, `probe-network` and `test-start-delay` at the end of the section, so later sections see today's behaviour.

- [ ] **Step 2: Run them to see them fail**

Run: `sh tests/run.sh test_ctl.sh 2>&1 | grep -E 'fallback|passed'`
Expected: FAIL (no `network_dns` in status).

- [ ] **Step 3: Implement the state, status field and `cmd_redirect` changes as described**

- [ ] **Step 4: Run all tests, twice under load**

Run: `sh tests/run.sh 2>&1 | grep -E 'FAIL|passed'`, then 10 parallel copies of test_ctl as in the earlier flake check (`busybox sh ./test_ctl.sh` ×10 with `&`).
Expected: 0 failed every time.

- [ ] **Step 5: shellcheck and commit**

Commit: `Keep blocking when Unbound cannot resolve: use the network's DNS servers`.

---

### Task 5: Make it loud

**Files:**
- Modify: `module/lib/daemon.sh` (`module_status_line`, `notify_problem`)
- Modify: `module/webroot/app.js:51-54` (status card), `module/webroot/settings.html:104` (NETWORK_FALLBACK description)
- Modify: `README.md` (Features "Health check" bullet), `CHANGELOG.md` (new `## Unreleased` section on top)
- Test: `tests/test_ctl.sh`, `tests/webui/webui.test.cjs`

**Interfaces:**
- Consumes: `run/netdns` (Task 4), `blocked_now` test helper.
- Produces: problem kind `netdns` for `problem_tick`.

Exact strings:

| Where | State | Text |
|---|---|---|
| Module list | network DNS fallback | `⚠ Network DNS fallback · Unbound cannot resolve here · 312,456 domains still blocked` (`1 domain still blocked`; `No blocklist`) |
| Module list | held off | `⚠ Not blocking · Unbound cannot resolve on this network, so apps use the network's DNS` |
| Module list | not running | `⚠ Not running · Unbound does not start, so apps use the network's DNS` |
| Module list | DNS fails (fallback off) | `⚠ Cannot resolve on this network · DNS lookups fail until Unbound can resolve` |
| Module list | blocklist did not load | `⚠ ` in front of today's `Running · …` text for both blocklist cases |
| Module list | redirect off, starting, stopped, last update failed alone | unchanged, no `⚠` |
| Notification | network DNS fallback | title `Network DNS fallback`, text `Unbound cannot resolve names on this network, so the network's DNS servers answer. Blocking still works, but DNSSEC is off and the network sees your lookups.` |
| WebUI card | network DNS fallback | `dot warn`, title `Network DNS fallback`, sub-text = `health_error` |
| WebUI card | held off | `dot bad`, title `Not blocking`, sub-text = `health_error` |
| WebUI card | DNS fails (fallback off) | `dot bad`, title `Cannot resolve on this network` |
| Settings | NETWORK_FALLBACK description | `When Unbound cannot resolve names on a network (one that allows only its own DNS servers, or with a wrong clock), it asks the network's DNS servers instead, still blocking but without DNSSEC. If those fail too, apps use the network's DNS without blocking. Off: DNS fails instead.` |

The fallback's module-list check comes before the `health.error` one in `module_status_line` (both files exist then). Going from the network DNS fallback to held off is a new problem kind, so it is posted again.

- [ ] **Step 1: Update the existing expected strings and write the new tests**

Change the five existing `wait_desc` expectations listed by `grep -n "Using the network's DNS\|Not running · \|Cannot resolve on this network ·\|Not blocking: the blocklist\|the new blocklist did not load" tests/test_ctl.sh` to the table's texts. In `tests/webui/webui.test.cjs:198-200`, the held-off checks now expect the title `Not blocking` and `#status-dot.bad` (was `warn`). New tests:

```sh
# test_ctl, in Task 4's section after the fallback is entered:
wait_desc 5 "⚠ Network DNS fallback · Unbound cannot resolve here · $(blocked_now | sed 's/ blocked$/ still blocked/')" "module list: network DNS fallback"
# test_ctl, notification section (UNBOUND_NOTIFY_AFTER=3), with dns-servers set:
wait_for 8 posted_more "$n0" && pass || fail "network DNS fallback is posted"
assert_eq "network DNS fallback: what is posted" \
  "$(post_line "Network DNS fallback" "Unbound cannot resolve names on this network, so the network's DNS servers answer. Blocking still works, but DNSSEC is off and the network sees your lookups.")" "$(last_post)"
# then echo none > probe-network: held off is posted as well (another kind).
```

```js
// webui.test.cjs, after the held-off checks and before probe goes back to '3':
// the network's DNS servers appear (the supervisor notices within a pass).
fs.writeFileSync(path.join(STATE, 'dns-servers'), ' /10.0.2.3 ');
await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Network DNS fallback', null, { timeout: 20000 });
check('network DNS fallback: amber dot', await page.isVisible('#status-dot.warn'));
check('network DNS fallback: says blocking still works', (await page.textContent('#status-sub')).includes('Blocking still works'));
await shot(page, 'network-dns-fallback-light', page.locator('#status-text'));
fs.unlinkSync(path.join(STATE, 'dns-servers'));
```

- [ ] **Step 2: Run them to see them fail**

Run: `sh tests/run.sh test_ctl.sh 2>&1 | grep -E 'FAIL|passed'` and `node tests/webui/webui.test.cjs | tail -5`
Expected: the changed and new checks FAIL.

- [ ] **Step 3: Implement the strings, the `netdns` notification kind, the WebUI card and settings text; add README and CHANGELOG lines**

CHANGELOG (`## Unreleased`, above `## v1.26.2-r13`), one entry: `- Health check: where Unbound cannot resolve, it now asks the network's DNS servers and keeps blocking, instead of letting apps bypass it. The module list, WebUI and a notification say so; if the network's DNS fails too, it falls back as before.` README's Health check bullet: the same in one or two lines.

- [ ] **Step 4: Run all tests and the WebUI test**

Run: `sh tests/run.sh 2>&1 | grep -E 'FAIL|passed'`; `node tests/webui/webui.test.cjs | tail -3`
Expected: 0 failed; `webui: all passed`.

- [ ] **Step 5: shellcheck and commit**

Commit: `Make the network fallback loud: module list, notification, WebUI`.

---

### Task 6: Emulator smoke test

**Files:**
- Modify: `tests/emulator/smoke.sh:247-279` (health section)

**Interfaces:**
- Consumes: `ctl status`'s `network_dns`, the module-list texts from Task 5.

- [ ] **Step 1: Add a network-DNS stage before today's "cut everything" stage**

`cut_unbound_except NETS...`: for uid 3003, `ACCEPT` UDP/TCP port 53 to each address in `network_dns_servers` (read on the device from `dumpsys connectivity` the way `netdns_read` does, expected `10.0.2.3` on this emulator), then today's `DROP` rules; `-D` undoes both. Checks:

- `wait_until 180 "network DNS fallback: switched" status_has '"network_dns":"10.0.2.3'` (with `failing_lookups`-style lookups driving the counters);
- `redirect_active && ok "network DNS fallback: redirect stays"`;
- `wait_until 10 "module list says network DNS fallback" desc_has "[⚠ Network DNS fallback · Unbound cannot resolve here · "`;
- `ctl block-add fallback-test.example`, then `wait_until 30 "a blocked name stays blocked" unresolvable fallback-test.example`;
- `wait_until 30 "ordinary names resolve through the network's DNS" resolves www.debian.org`;
- lift the cut; `wait_until 180 "back to normal" status_has '"network_dns":""'`; `desc_has "[Running · "`; `ctl block-remove fallback-test.example`.

Today's stage keeps `cut_unbound -I` (everything) and now expects `desc_has "[⚠ Not blocking · Unbound cannot resolve on this network, so apps use the network's DNS] "`.

- [ ] **Step 2: Lint**

Run: `shellcheck -S warning -x -P scripts scripts/*.sh tests/emulator/smoke.sh`
Expected: no output.

- [ ] **Step 3: Commit and push; CI runs the emulator**

Commit: `Emulator: keep blocking through the network's DNS`. Push the branch; the emulator job (Android 14) is the first run on a real system. Fix what it shows before calling the work done.
