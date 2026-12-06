# Handoff: state of the work, and what is left

Written 2026-12-05 for the next agent working on this repository. It covers
one long working session (2026-12-02 to 2026-12-05). Read the README first
for what the module does; this file is about where things stand.

## Where things stand

- **main** is at `ab1310d`, released as **v1.26.2-r15** (published
  2026-12-05 by the `release` workflow on that commit, emulator included;
  main was fast-forwarded from the branch at the owner's word). It holds,
  since r14: `f0bbc7e` (retry a blocklist three times before blaming it
  for a failed start, finding #1), this handoff file (`16cf055`),
  `8f7b13c` (finding #4 / M2, below) and `d16095b`, a complexity pass with
  no change in behaviour apart from a fix to `8f7b13c` itself ("Update
  lists" with no lists added counted the reload as failed; never
  released) and the removal, at the owner's word, of the SELinux test
  builds' start-time cleanup. The owner said no to the pass's two other
  ideas, which cost something: one tokenizer for `custom_locked` and
  `custom_sets_root` (one is broad on purpose, the other exact), and
  dropping the test Unbound (each fallback check would put Unbound back on
  its failing upstream for up to about 20 s).
- **Branch `claude/affectionate-mccarthy-vhps8n`**: main plus, after r15,
  the M6 fix (below) and **settings that keep the DNS cache**: a settings
  change reloads Unbound instead of restarting it (design
  `docs/superpowers/specs/2026-12-06-keep-cache-on-settings-change-design.md`,
  plan in `docs/superpowers/plans/`, owner-approved). It also fixed a
  released bug: settings saved while Unbound was still starting were
  rolled back. A fresh reviewer checked the branch; its important findings
  were fixed test-first (do-ip6 restarts, a list update under way makes it
  a restart, the update lock is held during the reload, custom.conf made
  readable to Unbound). `CHANGELOG.md` has all of it under `## Unreleased`.
  Not on main, not released.
- **Then, on the branch: the cache kept across restarts and reboots**
  (design `docs/superpowers/specs/2026-12-06-keep-cache-across-restarts-design.md`,
  owner-approved). `module/lib/cachesave.sh` saves Unbound's
  `dump_cache` to `run/cache.dump` at every stop on purpose and every 30
  minutes, and loads it at each start through `module/lib/cacheage.awk`,
  which ages every TTL by the time since the save (`load_cache` restarts
  countdowns). Setting `CACHE_KEEP` (default on). Forgotten on "Clear DNS
  cache", rebind protection on, or the setting off. Only the Unbound that
  went through the load saves (`run/cache.loaded`).
- **README trimmed for end users** (owner's request, 2026-12-06): one or
  two lines per feature, what the WebUI pages and toggles do, the Action
  button, a few commands and troubleshooting. Building, testing, releases
  and how the module works moved to `docs/DEVELOPMENT.md`. The four README
  edits this file used to list are in.
- All of the above was merged to main as PR #6 (`412831a`); not released.
- **Then, on branch `claude/unbound-dns-kernelsu-module-0d5kfl`: the open
  findings fixed** (2026-12-06, the owner
  asked for every known bug to be done), test-first: IPv6 DNS with "Use
  IPv6 to reach DNS servers" off, M5, the stale comments and help text, a
  settings change that cannot get the update lock (`regenerate` used to
  `die` mid-apply), and five gaps in the saved cache (below).
- No open pull requests. No scheduled tasks or PR subscriptions are left
  running from this session.

## What was done in this session

In order. PR numbers are in `corruptnova/Unbound-DNS-Module`.

1. **List exceptions never undo your own blocks** (`26ad200`). A list's
   `@@||name^` used to share the allowlist's tag and so beat your own
   `block-add`. List exceptions are now tag `E`, ranked below `A` (your
   allowlist) and `U` (your blocks); see `module/lib/merge.awk`.
2. **Blocklist rollback** (`89190c1`): when a reload with a new blocklist
   fails, the last loaded one (`run/blocklist.good`) goes back.
3. **Start fallback** (`978648f`): when Unbound cannot start, try the last
   loaded blocklist, then none (`blocklist_fallback` in
   `module/lib/daemon.sh`).
4. **Health check** (`e630edb`): while the redirect is on, the supervisor
   watches Unbound's counters; when lookups fail, it probes a random
   `.com` name (`dropexec probe`). If Unbound cannot resolve, the redirect
   is held off (`run/bypass`). Items 1 to 4 were PR #2.
5. **Module list status** (`c00ee0d`): the supervisor rewrites
   `module.prop`'s `description=` with the state, e.g.
   `[Running · Recursive (on this phone) · 312,456 domains blocked]`.
6. **Notifications for lasting problems** (`73060f6`): posted via
   `cmd notification post` as the shell user after 10 minutes, once per
   problem, same kind again only after 6 hours. Items 5 and 6 were PR #3,
   with the version bump; released as **r13** from its merge (`d3479ce`).
7. **Shorter changelog entries** (`0d26bbc`); the CHANGELOG header now
   says to keep each entry to a line or two.
8. **Network DNS fallback** (PR #4, merge `03da8f0`). Design:
   `docs/superpowers/specs/2026-12-03-keep-blocking-during-fallback-design.md`;
   plan: `docs/superpowers/plans/2026-12-03-keep-blocking-during-fallback.md`.
   When Unbound cannot resolve on a network, it forwards to the network's
   DNS servers (read from `dumpsys connectivity`) with
   `val-permissive-mode: yes`, so blocking continues. A short-lived "test
   Unbound" (same binary, `test.conf`, port 5336, no blocklist, no control)
   checks whether normal resolving works again; then Unbound switches back
   and its cache is flushed. If the network's servers fail too, the
   redirect is held off as before. Code: `module/lib/fallback.sh`, with
   `health_*` in `module/lib/daemon.sh`.
9. **Code review fixes** (`bfceb6a`): findings #2, #3, #5 to #8 of the
   review (see "Open review findings" for the rest).
10. **Smaller fallback fixes** (`7085b94`, `8eb2f25`): diagnostics include
    the test Unbound's log; only root or the Unbound user on port 5336
    counts as the test Unbound; the network's server list is read from the
    default network's own link details (a Wi-Fi name can't inject servers);
    `dumpsys` runs once on entry; an emulator stage covers switching back
    to DNS-over-TLS.
11. **Probe fix** (`ed999ef`): `dropexec probe` now repeats the question
    every second. Unbound drops its reply to a query that took longer than
    `discard-timeout` (1900 ms) to resolve, expecting the client to retry;
    a single-send probe then timed out and falsely reported "cannot
    resolve", typically right after a network outage.
12. **Release r14** (`e701f26`) and **CI double runs** (`5ecc0d6`): `ci.yml`
    skips `pull_request` runs for branches of this repository (the push run
    already covers them). PR #5 merged as `5327f97`; r14 published.
13. **Review finding #1** (`f0bbc7e`, released in r15): the
    supervisor counts failed starts with the same blocklist
    (`start_failed_again` in `daemon.sh`) and calls `blocklist_fallback`
    only after three in a row (5 s, then 10 s apart). Before, one passing
    failure (memory short at boot, port not free yet) dropped the
    blocklist until the next list update. Trade-off: if Unbound hangs
    instead of failing, each try waits 90 s, so up to about 4.5 minutes
    before the fallback.

## What is left

### Waiting on the owner's decision

- **Repository description and topics** are empty on GitHub. Proposed
  description: "KernelSU, Magisk and APatch module that runs Unbound on
  Android as a private, DNSSEC-validating resolver for every app, with
  blocklists and a WebUI." Topics: kernelsu, magisk, apatch, android, root,
  unbound, dns, dnssec, dns-over-tls, adblock, blocklist, privacy. Set only
  if the owner asks (`gh api -X PATCH repos/OWNER/REPO -f description=...`,
  `gh api -X PUT repos/OWNER/REPO/topics -f 'names[]=...'`).

### Open review findings (the owner said "leave the rest for now")

- **#4 / M2: fixed (2026-12-05).** A `custom.conf` that sets something for
  the root that the switch replaces (a forward or stub zone for `.`,
  `domain-insecure: "."`, `val-permissive-mode`; `custom_sets_root` in
  `fallback.sh`) makes `upstream_restore` reload Unbound instead
  (`reload_unbound fresh`), which puts back exactly what the files say;
  everyone else keeps the instant switch back. The owner chose this over
  always reloading. Checked with a real Unbound: a root `forward-zone` in
  `custom.conf` wins over the one in `options.conf` (Unbound keeps the last
  and logs "duplicate forward zone . ignored"), so this applied to every
  resolver setting, not only recursive.
- **M6: fixed (2026-12-05).** `ctl.sh redirect` printed a stale state
  after a slow health look. Three causes: `cmd_redirect` waited 20 s, but a
  look can take `look_timeout` (test Unbound start plus four probes, 50 s);
  the supervisor lost a wake (USR1) that came during a pass, so it acted
  only after its next sleep (`UNBOUND_POLL`, 30 s); and a look that ended
  held off could be printed as "on" just before the redirect came off.
  Now `cmd_redirect` waits `look_timeout + 10`, a wake during a pass skips
  the next sleep (`_woken` in `daemon_main`), and the line says "held off"
  whenever `run/bypass` is there.
- **IPv6 DNS with "Use IPv6 to reach DNS servers" off: fixed
  (2026-12-06).** `do-ip6: no` also stopped Unbound listening on `::1`,
  where ip6tables redirects IPv6 DNS. Now, when loopback has `::1`,
  `runtime.conf` always has `do-ip6: yes`, plus `outgoing-interface:
  0.0.0.0` when the setting is off (Unbound 1.26.2's
  `iterator_set_ip46_support` then sends over IPv4 alone).
  `outgoing-interface` is in `listen_lines`, so the toggle still restarts.
  Checked by the live test (CI's host has `::1`) and the emulator
  (`/proc/net/udp6`).
- **M5: fixed (2026-12-06).** `unbound.conf` and `runtime.conf` are
  written to a temp file and renamed into place (`conf_install` in
  `daemon.sh`), owner 0:3003, mode 0640.
- **Saved cache, fixed (2026-12-06):** a load cut short by a restart no
  longer deletes the file (`run/unbound.stopped`); rebind protection
  forgets the saved cache again after the apply, and saves and
  `cache_forget` take turns (`cachesave` lock), so a save under way never
  lands after; the save time is in the file's first line, not its mtime;
  leftover `cache.dump.tmp.PID` files of dead processes go at the
  supervisor's start; `run/cache.loaded` is removed at each start (pids
  repeat across reboots); `ctl.sh diag` no longer aborts on a file that
  vanishes or has no save time.
- **Settings vs a long list update: fixed (2026-12-06).** A new block
  answer rebuilds the blocklist under the update lock; `regenerate` used
  `run_locked`, which `die`d after 5 minutes with the new settings saved
  and the backup left. Now it waits `UNBOUND_UPDATE_WAIT` (300) seconds,
  then the apply is undone with "Not applied: a blocklist update is
  running".
- **Stale text: fixed (2026-12-06):** `ctl.sh help` for settings-apply,
  the resolver-label comments in `daemon.sh`, the `HEALTH_ZONE` block
  comment (the network DNS fallback first), and `run_locked`'s busy
  message for the apply lock. The emulator's "held off right after a
  restart" stage now restarts first (settings changes reload).
- **Test gaps left:** the restart path's longer `apply_timeout` while held
  off is untested; the fallback settings test checks the redirect only at
  the end.

### Second review list (2026-12-06), as checked against the code

Fixed, test-first: `dropexec run` closes every inherited descriptor above
3 (3 is how callers hand over a file, so not `close_range(3, ...)` as
suggested) and its own descriptor of PROG unless PROG is a `#!` script;
`custom-set` stages to `run/custom.new.$$`, so a second call cannot swap
the text a first one checked; `valid_forwarder` takes IPv4 parts 0-255
without leading zeros and ports 1-65535; the captive portal app is exempt
for every user (`/data/user/N/PKG`); the WebUI reads status one at a time.

Not changed, with the reason:
- `dropexec run` passes root's environment on: root chose it, it holds
  nothing the user could not see anyway, and `cmd` may need Android's
  variables.
- `dropexec probe .`: nothing asks for the root name.
- Lock order apply then update: every wait has a time limit and nothing
  takes them the other way round; the USR1 window was M6, fixed
  (`_woken`).
- "Rejects one-letter TLS names": it does not (`1.1.1.1#a` passes, tested).
- `eval` in `problem_tick`: `$_pk` only ever holds the module's own words.
- `dynlib-file`, `python-script` in `CUSTOM_LOCKED`: the bundled Unbound is
  built without those modules (`--without-pythonmodule`, no dynlib).
- `ln -f` across file systems: `run/` and `blocklist.conf` are both in
  `/data/adb/unbound`. Busybox `sort` works in memory, not in `TMPDIR`.
- NUL in WebUI input: `ctl.sh` refuses the value, as the finding says.

### Limits accepted on purpose during the review

Not bugs to fix unless the owner asks; listed so they are not rediscovered
as new:
- A VPN as the default network: its DNS servers are used, nothing special.
- A `custom.conf` setting its own `auto-trust-anchor-file`: both Unbounds
  may write it during a check.
- A network whose IPv6 server list keeps changing triggers a check every
  30 s.
- Out-of-range addresses such as `999.1.1.1` can pass the server parser;
  the result is the redirect held off, as before.
- A Wi-Fi name containing ` lp{` could set its own network's servers (no
  gain for an attacker: whoever runs the network already picks them).
- `dumpsys` runs every 30 s while Unbound cannot resolve.

### Ideas suggested earlier, not started

From the session's suggestion lists; none is in the code yet:
- "Show what's blocked" for a few minutes (`log-local-actions`, WebUI list
  with an Allow button).
- Local network names (`*.lan`, `home.arpa`, the network's own domain,
  private reverse zones) sent to the router; can reuse `netdns_read`.
- Rebinding protection: `settings.sh` (`REBIND_PROTECT`) lacks
  `127.0.0.0/8`, `0.0.0.0/8`, `::1/128`, `::/128`; plus a
  `private-domain` exceptions field.
- Opt-in fail-closed mode for DoT users while Unbound is down.
- Hardening: `unwanted-reply-threshold` in `module/conf/unbound.conf`;
  honour CAs disabled in Android settings (`/data/misc/user/0/cacerts-removed`)
  in `ca_bundle`; resource limits for curl and `unbound-anchor` in
  `src/dropexec.c`; build provenance attestations for releases.
- Later: app picker for redirect exemptions, settings/list export and
  import, one-tap suggested lists.
- Blocklist merging already removes duplicates across lists and
  subdomains covered by a blocked parent. Per-list "adds N unique domains"
  was offered and declined.

## How to work here

### Tests

```sh
sh tests/run.sh                    # all shell tests, ~8 min (busybox ash if present)
sh tests/run.sh test_ctl.sh        # one file; test_ctl takes most of the time
node tests/webui/webui.test.cjs    # WebUI (Playwright)
shellcheck -S warning -s dash -x module/ctl.sh module/lib/*.sh module/service.sh \
    module/action.sh module/uninstall.sh module/customize.sh tests/*.sh \
    tests/stubs/getprop tests/stubs/getevent tests/stubs/inotifyd tests/stubs/iptables \
    tests/stubs/iptables-save tests/stubs/settings tests/stubs/dumpsys tests/stubs/cmd \
    tests/stubs/bin/*
shellcheck -S warning -x -P scripts scripts/*.sh tests/emulator/smoke.sh
```

Counts on the branch after the settings reload: blocklist 21, ctl 630,
dropexec 60, install 29, signatures 9, live Unbound 49, and the WebUI test
passes.

- `tests/stubs/` fakes Android tools and the module's binaries
  (`tests/stubs/bin/unbound`, `unbound-control`, `dropexec`, `curl`). They
  are steered by files in `$STUB_STATE` (e.g. `start-fails N`, `max-zones`,
  `start-delay`, `probe`, `dns-servers`, `test-start-fails`); each stub's
  header comment lists its options.
- `module/` reads `UNBOUND_*` environment variables for timings and paths
  (`UNBOUND_POLL`, `UNBOUND_HEALTH`, `UNBOUND_PROBE_TIMEOUT`,
  `UNBOUND_START_TIMEOUT`, ...); the tests use them to run fast.
- `test_ctl.sh` copies `module/` at its start, so editing module files
  while it runs is safe; editing `tests/test_ctl.sh` itself is not.
- The Android emulator smoke test (`tests/emulator/smoke.sh`) runs only in
  CI (`build.yml`, job `emulator`, ~25 min). It runs under
  `set -uo pipefail`: `grep -c` exits 1 on a zero count, so compare counts
  as text, not via the exit status.
- Fix bugs test-first: write the check, watch it fail on the old code for
  the expected reason, then fix.

### CI and releases

- `ci` (push to any branch, PRs from forks, manual) calls `build.yml`:
  versions, test, builds for three ABIs, package, emulator. About 40 min.
- `check-updates` (daily, main only) pins new upstream versions whose
  signatures check out, then builds and publishes. It uses the
  `## Unreleased` notes when there is no section for the new version.
- `release` (tag `v*` or manual) builds, tests and publishes the version in
  `versions.env`; notes come from the CHANGELOG section of that version.
- To release by hand: bump `MODULE_REVISION` in `versions.env`, rename
  `## Unreleased` to `## v<unbound>-r<rev>` in `CHANGELOG.md` (see
  `e701f26`), merge to main, then start `release` on main:
  `gh api -X POST repos/corruptnova/Unbound-DNS-Module/actions/workflows/release.yml/dispatches -f ref=main`.
  In this session's cloud environment pushing a tag was refused by the
  egress proxy (HTTP 403), so the manual run was used.
- In that environment only `gh api` (REST) worked; `gh pr` and GraphQL did
  not.

### The owner's preferences seen so far

- Open a PR, merge or release only when asked. They often merge
  themselves; they asked for r14 to be merged and released in one go.
- Plain, short wording in user-facing text. Changelog entries are one or
  two lines about what changed for the user; the how and why go in the
  commit message.
- Commit messages: a short imperative subject, then prose explaining what
  and why.
- They review designs before building larger features
  (`docs/superpowers/specs/`, then a plan in `docs/superpowers/plans/`).

## Key facts about the code

- `module/ctl.sh` is the command line and the supervisor (`ctl.sh daemon`,
  `daemon_main` in `module/lib/daemon.sh`). Unbound runs in the foreground
  under it, chrooted in `/data/adb/unbound`, as uid 3003, on
  `127.0.0.1@5335`; iptables redirects port 53 to it (`module/lib/redirect.sh`).
- State lives in `/data/adb/unbound/run/`: `bypass` (redirect held off),
  `health.error`, `recheck`, `netdns` ("PID ADDR..." while in the network
  DNS fallback), `reloaded`, `test-unbound.pid`, `test-unbound.log`,
  `blocklist.good` (+`.count`), `blocklist.starting`, `blocklist.held`,
  `blocklist.error`, `start_error`.
- Switching upstream at runtime: `upstream_network` =
  `forward_add +i . ADDRS` + `set_option val-permissive-mode: yes`;
  `upstream_restore` = `forward_remove +i .` (recursive) or
  `forward_add +t . ...` + `insecure_remove .` (DoT), then the DNSSEC
  setting, then flushes. A reload undoes the switch, so the supervisor
  redoes it (`netdns_reloaded`, `netdns_reapply`).
- Settings: `module/lib/settings.sh` (`SETTING_KEYS`); `NETWORK_FALLBACK`
  (default 1) turns both fallbacks off; `NOTIFY` (default 1).
- Blocklists: `module/lib/blocklist.awk` parses any list format to
  `B`/`A` lines; `lists_merge` (`module/lib/lists.sh`) and
  `module/lib/merge.awk` dedupe across lists, drop subdomains of blocked
  names, and apply the allowlist and list exceptions.
- `src/dropexec.c` runs curl and `unbound-anchor` unprivileged and
  provides `probe` (one DNS question, asked again every second).
