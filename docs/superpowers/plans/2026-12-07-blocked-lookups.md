# Blocked Lookups Page Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A "Blocked lookups" WebUI page, opened from the main screen, with a switch that records every lookup Unbound blocks into a small capped tally, without touching Unbound's start, cache or readable log.

**Architecture:** Unbound's `log-local-actions` writes one line per local-zone answer to its stderr log. A new library (`module/lib/blocked.sh` + `blocked.awk`) folds the blocking lines into a tally file under `log/`, remembering how far it read; the supervisor folds every pass and before rotating the log, and `ctl.sh blocked` folds before printing JSON. One filter keeps those lines out of everything that shows Unbound's log. The switch is the setting `LOG_BLOCKED`, applied with `unbound-control set_option` (no reload).

**Tech Stack:** BusyBox ash / POSIX sh, BusyBox awk, Unbound 1.26.2, vanilla JS WebUI, Playwright test.

**Spec:** `docs/superpowers/specs/2026-12-07-blocked-lookups-design.md`

## Global Constraints

- Setting `LOG_BLOCKED`, values `0`/`1`, default `0`, in `SETTING_KEYS`.
- Only zone types `always_nxdomain` and `always_null` count as blocked.
- At most 500 names in the tally; the least recently blocked go first.
- Turning recording on or off alone never reloads, restarts or stops Unbound.
- Nothing is recorded while `LOG_BLOCKED` is `0`; turning it on starts from the log's current end.
- Page copy, verbatim: title "Blocked lookups"; switch "Record blocked lookups"; blurb "Off by default. While on, every blocked lookup is written to the phone's storage: a little more wear and battery, and a record of the blocked names this phone looked up, kept until you clear it. It can't tell which app asked."; header "N blocked since TIME"; empty "Recording is off." / "Nothing blocked yet."; Clear confirm "Tap again to clear"; row note "caught by ZONE".
- The page reads the list every 5 s while visible, one read at a time.
- Shell code passes CI's shellcheck (`-S warning -s dash`); tests use the stubs in `tests/stubs/`.
- Fix and build test-first: each test is seen failing for the expected reason before the code.
- Commit messages: short imperative subject, prose body, ending with only `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. No session links.

## Review Focus

- A line Unbound is still writing when a fold runs (no newline yet): counted once, whole, at the next fold. Test in Task 1.
- A name Unbound prints with escapes (`\\`, `\"`, `\032`): `ctl.sh blocked` stays valid JSON. Test in Task 1.
- `custom.conf` setting `log-local-actions: yes` while the switch is off: nothing recorded, and the lines still stay out of the Log card. Tests in Tasks 1 and 3.
- Switched on while Unbound is not running: saved, `applied:false`, and the next start records (the line is in `options.conf`). Test in Task 2.
- `custom.conf` setting `log-time-ascii: no` (lines start `[1796600000] unbound[...]`): still parsed. Test in Task 1.

---

### Task 1: The tally (setting key, fold, `ctl.sh blocked` and `blocked-clear`)

