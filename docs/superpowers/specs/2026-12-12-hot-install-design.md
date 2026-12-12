# Start right after install, without a reboot

## Why

Today a new install or an update only takes effect after a reboot: the
root manager unpacks the zip into `/data/adb/modules_update/unbound-dns`,
`customize.sh` prepares `/data/adb/unbound`, and the switch to
`/data/adb/modules/unbound-dns` plus `service.sh` (which starts the
supervisor) happen at the next boot. Some modules (NyaZygisk, NeoZygisk,
TEESimulator, bindhosts) start at once. This module needs nothing that only
happens at boot: it mounts no `system/` files, has no `sepolicy.rule`,
`post-fs-data.sh` or `system.prop`, and everything it runs lives in
`/data/adb`. So it can start right away where the root manager supports it.

## What the root managers allow

- **KernelSU (v3.3.2, released 2026-12-12, PR tiann/KernelSU#3901) and
  KernelSU-Next** have an official *hot install*. The installer sets
  `KSU_HAS_HOT_INSTALL=true`; `customize.sh` opts in with
  `export MODULE_HOT_INSTALL_REQUEST=true` and may name a script with
  `MODULE_HOT_RUN_SCRIPT`. After a successful install KernelSU moves the old
  `/data/adb/modules/<id>` aside (deleted at the next boot, so running
  processes keep their files), puts the new version in its place, loads
  `sepolicy.rule`, runs the script like a boot script (global mount
  namespace, stdin `/dev/null`, SIGPIPE ignored, waits at most 30 s) and
  leaves no `update` flag. It does **not** stop the old version and does
  **not** run `service.sh`. It enables the module even when the old version
  was disabled. It falls back to "reboot to apply" in safe mode, for
  metamodules, or when the folder cannot be replaced, and says so.
- **FinaSU** (a KernelSU fork, Tyler's manager) has the same in 2.0.0
  (`userspace/ksud/src/hot_install.rs`, `KSU_HAS_HOT_INSTALL=true` in its
  installer), with the same 30 s limit for the script.
- **Magisk and APatch** have no such feature. A module could start its
  daemon itself from `customize.sh`, but it would run from
  `modules_update`, which moves at the next boot, while the manager puts the
  disable/remove flags and the WebUI in `/data/adb/modules/unbound-dns`. The
  supervisor watches its own folder for those flags, writes its status into
  its own `module.prop`, and the WebUI calls `ctl.sh` from the live folder.
  On an update the old supervisor would also keep running beside it. Making
  that safe means teaching every path in the module about two folders, for
  a state that lasts only until the next reboot. Not worth it: these keep
  the reboot.

## What the user sees

- KernelSU / KernelSU-Next with hot install, booted (not recovery): the
  installer ends with "Unbound starts now: no reboot needed" and, within a
  few seconds, DNS goes through Unbound and Private DNS is switched off, as
  after a reboot. The manager does not ask for a reboot. On an update the
  old version stops first; apps use the network's DNS for those few seconds.
- Everyone else: unchanged ("After reboot all DNS goes to Unbound").
- If KernelSU itself falls back to a reboot, the user sees its message; our
  text says "if KernelSU asks for a reboot, reboot", so it is never wrong.

## How

1. `customize.sh`, at the end, when `$BOOTMODE` is true and
   `$KSU_HAS_HOT_INSTALL` is `true`:
   `export MODULE_HOT_INSTALL_REQUEST=true MODULE_HOT_RUN_SCRIPT=hotinstall.sh`
   and prints the hot-install text instead of the reboot text.
2. New `module/hotinstall.sh` (0755): starts
   `ctl.sh takeover` in the background with `nohup` and returns at once,
   printing one line. It must return well inside KernelSU's 30 s.
3. New `ctl.sh takeover`:
   - `leave_app_cgroups` first: it is a child of the installer, which runs
     in the manager app's cgroups (the same reason `daemon` and
     `update-lists` do it).
   - If a supervisor is running (the old version: its `daemon.pid` still
     names a live `ctl.sh`), stop it like `ctl.sh stop`, but wait up to
     `UNBOUND_TAKEOVER_WAIT` (60 s) instead of 20 s: the old one saves the
     cache when it stops Unbound. If it is still alive then, `kill -9` it.
   - `all_down` with the new code (redirect off, Unbound and test Unbound
     stopped), whatever the old one left.
   - `cmd_start`: the new supervisor, which does everything `service.sh`
     would.
   - Logs `install: the new version took over without a reboot`.
4. `service.sh` is unchanged: at every boot it starts the supervisor.

## Risks and how they are handled

- **The old supervisor sees the new files.** Its `$MODDIR` is the path
  `/data/adb/modules/unbound-dns`, which now holds the new version. Its own
  code is already in memory, but between the swap and `takeover` it may call
  `ctl.sh` or binaries from the new folder (a scheduled list update, say).
  `takeover` runs within a second of the swap, and the data folder layout is
  migrated by `ctl.sh setup` in `customize.sh` before the swap, as on every
  update today. Accepted.
- **Two supervisors.** `cmd_start` refuses while the old one's pid is alive,
  so `takeover` waits for it to exit (or kills it) before starting.
- **iptables redirect.** The old supervisor removes its rules on exit;
  `all_down` removes anything left; the new one applies its own. In between,
  apps use the network's DNS, never a dead port.
- **chroot.** Unbound chroots to `/data/adb/unbound`, which does not move.
  The binaries run from the module folder; the old ones stay on disk (moved
  aside) until the next boot, so a stopping old Unbound is not affected.
- **Old status text.** The old supervisor writes "Stopped" into
  `module.prop` (the new file) as it exits; the new one writes "Starting"
  after it, because `takeover` waits for the old one first.
- **Old inotifyd.** It watches the moved-aside folder; the old supervisor
  kills it when it stops. After a `kill -9` it may be left, harmless, until
  the next boot.
- **A disabled module.** KernelSU enables it on install, so starting is
  right. A user who stopped Unbound with "Stop" gets it started, as a reboot
  would.
- **Volume key prompt.** Unchanged: it runs before the swap.
- **Downgrade** to a version without `hotinstall.sh`: KernelSU reboots to
  apply, as today.

## Not doing

- Magisk / APatch live start (see above).
- A setting to turn hot install off: nothing a reboot does is skipped.

## Testing

- `tests/test_install.sh`: with `BOOTMODE=true KSU_HAS_HOT_INSTALL=true`
  the sourced `customize.sh` leaves `MODULE_HOT_INSTALL_REQUEST=true` and
  `MODULE_HOT_RUN_SCRIPT=hotinstall.sh` and prints the no-reboot text;
  without `KSU_HAS_HOT_INSTALL` (Magisk, APatch, old KernelSU) and with
  `BOOTMODE=false` they stay unset and the reboot text is printed;
  `hotinstall.sh` is executable.
- `tests/test_ctl.sh`: `takeover` with no supervisor starts one; with a
  running supervisor (the test's stubbed one) it stops it, then a new pid is
  in `daemon.pid`, exactly one supervisor runs, and the redirect is back;
  with an old supervisor that ignores TERM it is killed after
  `UNBOUND_TAKEOVER_WAIT`; `hotinstall.sh` returns in under 2 s.
- Shellcheck as in CI.
- On a phone with KernelSU v3.3.2: fresh install and update from r3, check
  the installer output, `ctl.sh status`, `ctl.sh redirect`, module.log, and
  that only one `ctl.sh daemon` runs (`ps -A | grep ctl.sh`).
