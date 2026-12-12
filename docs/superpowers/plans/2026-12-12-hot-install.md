# Hot Install Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On KernelSU / KernelSU-Next with hot install, a new install or an update takes effect at once, without a reboot. Magisk and APatch keep the reboot.

**Architecture:** `customize.sh` opts in with KernelSU's `MODULE_HOT_INSTALL_REQUEST` when `KSU_HAS_HOT_INSTALL=true`; KernelSU swaps the folder and runs the new `hotinstall.sh`, which backgrounds a new `ctl.sh takeover`: stop the old supervisor (wait up to 60 s, then kill -9), `all_down`, `cmd_start`.

**Tech Stack:** POSIX sh (BusyBox ash, toybox on the phone; dash/BusyBox in tests).

**Spec:** `docs/superpowers/specs/2026-12-12-hot-install-design.md`

## Global Constraints

- Branch `claude/hot-install` in the worktree `.worktrees/hot-install`, from `origin/main`. Do not touch `claude/release-r3`. No push or PR until Tyler says so.
- Commit messages: short imperative subject, prose body, only `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` at the end. No Claude-Session trailer. No "Requested by" line in a PR.
- No bashisms, no GNU-only flags; pass `shellcheck -S warning -s dash -x` (CI's command; add `-e SC2337` locally).
- Test-first. Tests that need root are run by Tyler: `sudo env PATH="$PWD/.cache/busybox-ci:$PATH" sh tests/run.sh test_ctl.sh` (and `test_install.sh`).
- Texts (fixed strings, matched by tests):
  - installer, hot: `- Unbound starts now: no reboot needed.` and `  (If KernelSU asks for a reboot, reboot.)`
  - hotinstall.sh: `- Starting Unbound`
  - log: `install: the new version took over without a reboot`
  - log, forced: `install: the old supervisor did not stop; killed it`
- Env: `UNBOUND_TAKEOVER_WAIT` (default 60).

---

### Task 1: customize.sh asks KernelSU for a hot install

**Files:** `module/customize.sh`, `tests/test_install.sh`

- [ ] Test: source customize.sh with `BOOTMODE=true KSU_HAS_HOT_INSTALL=true` (and the existing stubs, `UNBOUND_INSTALL_TIMEOUT=1`), capture `ui_print` output; after sourcing, `MODULE_HOT_INSTALL_REQUEST` = `true`, `MODULE_HOT_RUN_SCRIPT` = `hotinstall.sh`, output has the hot text and not "After reboot".
- [ ] Test: same without `KSU_HAS_HOT_INSTALL`, and with `BOOTMODE=false KSU_HAS_HOT_INSTALL=true`: both variables empty, output has "After reboot".
- [ ] Test: `$MODPATH/hotinstall.sh` is executable after customize.sh.
- [ ] Run, see them fail.
- [ ] Implement: add `hotinstall.sh` to the `set_perm ... 0755` loop; at the end replace the reboot `ui_print` block with an `if [ "${BOOTMODE:-false}" = true ] && [ "${KSU_HAS_HOT_INSTALL:-}" = true ]` branch that exports both variables and prints the hot texts; else the current texts. Settings/WebUI lines stay in both.
- [ ] Run, see them pass. Shellcheck. Commit "Ask KernelSU to apply the module without a reboot".

### Task 2: ctl.sh takeover

**Files:** `module/ctl.sh`, `tests/test_ctl.sh`

- [ ] Test (no supervisor): `ctl takeover`; `wait_for 10` a live pid in `run/daemon.pid`; module.log has the takeover line; redirect jump present once Unbound (stub) answers. Then `ctl stop`.
- [ ] Test (running supervisor): `ctl start`, wait for `daemon.pid`, remember it; `ctl takeover`; wait for a different live pid; the old pid is gone; exactly one process whose cmdline has `ctl.sh` and `daemon` (scan `/proc/*/cmdline`); redirect jump present. Then `ctl stop`.
- [ ] Test (stuck supervisor): a holder `sh -c 'trap "" TERM; while :; do sleep 1; done; :' ctl.sh` whose pid is written to `run/daemon.pid`; `UNBOUND_TAKEOVER_WAIT=2 ctl takeover`; within 10 s the holder is dead, a new supervisor runs, the forced log line is there. Then `ctl stop`.
- [ ] Run as root, see them fail ("unknown command").
- [ ] Implement in ctl.sh: factor `cmd_stop`'s wait into `stop_daemon WAIT` (cmd_stop keeps 20); `cmd_takeover`: `leave_app_cgroups`; `stop_daemon "${UNBOUND_TAKEOVER_WAIT:-60}"`; if `daemon_running` still, `kill -9` its pid and log the forced line; `all_down`; `rm -f "$RUN/daemon.pid"`; `cmd_start >/dev/null`; log the takeover line. Add `takeover) cmd_takeover ;;` and a usage line.
- [ ] Run as root, see them pass. Full `test_ctl.sh` still passes. Shellcheck. Commit "Add ctl.sh takeover: replace a running supervisor with this version's".

### Task 3: hotinstall.sh

**Files:** `module/hotinstall.sh` (new), `tests/test_ctl.sh`, `scripts/package.sh` (only if it lists files explicitly)

- [ ] Test: `UNBOUND_MODDIR=... sh module/hotinstall.sh` prints `- Starting Unbound`, returns in under 2 s (time it with `date +%s`), and a supervisor is running within 10 s. Then `ctl stop`.
- [ ] Run, see it fail (no file).
- [ ] Implement: `#!/system/bin/sh`, `MODDIR="${0%/*}"`, `echo "- Starting Unbound"`, `nohup sh "$MODDIR/ctl.sh" takeover >/dev/null 2>&1 &`. Check the zip contains it (`scripts/package.sh`, `unzip -l dist/*.zip`).
- [ ] Run, see it pass. Shellcheck. Commit "Run the takeover from KernelSU's hot install script".

### Task 4: Docs and changelog

**Files:** `README.md`, `CHANGELOG.md`

- [ ] README install section: "On KernelSU v3.3.2+ or KernelSU-Next it starts right away; Magisk and APatch: reboot."
- [ ] CHANGELOG: an Unreleased entry (do not touch the r3 section being released on `claude/release-r3`).
- [ ] Commit "Document starting without a reboot".

### Task 5: Verify

- [ ] Tyler runs the full root suite; shellcheck both CI commands; `scripts/build.sh all && scripts/package.sh`.
- [ ] On a phone with KernelSU v3.3.2: fresh install, then update over it. Check installer output, no reboot prompt, `ctl.sh status` running, `ctl.sh redirect` on, one `ctl.sh daemon` in `ps -A`, module.log takeover line, Private DNS off. Also install on Magisk or APatch if available: reboot text, nothing started.
- [ ] Ask Tyler before pushing and opening the PR.
