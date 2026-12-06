# Keep the DNS Cache Across Restarts: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Unbound's cache is saved to a root-only file and loaded back, aged, whenever Unbound starts; a setting turns it off.

**Architecture:** A new `module/lib/cachesave.sh` holds save, load and forget around `unbound-control dump_cache` / `load_cache`, and a new `module/lib/cacheage.awk` ages a dump by N seconds. `stop_unbound` saves, `start_unbound` loads, the supervisor's maintenance pass saves every 30 minutes, and `ctl.sh` forgets the file where answers must not come back.

**Tech Stack:** POSIX sh run by BusyBox ash, awk (BusyBox's, `LC_ALL=C`), Unbound 1.26.2 on the phone (1.19.2 in the live test), fakes in `tests/stubs/`.

**Spec:** `docs/superpowers/specs/2026-12-06-keep-cache-across-restarts-design.md`

## Global Constraints

- POSIX sh for BusyBox ash, clean under CI's shellcheck: `shellcheck -S warning -s dash -x module/ctl.sh module/lib/*.sh module/service.sh module/action.sh module/uninstall.sh module/customize.sh tests/*.sh tests/stubs/getprop tests/stubs/getevent tests/stubs/inotifyd tests/stubs/iptables tests/stubs/iptables-save tests/stubs/settings tests/stubs/dumpsys tests/stubs/cmd tests/stubs/bin/*`.
- Test first. `tests/test_ctl.sh` takes about 10 minutes, copies `module/` at its start (module files may change while it runs; the test file may not).
- Commit messages end with exactly `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` and nothing else. Push to `claude/affectionate-mccarthy-vhps8n` only; no PR, merge to main or release.
- Setting `CACHE_KEEP`, 0 or 1, default 1. File `run/cache.dump`, root's, 0600. Interval `UNBOUND_CACHE_SAVE` seconds, default 1800.
- Fixed copy. WebUI label "Keep the cache across restarts", hint "Saved to the phone (root only) and loaded at start, so lookups after a reboot are fast." Log line "cache: N answers kept from M minutes ago". CHANGELOG under `## Unreleased`: "The DNS cache is kept across restarts and reboots (Settings → Cache → Keep the cache across restarts)."

## Review Focus

1. Unbound dies in the middle of a dump: the good file stays. (Task 1, `dump-cut` test.)
2. A save while Unbound is still starting (not answering): no change to the file, no wait. (Task 1, `start-delay` test.)
3. The clock moved far forward: nothing loaded, Unbound runs normally. (Task 1, age test with a day-old file.)
4. The setting off with a file left from before: nothing loaded at start, nothing saved at stop. (Task 2, `CACHE_KEEP=0` tests.)
5. Unbound killed (a crash): the next start loads the last periodic save. (Task 1, crash test.)

---

### Task 1: Save at stop and every 30 minutes, load aged at start

**Files:**
- Create: `module/lib/cachesave.sh`, `module/lib/cacheage.awk`
- Modify: `module/ctl.sh` (source `cachesave.sh` after `fallback.sh`), `module/lib/daemon.sh` (`stop_unbound`, `start_unbound`, `daemon_main` maintenance), `module/lib/settings.sh` (`CACHE_KEEP`)
- Modify: `tests/stubs/bin/unbound-control`, `tests/stubs/bin/unbound`
- Test: `tests/test_ctl.sh` (a new section "cache kept across restarts" after the settings section, about line 1440)

**Interfaces:**
- Produces (`cachesave.sh`):
  - `CACHE_DUMP="$RUN/cache.dump"`.
  - `cache_save` returns 0 when it wrote the file. Skips (returns 1, file untouched) when `_cache_nosave` is 1, `CACHE_KEEP` is not 1 (`setting_var`), `$RUN/netdns` exists, or `ubctl status` fails. Writes `ubctl dump_cache` to `$CACHE_DUMP.tmp.$$`; keeps it only if its last line is `EOF` (`chmod 0600`, `mv -f` onto `$CACHE_DUMP`), else removes it. Not logged.
  - `cache_load` always returns 0. With `CACHE_KEEP` 1 and the file there: age = `now` minus `stat -c %Y`; a negative age logs "cache: saved in the future (clock changed); not used" and forgets. Otherwise pipes `LC_ALL=C awk -v age=AGE -f "$LIB_DIR/cacheage.awk" "$CACHE_DUMP"` into `ubctl load_cache`; output other than `ok` or a failing exit logs "cache: Unbound refused the saved cache; deleted it" and forgets; else logs "cache: N answers kept from M minutes ago" (N = `msg` lines in the aged dump, M = age / 60).
  - `cache_forget` removes `$CACHE_DUMP` and any `$CACHE_DUMP.tmp.*`.
  - `cache_tick` (supervisor, maintenance pass, after `stats_bank`, which leaves the answer count in `$_uc_ca`): when `$_now` ≥ `$_cs_next` and `$_uc_ca` differs from `$_cs_count`, `cache_save`; on success `_cs_count=$_uc_ca`. Then `_cs_next=$((_now + ${UNBOUND_CACHE_SAVE:-1800}))`. `daemon_main` sets `_cs_next=$((_now + ${UNBOUND_CACHE_SAVE:-1800})); _cs_count=""` before its loop.
- Produces (`cacheage.awk`, `-v age=SECONDS`, dump on input, aged dump on output):
  - `;rrset` line (fields: `;rrset`, optional `nsec_apex`, TTL, RRCOUNT, RRSIGCOUNT, TRUST, SECURITY): TTL − age ≤ 0 drops it and the RRCOUNT + RRSIGCOUNT lines after it; else prints it with the new TTL, and in those lines the second tab-separated field becomes max(TTL − age, 0).
  - `msg` line (TTL is field 7, AN NS AR are fields 9–11): TTL − age ≤ 0 drops it and the AN + NS + AR lines after it; else prints it with the new TTL.
  - Every other line, and every byte of a kept line but the TTL, passes through unchanged.
- `stop_unbound`: `cache_save` right after its `stats_bank`, before `ubctl stop`.
- `start_unbound`: `cache_load` after the blocklist bookkeeping of a start that answers, before `return 0`.
- `settings.sh`: `CACHE_KEEP` added to `SETTING_KEYS`, to the default-1 list in `setting_default`, and to the 0|1 list in `setting_valid`.
- Stubs:
  - `unbound-control dump_cache`: when up, a dump of `$STUB_STATE/ub.cached` answers. Answer I (1..N) is `n<I>.example. A` with TTL 300×I: a `;rrset 300×I 1 0 8 0` line, the record `n<I>.example.<TAB>300×I<TAB>IN<TAB>A<TAB>192.0.2.<I>`, and in the message part `msg n<I>.example. IN A 33152 1 300×I 0 1 0 0 -1` with the reference `n<I>.example. IN A 0`; framed by `START_RRSET_CACHE`, `END_RRSET_CACHE`, `START_MSG_CACHE`, `END_MSG_CACHE`, `EOF`. With `$STUB_STATE/dump-cut` it stops before `EOF` and exits 1.
  - `unbound-control load_cache`: when up, saves its input to `$STUB_STATE/loaded`; refuses (prints `error load failed`, exits 1) when `$STUB_STATE/load-refuses` exists or the last line is not `EOF`; else sets `ub.cached` to the number of `msg` lines and prints `ok`.
  - The fake `unbound` empties `ub.cached` when it starts, as a real start does.

- [ ] **Step 1: Write the failing tests**

With the supervisor running (start it as the settings section does). Helpers:

```sh
# aged_start AGE: stop (which saves), date the file AGE seconds back, start.
aged_start() {
    ctl stop >/dev/null; touch -d "@$(( $(date +%s) - $1 ))" "$D/run/cache.dump"
    log_mark="$(wc -l < "$D/log/module.log")"
    sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
    wait_for 10 jump_present || fail "up after an aged start"
}
# loaded_in A B: how many loaded answers have a TTL from A to B.
loaded_in() { awk -v a="$1" -v b="$2" '/^msg /{ if ($7 >= a && $7 <= b) n++ } END { print n + 0 }' "$STUB_STATE/loaded"; }
```

```sh
# A Restart keeps the cache: saved before the stop, loaded after the start.
echo 4 > "$STUB_STATE/ub.cached"; log_mark="$(wc -l < "$D/log/module.log")"
ctl restart >/dev/null; wait_for 10 jump_present
assert_eq "restart: cache kept" 4 "$(cat "$STUB_STATE/ub.cached")"
assert_eq "restart: saved file root's, 0600" "600 0" "$(stat -c '%a %u' "$D/run/cache.dump")"
new_log_has "cache: 4 answers kept from 0 minutes ago" && pass || fail "restart: load logged"
# Ten minutes old: TTLs 600 lower (a start takes a second or two); 300 and 600 are gone.
echo 4 > "$STUB_STATE/ub.cached"; aged_start 600
assert_eq "10 minutes old: two kept" 2 "$(cat "$STUB_STATE/ub.cached")"
assert_eq "10 minutes old: aged" "1 1" "$(loaded_in 290 300) $(loaded_in 590 600)"
```

Then, in the same style:
- a day-old file (`aged_start 86400` with 4 answers): `ub.cached` 0, `jump_present`, log "cache: 0 answers kept from 1440 minutes ago";
- a file an hour ahead (`aged_start -3600`): nothing loaded, no `run/cache.dump`, log "cache: saved in the future (clock changed); not used";
- `touch "$STUB_STATE/load-refuses"` then a Restart: no `run/cache.dump`, log "cache: Unbound refused the saved cache; deleted it", Unbound running (remove `load-refuses` after);
- a Restart to save, copy the file, `touch "$STUB_STATE/dump-cut"`, another Restart: the file still equals the copy (`cmp`), no `run/cache.dump.tmp.*` left (remove `dump-cut` after);
- in the network DNS fallback (`into_fallback`), a Restart leaves the file equal to a copy taken before;
- `echo 5 > "$STUB_STATE/start-delay"`, kill the fake Unbound, `sleep 1` (it is starting again, not answering): `ctl stop` leaves the file equal to a copy taken before (remove `start-delay` after);
- crash: a supervisor started with `UNBOUND_MAINT=2 UNBOUND_CACHE_SAVE=1`, `echo 5 > "$STUB_STATE/ub.cached"`, wait until the file's time changes, `kill -9` the fake Unbound, wait for `jump_present`: `ub.cached` 5;
- with that supervisor and the count unchanged, the file's time is the same after 5 s (two maintenance passes).

- [ ] **Step 2: Run them and see them fail**

Run: `sh tests/test_ctl.sh 2>&1 | grep -E '^FAIL|passed'`
Expected: FAIL for each new check ("restart: cache kept" first); no other failures.

- [ ] **Step 3: Implement** `cachesave.sh`, `cacheage.awk`, the hooks, the setting and the stubs, as in Interfaces.

- [ ] **Step 4: Run everything and see it pass**

Run: `sh tests/run.sh`, then the shellcheck command.
Expected: every suite `0 failed`; shellcheck silent. Existing tests that compare exact `unbound-control` call sequences now also see `dump_cache` and `load_cache` around stops and starts: narrow their filters to the calls they test, never change the behaviour to suit them.

- [ ] **Step 5: Commit and push**

```bash
git add module/lib/cachesave.sh module/lib/cacheage.awk module/ctl.sh module/lib/daemon.sh module/lib/settings.sh tests/stubs/bin/unbound-control tests/stubs/bin/unbound tests/test_ctl.sh
git commit   # "Cache: save it when Unbound stops and every 30 minutes, load it aged at start"
git push origin claude/affectionate-mccarthy-vhps8n
```

### Task 2: Forget the saved cache where answers must not come back

**Files:**
- Modify: `module/ctl.sh` (`_do_cache_clear`, `_do_settings_apply`, `apply_with_rollback`, `apply_reload`, `cmd_diag`)
- Test: `tests/test_ctl.sh` (the Task 1 section)

**Interfaces:**
- Consumes: `cache_forget`, `cache_save`, `_cache_nosave` (Task 1).
- Produces:
  - `apply_with_rollback` sets `_rebind_on=1` when `_oldrebind` is not 1 and `opt REBIND_PROTECT` is 1 (else empty), right after `regenerate`; when set: `cache_forget` and `_cache_nosave=1`. `apply_reload` uses `_rebind_on` for its plain reload instead of working it out again.
  - `_do_settings_apply`: `CACHE_KEEP` joins `NOTIFY` as supervisor-only (saved without touching Unbound); after the settings are saved on either path, `[ "$(opt CACHE_KEEP)" = 1 ] || cache_forget`.
  - `_do_cache_clear` calls `cache_forget`.
  - `cache_saved_info` (new, `cachesave.sh`) prints `saved cache: BYTES bytes, M minutes old` or `saved cache: none`; `cmd_diag` prints it under a `== saved cache` section.

- [ ] **Step 1: Write the failing tests**

- "Clear DNS cache": after a Restart (a file exists), `ctl cache-clear` → no `run/cache.dump`.
- `CACHE_KEEP=0`: `_m="$(calls_mark)"`; the apply gives `"applied":true`, no file, no `unbound-control reload` or `stop` in `calls_after "$_m"`; a Restart then leaves no file, and with a file copied back in place a start loads nothing (`ub.cached` 0); `CACHE_KEEP=1` again.
- Rebind protection on by a reload: file gone. Then off again (and a Restart to save one).
- Rebind protection on while Unbound is still starting (the restart path: `echo 3 > start-delay`, kill the fake Unbound, `sleep 1`, apply `REBIND_PROTECT=1`): no file afterwards and `ub.cached` 0 once it runs. Clean up `start-delay`, turn it off.
- `ctl diag` contains `== saved cache` and `saved cache:`.

- [ ] **Step 2: Run and see them fail**

Run: `sh tests/test_ctl.sh 2>&1 | grep -E '^FAIL|passed'`
Expected: FAIL for each new check, nothing else.

- [ ] **Step 3: Implement** as in Interfaces.

- [ ] **Step 4: Run everything and see it pass**

Run: `sh tests/run.sh`, then shellcheck. Expected: every suite `0 failed`.

- [ ] **Step 5: Commit and push**

```bash
git add module/ctl.sh module/lib/cachesave.sh tests/test_ctl.sh
git commit   # "Cache: forget the saved cache on clear, rebind protection on, or the setting off"
git push origin claude/affectionate-mccarthy-vhps8n
```

### Task 3: Prove the round trip with a real Unbound

**Files:**
- Modify: `tests/test_unbound_live.sh` (its `net.conf` heredoc, about line 160; a new block after the settings-reload block, about line 195)

**Interfaces:**
- Consumes: `module/lib/cacheage.awk` (`-v age=SECONDS`), the live file's `ubctl`, `q`, `upstream_network`.

- [ ] **Step 1: Write the test**

Add `local-data: "short.example.com. 100 IN A 192.0.2.8"` to `net.conf`. While forwarding to it, ask for `short.example.com` and `net.example.com` (TTL 3600). Then:
- `ubctl dump_cache > "$TMP/cache.dump"`; its last line is `EOF`;
- age it by 200 s: `LC_ALL=C awk -v age=200 -f "$LIB_DIR/cacheage.awk" "$TMP/cache.dump" > "$TMP/aged.dump"`;
- `ubctl reload` (empties the cache, as a fresh start), then `ubctl load_cache < "$TMP/aged.dump"` prints `ok`;
- `ubctl dump_cache` now has `net.example.com.` with a TTL of 3400 or less, and no `short.example.com.`;
- `q +short net.example.com A` answers `192.0.2.7` from the cache;
- `upstream_network "127.0.0.1@$((PORT + 1))"` again for the tests after it.

- [ ] **Step 2: Run it**

Run: `sh tests/test_unbound_live.sh`
Expected: `0 failed`, five more checks than before (54). A failure here means the dump format differs from the design: stop and report.

- [ ] **Step 3: Commit and push**

```bash
git add tests/test_unbound_live.sh
git commit   # "Live test: a saved cache, aged and loaded, comes back without what expired"
git push origin claude/affectionate-mccarthy-vhps8n
```

### Task 4: The setting in the WebUI, and the notes

**Files:**
- Modify: `module/webroot/settings.html` (cache card, after the `SERVE_EXPIRED` toggle, about line 60), `module/webroot/settings.js` (the key list, line 5; `NO_RESTART`, line 128)
- Modify: `tests/webui/webui.test.cjs` (after the NOTIFY checks, about line 305)
- Modify: `CHANGELOG.md`, `README.md` (feature list), `docs/HANDOFF.md`

**Interfaces:**
- Consumes: `CACHE_KEEP` in `ctl.sh settings` and `settings-apply` (Task 1, Task 2).

- [ ] **Step 1: Write the failing WebUI test**

As the NOTIFY test does: `check('keep the cache is on by default', await page.isChecked('input[name=CACHE_KEEP]'))`; uncheck it, apply, then `check('keep the cache turned off', settingsFile().includes('CACHE_KEEP=0'))`, `check('says saving for it', busyTexts.includes('Saving…'))`, `check('Unbound untouched for it', ubPid() === pidBefore)`; check it again and apply.

- [ ] **Step 2: Run it and see it fail**

Run: `node tests/webui/webui.test.cjs`
Expected: FAIL (no `CACHE_KEEP` input yet).

- [ ] **Step 3: Add the toggle** with the label and hint from Global Constraints, `CACHE_KEEP` in the key list and in `NO_RESTART`; the CHANGELOG line; a README feature line ("Keeps the DNS cache across restarts and reboots; Settings can turn it off."); `docs/HANDOFF.md` marks the spec done.

- [ ] **Step 4: Run and see it pass**

Run: `node tests/webui/webui.test.cjs`, then `sh tests/run.sh`.
Expected: `webui: all passed`; every suite `0 failed`.

- [ ] **Step 5: Commit, push, check CI**

```bash
git add module/webroot/settings.html module/webroot/settings.js tests/webui/webui.test.cjs CHANGELOG.md README.md docs/HANDOFF.md
git commit   # "WebUI: Keep the cache across restarts"
git push origin claude/affectionate-mccarthy-vhps8n
```

Then confirm the branch's CI run ends with every job, the emulator included, at `success`.
