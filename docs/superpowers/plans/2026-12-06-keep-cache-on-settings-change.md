# Keep the DNS Cache When Settings Change: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A settings change reloads the running Unbound and keeps its cache, instead of restarting it.

**Architecture:** `apply_with_rollback` (`module/ctl.sh`) tries a reload first (`reload_unbound`, `module/lib/daemon.sh`) and falls back to today's restart only where a reload cannot do the job. The supervisor learns about a settings reload from a flag file and refreshes the resolver name it shows.

**Tech Stack:** POSIX sh run by BusyBox ash (`ASH_STANDALONE=1`), Unbound 1.26.2 on the phone (1.19.2 in the live test), fake Android tools and binaries in `tests/stubs/`.

**Spec:** `docs/superpowers/specs/2026-12-06-keep-cache-on-settings-change-design.md`

## Global Constraints

- Shell code stays POSIX sh for BusyBox ash, and clean under CI's shellcheck: `shellcheck -S warning -s dash -x module/ctl.sh module/lib/*.sh module/service.sh module/action.sh module/uninstall.sh module/customize.sh tests/*.sh tests/stubs/getprop tests/stubs/getevent tests/stubs/inotifyd tests/stubs/iptables tests/stubs/iptables-save tests/stubs/settings tests/stubs/dumpsys tests/stubs/cmd tests/stubs/bin/*`.
- Test first: each new test is run and seen failing before the code it tests is written.
- `tests/test_ctl.sh` takes about 9 minutes. It copies `module/` at its start, so module files may be edited while it runs; `tests/test_ctl.sh` itself may not.
- Commit messages end with exactly one trailer line, `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`, and nothing else. Push to `claude/affectionate-mccarthy-vhps8n` only; no PR, merge to main or release.
- Fixed copy from the spec. CHANGELOG under `## Unreleased`: "Saving settings no longer empties the DNS cache, and apps no longer bypass the blocklist while they apply." WebUI busy texts: "Applying…", "Saving custom.conf…", "Restoring defaults…".
- Unchanged: `NOTIFY` alone still saves without touching Unbound; `ctl.sh restart` still restarts; the JSON results of settings-apply, settings-reset, custom-set and the trust anchor commands keep their shape.

## Review Focus

1. A settings change during the network DNS fallback: the same Unbound is switched to the network's servers again and the redirect stays on. (Task 1, updated fallback test.)
2. A settings change while the redirect is held off: it stays held off, and Unbound is asked again at once. (Task 1, the existing held-off tests plus the recheck.)
3. Unbound dies during the reload without logging a word: the change is rolled back and Unbound runs the previous settings. (Task 1, `reload-dies` test.)
4. Rebind protection turned on together with other settings in one apply: a plain reload, cache emptied. (Task 1, rebind test with two keys.)
5. Unbound still starting (not answering yet) when settings are applied: the restart path, and the new settings applied. (Task 1, `start-delay` test.)

---

### Task 1: Settings changes reload Unbound, keeping its cache

**Files:**
- Modify: `module/ctl.sh` (`backup_files`, `apply_with_rollback`; new `apply_reload`)
- Modify: `module/lib/daemon.sh` (`start_unbound`; new `ublog_mark`, `ublog_since`, `listen_changed`; the supervisor loop in `daemon_main`)
- Modify: `tests/stubs/bin/unbound`, `tests/stubs/bin/unbound-control`
- Modify: `tests/test_ctl.sh` (section "settings: applied to a running Unbound, rolled back when it fails", about line 1388; the fallback settings test, about line 945; the anchor tests, about line 1458)
- Modify: `CHANGELOG.md`

**Interfaces:**
- Produces (daemon.sh):
  - `ublog_mark` prints the byte position just past the end of `$UBLOG`, for `tail -c +MARK`.
  - `ublog_since MARK` prints the non-empty lines Unbound wrote to `$UBLOG` since `MARK`. `start_unbound` uses both instead of its inline `_mark` code.
  - `start_unbound` writes the `interface:` lines of `$DATA/runtime.conf` it starts with to `$RUN/unbound.listen`.
  - `listen_changed` returns 0 when `$DATA/runtime.conf`'s `interface:` lines differ from `$RUN/unbound.listen`, or that file is missing; 1 when they are the same.
  - The supervisor, on each pass before `module_status_line`: if `$RUN/settings.reloaded` exists, remove it and set `_ms_res="$(resolver_label "$(opt RESOLVER)")"`.
