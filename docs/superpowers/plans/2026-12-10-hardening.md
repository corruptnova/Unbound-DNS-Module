# Hardening Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Four protections: the saved cache follows Unbound's spoofing defence, certificates turned off in Android are left out of the module's bundle, programs started by `dropexec run` get fixed limits, and every release carries a verified build provenance attestation.

**Architecture:** Shell changes in the supervisor's existing hooks (`cachesave.sh`, `daemon.sh`'s maintenance pass and log rotation), a new `module/lib/trust.sh` that owns the certificate bundle, `setrlimit` calls in `src/dropexec.c`'s `do_run`, and two steps in the `publish` job of both release workflows. No new settings, no WebUI change.

**Tech Stack:** POSIX sh (BusyBox ash and toybox on the phone, dash/BusyBox in tests), C (dropexec), GitHub Actions, openssl on the build host for test certificates.

**Spec:** `docs/superpowers/specs/2026-12-10-hardening-design.md`

> The spec was amended during execution (commits 5b082e9: restart instead of reload for DNS-over-TLS; c258712: CPU hard limit 125 s). Where this plan says "reload" or "soft = hard", the spec wins.

## Global Constraints

- Work on branch `claude/affectionate-mccarthy-vhps8n`; push there only. No pull request until the owner asks; then one PR for all four parts.
- Commit messages: a short imperative subject, prose body, and only `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` at the end (the owner's preference in `docs/HANDOFF.md`).
- Shell code runs under BusyBox ash and toybox: no bashisms, no GNU-only flags. It must pass `shellcheck -S warning -s dash -x` (the command in `.github/workflows/build.yml`).
- Test-first: every behaviour below gets its failing test before the code. Never skip or weaken a test to get green.
- Threshold value: `unwanted-reply-threshold: 10000000`.
- Warning text matched (fixed string): `unwanted reply total reached threshold`.
- Log line on a trip: `unbound: emptied its cache after a flood of unwanted replies, a sign of a spoofing attempt; the saved copy is deleted too`.
- Log line for an unmatched removed certificate: `trust: a certificate turned off in Android settings was not found in the system store`.
- Limits (soft = hard): `RLIMIT_CORE` 0, `RLIMIT_CPU` 120 s, `RLIMIT_DATA` 256 MiB, `RLIMIT_FSIZE` 128 MiB, `RLIMIT_NOFILE` 128. Not `RLIMIT_AS`, not `RLIMIT_NPROC`.
- Exit words: 152 → `stopped: used too much CPU time`, 153 → `stopped: the download grew too big`.
- New state files: `run/unwanted.pos`, `run/unwanted.last`, `run/ca.stamp`, `run/ca.info`, `run/ca.unmatched`.
- Every GitHub Action is pinned to a full commit hash with the version in a comment.

## Review Focus

1. A warning line only half written when a scan runs: it must be found, once, when the rest arrives (Task 1 test "spoofing: a half-written warning").
2. Something the bundle builder cannot read (no `/data/misc/user`, a removed file that is neither DER nor PEM, a store file that does not decode) must never empty the bundle or stop it being built (Task 2 tests "trust: unreadable inputs").
3. A list update rebuilding `run/ca.pem` before the supervisor's pass: the chroot copy must still be replaced, and Unbound reloaded for DNS-over-TLS (Task 2 test "trust: rebuilt by a list update").
4. A list update holding the `update` lock when the bundle changes: the reload is put off to a later pass, never dropped (Task 2 test "trust: reload waits for a list update").
5. Unbound not answering (failing to start) when the bundle changes: the file is replaced, no reload is attempted, the next start reads it (Task 2 test "trust: Unbound down").

---

### Task 1: The saved cache follows Unbound's spoofing defence

**Files:**
- Modify: `module/conf/unbound.conf` (hardening options of the `server:` section)
- Modify: `module/lib/cachesave.sh` (new functions; hooks in `cache_save`, `cache_load`)
- Modify: `module/lib/daemon.sh` (`rotate_logs` ~line 754; maintenance block ~line 1137)
- Modify: `module/ctl.sh` (`cmd_diag`, "saved cache" section ~line 572)
- Test: `tests/test_ctl.sh` (after the saved-cache tests, ~line 2462), `tests/test_unbound_live.sh`
- Docs: `docs/DEVELOPMENT.md` ("How it works"), `CHANGELOG.md` (`## Unreleased`)

**Interfaces:**
- Produces (`cachesave.sh`):
  - `unwanted_scan` — no arguments. Scans the complete lines of `$UBLOG` from the byte position in `run/unwanted.pos` (missing or not a number: 0; larger than the file: 0) to the last newline, under lock `unwanted` (`lock_wait unwanted 10`, busy → return 1). On the warning text: `cache_forget`, the log line, `now > run/unwanted.last`. Moves the position past what it read. Returns 0 when it found the warning, else 1.
  - `unwanted_setpos N` — writes N to `run/unwanted.pos`.
  - `unwanted_info` — one line for diag: `spoofing defence: Unbound emptied its cache after a flood of unwanted replies, N minutes ago`, or `spoofing defence: no flood of unwanted replies seen`.
- Lock order: `blocked` → `unwanted` → `cachesave`, never the other way.

- [ ] **Step 1: Confirm the warning text** in Unbound 1.26.3's source (`grep -rn "unwanted reply total reached threshold" ` in the source tarball named in `versions.env`, or the 1.26.3 tag of NLnetLabs/unbound). Expected: the text is there, written with `log_warn`. If it changed, use the new fixed part everywhere below and record a ruling.

- [ ] **Step 2: Write the failing tests** in `tests/test_ctl.sh`, reusing `cache_up`, `restart_wait`, `new_log_has`, `wait_for`:
  - helper `ub_warn` appends `Dec 10 12:00:00 unbound[4242:1] warning: unwanted reply total reached threshold (10000000) you may be under attack. defensive action: clearing the cache` to `$D/log/unbound.log`; helper `warn_count` counts the log line in `module.log`.
  - "spoofing: the stop's save deletes the saved cache": cache up, `echo 4 > ub.cached`, `restart_wait` (a dump exists), `ub_warn`, `ctl stop` → `[ ! -e run/cache.dump ]`, `warn_count` = 1, `run/unwanted.last` holds a number.
  - "spoofing: once": `cache_up`, `ctl stop` again → dump exists (saved), `warn_count` still 1.
  - "spoofing: other lines do not": append `... warning: something else`, `cache_up`, `ctl stop` → dump exists.
  - "spoofing: the start's load": with the daemon stopped and a dump on disk, `ub_warn`, `cache_up` → no dump, no new `cache: N answers kept` line, `warn_count` = 2.
  - "spoofing: a log that shrank": `ctl stop`; `echo 999999 > run/unwanted.pos`; `: > unbound.log`; `ub_warn`; `cache_up` → dump gone, `warn_count` = 3.
  - "spoofing: a half-written warning" (Review Focus 1): `printf` the warning up to `reached thr` without a newline, `restart_wait` (scans: nothing), dump exists; append `eshold (10000000) you may be under attack. defensive action: clearing the cache\n`, `ctl stop` → dump gone, `warn_count` +1.
  - "spoofing: lines rotated away are still found": daemon with `UNBOUND_MAINT=2` as in the rotation test (~line 2646), a dump on disk, `ub_warn`, then the 9000 filler lines → `wait_for 10 test -f unbound.log.1`, then within 10 s the dump is gone and `warn_count` +1.
  - "spoofing: diag": `ctl diag` contains `spoofing defence: Unbound emptied its cache after a flood of unwanted replies`.
  - In `tests/test_unbound_live.sh` after the first `unbound-checkconf` on the shipped config: `assert_eq "live: spoofing defence on" 10000000 "$("$CHECK" -o unwanted-reply-threshold "$T/unbound.conf")"`.

- [ ] **Step 3: Run them to see them fail**

Run: `sudo sh tests/run.sh test_ctl.sh 2>&1 | tee /tmp/t1.log | grep -E 'FAIL|passed'` and `sudo sh tests/run.sh test_unbound_live.sh`
Expected: the new spoofing checks FAIL (dump still there, no log line); the live check prints expected `10000000`, actual `0`. Nothing else fails.

- [ ] **Step 4: Add the option** to `module/conf/unbound.conf` next to the other hardening options, with a one-line comment (Unbound's suggested value; on a trip Unbound empties its cache and the module deletes the saved copy).

- [ ] **Step 5: Implement `unwanted_scan`, `unwanted_setpos`, `unwanted_info`** in `module/lib/cachesave.sh`. Read the new bytes as `_blocked_fold` does (`tail -c +N | head -c M`, stop at the last newline), then `grep -qF`. Hooks:
  - `cache_save`: right after the `_cache_nosave` check, `unwanted_scan && return 1` (a save due at the trip is skipped).
  - `cache_load`: `unwanted_scan` before `_cache_load_file`.
  - `daemon.sh` maintenance block: `rotate_logs; unwanted_scan; stats_bank; cache_tick` (after rotation, so the rotation test proves the rotation hook).
  - `rotate_logs`: inside the `blocked` lock, `unwanted_scan` before the copy; `unwanted_setpos 0` together with `_blocked_setpos 0` after the log is emptied.
  - `cmd_diag`: `unwanted_info` after `cache_saved_info`.

- [ ] **Step 6: Run the tests to see them pass**

Run: `sudo sh tests/run.sh test_ctl.sh` and `sudo sh tests/run.sh test_unbound_live.sh`
Expected: `test_ctl.sh: N passed, 0 failed` and `test_unbound_live.sh: N passed, 0 failed`.

- [ ] **Step 7: Docs.** `CHANGELOG.md` under `## Unreleased`: one line for the user (Unbound's spoofing defence is on; when it empties the cache, the saved copy goes too). `docs/DEVELOPMENT.md` "How it works": two sentences on the threshold, the scan positions and the deleted dump.

- [ ] **Step 8: Full suite, lint, commit**

Run: `sudo sh tests/run.sh` and the two shellcheck lines from `build.yml`.
Expected: every file `0 failed`; shellcheck silent.

```bash
git add module/conf/unbound.conf module/lib/cachesave.sh module/lib/daemon.sh module/ctl.sh tests/test_ctl.sh tests/test_unbound_live.sh docs/DEVELOPMENT.md CHANGELOG.md
git commit   # "Delete the saved cache when Unbound's spoofing defence empties its own"
```

---

### Task 2: Leave out certificates turned off in Android's settings

**Files:**
- Create: `module/lib/trust.sh` (the bundle: `ca_bundle` moved here from `lists.sh`, plus `ca_tick`, `ca_info`)
- Modify: `module/lib/lists.sh` (remove `ca_bundle`, lines ~66-78), `module/ctl.sh` (source `trust.sh` after `lists.sh`; a diag section), `module/lib/daemon.sh` (maintenance block)
- Test: `tests/test_ctl.sh` (new section near the end), `tests/test_unbound_live.sh`, `tests/emulator/smoke.sh`
- Docs: `README.md` ("Good to know"), `docs/DEVELOPMENT.md`, `CHANGELOG.md`

**Interfaces:**
- Consumes: `install_ca_bundle`, `CA_IN_CHROOT` (`settings.sh`), `reload_unbound`, `stats_bank`, `unbound_running`, `ubctl` (`daemon.sh`), `lock`/`unlock`, `log`, `opt`.
- Produces (`trust.sh`):
  - `CA_STORES="${UNBOUND_CA_STORES:-/apex/com.android.conscrypt/cacerts /system/etc/security/cacerts}"` and `MISC_USER="${UNBOUND_MISC_USER:-/data/misc/user}"` — the two path variables tests set.
  - `ca_bundle` — same contract as today (prints the bundle's path, `UNBOUND_CA_BUNDLE` still overrides the printed path, non-zero when there is none). Rebuilds `run/ca.pem` when it is missing or empty or when the inputs' fingerprint differs from `run/ca.stamp`; no more daily rebuild.
  - `ca_tick` — the supervisor's maintenance pass; installs and reloads as below. Returns 0.
  - `ca_info` — one diag line: `trust store: N certificates, M turned off in Android settings left out` (from `run/ca.info`, "N M"), or `trust store: no bundle`.

- [ ] **Step 1: Confirm the inputs** (record each answer in the ledger):
  - AOSP `TrustedCertificateStore` (`deleteCertificateEntry` / `writeCertificate`): the removed copy is `x.getEncoded()` (DER), named `<subject_hash_old>.<n>` with n the first free or matching index. If it is PEM or named otherwise, adjust Step 4 and rule.
  - `base64 -d` exists and ignores line breaks in BusyBox (`busybox base64 -d`) and toybox (`toybox base64 -d`) on this host; the emulator run in Step 9 confirms the phone side.

- [ ] **Step 2: Write the failing tests** in a new `# --- trust store` section of `tests/test_ctl.sh` (skip with a note when `openssl` is missing). Every `ctl` call and the daemon in this section run with `UNBOUND_CA_BUNDLE=` (empty: the built bundle is used) and `UNBOUND_CA_STORES="$TMP/nostore $CS" UNBOUND_MISC_USER="$MU"`.
  - Helpers: `mkcert CN FILE` (`openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout /dev/null -subj "/CN=$1" -days 30 -out "$2"`); `chash FILE` (`openssl x509 -noout -subject_hash_old`); `store FILE N` writes `$CS/<hash>.N` as the PEM followed by `openssl x509 -noout -text` (Android's format); `der FILE` (`openssl x509 -outform DER`); `in_bundle FILE CERT` true when CERT's base64 body, newlines removed, is a substring of FILE with newlines removed.
  - Certificates: A (`CN=Alpha`) stored as `HA.0`, A2 (`CN=Alpha`, its own key, same hash) as `HA.1`, B (`CN=Beta`) `HB.0`, C (`CN=Gamma`) `HC.0`; E (`CN=Elsewhere`) not stored.
  - "trust: every store certificate": `ctl update-lists` → `$D/run/ca.pem` holds A, A2, B, C (the `.1` file too).
  - "trust: removals": A2's DER as `$MU/0/cacerts-removed/HA.0` (number differs from the store's), B's PEM as `$MU/10/cacerts-removed/HB.0` (second user, PEM), C's DER in `$MU/0/cacerts-added/HC.0`, E's DER as `$MU/0/cacerts-removed/HE.0` → after `ctl update-lists`: A in, A2 out, B out, C in; the unmatched line once; `ctl diag` has `trust store: 2 certificates, 2 turned off in Android settings left out`.
  - "trust: unmatched logged once": `touch` `HE.0` (new time, new fingerprint), `ctl update-lists` → still one unmatched line.
  - "trust: unreadable inputs" (Review Focus 2): with `UNBOUND_MISC_USER="$TMP/nomisc"` → all four in; a removed file of random bytes named `HA.0` → bundle still built with A in; a store file `HE.0` whose PEM body is not base64 while E's DER is removed → `HE.0`'s block kept, nothing fails.
  - Before the supervisor checks, store F (`CN=Foxtrot`), G (`CN=Golf`), J (`CN=Juliett`), K (`CN=Kilo`), L (`CN=Lima`); each check below turns off its own one (its DER into `$MU/0/cacerts-removed/<hash>.0`). "Reloads" = lines `unbound-control reload_keep_cache` in `calls.log`.
  - "trust: the supervisor picks it up, DoT": `ctl settings-apply RESOLVER=quad9`, daemon with `UNBOUND_MAINT=2`; note reloads and `ub.cached`; turn off F → within 10 s `$D/ca.pem` (the chroot copy) lacks F; reloads +1, still +1 after 6 more seconds; `ub.cached` unchanged; no new `unbound: running` line.
  - "trust: rebuilt by a list update" (Review Focus 3): turn off G, `ctl update-lists` (rebuilds `run/ca.pem` first and does its own reload while holding the `update` lock); note reloads when it returns → within 10 s `$D/ca.pem` lacks G and reloads +1.
  - "trust: reload waits for a list update" (Review Focus 4): hold `run/update.lock` (a live holder process, as the cachesave-lock test at ~line 2458 does) for 6 s, turn off J → no reload and the chroot copy unchanged while held; within 10 s of release, reloads +1 and `$D/ca.pem` lacks J.
  - "trust: recursive, no reload": `RESOLVER=recursive`, turn off K → chroot copy lacks K within 10 s, reloads unchanged.
  - "trust: Unbound down" (Review Focus 5): `BROKEN` in `custom.conf` (as ~line 2471) so starts fail, turn off L → chroot copy lacks L within 10 s, no reload; restore `custom.conf`, stop the daemon.
  - In `tests/test_unbound_live.sh` (a check of the design's assumption, not of module code): a CA and a server certificate (`subjectAltName=DNS:tls.example`) made with openssl; a second Unbound on `127.0.0.1@$((PORT + 3))` with `tls-port`, `tls-service-key`, `tls-service-pem`, `local-zone: "tls.example." redirect`, `local-data: "tls.example. A 192.0.2.80"`; the module's Unbound gets in `custom.conf` `tls-cert-bundle` → `$T/tls-ca.pem` (0644), `domain-insecure: "tls.example."` and a `forward-zone` for `tls.example.` with `forward-tls-upstream: yes`, `forward-addr: 127.0.0.1@<port>#tls.example`. Checks: `a.tls.example` → 192.0.2.80; bundle replaced by an unrelated certificate + `reload_keep_cache` → `b.tls.example` SERVFAIL; bundle back + `reload_keep_cache` → `c.tls.example` → 192.0.2.80. Remove these additions from `custom.conf` afterwards.

- [ ] **Step 3: Run them to see them fail**

Run: `sudo sh tests/run.sh test_ctl.sh 2>&1 | tee /tmp/t2.log | grep -E 'FAIL|passed'` and `sudo sh tests/run.sh test_unbound_live.sh`
Expected: the trust checks FAIL (the store variables are ignored; nothing is left out). The live TLS checks PASS already: they test Unbound. If `b.tls.example` still answers after the reload, stop: a reload does not re-read the bundle, and DNS-over-TLS would need a restart, which the design rules out; ask the owner.

- [ ] **Step 4: Implement `ca_bundle` in `module/lib/trust.sh`.** Algorithm (the parts the tests do not fix):
  - Store: the first directory in `$CA_STORES` holding `*.0` files. Inputs fingerprint: `{ echo "$store"; stat -c '%n %s %Y' "$store"/* "$MISC_USER"/*/cacerts-removed/* 2>/dev/null; } | cksum` → `run/ca.stamp`, written last, after the new bundle is in place.
  - Each removed file → DER in a temp folder under `run/` (PEM when it starts with `-----BEGIN`: the block between the markers, `base64 -d`).
  - Each store file `<hash>.<n>` (every number, not only `.0`; `ls` order): when a removed file has the same hash, decode its PEM block and `cmp` with each such removed DER; equal → left out, that removed file matched. Otherwise appended whole to the new bundle.
  - Removed files that matched nothing: the unmatched line, followed by ` (<file name>)`, once per path: `run/ca.unmatched` holds the paths already logged and is rewritten with the current set.
  - `run/ca.info` ← "kept left-out". Bundle written to a temp file and moved over `run/ca.pem`. No store directory found: nothing is rebuilt and the old file stays, as today.
  - Every store file is taken, `.1` and up included: today's `cat *.0` leaves out the second certificate of a subject hash (a call made in this plan; it can make one extra reload for DNS-over-TLS users after the update).

- [ ] **Step 5: Implement `ca_tick` and `ca_info`.** `ca_tick`: `_ct="$(ca_bundle)"` or return; `cmp -s "$_ct" "$CA_IN_CHROOT"` → return. Recursive resolver, or Unbound not answering (`unbound_running && ubctl status`): `install_ca_bundle`, log, return. Otherwise `lock update` (busy → return; the files still differ, so the next pass tries again), `install_ca_bundle`, `stats_bank`, `reload_unbound` (keeps the cache, redoes the runtime switches), `unlock update`. Log `trust: certificate bundle updated: <ca_info's numbers>` on each install. Call `ca_tick` in the maintenance block after `cache_tick`; `_sec "trust store"; ca_info` in diag.

- [ ] **Step 6: Run the tests to see them pass**

Run: `sudo sh tests/run.sh test_ctl.sh` and `sudo sh tests/run.sh test_unbound_live.sh`
Expected: `0 failed` in both.

- [ ] **Step 7: Emulator stage** in `tests/emulator/smoke.sh`, after "blocklist download over TLS on the device": `say "a certificate authority turned off in Android settings"`. On the host: the root's hash = `openssl x509 -noout -issuer_hash_old` of the last certificate `openssl s_client -connect raw.githubusercontent.com:443 -servername raw.githubusercontent.com -showcerts` sends; the store file `$H.0` from `/apex/com.android.conscrypt/cacerts` (else `/system/etc/security/cacerts`) read with `sh_dev cat`, converted with `openssl x509 -outform DER`, pushed to `/data/misc/user/0/cacerts-removed/$H.0` (`mkdir -p` first). Then `ctl update-lists` fails and `ctl lists` shows a message containing `certificate`; `rm` the file; `ctl update-lists` passes. If the download still passes (the server's chain also reaches another root in the store), record it in the ledger and remove that root's copy as well.

- [ ] **Step 8: Docs.** README "Good to know": certificates turned off in Android's settings are not trusted for list downloads or DNS-over-TLS either. `docs/DEVELOPMENT.md`: the trust store rule (store, removed copies by any user, fingerprint, 5-minute pickup, reload only for DoT). `CHANGELOG.md`: one user line.

- [ ] **Step 9: Full suite, lint, commit, push, emulator**

Run: `sudo sh tests/run.sh`, the shellcheck lines, then `git push -u origin claude/affectionate-mccarthy-vhps8n` and watch the `ci` run (`gh api repos/corruptnova/Unbound-DNS-Module/actions/runs?branch=claude/affectionate-mccarthy-vhps8n`).
Expected: local `0 failed`; CI green including the emulator's new stage and the existing download and trust-anchor stages.

```bash
git add module/lib/trust.sh module/lib/lists.sh module/lib/daemon.sh module/ctl.sh tests/test_ctl.sh tests/test_unbound_live.sh tests/emulator/smoke.sh README.md docs/DEVELOPMENT.md CHANGELOG.md
git commit   # "Leave certificates turned off in Android's settings out of the bundle"
```

---

### Task 3: Fixed limits for programs `dropexec run` starts

**Files:**
- Modify: `src/dropexec.c` (header comment; `do_run` ~line 177)
- Modify: `module/lib/lists.sh` (`download_source` ~line 97), `module/ctl.sh` (`_anchor_update` ~line 473)
- Modify: `tests/stubs/bin/curl`, `tests/stubs/bin/unbound-anchor` (exit-status files)
- Test: `tests/test_dropexec.sh`, `tests/test_ctl.sh`
- Docs: `docs/DEVELOPMENT.md`, `CHANGELOG.md`

**Interfaces:**
- Produces (`lists.sh`): `limit_words CODE` — prints `stopped: used too much CPU time` for 152, `stopped: the download grew too big` for 153, nothing otherwise; returns 0.
- Stubs: `$STUB_STATE/curl.exit` (curl exits with that status, no output, until removed); `$STUB_STATE/anchor.exit` (the same for unbound-anchor).

- [ ] **Step 1: Write the failing tests.** In `tests/test_dropexec.sh`, after "file handed over on fd 3":
  - "run: fixed limits": `"$DX" run 9999 9999 - /bin/sh -c 'cat /proc/self/limits'` reduced with awk to `NAME: SOFT HARD` for the five rows; expected
    `Max cpu time: 120 120`, `Max file size: 134217728 134217728`, `Max data size: 268435456 268435456`, `Max core file size: 0 0`, `Max open files: 128 128` (one per line, in that order).
  - "run: cannot raise the CPU limit": `assert_fails ... /bin/sh -c 'ulimit -t 121'`; the same for `ulimit -n 129`.
  - "run: CPU limit ends the program with 152": `sh -c 'ulimit -S -t 1; while :; do :; done'` → exit 152.
  - "run: file size limit ends the program with 153": `sh -c 'ulimit -S -f 1; head -c 4096 /dev/zero' > "$TMP/big"` → exit 153.
  In `tests/test_ctl.sh` next to the other download failures: `echo 152 > curl.exit`, `ctl update-lists`, the list's `message` in `ctl lists` is `stopped: used too much CPU time`; 153 likewise; `echo 152 > anchor.exit`, `ctl anchor-update` contains `stopped: used too much CPU time`. Remove the files after.

- [ ] **Step 2: Run them to see them fail**

Run: `sudo sh tests/run.sh test_dropexec.sh` and `sudo sh tests/run.sh test_ctl.sh`
Expected: limits show `unlimited` (FAIL); the 152/153 exit checks PASS already (they prove the shell's numbering the words rely on); the ctl message checks FAIL (curl's empty error gives `download failed`).

- [ ] **Step 3: Implement.** In `do_run`, after `close_above_3` and before `drop`, a small `limit(int res, rlim_t v)` that sets soft and hard and dies (126) when `setrlimit` fails. Header comment: the five values and why there is no `RLIMIT_AS`/`RLIMIT_NPROC`. In `download_source`, keep curl's exit status and use `limit_words` for the message when it is 152 or 153; in `_anchor_update`, keep unbound-anchor's status (`_out=...; _ax=$?`) and use the words in `_anchor_fail`. Stubs: the two exit files.

- [ ] **Step 4: Run the tests to see them pass**

Run: `sudo sh tests/run.sh test_dropexec.sh` and `sudo sh tests/run.sh test_ctl.sh`
Expected: `0 failed` in both; dropexec builds with `-Wall -Wextra -Werror`.

- [ ] **Step 5: Docs.** `docs/DEVELOPMENT.md`: the limits table in the sandbox description (the section on dropexec in "How it works" if there is no "Sandbox" heading). `CHANGELOG.md`: one line.

- [ ] **Step 6: Full suite, lint, commit, push, emulator**

Run: `sudo sh tests/run.sh`, shellcheck, push, watch CI.
Expected: `0 failed`; CI's emulator passes the list download, the trust anchor update and the notification stages under the limits with the bundled static curl. If a download fails there because of `RLIMIT_DATA`, drop that one limit, record why in the dropexec header comment and the ledger, and rerun.

```bash
git add src/dropexec.c module/lib/lists.sh module/ctl.sh tests/stubs/bin/curl tests/stubs/bin/unbound-anchor tests/test_dropexec.sh tests/test_ctl.sh docs/DEVELOPMENT.md CHANGELOG.md
git commit   # "Give programs started by dropexec fixed limits"
```

---

### Task 4: Build provenance for every release, and the handoff

**Files:**
- Modify: `.github/workflows/release.yml` (`publish` job), `.github/workflows/check-updates.yml` (`publish` job)
- Docs: `README.md` ("Check a download"), `docs/DEVELOPMENT.md` ("Releases"), `CHANGELOG.md`, `docs/HANDOFF.md`

**Interfaces:**
- Consumes: the `module` artifact (`dist/*.zip`, `dist/update.json`, `dist/changelog.md`) both jobs already download.

- [ ] **Step 1: Find the action's pin.** The latest release of `actions/attest-build-provenance` and its commit (`git ls-remote --tags https://github.com/actions/attest-build-provenance`). If the session cannot reach it, ask the owner for the hash; do not guess one.

- [ ] **Step 2: Edit both `publish` jobs.** Job-level `permissions: { contents: write, id-token: write, attestations: write }`. After the download step, before "Publish GitHub release":
  - `uses: actions/attest-build-provenance@<hash>  # <version>` with `subject-path` listing `dist/*.zip` and `dist/update.json`;
  - a step "Verify the attestation": `gh attestation verify dist/*.zip --repo "${{ github.repository }}"` with `GH_TOKEN: ${{ github.token }}`.

- [ ] **Step 3: Check the workflows.**

Run: `python3 -c` a short script with `yaml.safe_load` on both files asserting, for `jobs.publish`: the three permissions; step order download → attest → verify → release; the attest `uses` pinned to 40 hex characters.
Expected: no assertion error. (Nothing runs the jobs before a release; the verify step is the check, and after the next release the zip is verified once by hand.)

- [ ] **Step 4: Immutable releases.** From GitHub's docs and `gh`'s source for `release create`: does creating a release with files in one call work when immutable releases are on (gh uploads to a draft, then publishes)? Write the answer in `docs/HANDOFF.md` for the owner; do not change the repository setting.

- [ ] **Step 5: Docs.** README "Check a download": compare the SHA-256 GitHub shows on the release page, or run `gh attestation verify unbound-dns-vX.zip --repo corruptnova/Unbound-DNS-Module`. `docs/DEVELOPMENT.md` "Releases": both publish jobs attest and verify before publishing. `CHANGELOG.md`: one line. `docs/HANDOFF.md`: the new state files (`run/unwanted.pos`, `run/unwanted.last`, `run/ca.stamp`, `run/ca.info`, `run/ca.unmatched`), the test counts, what the builder confirmed (warning text, AOSP format, `base64 -d`, `RLIMIT_DATA` on the emulator, reload and the bundle, the action's version, immutable releases), and that the work waits for the owner's review and one PR.

- [ ] **Step 6: Full suite, lint, commit, push**

Run: `sudo sh tests/run.sh`, shellcheck, `node tests/webui/webui.test.cjs`, push, watch CI.
Expected: every test file `0 failed`; WebUI passes; CI green.

```bash
git add .github/workflows/release.yml .github/workflows/check-updates.yml README.md docs/DEVELOPMENT.md CHANGELOG.md docs/HANDOFF.md
git commit   # "Attest and verify every release before publishing it"
```