**Files:**
- Create: `module/lib/blocked.sh`, `module/lib/blocked.awk`
- Modify: `module/lib/settings.sh` (`SETTING_KEYS`, `setting_default`, `setting_valid`), `module/ctl.sh` (source `blocked.sh` after `cachesave.sh`; commands `blocked`, `blocked-clear`; `usage` lines; `_do_settings_apply` marks the log's end when `LOG_BLOCKED` goes from 0 to 1)
- Test: `tests/test_ctl.sh` (new section `# --- blocked lookups ---` before `# --- module disabled in the manager`), `tests/test_unbound_live.sh`

**Interfaces:**
- Produces (in `blocked.sh`):
  - `BLOCKED_FILE="$LOGDIR/blocked"`, `BLOCKED_POS="$RUN/blocked.pos"`
  - `blocked_fold` — returns 0; does nothing unless `opt LOG_BLOCKED` is 1; under `lock_wait blocked 10`.
  - `blocked_json` — prints `{"on":BOOL,"since":EPOCH,"total":N,"names":[{"name":S,"zone":S,"count":N,"last":S}...]}`, names newest first; names and zones without the trailing dot.
  - `blocked_clear` — empties the tally, `since` = now, total 0, position = end of log.
  - `blocked_mark_end` — position = current size of `$UBLOG` (0 if absent).
  - `ublog_filter` — stdin to stdout, without blocked-lookup lines.
- `blocked.awk` call: `LC_ALL=C awk -v tally="$OLD_TALLY" -v now="$(now)" -f "$LIB_DIR/blocked.awk" < NEW_LOG_LINES > NEW_TALLY`; it reads the old tally itself in `BEGIN` (missing or empty: a new one, `since` = `now`).
- Tally file format (decided here): first line `#<TAB>SINCE<TAB>TOTAL<TAB>SEQ`; then one line per name `SEQ<TAB>COUNT<TAB>TIME<TAB>NAME<TAB>ZONE`, `SEQ` growing with each fold so the newest has the highest. `TIME` is the log line's time text as Unbound wrote it.
- A blocked-lookup line is one where the field after `info:` is followed by `always_nxdomain` or `always_null`: `... info: ZONE TYPE IP@PORT NAME QTYPE QCLASS`. Find `info:` by field, not by position, so the time format does not matter.

- [ ] **Step 1: Write the failing tests** in `tests/test_ctl.sh`, with a helper

```sh
# blocked_line NAME ZONE [TYPE] [TIME]: a line as Unbound's log-local-actions writes it.
blocked_line() { printf '%s unbound[4242:0] info: %s. %s 127.0.0.1@41234 %s. A IN\n' \
    "${4:-Dec 07 12:04:31}" "$2" "${3:-always_nxdomain}" "$1" >> "$D/log/unbound.log"; }
```
  and these checks (Unbound not running; `ctl settings-apply LOG_BLOCKED=1` saves it):
  - `ctl settings-apply LOG_BLOCKED=2` fails; default `opt LOG_BLOCKED` is 0 (`ctl settings` JSON has `"LOG_BLOCKED":"0"`).
  - off: two `blocked_line`s, then `ctl blocked` → `assert_contains '"on":false'`, `'"names":[]'`.
  - `ctl settings-apply LOG_BLOCKED=1`; lines logged before it are not counted: `'"total":0'`.
  - `blocked_line ads.example.com ads.example.com` ×3, `blocked_line x.tracker.net tracker.net always_null "Dec 07 12:05:00"` → JSON valid (`assert_json`); first name is `x.tracker.net` with `"zone":"tracker.net"`, `"count":1`, `"last":"Dec 07 12:05:00"`; `ads.example.com` has `"count":3`; `"total":4`.
  - not blocks: `blocked_line ok.ads.example.com ok.ads.example.com transparent`, `blocked_line localhost localhost static` → neither name in the JSON, total still 4.
  - a line cut short: `printf 'Dec 07 12:06:00 unbound[4242:0] info: half.example. always_nxdomain 127.0.0.1@1 half.ex' >> log`; `ctl blocked` has no `half.`; then `printf 'ample. A IN\n' >> log`; `ctl blocked` has `"name":"half.example"` with `"count":1`.
  - escapes: `blocked_line 'we\\"ird\\032.example' weird.example` → `assert_json` on `ctl blocked`.
  - log-time-ascii off: `printf '[1796600000] unbound[4242:0] info: epoch.example. always_nxdomain 127.0.0.1@1 epoch.example. A IN\n' >> log` → `"name":"epoch.example"` present.
  - rotation: `cp log log.1; : > log`, two `blocked_line rot.example rot.example` → `rot.example` with `"count":2`.
  - cap: 510 distinct names logged in order → `grep -o '"name"' | wc -l` is 500, and the first 10 names are gone.
  - `ctl blocked-clear` → `'"total":0'`, `'"names":[]'`, `since` within 5 s of `date +%s`; a line logged before the clear is not counted afterwards.
  - off again keeps the list: `ctl settings-apply LOG_BLOCKED=0` after one new line → that name still listed; a further line → not counted.
  - the tally file is root's, mode 600.

- [ ] **Step 2: Run to see them fail**

Run: `sh tests/test_ctl.sh 2>&1 | grep -E 'FAIL|passed'` (about 12 minutes; or temporarily run only the new section by sourcing the setup part)
Expected: FAILs on `LOG_BLOCKED` unknown and `blocked` an unknown command.

- [ ] **Step 3: Add `LOG_BLOCKED`** to `settings.sh`: in `SETTING_KEYS` (after `NOTIFY`), default `0` with `DNSSEC_PERMISSIVE|REBIND_PROTECT`, valid with the other 0/1 keys.

- [ ] **Step 4: Write `blocked.awk`** — reads the old tally in `BEGIN` (`getline < tally`), then new log lines on stdin; prints the new tally. Per blocked line: `SEQ` = old `SEQ` + 1 once per run, count += 1, time and zone replaced; total += 1. Keeps the 500 names with the highest `SEQ` (ties: keep the ones met last). Fails closed on nothing: unknown lines are skipped.

- [ ] **Step 5: Write `blocked.sh`** with the interfaces above. `blocked_fold`: size of `$UBLOG`; if smaller than the position, the position is 0; read the bytes from the position to the last newline only (a partial last line stays for the next fold); run `blocked.awk`; write the tally to a temp file, `chmod 0600`, `mv -f`; then store the new position. `blocked_json` uses `json_esc` for names, zones and times. `ublog_filter`: `grep -v -E ' info: [^ ]+ always_(nxdomain|null) '`.

- [ ] **Step 6: Wire `ctl.sh`**: `. "$LIB_DIR/blocked.sh"` after `cachesave.sh`; `blocked) blocked_fold; blocked_json ;;` and `blocked-clear) blocked_clear && printf '{"ok":true}\n' ;;`; two `usage` lines ("blocked: blocked lookups recorded (JSON)", "blocked-clear: empty that list"). In `_do_settings_apply`, before anything is saved: if the keys set `LOG_BLOCKED=1` and `opt LOG_BLOCKED` is 0, `blocked_mark_end`.

- [ ] **Step 7: Live check of the format** in `tests/test_unbound_live.sh`, after the "always_null answers" checks: `ubctl set_option log-local-actions: yes`, `q null.example A`, then `tail -n 5 "$TMP/unbound.out" | LC_ALL=C awk -v tally=/dev/null -v now=0 -f "$LIB_DIR/blocked.awk"` and assert, with `awk -F'\t' '$4 == "null.example" && $5 == "null.example" && $2 == 1'`, that a row is there; `ubctl set_option log-local-actions: no` after.

- [ ] **Step 8: Run the tests and shellcheck**

Run: `sh tests/run.sh 2>&1 | grep -E 'FAIL|passed'` and CI's two shellcheck commands (in `docs/HANDOFF.md`, "Tests").
Expected: no FAIL; shellcheck silent.

- [ ] **Step 9: Commit** — `Blocked lookups: tally of what Unbound blocks (ctl.sh blocked, blocked-clear)`

### Task 2: The switch applies at once

**Files:**
- Modify: `module/lib/settings.sh` (`write_options_conf`), `module/ctl.sh` (`_do_settings_apply`)
- Test: `tests/test_ctl.sh` (the blocked lookups section)

**Interfaces:**
- Consumes: Task 1's `LOG_BLOCKED` key and its 0-to-1 `blocked_mark_end` in `_do_settings_apply`.
- Produces: `options.conf` has `    log-local-actions: yes` while `LOG_BLOCKED` is 1, nothing about it while 0.

- [ ] **Step 1: Write the failing tests**
  - Unbound not running: `ctl settings-apply LOG_BLOCKED=1` → `'"applied":false'`; `options.conf` contains `log-local-actions: yes`; set back to 0 → no `log-local-actions` in `options.conf`.
  - supervisor running (`cache_up`-style start): `_m="$(calls_mark)"; _ub=$(cat "$STUB_STATE/unbound.pid")`; `ctl settings-apply LOG_BLOCKED=1` → `'"applied":true'`; `calls_after "$_m"` contains `unbound-control set_option log-local-actions: yes` and no `reload`, `reload_keep_cache` or `stop`; same `unbound.pid`. Off → `set_option log-local-actions: no`, again no reload.
  - with another setting (`LOG_BLOCKED=1 PREFETCH=0`): applied with the usual reload, and `options.conf` has the line.
  - "Restore all defaults" (`ctl settings-reset`) → `LOG_BLOCKED` back to 0, no line in `options.conf`.

- [ ] **Step 2: Run to see them fail**

Run: `sh tests/test_ctl.sh 2>&1 | grep -E 'FAIL|passed'`
Expected: FAIL on `set_option` not called and the `options.conf` line missing.

- [ ] **Step 3: Implement.** `write_options_conf`: the line when `opt LOG_BLOCKED` is 1. `_do_settings_apply`: `LOG_BLOCKED` joins `NOTIFY|CACHE_KEEP` as a key that does not need a reload; on that path, when `LOG_BLOCKED` is among the keys, `write_options_conf`, then `ubctl set_option "log-local-actions: yes|no"` if `unbound_running`; print `"applied":true` only if that succeeded, else `"applied":false` and log "settings: saved (...); used when Unbound next starts".

- [ ] **Step 4: Run the tests and shellcheck** (as Task 1, Step 8). Expected: no FAIL.

- [ ] **Step 5: Commit** — `Blocked lookups: the switch applies at once, without a reload`

### Task 3: Unbound's log stays readable; the supervisor folds

**Files:**
- Modify: `module/lib/daemon.sh` (`ublog_since`, `rotate_logs`, `daemon_main`), `module/ctl.sh` (`log` command, `cmd_diag`)
- Modify: `tests/stubs/bin/unbound-control` (new option `$STUB_STATE/log-after-error`)
- Test: `tests/test_ctl.sh` (the blocked lookups section)

**Interfaces:**
- Consumes: `ublog_filter`, `blocked_fold` (Task 1).
- Produces: nothing new for later tasks.

- [ ] **Step 1: Stub option.** In `unloadable`, after writing an error line to the log, if `$STUB_STATE/log-after-error` exists, append one `always_nxdomain` line in the format above (then remove the file).

- [ ] **Step 2: Write the failing tests**
  - `ctl log unbound 200` and `ctl diag` after `blocked_line`s and an ordinary `error: x` line: contain `error: x`, not `always_nxdomain`. Also with `LOG_BLOCKED=0` (custom.conf's own logging).
  - a settings change that fails (`echo 'cache-max-ttl: 999' > "$STUB_STATE/fail-if"`, `touch "$STUB_STATE/log-after-error"`, `ctl settings-apply CACHE_MAX_TTL=999`): output contains `value out of range`, not `always_nxdomain`.
  - supervisor folds on its own: supervisor with `UNBOUND_POLL=1`, `LOG_BLOCKED=1`, `blocked_line pass.example pass.example` → `wait_for 5` until `$D/log/blocked` contains `pass.example` (no `ctl blocked` call).
  - rotation keeps everything: supervisor with `UNBOUND_MAINT=2`; fill `unbound.log` past 512 KB with ordinary lines, then `blocked_line big.example big.example` and `error: keep me` → `wait_for 10` until `unbound.log.1` exists; `unbound.log.1` contains `keep me`, not `always_nxdomain`; `ctl blocked` lists `big.example`.

- [ ] **Step 3: Run to see them fail.** Expected: FAILs on blocked lines in the log views, the error text, no fold without `ctl blocked`, and the rotated copy.

- [ ] **Step 4: Implement.** `ublog_since` pipes through `ublog_filter`; `ctl.sh log unbound` filters before `tail`; `cmd_diag`'s unbound log filters before `tail -n 40`; `rotate_logs` calls `blocked_fold` first, then writes `unbound.log.1` with `ublog_filter < "$UBLOG"` instead of `cp`, then empties `unbound.log`; `daemon_main` calls `blocked_fold` once per pass (next to `module_status_line`), which returns at once when the setting is off or the log has not grown.

- [ ] **Step 5: Run the tests and shellcheck.** Expected: no FAIL.

- [ ] **Step 6: Commit** — `Blocked lookups: kept out of Unbound's log views; folded every pass and before rotation`

### Task 4: The page

**Files:**
- Create: `module/webroot/blocked.html`, `module/webroot/blocked.js`
- Modify: `module/webroot/index.html` (top bar: `<a class="icon-btn" href="blocked.html" id="blocked-link" aria-label="Blocked lookups" title="Blocked lookups">` before `#settings-link`, an outline "block" icon), `module/webroot/style.css` (rows only if existing classes do not do)
- Test: `tests/webui/webui.test.cjs`

**Interfaces:**
- Consumes: `ctl.sh blocked`, `ctl.sh blocked-clear`, `ctl.sh settings-apply LOG_BLOCKED=0|1` (Tasks 1, 2); `ctlJson`, `ctlResult`, `confirmButton`, `toast`, `el` from `common.js`.
- Produces: element ids `#blocked-switch` (checkbox), `#blocked-summary`, `#blocked-list`, `#blocked-empty`.

- [ ] **Step 1: Write the failing WebUI checks** (light scheme, after the Settings page part, back on the main page):
  - `#blocked-link` opens the page; heading "Blocked lookups"; the blurb text from Global Constraints is present; `#blocked-switch` unchecked; `#blocked-empty` reads "Recording is off.".
  - checking the switch → `settings.conf` contains `LOG_BLOCKED=1`; `#blocked-empty` reads "Nothing blocked yet.".
  - two lines for `ads.example.com` and one for `x.tracker.net` caught by `tracker.net` appended to `UNBOUND_DATA/log/unbound.log` → within 15 s `#blocked-list` shows `x.tracker.net` first, `caught by tracker.net`, `×2` on `ads.example.com`; `#blocked-summary` starts with "3 blocked since".
  - Clear: first tap shows "Tap again to clear", second → list empty, "Nothing blocked yet.".
  - unchecking → `LOG_BLOCKED` gone from `settings.conf`.
  - no page errors (existing check covers it if the page is visited in both schemes; visit it in dark too).

- [ ] **Step 2: Run to see them fail**

Run: `node tests/webui/webui.test.cjs 2>&1 | grep -E 'FAIL|webui:'`
Expected: FAIL at `#blocked-link`.

- [ ] **Step 3: Build the page** like `settings.html` (back link, top bar, cards): card 1 the switch and blurb; card 2 the summary line with the Clear `confirmButton` (`{ text: 'Clear', armedText: 'Tap again to clear' }`) and the list. Row: time, name, `×COUNT`, and "caught by ZONE" under it when the zone differs from the name. "since" shows the time, with the date when not today. The switch calls `ctlResult('settings-apply', 'LOG_BLOCKED=' + (on ? 1 : 0))` and toasts on failure. Reads every 5 s while visible with the one-at-a-time pattern of `refreshStatus` in `app.js`.

- [ ] **Step 4: Run the WebUI test** — Expected: `webui: all passed`; look at the `--screenshots` image of the page in light and dark.

- [ ] **Step 5: Commit** — `WebUI: Blocked lookups page`

### Task 5: Emulator, docs

**Files:**
- Modify: `tests/emulator/smoke.sh`, `README.md`, `CHANGELOG.md`, `docs/DEVELOPMENT.md`, `docs/HANDOFF.md`

- [ ] **Step 1: Emulator stage** after the own-blocklist stage: `ctl settings-apply LOG_BLOCKED=1` → `"applied":true`; `ctl block-add example.org`; `wait_until 15 ... unresolvable example.org`; `wait_until 40 "blocked lookup recorded" sh -c "ctl blocked | grep -q '\"name\":\"example.org\"'"` (through `ctl`, `sh_dev`); then `block-remove`, `LOG_BLOCKED=0`. Shellcheck it.

- [ ] **Step 2: Docs.** README: one feature line and one line for the page in the WebUI section. CHANGELOG under `## Unreleased`: "A Blocked lookups page (from the main screen) can record which names are blocked; off by default." DEVELOPMENT.md: a paragraph under "How it works" (log-local-actions, the fold, the filter). HANDOFF: the new state files (`log/blocked`, `run/blocked.pos`) and the setting.

- [ ] **Step 3: Full run.** `sh tests/run.sh`, the WebUI test, both shellchecks; push the branch and watch CI, emulator included. Expected: all green.

- [ ] **Step 4: Commit** — `Blocked lookups: emulator check and docs`