- Produces (ctl.sh):
  - `backup_files` also sets `_oldrebind="$(opt REBIND_PROTECT)"`.
  - `apply_reload` returns 0 when the running Unbound loaded the files by a reload; 1 when Unbound did not survive the reload, with `_err` set to Unbound's reason (empty if it logged none); 2 when a reload is not the way (supervisor running but Unbound not answering, or `listen_changed`), or Unbound was not up for it (`reload_unbound` returned 2).
- Stubs:
  - `$STUB_STATE/fail-if` (a pattern) replaces the `STUB_UNBOUND_FAIL_IF` environment variable: the fake `unbound` refuses to start when `options.conf` matches it, as now.
  - The fake `unbound-control`'s `unloadable` (run after "ok" on `reload` and `reload_keep_cache`) also ends Unbound when `custom.conf` contains `BROKEN` or `options.conf` matches `$STUB_STATE/fail-if`, first appending the same error line the fake `unbound` prints (`/data/adb/unbound/custom.conf:1: error: syntax error` or `/data/adb/unbound/options.conf: error: value out of range`) to `$UNBOUND_DATA/log/unbound.log`.

- [ ] **Step 1: Move the stubs to `fail-if` and teach the reload to fail**

In `tests/test_ctl.sh` line ~1390, start the supervisor plainly and write `echo 'cache-max-ttl: 999' > "$STUB_STATE/fail-if"` first; remove `fail-if` at the end of that section. Change the two stubs as in Interfaces.

- [ ] **Step 2: Write the failing tests**

In the settings section, after the supervisor is up (`wait_for 10 jump_present`), add these, in this order, before the existing "bad apply" tests. `calls_mark`, `calls_after`, `queries_now`, `log_mark` and `new_log_has` already exist in the file. Define `reloads() { calls_after "$_m" | grep '^unbound-control \(reload\|reload_keep_cache\|stop\)$'; }` first.

```sh
# A settings change reloads Unbound, keeping its cache, counters and redirect.
_ub="$(cat "$STUB_STATE/unbound.pid")"; echo 7 > "$STUB_STATE/ub.cached"; echo 5 > "$STUB_STATE/ub.queries"
_q0="$(queries_now)"; log_mark="$(wc -l < "$D/log/module.log")"; _m="$(calls_mark)"
assert_contains "settings reload: applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
[ ! -f "$D/run/cache.max" ] && pass || fail "settings reload: the cache's limit is read again"   # before any status call
assert_eq "settings reload: keeps the cache" "unbound-control reload_keep_cache" "$(reloads)"
assert_eq "settings reload: same Unbound" "$_ub" "$(cat "$STUB_STATE/unbound.pid")"
assert_eq "settings reload: cached answers kept" 7 "$(cat "$STUB_STATE/ub.cached")"
assert_eq "settings reload: counters kept" "$_q0" "$(queries_now)"
new_log_has "redirect: removed" && fail "settings reload: the redirect stays on" || pass
# Rebind protection turned on (with another setting): a plain reload.
_m="$(calls_mark)"; ctl settings-apply REBIND_PROTECT=1 PREFETCH=1 >/dev/null
assert_eq "rebind on: a plain reload" "unbound-control reload" "$(reloads)"
assert_eq "rebind on: cache emptied" 0 "$(cat "$STUB_STATE/ub.cached")"
_m="$(calls_mark)"; ctl settings-apply REBIND_PROTECT=0 >/dev/null
assert_eq "rebind off: keeps the cache" "unbound-control reload_keep_cache" "$(reloads)"
# A new block answer: the blocklist just loaded is the last good one.
ctl settings-apply BLOCK_ANSWER=null >/dev/null
assert_eq "block answer: last good blocklist" "$(stat -c %i "$D/blocklist.conf")" "$(stat -c %i "$D/run/blocklist.good")"
ctl settings-apply BLOCK_ANSWER=nxdomain >/dev/null
# Unbound dies during the reload without a word: rolled back.
touch "$STUB_STATE/reload-dies"
out="$(ctl settings-apply PREFETCH=0)"
assert_contains "died in the reload: not applied" '"ok":false' "$out"
assert_not_contains "died in the reload: rolled back" "PREFETCH=0" "$(cat "$D/settings.conf")"
wait_for 10 jump_present && pass || fail "died in the reload: Unbound and the redirect back"
# Unbound still starting: restarted with the new settings, as before.
echo 3 > "$STUB_STATE/start-delay"; kill "$(cat "$STUB_STATE/unbound.pid")"; sleep 1
_m="$(calls_mark)"
assert_contains "still starting: applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
calls_after "$_m" | grep -q '^unbound-control reload' && fail "still starting: no reload" || pass
rm -f "$STUB_STATE/start-delay"; ctl settings-apply PREFETCH=1 >/dev/null
# New listening addresses (::1 gone from loopback): a restart.
: > "$TMP/if_inet6"; _ub="$(cat "$STUB_STATE/unbound.pid")"; _m="$(calls_mark)"
assert_contains "new addresses: applied" '"applied":true' "$(ctl settings-apply PREFETCH=0)"
calls_after "$_m" | grep -q '^unbound-control reload' && fail "new addresses: no reload" || pass
[ "$(cat "$STUB_STATE/unbound.pid")" != "$_ub" ] && pass || fail "new addresses: Unbound restarted"
printf '00000000000000000000000000000001 01 80 10 80       lo\n' > "$TMP/if_inet6"
ctl settings-apply PREFETCH=1 >/dev/null
```

