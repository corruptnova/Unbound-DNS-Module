# Handoff: state of the work, and what is left

Updated 2026-12-11 for the next agent working on this repository. It covers
the working sessions of 2026-12-02 to 2026-12-11. Read the README for what
the module does and `docs/DEVELOPMENT.md` for how it is built and how it
works; this file is about where things stand.

## Where things stand

- **main** is at `52e6916` (PR #17). `versions.env` names **v1.26.3-r2**
  (`MODULE_REVISION=2`), and `CHANGELOG.md`'s `## v1.26.3-r2` holds its
  notes: the four hardening notes (PR #14), the local-names recheck fix
  (PR #16) and the libevent build (PR #17). There is no `## Unreleased`
  section until the next change.
- The latest published release is **v1.26.3-r1** (2026-12-09), the
  automatic upstream update (Unbound 1.26.2 -> 1.26.3, curl 8.23.0 ->
  8.24.0). Before that: **v1.26.2-r18** (2026-12-08, local network names,
  PR #13) and **r17** (2026-12-07, the Blocked lookups page and its tile).
- r2 is released with the `release` workflow once this handoff's PR is
  merged. If that has not happened, the daily `check-updates` run
  (04:17 UTC) publishes it by itself, because `versions.env` names a
  version with no release.
- **Branches:** every `claude/*` branch on the remote is fully merged.
- No scheduled tasks are left running.

## What was done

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
   review (see "Review findings, fixed" for the rest).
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
14. **M6** (`81b6cf1`): `ctl.sh redirect` waits through a slow health look,
    and the supervisor loses no wake (see "Review findings, fixed").
15. **Settings keep the DNS cache** (`4e39902`, `21b5fb1`; design and plan
    `2026-12-06-keep-cache-on-settings-change*`): a settings change reloads
    Unbound (`apply_reload` in `ctl.sh`) instead of restarting it. It
    restarts only when Unbound is not answering, where it listens or sends
    from changes (`listen_changed`), or a list update holds the update
    lock. Also fixed a released bug: settings saved while Unbound was still
    starting were rolled back.
16. **Cache kept across restarts and reboots** (`802d653` to `7cd18ee`;
    design and plan `2026-12-06-keep-cache-across-restarts*`):
    `module/lib/cachesave.sh` saves `dump_cache` to `run/cache.dump` at
    every stop on purpose and every 30 minutes, and loads it at each start
    through `module/lib/cacheage.awk`, which ages every TTL by the time
    since the save. Setting `CACHE_KEEP` (default on). Forgotten on "Clear
    DNS cache", rebind protection turned on, or the setting off.
17. **README trimmed for users** (`9d9d93f`): building, testing, releases
    and how the module works moved to `docs/DEVELOPMENT.md`. Items 14 to 17
    were PR #6 (`412831a`).
18. **Open findings fixed** (PR #7, `e7b65e8`) and **the second review
    list** (PR #8, `cebabaa`), test-first: see "Review findings, fixed"
    and "Second review list".
19. **Release r16** (`8281e6c`): pushed straight to main and released at
    the owner's word.
20. **Settings page spacing and CI on main** (PR #9, `210fc04`): the
    Settings cards sat in a `<form>` outside `main`'s gap (a WebUI test now
    measures it); `ci.yml` no longer runs on pushes to main.
21. **Blocked lookups page** (design and plan `2026-12-07-blocked-lookups*`):
    setting `LOG_BLOCKED` turns on Unbound's `log-local-actions`; the
    supervisor folds the log into `log/blocked` (`module/lib/blocked.sh`,
    `blocked.awk`); `ctl.sh blocked` and `blocked-clear`; a filter keeps
    those lines out of the log views; WebUI page `blocked.html`. Built
    task by task by subagents with a review after each, then a whole-branch
    review whose fixes were re-reviewed (PR #10, `2ed62d1`).
22. **Blocked tile on the main page** (PR #11, with the r17 version bump):
    Unbound has no counter for answers from local zones, so `ctl.sh status`
    reads the record's first line (`blocked_recording`, `blocked_lookups`,
    `blocked_since`); the tile shows the count while recording, and "Turn on
    recording" otherwise; both open the Blocked lookups page.
23. **Release r17** (`7ee6350`): the version bump came in PR #11; the
    `release` workflow was started on main once the owner merged it.
24. **Local network names** (design and plan `2026-12-07-local-network-names*`):
    setting `LOCAL_NAMES`; `module/lib/localnames.sh` forwards the local
    zones to the network's DNS on Wi-Fi/Ethernet at runtime; state in
    `run/localnames`; `ctl.sh diag` prints a `local names:` line; WebUI
    switch; an emulator stage turns Wi-Fi off and on. PR #13 (`a52d726`).
25. **Release r18** (2026-12-08, by the owner): `MODULE_REVISION` bumped to
    18 (`eb82865`), then published by running `check-updates` by hand,
    which publishes whenever `versions.env` names a version with no release
    yet; its notes came from `## Unreleased`, renamed afterwards
    (`a90063d`). A `release` run started before the bump failed harmlessly
    ("a release with the same tag name already exists: v1.26.2-r17").
26. **v1.26.3-r1** (`09dc25c`, 2026-12-09): the automatic upstream update
    above.
27. **Hardening** (PR #14, `58f35b1`): spoofing defence, turned-off
    certificates left out of the trust store, limits for programs started
    by `dropexec`, release attestation. See "Hardening (PR #14)" below.
28. **r2 prepared** (PR #15, `836a892`): `MODULE_REVISION` 1 -> 2 and
    `## Unreleased` renamed to `## v1.26.3-r2`.
29. **Local names recheck** (PR #16, `5d6052b`): PR #13's second open
    question. `_ln_make` now checks `run/localnames.reload` again after
    each lift that succeeded and puts the zone back (`local_zone ...
    static`) if a reload landed in between. Test hook: `reload-before-lift
    ZONE` in the fake `unbound-control`. PR #13's first question (limit
    forwarding to private server addresses when Wi-Fi hands out a public
    resolver) was answered "stay as designed for now": not changed.
30. **libevent** (PR #17, `52e6916`): Unbound is built with libevent
    2.1.13-stable (`--with-libevent`; the build stops if configure falls
    back to mini-event). With 2 or more threads Unbound no longer warns
    about too many file descriptors or cuts its outgoing ports. The
    signature is checked against `keys/libevent.asc`; `tests/test_build.sh`
    is new. Its CHANGELOG line was moved into `## v1.26.3-r2`, which had
    not been published yet.

## What is left

### Waiting on the owner's decision

- **Repository description and topics** are empty on GitHub. Proposed
  description: "KernelSU, Magisk and APatch module that runs Unbound on
  Android as a private, DNSSEC-validating resolver for every app, with
  blocklists and a WebUI." Topics: kernelsu, magisk, apatch, android, root,
  unbound, dns, dnssec, dns-over-tls, adblock, blocklist, privacy. Set only
  if the owner asks (`gh api -X PATCH repos/OWNER/REPO -f description=...`,
  `gh api -X PUT repos/OWNER/REPO/topics -f 'names[]=...'`).
- **Immutable releases**: whether to turn the setting on (see the end of
  "Hardening (PR #14)").

### After the r2 release

- Check the attestation by hand once:
  `gh attestation verify unbound-dns-v1.26.3-r2.zip --repo corruptnova/Unbound-DNS-Module`.
  The attest and verify steps run for the first time with r2.

### Test gaps

- The restart path's longer `apply_timeout` while DNS is held off is
  untested.
- The fallback settings test checks the redirect only at the end.

### Review findings, fixed

Kept for reference, so they are not reported as new:
- **#4 / M2 (2026-12-05).** A `custom.conf` that sets something for the
  root that the fallback switch replaces (`custom_sets_root` in
  `fallback.sh`) makes `upstream_restore` reload Unbound instead
  (`reload_unbound fresh`); everyone else keeps the instant switch back.
- **M6 (2026-12-05).** `cmd_redirect` waits `look_timeout + 10`; a wake
  during a supervisor pass skips the next sleep (`_woken`); the line says
  "held off" whenever `run/bypass` is there.
- **IPv6 DNS with "Use IPv6 to reach DNS servers" off (2026-12-06).**
  `do-ip6: no` also stopped Unbound listening on `::1`, where ip6tables
  redirects IPv6 DNS. Now, when loopback has `::1`, `runtime.conf` has
  `do-ip6: yes`, plus `outgoing-interface: 0.0.0.0` with the setting off
  (Unbound then sends over IPv4 alone). `outgoing-interface` is in
  `listen_lines`, so the toggle restarts. Checked by the live test on CI
  (its host has `::1`) and the emulator (`/proc/net/udp6`).
- **M5 (2026-12-06).** `unbound.conf`, `runtime.conf` and `control.conf`
  are written to a temp file and renamed into place (`conf_install` in
  `daemon.sh`), owner 0:3003, mode 0640.
- **Saved cache (2026-12-06).** A load cut short by a restart keeps the
  file (`run/unbound.stopped`); rebind protection forgets it again after
  the apply, and saves and `cache_forget` take turns (`cachesave` lock);
  the save time is in the file's first line, not its mtime; leftover
  `cache.dump.tmp.PID` files of dead processes go at the supervisor's
  start; `run/cache.loaded` is removed at each start (pids repeat across
  reboots); `ctl.sh diag` survives a vanished or old-format file.
- **Settings vs a long list update (2026-12-06).** `regenerate` waits
  `UNBOUND_UPDATE_WAIT` (300) seconds for the update lock, then the apply
  is undone ("Not applied: a blocklist update is running"). Before, a
  nested `run_locked` died mid-apply and left the apply lock behind.
- **Stale text (2026-12-06):** `ctl.sh help`, comments in `daemon.sh`, the
  busy message; the emulator's "held off right after a restart" stage
  restarts first.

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
- A Wi-Fi name containing ` lp{` could set its own network's servers (no
  gain for an attacker: whoever runs the network already picks them).
- `dumpsys` runs every 30 s while Unbound cannot resolve, and, with local
  names on (the default), at every maintenance pass (5 min) and twice
  after each change of the phone's addresses.
- Local names leave a VPN alone only when Android lists `VPN` among the
  default network's transports. They are read from the last
  ` nc{[ Transports: ` on its `dumpsys` line, so the search domains a VPN
  app sets cannot pass for them; text Android prints after them inside
  `nc{}` still could. A real internet name still needs the DNSSEC proof.
- Local names do not notice `unblock-lan-zones` in `custom.conf`, a
  forward of a parent zone (such as `in-addr.arpa.`), or an `auth-zone`
  for a local zone: only what `custom_zones` finds (a forward or stub
  zone, `local-zone` or `domain-insecure` named for the zone itself) is
  left alone. On Wi-Fi the module's forwards win for those zones; off it,
  zones unblocked in `custom.conf` answer "does not exist" until the next
  reload (fails closed). How an `auth-zone` and the runtime forward
  interact was not checked.
- Blocked names stay in the live `unbound.log` until it is rotated, also
  after Clear or after switching the recording off (rotation counts and
  filters them out of the copy, `unbound.log.1`).
- Rotation folds, copies and empties `unbound.log` under the `blocked`
  lock, so no other fold or position change comes in between; Unbound
  itself does not take that lock, so lines it writes between the copy and
  the emptying are lost, as before this feature. If the lock stays busy
  for 10 s, the rotation waits for the next check.

### Hardening (PR #14, merged 2026-12-11; ships in r2)

Design `docs/superpowers/specs/2026-12-10-hardening-design.md`, plan
`docs/superpowers/plans/2026-12-10-hardening.md`. Built on
`claude/affectionate-mccarthy-vhps8n` and merged as one PR for all four parts.
1. **Spoofing defence.** `unwanted-reply-threshold: 10000000` in
   `module/conf/unbound.conf`. When Unbound logs "unwanted reply total
   reached threshold", the supervisor deletes the saved cache
   (`run/cache.dump`) and logs "unbound: emptied its cache after a flood of
   unwanted replies, a sign of a spoofing attempt; the saved copy is deleted
   too". It reads `log/unbound.log` from `run/unwanted.pos` (that position
   is what makes it log once). It never reads the rotated `.1`: it scans
   before and after the copy, inside one lock. `run/unwanted.last` is only
   for diag.
2. **Trust store.** `ca_bundle` leaves out the certificates turned off in
   Android's settings (`/data/misc/user/<n>/cacerts-removed`, any user).
   State: `run/ca.stamp` (line 1: what the bundle was built from; line 2:
   the cksum of the bundle built, so a `run/ca.pem` an older release
   rewrote is rebuilt; an old one-line stamp rebuilds once), `run/ca.info`,
   `run/ca.unmatched` (removed files not found in the system store, logged
   once), `run/ca.started` (cksum of the bundle copy the running Unbound
   started with; added in review, so a DNS-over-TLS Unbound is restarted
   after a switch from recursive), and the `trust` lock
   (`run/trust.lock`). Changes are picked up within a maintenance pass; a
   DNS-over-TLS Unbound restarts once and loads the saved cache back, a
   recursive one does not. `ca_tick` takes `apply`, then `update`, without
   waiting, like the other restarts the supervisor starts on its own, and
   restarts only when the install of the copy worked.
3. **Limits.** `src/dropexec.c` sets them for curl, `unbound-anchor` and
   `cmd notification post` (the probe does not go through `do_run`): core 0, CPU soft 120 s / hard 125 s, data 256 MiB, file size
   128 MiB, open files 128; no `RLIMIT_AS` or `RLIMIT_NPROC`. Exit 152
   reads "stopped: used too much CPU time", 153 "stopped: the download
   grew too big".
4. **Provenance.** Both `publish` jobs attest the zip and `update.json`,
   then verify the zip, before `gh release create`.

What the builder confirmed:
- **Warning text:** "unwanted reply total reached threshold" is in Unbound
  1.26.3, `services/outside_network.c`.
- **AOSP format:** the removed copy is `getEncoded()` DER named
  `<subject_hash_old>.<n>` (`TrustedCertificateStore.writeCertificate`).
  PEM is accepted as a fallback.
- **`base64 -d`** ignores line breaks in both BusyBox and toybox.
- **Reload vs restart:** a reload does not make Unbound read
  `tls-cert-bundle` again. Live test on 1.19.2 and the 1.26.3 source: a
  reload rebuilds the outgoing TLS context only when `tls-service-key`
  files change, and fast_reload only when the bundle path changes. Hence
  the restart for DNS-over-TLS (owner decision; spec amended).
- **CPU limit:** with equal soft and hard limits Linux sends SIGKILL (137)
  at the hard limit before SIGXCPU (152), so the hard limit is 5 s above
  the soft one (spec amended). The other limits are soft = hard.
- **`RLIMIT_DATA` on the emulator:** CI ran the emulator with all five
  limits in place (data at 256 MiB) and the bundled static curl, with 0
  FAIL lines: list download, TLS trust stage, trust anchor checked with
  IANA, and the notification posted with `cmd notification post`. The
  limit is kept.
- **Emulator trust stage:** CI passed it on a real Android image: a
  download fails with the certificate's root turned off, the list names the
  certificate, and it works again once turned back on.
- **The action:** `actions/attest-build-provenance` v4.2.2, pinned to
  a full commit hash in both workflows (the owner supplied hash and
  version).
  Its v4 inputs (`subject-path` as a list of paths) could not be checked
  against its source from this session; the first release run shows
  whether the attest and verify steps work.
- **Not verified:** nothing runs the attest and verify steps before a
  release. After the first release with them, run
  `gh attestation verify unbound-dns-vX.zip --repo corruptnova/Unbound-DNS-Module`
  once by hand.
- **Immutable releases (open, for the owner).** GitHub's docs say that
  with the setting on, a published release's assets and tag cannot change,
  and that creating one also generates a release attestation
  (docs.github.com, "Immutable releases"). They recommend creating the
  release as a draft, attaching all assets, then publishing, and say a
  release created as a draft first lets you attach assets before it
  becomes immutable ("Managing releases in a repository"). They do not say
  whether `gh release create TAG files...` does that in one call; the
  `cli/cli` source was not read (out of this session's scope). Open: to
  settle it, turn the setting on for a test release (or a scratch
  repository), run `gh release create test-1 file --target SHA`, and see
  whether it succeeds. If it fails, publish in three steps: `gh release
  create --draft`, `gh release upload`, `gh release edit --draft=false`.
  The setting is not changed.

Review notes left for later. The final whole-branch review triaged each
of these as safe to leave; none changes what a user gets in practice:

- Spoofing scan: its temp file (`run/unwanted.tmp.<pid>`) is not cleaned by
  `cache_leftovers` after a shutdown mid-scan; the new-bytes logic repeats
  `_blocked_fold`'s; it forks a few times per pass even when the log has
  not grown; lines Unbound writes between the rotation's second scan and
  the emptying are neither copied nor scanned (milliseconds).
- Wording and diag: with `CACHE_KEEP=0` the trip line still says "the saved
  copy is deleted too"; a busy start logs "not loaded" even when there is
  no dump; `run/unwanted.last` is not written in one step (a diag line can
  blank for a moment); the `cache_save`/`cache_load` doc comments predate
  the scan.
- Blocked tally: `_blocked_fold` runs before the rotation's lock wait, so
  blocked lines written in that window are not counted.
- Trust store: an Unbound started with no chroot copy removes
  `run/ca.started`, so a later switch to DNS-over-TLS by a reload gives no
  restart (needs a phone with no system CA store); the DER writes of the
  removed copies are not checked on a full /data (the bundle write fails
  first and keeps the old bundle); `cksum < missing file` prints a shell
  error into the supervisor's stderr (/dev/null).
- Limits: the dropexec comment says "256 MiB of data (heap)", though since
  Linux 4.7 `RLIMIT_DATA` also counts private writable mappings;
  `limit()` dies with "setrlimit" without naming which limit.
- Releases: verify runs right after attest, so a lagging attestation API
  would fail that day's release visibly (retried the next day);
  `gh attestation verify` could add `--signer-workflow`; the attest step has
  no `name:`.
- Tests: the list-update pickup test does not pin who rebuilt the bundle;
  the "cache: 7 answers kept" check could match the daemon's first start;
  the live test's skip note still says "reload"; no test for a non-numeric
  `run/unwanted.pos`; tests leave `run/unwanted.*` for later tests;
  `lock_holder` has no cleanup if a test aborts (bounded at 120 s); the
  install-failure test relies on `mv` refusing a directory over a file;
  some "nothing happened" checks follow a fixed sleep (they can only pass
  wrongly, and each is followed by a positive check).
- Flaky tests: two release-gating flakes were fixed in the tests (the
  failed-unforward local-names test now waits for the prove call;
  `lock_holder` takes its lock with plain `mkdir`, never `-p`). One more
  failed once, only under heavy artificial load (3 parallel test_ctl runs
  plus 8 busy loops): "announced, DNSSEC on again: forwarded". Left alone;
  look at its wait first if it shows up on CI.

### Ideas suggested earlier, not started

From the session's suggestion lists; none is in the code yet:
- Rebinding protection: `settings.sh` (`REBIND_PROTECT`) lacks
  `127.0.0.0/8`, `0.0.0.0/8`, `::1/128`, `::/128`; plus a
  `private-domain` exceptions field.
- Opt-in fail-closed mode for DoT users while Unbound is down.
- Later: app picker for redirect exemptions, settings/list export and
  import, one-tap suggested lists.
- Blocklist merging already removes duplicates across lists and
  subdomains covered by a blocked parent. Per-list "adds N unique domains"
  was offered and declined.
- "Show what's blocked" is built as the Blocked lookups page (r17). Its
  Allow button was left out at the owner's word.

## How to work here

### Tests

```sh
sh tests/run.sh                    # all shell tests, ~13 min (busybox ash if present)
sh tests/run.sh test_ctl.sh        # one file; test_ctl takes most of the time
node tests/webui/webui.test.cjs    # WebUI (Playwright)
shellcheck -S warning -s dash -x module/ctl.sh module/lib/*.sh module/service.sh \
    module/action.sh module/uninstall.sh module/customize.sh tests/*.sh \
    tests/stubs/getprop tests/stubs/getevent tests/stubs/inotifyd tests/stubs/iptables \
    tests/stubs/iptables-save tests/stubs/settings tests/stubs/dumpsys tests/stubs/cmd \
    tests/stubs/bin/*
shellcheck -S warning -x -P scripts scripts/*.sh tests/emulator/smoke.sh
```

Counts on CI for main (2026-12-09, v1.26.3-r1): blocklist 21, cacheage 8,
ctl 964, dropexec 82, install 29, signatures 9, live Unbound 70 (fewer
where loopback has no `::1`), and the WebUI test passes.

Counts on the hardening branch (last full runs): blocklist 21, cacheage 8,
ctl 1063, dropexec 88, install 29, signatures 9, live Unbound 69, and the
WebUI test passes. CI on the branch's last commit passed every job,
including the emulator (2026-12-10).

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

- `ci` (push to any branch but main, PRs from forks, manual) calls
  `build.yml`: versions, test, builds for three ABIs, package, emulator.
  About 40 min. A merge commit on main gets no run of its own; a release
  builds and tests main again before publishing.
- `check-updates` (daily, main only) pins new upstream versions whose
  signatures check out, then builds and publishes. It publishes whenever
  `versions.env` names a version that has no release yet, also with no
  upstream change (run by hand after a bump, as for r18). It uses the
  `## Unreleased` notes when there is no section for the new version.
- `release` (tag `v*` or manual) builds, tests and publishes the version in
  `versions.env`; notes come from the CHANGELOG section of that version
  (else `## Unreleased`). It fails at the end if that version is already
  released, so bump first.
- To release by hand: bump `MODULE_REVISION` in `versions.env`, rename
  `## Unreleased` to `## v<unbound>-r<rev>` in `CHANGELOG.md` (see
  `9ce0d9d`), get it onto main (a PR, or a fast-forward when the owner
  says so), then start `release` on main:
  `gh api -X POST repos/corruptnova/Unbound-DNS-Module/actions/workflows/release.yml/dispatches -f ref=main`.
  In this session's cloud environment pushing a tag was refused by the
  egress proxy (HTTP 403), so the manual run was used.
- In that environment only `gh api` (REST) worked; `gh pr` and GraphQL did
  not.

### The owner's preferences seen so far

- Open a PR, merge or release only when asked. They usually merge PRs
  themselves (#6 to #13); they asked for r14 to be merged and released in
  one go, for r16 to be released straight from main, and for r17's bump to
  ride in its PR and be released once they merged it. They bumped and
  released r18 themselves.
- Plain, short wording in user-facing text. Changelog entries are one or
  two lines about what changed for the user; the how and why go in the
  commit message.
- Commit messages: a short imperative subject, then prose explaining what
  and why, ending with only the `Co-Authored-By` line. No session links in
  commits or PR bodies.
- Short replies; one report when something finishes, not a message per
  CI job.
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
  `blocklist.error`, `start_error`; `unbound.listen` (where the running
  Unbound listens and sends from, for `listen_changed`), `unbound.stopped`
  (the pid stopped on purpose), `settings.reloaded`; the saved cache
  `cache.dump` (first line `# unbound VERSION saved EPOCH`) and
  `cache.loaded` (the pid whose start loaded it; only that one saves);
  `blocked.pos` (how far the supervisor has read `log/unbound.log` for the
  blocked-lookups tally, which is `log/blocked`); `localnames` (what is
  forwarded to the network's DNS: servers, zones, announced domains and the
  reason when off) and `localnames.reload`. Hardening adds `unwanted.pos`
  and `unwanted.last` (the spoofing-flood scan of `log/unbound.log`), and
  `ca.stamp`, `ca.info`, `ca.unmatched`, `ca.started` and `trust.lock` (the
  trust store bundle; see "Hardening" above).
- Switching upstream at runtime: `upstream_network` =
  `forward_add +i . ADDRS` + `set_option val-permissive-mode: yes`;
  `upstream_restore` = `forward_remove +i .` (recursive) or
  `forward_add +t . ...` + `insecure_remove .` (DoT), then the DNSSEC
  setting, then flushes. A reload undoes the switch, so the supervisor
  redoes it (`netdns_reloaded`, `netdns_reapply`).
- Settings: `module/lib/settings.sh` (`SETTING_KEYS`); `NETWORK_FALLBACK`
  (default 1) turns both fallbacks off; `NOTIFY` (default 1) and
  `CACHE_KEEP` (default 1) are read only by the supervisor and `ctl.sh`,
  so changing them does not touch Unbound. `LOG_BLOCKED` (default 0) is
  applied with `unbound-control set_option log-local-actions`, no reload.
  `LOCAL_NAMES` (default 1) is applied at runtime by
  `module/lib/localnames.sh` (`forward_add` for the local zones, Unbound's
  own `home.arpa.` and private reverse zones lifted meanwhile), also
  without a reload; see "Local network names" in `docs/DEVELOPMENT.md`.
- Blocklists: `module/lib/blocklist.awk` parses any list format to
  `B`/`A` lines; `lists_merge` (`module/lib/lists.sh`) and
  `module/lib/merge.awk` dedupe across lists, drop subdomains of blocked
  names, and apply the allowlist and list exceptions.
- `src/dropexec.c` runs curl and `unbound-anchor` unprivileged, under fixed
  resource limits, and provides `probe` (one DNS question, asked again
  every second).
