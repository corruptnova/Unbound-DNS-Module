# Fail closed (falling back off) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** With "Fall back to the network's DNS" off, apps' DNS never reaches the network's servers: the redirect stays while Unbound is down (and goes in at the supervisor's start), and IPv6 DNS is rejected where IPv6 NAT is missing.

**Architecture:** The supervisor (`daemon_main`) stops removing the redirect when Unbound is not running and the switch is off; `redirect.sh` gains an IPv6 filter-table reject chain used instead of "not redirected" when the switch is off; the status line, `ctl.sh status` consumers and the WebUI say DNS is blocked. A takeover marker keeps the redirect across a hot install's switch-over.

**Tech Stack:** BusyBox ash shell (`module/`), iptables/ip6tables (stubbed in tests), WebUI (plain JS, Playwright test), Android emulator smoke test.

**Spec:** `docs/superpowers/specs/2026-12-13-fail-closed-design.md`

## Global Constraints

- Setting: `NETWORK_FALLBACK` (0/1, default 1). Only `0` changes anything; with `1` every behaviour stays exactly as today.
- Switch text (settings.html), the sentence's new end, verbatim: `Off: DNS fails instead, also while Unbound is not running.`
- Module list status while Unbound is down and the redirect is kept, verbatim: `⚠ Not running · DNS is blocked until Unbound runs (falling back is off)`
- Log line when the redirect is kept, once per Unbound outage: `redirect: kept while Unbound is not running (falling back is off)`
- IPv6 reject chain: filter table, name `UNBOUND_DNS6`; exempt uids `RETURN` first (as `UNBOUND_DOT`), then `-p udp --dport 53 -j REJECT` and `-p tcp --dport 53 -j REJECT --reject-with tcp-reset`; jump `-j UNBOUND_DNS6` in filter `OUTPUT`. `run/redirect.v6` then holds `blocked`.
- The way out always restores normal DNS: Stop, module disabled or removed, and `REDIRECT=0` (Action button) remove everything, Unbound up or down.
- Exemptions unchanged: Unbound's uid, `1073`, the captive-portal app, the NAT64 discovery name.
- Shell: BusyBox ash; `shellcheck -S warning -s dash` clean; commit messages end with only `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. A start that keeps failing (broken `custom.conf`) with the switch off: the redirect stays, the status says DNS is blocked, and the Action button still removes the redirect while Unbound is down. (Task 2 tests.)
2. Stop, or the module disabled, while fail-closed: every rule goes, as today. (Task 2 tests.)
3. The switch turned on while Unbound is down: the kept redirect goes within a pass, without Unbound running. (Task 2 test.)
4. Another app flushing our ip6tables rules while `UNBOUND_DNS6` is in place: the repair puts the reject chain back, not "unsupported". (Task 1 test.)
5. A hot install from a version without this feature: its old supervisor removes the redirect as it stops, so that first switch-over still has a gap. Accepted, not testable; noted in the handoff by Task 5.

---

### Task 1: IPv6 reject where IPv6 NAT is missing

**Files:**
- Modify: `module/lib/redirect.sh`
- Test: `tests/test_ctl.sh` (redirect section; stub `ip6tables.nonat` makes the nat table fail)

**Interfaces:**
- Produces: `_v6_block_add` (builds `UNBOUND_DNS6` and its jump; 0 on success), `_v6_block_del`; `redirect_v6_sync` (called by the supervisor each pass while the redirect is applied: when `run/redirect.v6` is `unsupported` or `blocked` and does not match `NETWORK_FALLBACK`, adds or removes the block and rewrites the file; logs `redirect: IPv6 DNS rejected (no IPv6 NAT, falling back is off)` or `redirect: IPv6 DNS not redirected (no IPv6 NAT)` on a change). `redirect_apply`, `redirect_repair` and `redirect_remove` keep their names and return values.

- [ ] **Step 1: Write the failing tests** (daemon started with `UNBOUND_POLL=1 UNBOUND_MAINT=2`, as the blocked-rotation test does, since the IPv6 repair runs on maintenance passes; `touch "$STUB_STATE/ip6tables.nonat"` before it starts):

```sh
v6_block_present() { grep -qx -- '-j UNBOUND_DNS6' "$STUB_STATE/ip6tables/filter/OUTPUT" 2>/dev/null \
    && grep -qx -- '-p udp --dport 53 -j REJECT' "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6" 2>/dev/null; }
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
wait_for 10 v6_block_present && pass || fail "fail closed: IPv6 DNS rejected without IPv6 NAT"
assert_contains "fail closed: status says ipv6 blocked" '"ipv6":"blocked"' "$(ctl status)"
head -n 1 "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6" | grep -q -- '--uid-owner' && pass || fail "fail closed: exempt uids first"
rm -f "$STUB_STATE/ip6tables/filter/UNBOUND_DNS6"; : > "$STUB_STATE/ip6tables/filter/OUTPUT"   # another app flushed them
wait_for 10 v6_block_present && pass || fail "fail closed: the IPv6 reject put back"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
wait_for 10 eval '! v6_block_present' && pass || fail "falling back on: IPv6 DNS not rejected"
assert_contains "falling back on: ipv6 unsupported again" '"ipv6":"unsupported"' "$(ctl status)"
ctl redirect off >/dev/null
v6_block_present && fail "redirect off: no IPv6 reject" || pass
```

- [ ] **Step 2: Run** `sh tests/run.sh test_ctl.sh`. Expected: the new checks FAIL (no `UNBOUND_DNS6`, `"ipv6":"unsupported"`).
- [ ] **Step 3: Implement** in `redirect.sh`: `redirect_apply`'s and `redirect_repair`'s "no IPv6 NAT" branches call `_v6_block_add` and write `blocked` when `opt NETWORK_FALLBACK` is `0` (else `unsupported` as today); `redirect_remove` calls `_v6_block_del`; `redirect_missing all` counts a missing `UNBOUND_DNS6` jump when `redirect.v6` is `blocked`. `redirect_v6_sync` as in Interfaces; `daemon_main` calls it each pass where it already calls `redirect_missing`.
- [ ] **Step 4: Run** `sh tests/run.sh test_ctl.sh` and both shellchecks from the handoff. Expected: 0 failed, silent.
- [ ] **Step 5: Commit** `Fail closed: reject IPv6 DNS where IPv6 NAT is missing`.

### Task 2: Keep the redirect while Unbound is down

**Files:**
- Modify: `module/lib/daemon.sh` (`daemon_main`'s "Unbound not running" branch and its start), `module/ctl.sh` (settings-apply wakes the supervisor for `NETWORK_FALLBACK`)
- Test: `tests/test_ctl.sh`

**Interfaces:**
- Consumes: Task 1's `redirect_apply` (sets `blocked` when the switch is off).
- Produces: `fail_closed` in `daemon.sh`: true (0) when `opt NETWORK_FALLBACK` is `0` and the `REDIRECT` setting is `1`. Task 3 and Task 4 use it.

- [ ] **Step 1: Write the failing tests** (Unbound kept down with `echo 1000 > "$STUB_STATE/start-fails"`, then `rm` it; `jump_present` as in the file):

```sh
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null
kill "$(cat "$D/run/unbound.pid")"; echo 1000 > "$STUB_STATE/start-fails"
wait_for 10 eval 'ctl status | grep -q "\"running\":false"' || fail "fail closed: Unbound down"
jump_present && pass || fail "fail closed: redirect kept while Unbound is down"
wait_for 5 new_log_has 'redirect: kept while Unbound is not running (falling back is off)' && pass || fail "fail closed: logged"
ctl redirect off >/dev/null; wait_for 10 jump_absent && pass || fail "fail closed: Action still turns the redirect off"
ctl redirect on >/dev/null; wait_for 10 jump_present && pass || fail "fail closed: redirect back on while Unbound is down"
ctl settings-apply NETWORK_FALLBACK=1 >/dev/null
wait_for 10 jump_absent && pass || fail "falling back on while Unbound is down: redirect removed"
ctl settings-apply NETWORK_FALLBACK=0 >/dev/null; wait_for 10 jump_present || fail "fail closed again"
ctl stop >/dev/null; jump_absent && pass || fail "fail closed: Stop removes the redirect"
# At the start: in place before Unbound answers.
rm -f "$STUB_STATE/start-fails"; echo 5 > "$STUB_STATE/start-delay"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 3 jump_present && pass || fail "fail closed: redirect in place before Unbound answers"
rm -f "$STUB_STATE/start-delay"
```

Plus: `settings-apply NETWORK_FALLBACK=0` with Unbound running makes no reload (`reloads_since` as in the local-names tests: 0) and prints `"applied":true`.

- [ ] **Step 2: Run** `sh tests/run.sh test_ctl.sh`. Expected: the new checks FAIL (redirect removed while down; not in place at the start).
- [ ] **Step 3: Implement** `fail_closed` and, in `daemon_main`'s `! child_alive` branch: with `fail_closed`, keep `_applied` (log the line once per outage) and `redirect_apply` when `_applied` is `0`; otherwise remove as today. `ctl.sh` settings-apply: `NETWORK_FALLBACK` joins `NOTIFY|CACHE_KEEP` as saved without a reload, and wakes the supervisor. `settings.js`: `NETWORK_FALLBACK` joins `NO_RESTART`.
- [ ] **Step 4: Run** `sh tests/run.sh test_ctl.sh`, the WebUI test and the shellchecks. Expected: 0 failed; the existing "falling back on" tests unchanged.
- [ ] **Step 5: Commit** `Fail closed: keep the redirect while Unbound is not running`.

### Task 3: A hot install keeps the redirect

**Files:**
- Modify: `module/ctl.sh` (`cmd_takeover`), `module/lib/daemon.sh` (`all_down`, the supervisor's exit)
- Test: `tests/test_ctl.sh` (hot install section)

**Interfaces:**
- Consumes: `fail_closed` (Task 2).
- Produces: `all_down keep` (everything but `redirect_remove`); marker `run/takeover` (written by `cmd_takeover` before it stops the old supervisor, removed after the new one starts).

- [ ] **Step 1: Write the failing test** (switch off, supervisor running):

```sh
_m="$(calls_mark)"; ctl takeover >/dev/null 2>&1
wait_for 30 new_dpid "$old" || fail "fail closed: takeover: a new supervisor"
assert_eq "fail closed: takeover never removed the redirect" "" \
    "$(calls_after "$_m" | grep -- '-t nat -D OUTPUT -j UNBOUND_DNS')"