Also:
- Rename "apply restarts unbound" (line ~1392) to "apply reaches unbound".
- In the fallback test (line ~945, "Settings applied meanwhile restart Unbound"), expect the same Unbound switched again: replace both `switched_new "$_ub"` waits with `wait_for 10 eval 'in_net && in_fallback && jump_present && [ "$(cat "$STUB_STATE/unbound.pid")" = "$_ub" ]'`, and fix the comment.
- After "anchor updated" (line ~1458), when the supervisor runs there, assert that the change was a reload: `calls_after "$_m" | grep -qx 'unbound-control reload_keep_cache'`, with `_m="$(calls_mark)"` taken before the command.

- [ ] **Step 3: Run the tests and see them fail**

Run: `sh tests/test_ctl.sh 2>&1 | tail -n 30`
Expected: FAIL lines for the new reload tests (today's code restarts), including "settings reload: keeps the cache"; the "still starting" and "new addresses" tests may already pass. The renamed and updated tests fail where they expect the same Unbound.

- [ ] **Step 4: Implement**

- `daemon.sh`: `ublog_mark`, `ublog_since`, `listen_changed`, the `unbound.listen` record in `start_unbound`, and the `settings.reloaded` check in the supervisor loop, as in Interfaces.
- `ctl.sh`, `apply_reload`: return 2 unless `unbound_running && ubctl status` and `! listen_changed`. Otherwise `stats_bank`; take `ublog_mark`; call `reload_unbound fresh` when `_oldrebind` is not 1 and `opt REBIND_PROTECT` is 1, else `reload_unbound`. On 0: `blocklist_keep blocklist.good`, remove `$RUN/cache.max`, touch `$RUN/recheck` if `$RUN/health.error` exists, touch `$RUN/settings.reloaded`, `wake_daemon`. On 1: set `_err` to the last two lines of `ublog_since`, joined by spaces as `start_error` is. Return its result.
- `ctl.sh`, `apply_with_rollback`: after `regenerate` and the supervisor check, `apply_reload`. On 0 it is applied (same log line and JSON as today). On 1 skip the restart and go to today's rollback, using `_err` from `apply_reload`. On 2 do today's `restart_unbound_wait failfast` path unchanged.
- `CHANGELOG.md`: the spec's line under `## Unreleased`.

- [ ] **Step 5: Run everything and see it pass**

Run: `sh tests/run.sh`, then the shellcheck command from Global Constraints.
Expected: every suite reports `0 failed` (test_ctl above its old 594 by the new checks); shellcheck prints nothing.

- [ ] **Step 6: Commit and push**

```bash
git add module/ctl.sh module/lib/daemon.sh tests/stubs/bin/unbound tests/stubs/bin/unbound-control tests/test_ctl.sh CHANGELOG.md
git commit   # "Settings: reload Unbound and keep its cache, instead of restarting"
git push origin claude/affectionate-mccarthy-vhps8n
```

### Task 2: Prove Unbound keeps the cache on a real reload

**Files:**
- Modify: `tests/test_unbound_live.sh` (after "live: still blocking through the network's DNS server", about line 180)

**Interfaces:**
- Consumes: `reload_unbound` (daemon.sh, already sourced there), the live file's `render` and `ubctl`, and `upstream_network`.

- [ ] **Step 1: Write the test**

While the main Unbound forwards to the test network server, its answer for `net.example.com` is in the cache. Write `echo "$UB" > "$RUN/unbound.pid"` so `reload_unbound` can find it. Then, with `cnt` reading `msg.cache.count` from `ubctl stats_noreset`:
- `c0="$(cnt)"`, then `[ "$c0" -gt 0 ]`: "live: an answer cached before the reload".
- `render PREFETCH=0; reload_unbound`, then `assert_eq "live: a settings reload keeps the cache" "$c0" "$(cnt)"`.
- `render CACHE_SIZE=small; reload_unbound`, then `assert_eq "live: a new cache size empties it" 0 "$(cnt)"` and `assert_contains "live: Unbound says why" "cannot reuse caches" "$(cat "$TMP/unbound.out")"`.
- `render; reload_unbound; upstream_network "127.0.0.1@$((PORT + 1))"`, because the reloads dropped the switch that the following "switched back" test undoes.

- [ ] **Step 2: Run it**

Run: `sh tests/test_unbound_live.sh`
Expected: `test_unbound_live.sh: 49 passed, 0 failed` (45 plus four). This checks Unbound's own behaviour, which already exists, so it passes at once. If it fails, the design's premise is wrong: stop and report.

- [ ] **Step 3: Commit and push**

```bash
git add tests/test_unbound_live.sh
git commit   # "Live test: a settings reload keeps Unbound's cache; a new size empties it"
git push origin claude/affectionate-mccarthy-vhps8n
```

### Task 3: WebUI and emulator wording

**Files:**
- Modify: `module/webroot/settings.js:134,149,172`, `module/webroot/settings.html:147`
- Modify: `tests/webui/webui.test.cjs` (after "quad9 rendered", about line 282)
- Modify: `tests/emulator/smoke.sh:201-205`

**Interfaces:**
- Consumes: Task 1's behaviour (the WebUI test drives `ctl.sh` with the stubs).

- [ ] **Step 1: Write the failing WebUI test**

Record the busy texts from the "quad9" apply onward, as the NOTIFY test does, and the fake Unbound's pid before that apply. Assert: `check('applies without restarting Unbound', ubPid() === pidBefore)` and `check('says applying', busyTexts.includes('Applying…'))`. Move the existing `ubPid` and observer setup up so both tests share them.

- [ ] **Step 2: Run it and see it fail**

Run: `node tests/webui/webui.test.cjs`
Expected: FAIL "says applying" (today's text is "Applying… Unbound is restarting"). "applies without restarting Unbound" already passes after Task 1.

- [ ] **Step 3: Change the texts**

`settings.js`: "Applying…", "Saving custom.conf…", "Restoring defaults…" in place of the three "… Unbound is restarting" texts. `settings.html`: `busy-text` default "Applying…". Leave `NO_RESTART` as it is.

- [ ] **Step 4: Emulator wording**

`tests/emulator/smoke.sh`: "query totals survive the restart" becomes "query totals survive the change", and "dropped on restart" becomes "dropped on the change". It runs only in CI's emulator job.

- [ ] **Step 5: Run and see it pass**

Run: `node tests/webui/webui.test.cjs`, then `sh tests/run.sh`.
Expected: `webui: all passed`; every suite `0 failed`.

- [ ] **Step 6: Commit, push, check CI**

```bash
git add module/webroot/settings.js module/webroot/settings.html tests/webui/webui.test.cjs tests/emulator/smoke.sh
git commit   # "WebUI: settings apply without saying Unbound restarts"
git push origin claude/affectionate-mccarthy-vhps8n
```

Then wait for the branch's CI run (`gh api 'repos/corruptnova/Unbound-DNS-Module/actions/runs?branch=claude/affectionate-mccarthy-vhps8n&per_page=1'`) and confirm every job, the emulator included, ends in `success`. Mark the spec done in `docs/HANDOFF.md`.
