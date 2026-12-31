# Development

For people changing the module: building, testing, finding your way in the code,
how it works, and releasing. The README is for people using it.

- [Building](#building)
- [Testing](#testing)
- [Finding your way](#finding-your-way) in the code
- [How it works](#how-it-works): the pages in `docs/internals/`
- [CI and releases](#ci-and-releases)

Beside this: [HANDOFF.md](HANDOFF.md) says where the work stands and what is left,
[HISTORY.md](HISTORY.md) what was done and why, and `docs/superpowers/` has the
designs and plans written before larger features.

## Building

```sh
scripts/build.sh all     # cross-compile with the pinned NDK (versions.env)
scripts/package.sh       # -> dist/unbound-dns-<version>.zip
```

What goes into the zip:
- **Unbound** (`unbound`, `unbound-control`, `unbound-anchor`), statically
  linked with **OpenSSL 3.5 LTS** and **expat**;
- an HTTPS-only **curl** for list downloads;
- **dropexec** (`src/dropexec.c`), a small helper that runs a program as an
  unprivileged user (downloads, `unbound-anchor`), reads files the Unbound
  user owns without following links, empties folders by file descriptor,
  and sends the health check's DNS probe;
- **approute** (`src/approute.c`), a small helper that sets the routing
  rules for "Apps without blocking" and the Wi-Fi login app;
- **localnet** (`src/localnet.c`), a small helper that lets Unbound's user
  reach a server at home on Android 17, which keeps programs off
  [local networks](internals/home-network.md#local-networks-on-android-17).

Every source tarball must carry a good release signature from its project's
key in `keys/` (see `keys/README.md`) and match the sha256 pinned in
`versions.env`. GitHub Actions are pinned to commit hashes.

## Testing

```sh
sh tests/run.sh                              # every tests/test_*.sh, under BusyBox ash when present
sh tests/run.sh test_ctl_cache.sh            # only the files named
sh tests/run.sh --except test_ctl.sh         # all but the files named
sh tests/run.sh -j 4                         # 4 files at once (CI runs one at a time)
node tests/webui/webui.test.cjs              # the WebUI, in Chromium (Playwright)
node tests/webui/part-home.cjs light         # one part of it, light or dark
```

One at a time they take about half an hour, with `-j 4` a third of that. Fix bugs
test-first: write the check, watch it fail on the old code for the expected reason,
then fix.

**What tests what**

| Test | What it runs |
| --- | --- |
| `tests/test_ctl*.sh` | `ctl.sh` and the supervisor, against fakes of Android's tools and the module's binaries |
| `tests/test_*_kernel.sh` | the firewall, routing and packet filter rules, on this computer's kernel in network namespaces |
| `tests/test_unbound_live.sh` | the shipped config with the computer's real Unbound (CI's is older than the bundled one) |
| `tests/test_cacheage.sh`, `test_blocklist.sh` and the others | one program each |
| `tests/webui/part-*.cjs` | clicks through the pages, against the real `ctl.sh` and the same fakes |
| `tests/emulator/smoke.sh` | the built zip with the bundled Unbound on Android emulators, in CI only: Android 14; 17, for its [packet filter](internals/home-network.md#local-networks-on-android-17); and 16, which has some of that already |

**Good to know**

- **Run them as root** (CI uses `sudo`). As another user about 39 `test_ctl*.sh`
  checks fail on file owners (Unbound's uid 3003) and on the supervisor starting.
  Compare with a run of the old code rather than reading those as new failures.
- **The fakes** are in `tests/stubs/` (`tests/stubs/bin/unbound`,
  `unbound-control`, `dropexec`, `curl`). Files in `$STUB_STATE` steer them, such as
  `start-fails N`, `max-zones`, `start-delay`, `probe`, `dns-servers` or
  `test-start-fails`; each one's header comment lists its options.
- **Timings and paths** come from `UNBOUND_*` variables (`UNBOUND_POLL`,
  `UNBOUND_HEALTH`, `UNBOUND_PROBE_TIMEOUT`, `UNBOUND_START_TIMEOUT`, ...); the
  tests use them to run fast.
- **`tests/ctl_lib.sh`** is what the `test_ctl*.sh` files share: the set-up, the
  helpers more than one uses, and `ctl_fixture`, which starts every file but
  `test_ctl.sh` from what that file's first sections leave (the module set up, a
  blocklist loaded). A section that needs more than that belongs in the file of the
  section that leaves it.
- **"This never happens"** is checked by waiting for whole supervisor passes
  (`passes`), not only for a fixed time, so a slow machine cannot pass it unchecked.
- **Editing while they run:** each file copies `module/` at its start, so module
  files are safe to edit. The test file itself and `ctl_lib.sh` are not (busybox
  reads a script as it goes).
- **Which shell:** the supervisors run under `sh` (dash on CI), except in one section
  of `test_ctl_daemon.sh`, which uses busybox ash, as on the phone.
  `UNBOUND_TEST_BUSYBOX` names another busybox for it (a 1.38 build shows the signal
  bug of [the supervisor](internals/supervisor.md#supervisor)). `sh` there is mksh,
  as Android's is, when it is installed.
- **The WebUI's parts** run side by side, each in both colour schemes with a phone and
  a browser of its own (`harness.cjs`). `webui.test.cjs --screenshots DIR` keeps a
  picture of every page.

**Lint,** as CI runs it:

```sh
shellcheck -S warning -x -P scripts scripts/*.sh tests/emulator/smoke.sh
shellcheck -S warning -s dash -x -a -P SCRIPTDIR module/ctl.sh     # with all of lib/, as one program
shellcheck -S warning -s dash -x -P SCRIPTDIR module/service.sh module/action.sh \
    module/uninstall.sh module/customize.sh module/hotinstall.sh module/lib/notify.sh \
    tests/*.sh tests/stubs/getprop tests/stubs/getevent tests/stubs/inotifyd tests/stubs/iptables \
    tests/stubs/iptables-save tests/stubs/settings tests/stubs/device_config tests/stubs/dumpsys \
    tests/stubs/cmd tests/stubs/bin/*
```

## Finding your way

**The pieces.** Two things run on the phone: Unbound, and a supervisor that
starts it and keeps everything around it in step. Everything else is a
command that changes a file and wakes the supervisor.

| Where | What |
| --- | --- |
| `module/ctl.sh` | every command of the module, and the supervisor's entry (`daemon`). The table at its end says which function a command runs; start reading there |
| `module/lib/*.sh` | what those commands and the supervisor use, one subject a file (below); sourced by `ctl.sh`, so all of it is one program with one set of names |
| `module/lib/*.awk` | the text work: reading lists, merging them, folding the log, ageing the cache. Each says at its top what goes in and what comes out |
| `module/webroot/` | the WebUI: `index.html` holds every page, `common.js` what the tabs share, then one script per tab |
| `module/conf/` | what is shipped as it is: Unbound's main config, the built-in trust anchor, the known DNS-over-HTTPS names |
| `module/customize.sh`, `service.sh`, `action.sh`, `hotinstall.sh`, `uninstall.sh` | what the root manager runs: at install, at boot, for the Action button, after an install without a reboot, at removal |
| `src/*.c` | three small helpers for what a shell cannot do ("Building", above) |
| `scripts/` | building, packaging, looking for new upstream versions |
| `tests/` | see "Testing", above |

In `module/lib/`:

| File | Subject |
| --- | --- |
| `common.sh` | paths, logging, reading settings, checking input. Read this one first |
| `daemon.sh` | the supervisor: setting up the data folder, starting Unbound, one pass after another |
| `settings.sh` | every setting: its default, what it may be, and what it writes into Unbound's config |
| `redirect.sh` | the firewall rules that bring the phone's DNS to Unbound |
| `apps.sh`, `login.sh`, `hotspot.sh`, `localnet.sh` | who is treated differently: apps without blocking, Android's sign-in app, a hotspot's devices, and Unbound itself on a local network |
| `fallback.sh`, `hidename.sh`, `localnames.sh` | what changes with the network: its own DNS servers, hiding the server's name, names of devices at home |
| `lists.sh`, `trust.sh` | downloading and merging blocklists, and the certificates that takes |
| `blocked.sh`, `cachesave.sh`, `netcheck.sh`, `backup.sh`, `notify.sh` | the record of blocked lookups, the cache across restarts, the "This network" page, backups, waking the supervisor |

**Following one tap.** Someone turns on "Rebind protection" and taps Apply:

1. `settings.js` collects what changed and calls `ctl.sh settings-apply
   REBIND_PROTECT=1` (`ctlResult` in `common.js`).
2. `cmd_settings_apply` checks every value first (`setting_valid`) and writes
   nothing if one is wrong. Then `_do_settings_apply` runs with the `apply`
   lock held, keeps a copy of the files and writes `settings.conf`.
3. `apply_with_rollback` writes Unbound's config anew and has Unbound reload
   it. If Unbound refuses, the copies come back and the reason goes to the
   WebUI.
4. The supervisor is woken; its next pass (`_supervisor_pass`) brings the
   rest in line, such as the status line in the root manager.

**A supervisor pass** calls one function per subject, most of them named
`..._tick`: each looks at how things are and at how they should be, and
changes only what differs. So a new feature that follows the network, or must
survive something else changing it, is a tick of its own, not code in the command
that turns it on.

**Names.** So that a line can be read where it stands:

- `UPPER_CASE`: paths, constants and settings (`DATA`, `RUN`, `HOT_PORT`).
  `UNBOUND_...` can be set from outside, which is how the tests point the
  module at their own folders.
- `lower_case` words in full for everything else. A function's own variables
  are `local`. One without `local` is meant for others: the comment above the
  function says which it sets (`# Sets: $net_dns`), and its name says whose
  it is (`redirect_applied`, not `applied`).
- `_name`: a helper, a part of what the functions around it do. Mostly only
  its own file uses it; the building blocks for firewall and routing rules in
  `redirect.sh` and `apps.sh` (`_chain_open`, `_ip_rules_del`) are also used
  by `login.sh` and `hotspot.sh`. `_do_name`: the part of a command that runs
  with a lock held.
- `cmd_name`: a command of `ctl.sh`. `name_json`: prints JSON for the WebUI.
  `name_tick`: a step of the supervisor's pass.
- Short names stay where they are what everyone expects: `i` in a counting
  loop, `$1` in a function of one line; `len`, `buf` and `fd` in C.
- The comment above a function says what it is for, what its arguments
  (in capitals: `# name WHAT FILE:`) mean and what it answers. A comment
  inside says why, not what.

**Traps** that have cost time before:

- `local x` in busybox's ash keeps the value of an outer `x` until `x` is
  set. Set it.
- Empty a file with `true > file`, not `: > file`: a failed redirection of
  `:` ends the whole shell.
- `system`, `index` and `length` are awk functions and cannot be names.
- A pipe into `grep -q` can end the writer early and, with `pipefail`, fail
  the line; `tests/emulator/smoke.sh` has `has` for that. It runs under
  `set -uo pipefail`, so mind `grep -c` too: it exits 1 when it counts none.
  Compare counts as text, not by the exit status.
- Everything in `module/lib/` shares its names with `ctl.sh`. shellcheck reads
  them as one program for that reason; look a name up in all of it before
  using it for something new.
- `tests/emulator/smoke.sh` calls a few functions of `module/lib/` by
  themselves and reads what they set. `test_build.sh` checks that the names
  are still there; what they mean it cannot.
- Some tests make a variant of the code by editing its text with `sed`:
  `test_login_kernel.sh` and `test_apps_kernel.sh` an older `approute`,
  `test_ctl_cache.sh` and `test_ctl_truststore.sh` single functions. After a
  change to a line they look for, change them too.

## How it works

One page per subject, in `docs/internals/`. Each section begins with the short
version. "Limits" lists what is known and accepted, so that it is not reported as a
bug again. Paths like `lib/redirect.sh` are below `module/`, and `run/` is
`/data/adb/unbound/run/` on the phone.

| Page | What is in it |
| --- | --- |
| [The supervisor, settings and the WebUI](internals/supervisor.md) | the shell everything runs under, the supervisor and its passes, locks, how a setting is applied, `custom.conf`, the WebUI, every file and what is in `run/` |
| [How the phone's DNS reaches Unbound](internals/redirect.md) | the firewall rules and who is exempt, DNS servers at `fe80::` addresses, fail closed |
| [Apps](internals/apps.md) | keeping apps from their own encrypted DNS, apps without blocking, Android's Wi-Fi login app |
| [Hotspot devices](internals/hotspot.md) | the second port, the rules for IPv4 and IPv6, Android's fast path |
| [When a network gets in the way](internals/networks.md) | the health check, the network DNS fallback, dead spots, Unbound's own limits, hiding the server's name, the Network page |
| [Servers and names on the local network](internals/home-network.md) | Android 17's packet filter and what crashed r7, names of devices at home |
| [Lists, cache, certificates, backups](internals/data.md) | those, the record of blocked lookups, and the sandbox around Unbound and downloads |

## CI and releases

- **ci** runs on every push except to `main`: lint, tests, builds for all three
  architectures, and the emulator tests, in about 30 minutes. What reaches `main` has
  passed on its branch, and a release builds and tests it again before publishing.
  - A push that changes only `docs/**`, `README.md` or `LICENSE` gets no run. A new push
    cancels the branch's run still in progress.
  - A pull request from a branch here shows the push's checks. One from a fork gets no
    run (there is no `pull_request` trigger).
  - The tests run in two jobs at once: part 1 the files in `PART1` (with shellcheck and
    the WebUI test), part 2 every other file, so a new test file runs there. The
    emulators run beside them, once the zip is built.
  - Each architecture's binaries are reused from an earlier run when nothing that goes
    into them changed (`scripts/build-inputs.sh`: the pinned versions but not
    `MODULE_REVISION`, the build scripts, `src/*.c`, the keys) on the same runner image.
    A release builds them all from source.
- **check-updates** runs daily on `main`. It pins new upstream versions whose
  signatures check out, then builds, tests and publishes a release. A release signed
  with an unknown key stops it until `keys/` is updated.
  - **It publishes whatever version `versions.env` on `main` names if that has no release
    yet,** also with no upstream change.
  - It uses the `## Unreleased` notes when there is no section for the new version.
- **release** publishes the version in `versions.env`, with the notes from that version's
  `CHANGELOG.md` section (else `## Unreleased`). It runs when a `v<unbound>-r<revision>`
  tag is pushed, or by hand. It fails at the end if that version is already released.
- **Dependabot** (`.github/dependabot.yml`) opens one pull request a month with new
  versions of the GitHub Actions. Its branch gets a `ci` run like any other. That run does
  not use `actions/attest-build-provenance`: a new version of it runs for the first time
  when a release is published. The libraries are not Dependabot's: that is
  **check-updates**.
- `release` and `check-updates` are never cancelled.

**To release by hand** (after changes to the scripts only):

1. Bump `MODULE_REVISION` in `versions.env`, and rename `## Unreleased` in
   `CHANGELOG.md` to `## v<unbound>-r<rev>` (as in `9ce0d9d`).
2. Get that onto `main`. Not in a pull request that may be merged before the release is
   wanted: from then on, check-updates publishes it.
3. Start `release` on `main`, from the Actions tab or with `gh api -X POST
   repos/corruptnova/Unbound-DNS-Module/actions/workflows/release.yml/dispatches -f
   ref=main`.
4. Check what was published. Both publish jobs attest the zip and `update.json` with
   `actions/attest-build-provenance`, then run `gh attestation verify` on each of the two
   for this repository, and publish nothing if one fails. But nothing runs these steps
   before a release, so verify both by hand afterwards: `gh attestation verify FILE --repo
   corruptnova/Unbound-DNS-Module` (`--signer-workflow
   corruptnova/Unbound-DNS-Module/.github/workflows/release.yml` to require that
   workflow).