jump_present && pass || fail "fail closed: takeover: redirect on"
[ -e "$D/run/takeover" ] && fail "fail closed: takeover: marker gone" || pass
```

- [ ] **Step 2: Run**; expected FAIL (the old supervisor's exit and `cmd_takeover`'s `all_down` remove the jump).
- [ ] **Step 3: Implement:** the supervisor's exit and `cmd_takeover` call `all_down keep` when `run/takeover` exists and `fail_closed`; `cmd_takeover` removes the marker after `cmd_start`.
- [ ] **Step 4: Run** `sh tests/run.sh test_ctl.sh`; expected 0 failed, existing takeover tests (switch on) unchanged.
- [ ] **Step 5: Commit** `Fail closed: a hot install keeps the redirect`.

### Task 4: Say so: status line, WebUI, switch text

**Files:**
- Modify: `module/lib/daemon.sh` (`module_status_line`), `module/webroot/app.js` (`renderStatus`, the IPv6 tile, the Network card's `down`), `module/webroot/settings.html` (switch text)
- Test: `tests/test_ctl.sh` (module.prop), `tests/webui/webui.test.cjs`

**Interfaces:**
- Consumes: `fail_closed`; status JSON as today (`running:false` with `redirect_active:true` means DNS is blocked; `ipv6:"blocked"`).

- [ ] **Step 1: Write the failing tests:** `test_ctl.sh`, Unbound down with the switch off: `wait_for 10 desc_has '[⚠ Not running · DNS is blocked until Unbound runs (falling back is off)] '`. WebUI test, status stubbed to `running:false, redirect_active:true, redirect_enabled:true`: `#status-text` is `DNS blocked`, `#status-sub` contains `falling back to the network's DNS is off`; with `ipv6:"blocked"` the IPv6 tile reads `Blocked`; the Settings switch text contains `Off: DNS fails instead, also while Unbound is not running.`
- [ ] **Step 2: Run** both tests; expected FAIL.
- [ ] **Step 3: Implement:** `module_status_line`'s `! child_alive` branch uses the Global Constraints text when `fail_closed` and the redirect is applied; `renderStatus` shows `DNS blocked` / `Unbound is not running, and falling back to the network's DNS is off, so lookups fail until it runs again.`; the IPv6 tile maps `blocked` to `Blocked`; the Network card's `down` reads `nothing: DNS is blocked until Unbound runs` when the redirect is active; the switch text.
- [ ] **Step 4: Run** `sh tests/run.sh test_ctl.sh` and `node tests/webui/webui.test.cjs --screenshots DIR` (look at the status card in light and dark). Expected: 0 failed.
- [ ] **Step 5: Commit** `Fail closed: say DNS is blocked while Unbound is down`.

### Task 5: Emulator stage and docs

**Files:**
- Modify: `tests/emulator/smoke.sh`, `README.md`, `docs/DEVELOPMENT.md`, `CHANGELOG.md`, `docs/HANDOFF.md`

- [ ] **Step 1: Emulator stage** (after the fail-safe stage, before the stages that stop Unbound on purpose): `ctl settings-apply NETWORK_FALLBACK=0`; the emulator has no IPv6 NAT, so `ctl status` shows `"ipv6":"blocked"`; `kill -9` Unbound; while it is down `redirect_active` stays and `unresolvable www.example.org`; once it restarts, `resolves` again; `ctl settings-apply NETWORK_FALLBACK=1`, `"ipv6":"unsupported"` again. `bash -n` and the smoke shellcheck silent.
- [ ] **Step 2: Docs:** README's setting line; DEVELOPMENT.md (the fail-closed paragraph: kept redirect, `UNBOUND_DNS6`, `run/takeover`); CHANGELOG `## Unreleased`: `With "Fall back to the network's DNS" off, DNS now also fails while Unbound is not running, instead of going to the network's DNS; IPv6 DNS that cannot be redirected is blocked too.`; HANDOFF: the item in "What was done", Review Focus 5 under accepted limits, the fail-closed idea removed from "Ideas".
- [ ] **Step 3: Full run:** `sh tests/run.sh` as root, the WebUI test, both shellchecks: 0 failed. Push; CI with the emulator green.
- [ ] **Step 4: Commit** `Fail closed: emulator stage and docs`.
