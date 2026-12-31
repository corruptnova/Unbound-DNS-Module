# Handoff: state of the work, and what is left

Updated 2026-12-31 for the next agent working on this repository. It covers
the working sessions of 2026-12-02 to 2026-12-31. Read the README for what
the module does and `docs/DEVELOPMENT.md` for how it is built and how it
works; this file is about where things stand.

## Where things stand

- **v1.26.3-r9** is prepared, not released: PR #59, asked for by the owner on
  2026-12-31, after their test of item 84. It holds items 84 to 89: DNS servers
  at home on Android 17 again; lookups back within seconds after a dead spot;
  networks that swallow DNS noticed within some two minutes; and Recursive on
  networks without working IPv6. The version bump is left out of the PR on
  purpose: once `versions.env` on `main` names a version without a release, the
  daily job publishes it, so merging would release r9 without the owner's word.
  When they give it, see "To release by hand" below.
- **main** (`8822392`) is **v1.26.3-r8**, PR #57 (Dependabot, this file) and
  PR #58 (Dependabot's first, new versions of the pinned Actions).
  r8, released 2026-12-30, was the urgent release for item 81, asked for by the
  owner, as r7 crashes Android 17 whenever an app is removed. It also holds
  items 72 to 75 (PR #55) and 76 to 80 (PR #56). Nobody has said yet how it runs
  on a phone; the owner was still on an earlier build that day.
- **Item 84 on the owner's phone** (2026-12-31, a test zip of the branch:
  `afb4fcb`, with 84 alone, or `40adf6c`, with all of it; Pixel 10 with Android
  17), with the hotspot on: Diagnostics says "may reach every device on" its
  interface, a PC there that asks 8.8.8.8 over TCP for a blocked name gets
  NXDOMAIN, and removing an app, which crashed Android with r7, does no harm.
  Nothing in the module's log, which they sent, points to a crash since; r7's
  show in it (the permission asked for again and again). They use servers of
  their own, not Recursive. Not tried on a phone yet: a DNS server at home.
- **r7 is pulled** (2026-12-30): the owner made it a pre-release with a
  warning on top, so "latest" was r6 until r8 came out. While `main` named r7
  in `versions.env`, its release had to stay: the daily job publishes the
  version named there if it has no release. That holds for r8 now, and r7 may
  be deleted.
- **The release pages** (2026-12-30): r7 has no zip any more, its
  `update.json` is r6's, and its warning links to r8. r6's zip was off its
  page for a while and is back: the original, from the `module` artifact of
  its release run (51264702982, kept until 2027-03-23), so its attestation
  still verifies. An agent's session cannot edit releases (403), only start
  the workflow.
- **Seen in the emulators** (r8's release run): with the fix, Android 17 lives
  through an app being removed, twice, and r7's block is gone after the hot
  install. With r7's block put back, the next removal brings the owner's
  trace: a NullPointerException in `BpfNetMaps.forEachUidPermission`.
- **On the owner's phone:** a test build of items 72 to 75 since 2026-12-27;
  the sign-in page works with it (item 74). They were sent one of items 76 to
  80 the same day; not heard about.
- **PR #53 on the owner's phone** (item 70): on a real network that blocks by
  name, the name was hidden and Unbound resolved again within 8 seconds, and
  it was sent again once they were on another network. Not seen there: the
  warning.
- **PR #52 on the owner's phone:**
  - The tabs: they used it as a test build first, "The design of the UI looks
    good". Not heard about: Back in the root manager, the keyboard, and the
    bar next to the gesture bar.
  - The hotspot, on their Pixel 10: a PC that asks 8.8.8.8 or
    2001:4860:4860::8888 for a blocked name gets NXDOMAIN; with r6 it got the
    real addresses. Not heard about: a device with Private DNS, the hotspot
    off and on again, a VPN on the phone.
- **Tried on the owner's phone** (2026-12-23, PR #51's build, Pixel 10 with
  FinaSU): "It all works". They had been asked to try a hot install over
  their version, Chrome and Firefox with item 60, apps without blocking on
  T-Mobile with FinaSU's names and icons (61), a backup and a restore (62),
  and a Wi-Fi login page if they came across one (63). Whether they met one
  was not said, nor whether any router there gives an `fe80::` DNS server
  (65).
- **Wake-ups (item 52):** the owner added the new rule by hand before r5
  to measure the radio wake-ups; with r5 the module makes it. Before the
  fix, BetterBatteryStats put Unbound at about 23% of the phone's radio
  wake-ups, and batterystats counted 267 Wi-Fi wake-ups for Unbound in a
  day. With the rule (2026-12-17): one radio wake-up in a couple of hours.
- **Hot install** works on the owner's phone with r4 (2026-12-16): the
  update went in without a reboot and the supervisor is idle (item 50).
- The latest published release is **v1.26.3-r8** (2026-12-30, the
  `release` workflow, run 52727009211; checked afterwards: the zip holds
  `module/` as on `main`, and the attestations of the zip and `update.json`
  verify). Before that: **v1.26.3-r7** (2026-12-26, run 51924326776; pulled),
  **v1.26.3-r6** (2026-12-23, run 51264702982),
  **v1.26.3-r5**
  (2026-12-17, run 50048414080: the wake-ups from closed DNS-over-TLS
  connections, item 52), **v1.26.3-r4**
  (2026-12-15, run 49640010271: the supervisor after a hot install, item
  50, fail closed, hot install itself, settings under a lock, the
  localhost ranges in rebind protection, local names off after a reload,
  and the Action button race), **v1.26.3-r3** (2026-12-12:
  Hide server name, the Network card, the review fixes of PRs #21 to #23),
  **v1.26.3-r2** (2026-12-11: hardening, the local-names recheck,
  libevent) and **v1.26.3-r1** (2026-12-09, the automatic upstream update:
  Unbound 1.26.2 -> 1.26.3, curl 8.23.0 -> 8.24.0).
- **Branches:** the remote has `main` and
  `claude/unbound-dns-kernelsu-module-0d5kfl`, the working branch; the merged
  ones are deleted.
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
    question. `_localnames_make` now checks `run/localnames.reload` again after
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
31. **Release r2** (2026-12-11, `release` workflow on main after PR #18,
    the handoff update `540b3e3`).
32. **Tests on any `sh`** (PR #19, `f4706d7`): the fake update-lock holder
    in `test_ctl.sh` ends with `; :`, so bash and newer dash, which exec the
    last command of `sh -c`, keep it a shell named `ctl.sh`.
33. **Emulator waits for Wi-Fi** (PR #20, `fec7ce9`): the local names
    stage turns Wi-Fi on and waits up to 60 s. It is skipped only when
    Android itself says the default network is not Wi-Fi (tightened in
    PR #23); Android on Wi-Fi with the module saying otherwise fails.
    Since 2026-12-31 it turns Wi-Fi off and on before it gives up, and if it
    does, the later checks with a DNS server at home are skipped too: on an
    Android 14 whose Wi-Fi Android found no internet on (2 of some 100 stored
    runs), they failed for want of that server.
34. **Hide server name** (PR #21, `bb2f648`): setting `HIDE_SNI` (default
    0) writes `tls-use-sni: no` for an encrypted resolver; the certificate
    is still checked. `health_why` in `daemon.sh` says the network may block
    encrypted DNS and suggests this or Recursive.
35. **Network card** (PR #22, `89cb1e6`; design
    `2026-12-12-network-card-design.md`): `ctl.sh network` and `netcheck`
    (`module/lib/netcheck.sh`), a collapsed card on the main page. The
    supervisor starts a check (`netcheck_start`) when an encrypted resolver
    cannot resolve. Tests: `tests/test_netcheck.sh`.
36. **Review fixes** (PR #23, `352b347`), from a review of PRs #14 to #20:
    an Unbound started with no CA copy counts as stale for DNS-over-TLS,
    and options.conf is written again before that restart; the rotation
    keeps and scans the tail of the log written after its last scan; scan
    temp files are cleaned at start; releases verify `update.json`'s
    attestation too.
37. **Release r3** (PR #24, `7c137f2`; published 2026-12-12 by `release`).
38. **CI** (PR #26, `78c1181`): see "CI and releases" below.
39. **Hot install** (PR #27, `c27cf14`; design and plan
    `2026-12-12-hot-install*`): on KernelSU, KernelSU-Next and FinaSU
    (`KSU_HAS_HOT_INSTALL`), `customize.sh` asks for a hot install and
    `hotinstall.sh` runs `ctl.sh takeover`: it stops the old supervisor
    (`kill -9` after 60 s), cleans up with `all_down`, and starts this
    version's. Magisk and APatch still need a reboot. The emulator cannot
    run it; the owner confirmed it works on a Pixel 10 with FinaSU
    (2026-12-13).
40. **WebUI test wait** (PR #25, `9b44cf9`): the test waits for the Network
    card to save its open state before reloading (it failed five CI runs).
41. **Review fixes 2** (PR #28, `d997fdd`), from a review of PRs #19 to
    #27: with no CA bundle the network check still sends the name but
    checks no certificate (`ca=0`, `"certs":false`, said in its text)
    instead of blaming the network; its handshakes offer no ALPN; blocked
    lookups logged during a rotation are counted once (a second fold, then
    the tail past it; `_blocked_count` split out of `_blocked_fold`).
42. **Clock note** (PR #29, `f7f9643`): every check reads the time from
    https://1.1.1.1/, whatever the resolver. The owner chose to keep it and
    say so: the card now does, under the check's title.
43. **Settings under a lock, and failure context** (PR #32, `39d151a`):
    `setting_set` takes the `settings` lock (10 s, then writes anyway, as
    before), so two writers at once no longer lose one's change. The first
    five failures of a test run print `fail_context` (in `test_ctl.sh`: the
    module log's tail and the last stub calls). The takeover test counts a
    zombie as gone (a container's PID 1 can reap a second late).
44. **Rebind protection: localhost too** (PR #31, `23fde53`):
    `127.0.0.0/8`, `0.0.0.0/8`, `::1/128` and `::/128` joined the private
    address list, so a public name can no longer point at the phone itself.
    Checked with Unbound 1.19.2: Unbound's own answers (blocked names'
    0.0.0.0, `localhost`) are not affected; the live test pins it.
45. **Fail closed** (PR #33, `0cdfabe`; design and plan
    `2026-12-13-fail-closed*`, built task by task with a review after each,
    then a whole-branch review and one round of fixes): with
    `NETWORK_FALLBACK=0` the supervisor keeps the redirect while Unbound is
    not running and applies it at its start; `UNBOUND_DNS6` rejects IPv6
    DNS where IPv6 NAT is missing (exempt uids and NAT64 discovery pass); a
    hot install's takeover keeps the redirect (`run/takeover`, only when
    falling back is off). Status, notification, Action button and WebUI say
    DNS is blocked; `ctl status` carries `network_fallback`, so nothing
    guesses. Stop, disabling the module and `REDIRECT=0` remove every rule,
    also during a start in progress. A switch change no longer reloads
    Unbound. A chain already in place is rebuilt without an empty moment:
    the new rules are appended and the old ones deleted from the last one
    up (`-S`, `-D CHAIN N`), flushed only if it cannot be listed. The
    emulator stage keeps Unbound down with a broken config and checks that
    a real public name fails, not leaks. See "Fail closed" in
    `docs/DEVELOPMENT.md`.
46. **Locks taken one at a time** (in PR #33, by another session):
    `lock` (`common.sh`) broke a lock whose pid file was not written yet,
    and two waiters could both break a dead holder's lock, each removing
    the other's new one; both then ran. Found by CI (PR #32's settings lock check lost `REDIRECT=0`);
    ten writers at once lost a change in 11 of 30 runs. A lock is now
    broken only when its pid names no live `ctl.sh` or it has had no pid
    for 10 s, by one waiter at a time (`NAME.lock.break`), which looks
    again first. CI still let two in, never here: `ubuntu-latest` is now
    Ubuntu 26.04, whose uutils `mkdir` (before 0.11) says it made a folder
    another made at the same moment. Whoever writes the pid file holds the
    lock, so it and `.break` are made with noclobber (`set -C`, O_EXCL);
    the stress check also runs with a `mkdir` that does what uutils does.
47. **Local names off after a reload** (PR #34): the CI
    failure "local names: a reload before a lift: off first" (run
    48826543838). Clear DNS cache marks local names for a full redo before
    its reload and again once Unbound answers, and a supervisor pass in
    between makes every zone on the reloaded Unbound. Turned off before the
    pass that takes the second mark, local names found nothing to undo (a
    forced redo took the reloaded Unbound to forward nothing), so every
    zone stayed forwarded to the router and lifted. A forced redo now starts
    from the zones in `run/localnames` and makes them all again; undoing one
    that is not there costs nothing. The new check holds the supervisor
    (SIGSTOP) while the mark and the switch land, so it fails every time
    without the fix. Its branch's emulator job then showed a gap in the
    smoke test: the emulator, out of memory just after boot, gave an empty
    CPU ABI, which the test took for arm and installed arm binaries on
    x86_64. `dev_prop` now reads it again until it answers, and an ABI it
    does not know stops the test.
48. **Fail-closed test gaps** (left from its reviews): `test_ctl.sh` checks
    that the "kept" line is logged once over several passes, a second
    outage after the supervisor's own recovery (kept again, never removed,
    logged again once), and the IPv6 reject while Unbound is down (kept,
    put back, removed by Stop, there from the start while Unbound cannot
    start). The stale-hold check now has a hold to clear: the network's DNS
    fails too (`probe-network none`), else a look switched to it first. The
    WebUI test makes the module write `run/redirect.v6` (`ip6tables.nonat`
    from a fresh start); the emulator stage counts the "kept" line by the
    emulator's clock in `module.log.1` and `module.log`, and checks it is
    logged once. Each new check was seen to fail with the behaviour broken.
49. **Minor items** (PR #37): the emulator's Action
    button check failed once (run 48024669141, before its output was kept):
    the action printed iptables' "Couldn't find target `UNBOUND_DNS'" and
    no "redirect: off", yet the rules were gone a second later. A
    supervisor pass that read REDIRECT before the change was putting the
    rules back, so `cmd_redirect` took a moment's state for the answer. It
    now writes `run/redirect.asked` before waking the supervisor and, while
    Unbound runs, answers only after a pass that began after it (the pass
    renames it `redirect.seen` as it begins and removes that once the
    redirect is done). Not while Unbound is down or starting
    (`run/blocklist.starting`): a start can take 90 s, its wait already
    removes the redirect when it is turned off (the "way out" check caught
    a first version that waited through it), and the pass reads the setting
    after the start. Local names no longer say
    "off (mobile data)" for every network that is not Wi-Fi, Ethernet or a
    VPN: CELLULAR is mobile data, another type is named ("not Wi-Fi or
    Ethernet: BLUETOOTH"), and a default network whose line was not read
    says Android did not list its type.

50. **Supervisor at 100% CPU after a hot install** (reported on a Pixel 10,
    Android 17, KernelSU): the supervisor that took over ran one core at
    100% for a day, logged nothing after "redirect: on", and SIGTERM did
    not stop it. It ran under Android's mksh, not busybox: `hotinstall.sh`
    runs `ctl.sh takeover` under busybox with `UNBOUND_IN_BB=1` exported,
    `cmd_start`'s `nohup sh` runs `sh` from `PATH` (`/system/bin/sh`), and
    `ctl.sh` took the inherited variable for "already under busybox". In
    mksh an unquoted `|` in a pattern is an alternative, so in
    `netdns_read` `${x%%|*}` gave "" and `${x#*|}` gave its input back, and
    the loop never ended; its TERM trap only set `_stop`, which the loop
    never looked at. The emulator's hot-install stage (run as KernelSU runs
    it) showed it: the supervisor's caught signals were bionic's (a
    dynamically linked program), the boot one's busybox's. `ctl.sh` now
    looks at `/proc/$$/exe` (`-ef` the busybox) and `UNBOUND_IN_BB` only
    holds the pid that switched, against a loop; `UNBOUND_BUSYBOX` names
    the busybox in tests.
    Found on the way, with busybox 1.38's ash (the managers may ship it
    one day): it sets a "got a signal" flag whenever a signal with a trap
    arrives and, in a script, never clears it, so `read` then returns EINTR
    at once and goes round for ever; every child's exit fired the
    supervisor's `trap ':' CHLD`. So the supervisor now keeps no signal
    handlers while it runs. A wake is a `run/wake` file plus its sleep
    killed (`wake_daemon`; the sleep's pid in `run/daemon.sleep`, killed
    only if it is the supervisor's child); SIGUSR1 is ignored. Unbound is
    started by a keeper subshell that waits for it and wakes the supervisor
    when it ends (SIGCHLD before). SIGTERM and SIGINT exec `ctl.sh
    daemon-exit`, a fresh shell in the same process that lets go of the
    locks and the sleep the cut-short pass held and runs the cleanup
    (`daemon_exit`). The traps are set before the pid file is written, and
    the cleanup ignores SIGTERM. `stop_daemon` writes `run/stop` and wakes
    it, then sends SIGTERM after 3 s (a long step, or a supervisor of a
    version before this one); one that came during the cleanup started it
    over (a slow stop saved the cache twice). A trap runs only between
    commands (or in `wait`/`read`), so nothing a cut-short pass ran in the
    foreground goes on beside the cleanup. `_stop` became `stopping` (the
    stop file). `wait -n` was tried and dropped: busybox 1.38's returns
    only for a job that exited with 0, so a killed sleep or a crashed
    Unbound left it waiting.
    `test_ctl.sh` runs a supervisor as on the phone: `sh` is mksh (CI
    installs it), the busybox found through `UNBOUND_BUSYBOX`, 30 s between
    passes. It checks that the supervisor is run by the busybox at boot and
    after a takeover that follows a `kill -9`, a wake, SIGUSR1, Unbound's
    end, SIGTERM, a lock the killed one held, and local names after a
    switch to mobile data. Before the `ctl.sh` fix the one after the
    takeover ran under mksh and spun; with busybox 1.38, the code before
    the signal change fails 17 of the 27 checks. The emulator's
    hot-install stage checks one supervisor, its CPU, its passes, local
    names following Wi-Fi, and SIGTERM.

51. **Two test gaps closed** (left from the reviews of 2026-12-06): a
    settings change that restarts Unbound (`UPSTREAM_IPV6`) while DNS is
    held off and the checks are slow now runs in `test_ctl.sh`; its wait
    needs the three probes `apply_timeout` adds (it takes longer than
    `UNBOUND_APPLY_TIMEOUT`, and fails without them). The fallback's
    settings test now checks the redirect all along (`calls.log`: the jump
    never deleted; the log: never held off or removed), not only at the
    end; a supervisor that dropped it on a settings reload passed the old
    checks and fails this one.

52. **Wake-ups from closed DNS-over-TLS connections** (PR #41, in r5;
    reported with BetterBatteryStats: Unbound 23% of the phone's radio
    wake-ups; Custom servers, encrypted, 9.9.9.11 and 1.1.1.1).
    `dumpsys connmetrics` listed the wake-up packets: from port 853, mostly
    `uid: -1` (no socket any more), again and again to the same closed port
    at growing intervals, the server sending again. The DoT block
    (`UNBOUND_DOT`) let through only the exempt uids, and the kernel's last
    ACK or reset of a closed connection has no socket, so no uid: it was
    rejected (the chain's REJECT counter: about 2000 packets of 42 bytes on
    average, bare ACKs and resets, not apps opening connections), so the
    server never heard it. Both DoT chains and the IPv6 DNS reject
    (`UNBOUND_DNS6`, its TCP port 53) now let packets without a socket
    through after the exempt uids (`-m owner ! --socket-exists`); an app's
    own connection always has its socket. Tried first, and wrong:
    `tcp-reuse-timeout: 2000` and 1 thread doubled the wake-ups (more
    connections closed), and prefetch and serve-expired counted nothing.
    `test_ctl.sh` checks the rule's place in all three chains; the emulator
    checks that Android's iptables holds it in the IPv4 DoT chain and the
    IPv6 DNS reject (its kernel has no IPv6 NAT, so the module makes no IPv6
    DoT chain there). The most frequent wake-ups in that list were KDE
    Connect's (port 1716, every 30 s or so), not ours.
53. **Faster CI** (PR #41, with item 52; about 40 min before). The emulator
    test no longer waits for the tests: `package` needs only `versions` and
    `build`, and a release still waits for every job (its publish needs the
    whole `build.yml`). The tests run as two jobs at once (`test (1)`,
    `test (2)`): part 1 runs `PART1`'s files with shellcheck and the WebUI
    test, part 2 every other test file, so a new one is never left out
    (`run.sh FILE...` and `run.sh --except FILE...`). For that `test_ctl.sh`
    (35 sections, ~20 min) is now eight files in the old order:
    `test_ctl.sh` (set-up, lists, status, upstreams, the supervisor's start
    and health check), `test_ctl_fallback.sh`, `_localnames`, `_daemon`,
    `_settings`, `_cache`, `_lifecycle` and `_truststore`. The code moved
    unchanged; 21 helpers that more than one file uses went to `ctl_lib.sh`,
    with the old header. Four sections in the later files need what the
    lists section leaves (run alone, 20 of their checks failed);
    `ctl_fixture` gives every file after `test_ctl.sh` the module set up and
    one blocklist loaded. The trust anchor section needs the supervisor the
    settings section leaves running, so they share a file. A supervisor a
    file leaves running is stopped when it ends. Checked before the push:
    with both parts running at once (553 s and 695 s here), every section's
    check count matches the old file's (1264 in all, none failing), and with
    a fixture that loads no blocklist the same 20 checks fail. CI (run
    50042680349): 18 min; test (1) 13 min, test (2) 12 min, the emulator 15
    min from 3½ min in; the same counts.
54. **Review notes cleared** (the list "left for later" in the Hardening
    part, 2026-12-17). Tests that could pass wrongly: the trust store's
    "cache: 7 answers kept" mark now starts after the first start; a list
    update's own download is checked to use the rebuilt bundle (the fake
    curl keeps the `--cacert` it got); a damaged `run/unwanted.pos` is
    scanned from the start; the spoofing tests remove `run/unwanted.*` when
    done; a lock holder a file leaves is let go at its end; and 33 checks
    that something never happens now wait for a whole supervisor pass after
    their fixed sleep (`passes` in `ctl_lib.sh`, the handshake
    `ctl.sh redirect` uses), so a slow machine cannot pass them unchecked.
    Left as they are: the checks that something does not happen yet (a time
    bound), and those that wait on a `ctl.sh` command, not the supervisor.
    Module: the spoofing line names the saved copy only when there was one
    (`cache_forget` sets `$_cf_had`); a start whose scan cannot have its
    lock says "not loaded" only when there is a saved cache;
    `run/unwanted.last` is replaced in one step; `2>/dev/null` comes before
    `< FILE` in 12 places, as a missing file's error is the shell's own
    (busybox, dash and mksh all print it otherwise; the supervisor did, for
    `/proc/PID/stat` of a process just ended), and `test_ctl.sh` checks the
    first supervisor's stderr for it; `dropexec` names the limit it could
    not set (`setrlimit RLIMIT_CPU`), tested with `setpriv` dropping
    `CAP_SYS_RESOURCE`. Releases: both publish jobs verify with
    `--signer-workflow` (checked by hand against r5: its own workflow
    passes, the other fails; first used by the next release). `run.sh -j N`
    runs N files at once. The install-failure test's `mv` refusing a folder
    over a file is POSIX, now said in its comment.
55. **Built binaries reused in CI** (PR #44, with item 54). Each build job
    keys its `out/<abi>` on `scripts/build-inputs.sh` (the sha256 of
    `versions.env` without `MODULE_REVISION` and comments,
    `scripts/build.sh`, `scripts/lib.sh`, `src/dropexec.c`, `keys/*.asc`)
    and the runner image (`$ImageOS`), and restores it from the Actions
    cache instead of building when the key matches; it saves what it built.
    Releases (`release.yml`, `check-updates.yml`) pass `fresh: true`:
    nothing is restored, every binary is built from source. A job that
    reuses takes seconds instead of about 2¼ min; ccache was weighed and
    left out (about 1 min, the configure scripts stay). `test_build.sh`
    checks what changes the key and that releases build afresh. On CI (PR
    #44): run 50121682197 found nothing, built and saved (18 min); run
    50125504035, started by hand on the same commit, restored all three in 7
    to 17 s, the emulator began 47 s in, and the run took 16 min, the
    emulator (15 min) alone setting the pace.
56. **Standalone mode again** (found in a review of PRs #34 to #44):
    since item 50, `ctl.sh` stayed put when the busybox already ran it,
    also without its standalone mode, in which busybox's own `awk`, `sed`
    and the rest replace Android's from `PATH`. The phone's own ways in
    were not affected (the WebUI and `nohup sh` run Android's `sh`, and
    the managers set `ASH_STANDALONE=1` for module scripts), but the
    emulator test's `ctl` helper and a `busybox sh ctl.sh ...` by hand
    were. It now switches unless both hold: the busybox runs it and
    `ASH_STANDALONE=1`. `test_ctl_daemon.sh` starts a supervisor with the
    busybox and without the variable and checks that it switched (the
    variable in `/proc/PID/environ`); it fails without the change.
57. **IPv6 DoT block without IPv6 NAT, and emptied chains** (picked by the
    owner from a list of ideas, 2026-12-21). Where the kernel had no IPv6
    NAT, `_v6_none` deleted every IPv6 chain, the DoT block too, and never
    built it again, so apps could reach port 853 over IPv6 past Unbound
    (the emulator, and item 52, showed it). The block is a filter-table
    rule: it is now built there too, and put back like the others. And the
    check for rules another app removed looked only at our jumps: a chain
    emptied with its jump left in place (`iptables -F UNBOUND_DNS`) let
    everything through until the next restart. `_in_place` also wants a
    rule in the chain, from the same `iptables-save` read (no extra process
    on a pass; with no `iptables-save`, `-S CHAIN`); the repair refills
    such a chain without an empty moment. `test_ctl_lifecycle.sh` empties
    each of our chains (with and without `iptables-save`) and
    `test_ctl_daemon.sh` checks the IPv6 DoT block without IPv6 NAT (built,
    put back, kept across a switch change, removed by Stop); each new check
    fails without the change. The emulator now requires the IPv6 DoT block.
58. **The Wi-Fi login app exempt after a reboot** (from the same list; in
    PR #46 with item 57). Its uid was read from `/data/data/PKG` and
    `/data/user/N/PKG`, once, when the redirect was set up. At boot the
    supervisor starts before the first unlock, while those names are
    encrypted (file-based encryption), so on a phone with a screen lock the
    app was likely not exempt until the redirect was next rebuilt (with
    fail closed, maybe days): a Wi-Fi login page could not load. The uid is
    now read first from `/data/user_de/N/PKG` (device-encrypted, there from
    boot), and a maintenance pass rebuilds the rules when the exempt uids
    change (a user added or removed, the app installed later), against
    `run/exempt.uids`; the rebuild is `redirect_apply` over the rules in
    place (no empty moment), logged once. An app update keeps its uid.
    `test_ctl_lifecycle.sh` starts a supervisor with only the
    device-encrypted folder, adds and removes a user's copy, and checks
    every chain, no empty moment and no second rebuild.
59. **Fail-closed wording in the WebUI** (from the same list; in PR #46).
    With falling back off: while Unbound starts, the status card says
    "Starting" (amber; lookups fail until it answers), not "Protecting all
    DNS": `ctl status` has `"starting"` (Unbound runs, `run/blocklist.starting`
    is there). A notice says why the IPv6 tile reads "Blocked". The Network
    card's folded line says "DNS blocked: Unbound is not running" or "...
    is starting" (`netcheck.sh`). With falling back on, every text is as
    before. The WebUI test runs a real slow start (`start-delay`) with
    falling back off; each new check failed on the old code.
60. **Stop apps using their own encrypted DNS** (item 5 of the idea list;
    design and plan `2026-12-22-doh-block*`; the owner chose names only, on
    by default). `BLOCK_DOH=1`: `options.conf` gets an `always_nxdomain`
    zone for each name in `conf/doh.list` (about 50 DNS-only names of
    DNS-over-HTTPS servers, every provider Chrome has built in, as in
    `net/dns/public/doh_provider_entry.cc` on 2026-12-22, and Firefox's
    `use-application-dns.net`), minus
    what the allowlist covers, a `transparent` zone for an allowed name
    under a listed one; an allowlist change rewrites `options.conf` first.
    Chrome in automatic mode then uses the phone's DNS; Chrome set to a
    custom provider stops loading pages (the switch's text says so). Left
    out of the list: `one.one.one.one` (the 1.1.1.1 site and its check
    page), `cloudflare-gateway.com` and `doh.umbrella.com` (companies use
    them without a fallback). `options.conf` is written through a temporary
    file of the writer's own (`.tmp.PID`): an allowlist edit and a settings
    change may write it at once. Tests: `test_ctl_settings.sh` (default, allowlist, diag,
    reset), the live Unbound (no such domain with 0.0.0.0 answers, a name a
    list blocks too), the WebUI switch, and the emulator (`dns.google` and
    `cloudflare-dns.com` do not exist, `www.cloudflare.com` does).
61. **Apps without blocking** (item 6 of the idea list; design and plan
    `2026-12-22-apps-without-blocking*`; the owner chose "skip only the
    blocking" over leaving Unbound altogether, which would send an app's
    lookups to the network unencrypted). First built with
    the firewall's `owner` match and a second Unbound port; the review found
    that this match never sees an app's lookup, as netd opens the socket as
    root (`DnsResolver/res_send.cpp`, `resolv_private.h`; `xt_owner` looks
    at `f_cred`). Now by routing rules, which go by the socket's owner; see
    "Apps without blocking" in `docs/DEVELOPMENT.md`. Kernel 4.17 or later.
    Tests: `test_apps_kernel.sh` (real kernel, sockets handed over as netd
    does; with IPv6 and on 6.8 and 4.15 by hand in a virtual machine),
    `test_ctl_apps.sh`, the live Unbound, the WebUI page with and without
    the manager's app names, and the emulator (Play services' uid, chosen
    and taken back). Not checked: whether FinaSU gives the page names and
    icons (no public source found); package names show otherwise. The same
    finding means the uid exemption of the Wi-Fi login app (item 58, and
    older) never matches its ordinary lookups either (0 packets on the
    emulator); see item 63.
62. **Backup and restore** (item 7 of the idea list; design and plan
    `2026-12-22-backup-restore*`). See "Backup and restore" in
    `docs/DEVELOPMENT.md`. Manual only, by the owner's choice: nothing is
    saved at removal. Tests: `test_ctl_backup.sh` (round trip, each kind of
    line left out, refused files, a swapped file, rollback, a running list
    update, nearly full storage on a small tmpfs), the WebUI card, and the
    emulator (saved, readable through shared storage, restored).
63. **Wi-Fi login pages** (design `2026-12-22-wifi-login-design.md`). The
    login app's lookups now go to the DNS server of the network it signs in
    to; see "Wi-Fi login pages" in `docs/DEVELOPMENT.md`. Before, with mobile
    data on, a page only the Wi-Fi's server knows never loaded, as Unbound
    works over mobile data and the fallback does not start. The owner chose
    to leave Android's network check (uid 1073) on Unbound; the catch: without
    mobile data and with falling back off, the sign-in prompt may not appear
    unless the check's answer is in Unbound's cache (kept a day past its
    time). Tests: `test_login_kernel.sh` (also on 6.8 with the older iptables
    by hand, in a virtual machine; each rule broken in turn fails it),
    `test_ctl_login.sh`, and the emulator (the login app's uid resolves a
    blocked name, and any name while Unbound is down with falling back off).
    A real login page works on the owner's Pixel 10 (item 74), but it did
    before the module had any of this, too. Left out: (a) IPv6 DNS servers. A
    Wi-Fi that gives those too may have the login app ask them first, and
    Unbound answers (fixed since: item 72). (b) Android 16 may open the page in the default browser
    (a custom tab; Google's flag `captive_portal_custom_tabs`, or the Wi-Fi's
    own wish): the lookups are the browser's then and go to Unbound. "Use
    classic view" in the tab's menu goes back to the login app. The
    diagnostics show the flag (kept in the login app since: item 74).
64. **Review of items 61 and 63** (PR #50; a fresh reviewer, on real kernels;
    nothing critical). Fixed, each with a test that failed before: (a) an
    app's routing rule could outlive the redirect (a repair that failed, then
    the redirect turned off; `approute` failing or gone), which leaves that app
    without any DNS: see "A rule without the redirect" in
    `docs/DEVELOPMENT.md`; (b) with the IPv6 jump removed by something else,
    chosen apps waited up to 5 minutes for it; (c) with IPv6 off by sysctl,
    the page said a choice was not in use yet, and the log got a line per
    maintenance pass; (d) with the storage full, `app-add` emptied the list
    and said yes, as did `allow-add` and `block-add`, r5's too (`line_edit`); (e) `approute check` could say no when two ran at once;
    (f) the login rule leaves out what has the mark bit, and its address is
    now 203.0.113.53, as VPN apps with made-up addresses use 198.18.0.0/15;
    (g) `: > FILE` ends an ash or dash that cannot open FILE, the supervisor
    included: `true > FILE` everywhere, and a test looks for new ones. Said
    in the documents now: other apps get the login app's answers from
    Android's cache. Not changed: `approute list` during a change may show a
    rule twice or not at all, as the kernel does not say when that happened.
65. **DNS servers with a link-local IPv6 address** (PR #51; found in item
    64's review, there since the redirect has done IPv6). Lookups to
    `fe80::1%wlan0` went out to the router, addressed to `::1` and
    unencrypted, and timed out. See the section of that name in
    `docs/DEVELOPMENT.md` for the cause, the fix, and what was tried and
    dropped. Tests: `test_apps_kernel.sh` (needs IPv6, so CI, or a virtual
    machine: passed on Linux 6.8, 5.4 and, but for the apps without blocking,
    which it cannot do, 4.15), also from the Wi-Fi's side and on the wire;
    `test_ctl_lifecycle.sh`; the emulator has no IPv6 NAT, so there only the
    route and the rule. **Not tried on a phone with such a router yet.** An
    idea from it, not built: refusing the login app all IPv6 DNS, not only
    link-local, would have Android ask the Wi-Fi's IPv4 server where it gives
    both (item 63, (a)).
    The PR's first emulator run failed for another reason: that boot had no
    mobile data (`eth0` never up), so with Wi-Fi off there was no network and
    "ordinary lookups still resolve with Wi-Fi off" could not pass. The 15
    runs before it all had it. The stage now makes sure of it first, restarts
    the emulated modem if need be (airplane mode on and off; tried only
    against a stub, as no boot has needed it since), and otherwise fails with
    that reason and the radio's log. The second run failed elsewhere: after
    fail closed, `www.netbsd.org` did not resolve for 30 s (3 to 7 s in the 16
    runs before, the last of them with the same module code). The log said
    nothing of it. Most likely Unbound's limit of 200 packets for a lookup (89):
    the emulator has IPv6 that gets nowhere, and that name takes many. The check
    now prints what Unbound knows of its servers (`why_unresolved`) and lets a
    second name decide; look there if the note "does not resolve" turns up
    again.
66. **The WebUI with tabs** (asked for 2026-12-23: "way too cluttered and
    disjointed"; design `docs/superpowers/specs/2026-12-23-webui-tabs-design.md`,
    plan of the same date). One page with Home, Blocking, Activity and
    Settings in a floating bar, each with pages of its own, instead of
    `index.html`, `settings.html`, `apps.html` and `blocked.html`. New in it:
    Allow beside a blocked name, custom servers as a list, and what is under
    Blocking applies at once. `ctl.sh` is unchanged. Found by its tests and
    fixed: a status read from before an action, answered after it, put the
    switch back for a moment. The test is split into parts that run side by
    side (`tests/webui/part-*.cjs`). See "WebUI" in `docs/DEVELOPMENT.md`.
    Its first CI run failed in `test_ctl_fallback.sh` ("new network's servers
    used"), which it does not touch: that look takes 2 to 3 s even on an idle
    machine and had 3. The waits of that section are 10 s now; a module that
    misses the new network still fails them (tried).

67. **Hotspot devices** (asked for 2026-12-23; design
    `docs/superpowers/specs/2026-12-23-hotspot-design.md`, plan of the same
    date). The owner chose "through Unbound" over Android's dnsmasq in the
    middle ("Hotspot's are generally passworded and aren't open to untrusted
    devices") and lets the devices' own encrypted DNS through ("Yeah, let it
    through"), which r6 did not. See "Hotspot devices" in
    `docs/DEVELOPMENT.md`. `test_hotspot_kernel.sh` passed on kernels 6.8,
    5.4 and 4.15 in virtual machines, with IPv6. Found on the way and fixed:
    an update that waits for a reboot replaced the files the running Unbound
    reads; its next list update would have ended it, now that they name a
    port it has not opened (`setup_data` leaves them, `_sd_new`).
68. **Android 17's local network protection** (2026-12-23). Lookups over TCP
    from a PC on the owner's hotspot hung, though all of `smoke.sh` passed.
    Found over adb: the phone runs Android 17 (SDK 37.2, kernel 6.12), not 16
    as noted before, and its packet filter keeps Unbound's user off local
    networks (`su 3003 -c "ping 192.168.1.1"`: "Operation not permitted"; as
    root it answers). Lookups to the DNS server the Wi-Fi announces are let
    through all the same, so of r6 only a custom DNS server at home is
    affected (and blocklists from one: item 76). Fixed with `localnet` and
    `lib/localnet.sh`, **in a way that crashed Android and had to go (item 81);
    done differently since item 84.** CI has an Android 17 emulator since.
    Confirmed on the owner's phone on 2026-12-24: over TCP from the PC, a
    blocked name is NXDOMAIN and another one resolves.
69. **Hotspot devices' lookups over IPv6** (2026-12-24). They timed out on the
    owner's phone, whatever server the PC asked, though the hotspot test
    passed with IPv6. Seen over adb: the questions reached Unbound, and each
    answer raised the counter of Android's firewall rule that drops what
    leaves the phone from ::1 (`fw_OUTPUT`, in netd since Android 13), which
    the test did not have. The same look showed that Android 17 keeps the
    hotspot's routes in a table of its interface's own and leaves table 97
    empty, so with a VPN on the phone every answer, IPv4 too, would have gone
    into the VPN. Both are in `test_hotspot_kernel.sh` now (75 checks on
    kernels 6.8 and 5.4); the emulators have no IPv6 NAT and check the two
    rules only. Confirmed on the owner's phone on 2026-12-24: the PC, asking
    2001:4860:4860::8888, gets NXDOMAIN for a blocked name and another one
    resolves. Not tried there: a VPN on the phone.
70. **The server's name hidden by itself, and a warning** (2026-12-26, design
    `2026-12-26-hide-name-automatically-design.md`, asked for by the owner).
    `lib/hidename.sh`; how it works is in "Hiding the name by itself" in
    `docs/DEVELOPMENT.md`. Found on the way: the check tried two names of the
    first servers, which could both be NextDNS, and said nothing about the
    Quad9 after them; it blamed the network for a server that was down; and
    with falling back off, the Network card said "all good" while lookups
    failed. All three are fixed. Where the name has to be hidden, NextDNS and
    ControlD do not answer, so NextDNS's own filters do not apply there: the
    owner knows. Confirmed on the owner's phone on 2026-12-26, on a real
    network that cuts by name: the name was hidden and Unbound resolved again
    8 seconds after the lookups were found failing. Before, the same finding
    ("sni") left it on the network's DNS for up to 70 minutes. After they left
    that network, the name was sent again. Not seen there: the warning.
71. **The Network page read the last check twice** (`c31f243`, 2026-12-26).
    The first release run of r7 (51919120392) failed in one WebUI check, "the
    fix offered": `network_json` decided early on whether the last check is of
    this network, and read the check itself at the end, so one that ended in
    between was shown without the "Turn on Hide server name" button until the
    page was read again. In r6 too. `netcheck_load` reads it once now, and
    `test_netcheck.sh` has the race every time. `test_ctl_hidename.sh` had two
    of its own, seen under load only: it set failing lookups once, before the
    supervisor had taken its new count (`hides` waits for that), and looked
    for log lines a moment early.
72. **Wi-Fi login pages with IPv6 DNS servers** (item 63, (a)). Android lists
    a Wi-Fi's IPv6 servers first and stops at the first answer, so there the
    login app always got Unbound's. The rule of item 65 that refuses it
    link-local servers now covers all IPv6 ones, and Android goes on to the
    IPv4 server. On a Wi-Fi with IPv6 servers alone the login app gets no
    answer. A hot install may find r7's narrower rule: `approute` removes
    it before it adds the new one, as the kernel takes the two for the same
    (found by the test). `test_login_kernel.sh` has IPv6 on both networks now
    (89 checks; needs IPv6: CI, or a virtual machine).
73. **Exceptions from rebind protection** in Settings (`REBIND_ALLOW`): at
    most 20 domains, a `private-domain` line each. Changing them empties the
    cache: without that, real Unbound went on answering a domain's local
    address after it was taken away.
    The first CI run of 72 and 73 failed on both emulators, each time in the
    test: (a) its new check of 72 asked `ip route get` for a port, which
    Android's `ip` does not know; (b) "a notification, though hiding helped"
    found the one of the stage before, which cuts port 853 for longer or
    shorter; (c) "DNS after disable": `... | grep -q` under `pipefail`. The
    runners have Ubuntu 26.04 now, whose `tr` (Rust) passes on each piece at
    once: output that came in two made the check fail (78 of 80 in a trial
    with that `tr`, none with the old one). `smoke.sh` uses `has` instead,
    which reads all of it.
74. **Sign-in pages stay in Android's login app** (item 63, (b); the owner
    chose A of `2026-12-26-login-page-in-browser-design.md`). Android's own
    flag for opening them in the browser, at -1 as the phone's own value,
    while DNS is redirected; see "Wi-Fi login pages" in `docs/DEVELOPMENT.md`.
    No switch. Android can say yes and not do it, so it is read back; what
    Android does not answer is asked again, with the note that it is ours
    kept meanwhile. `test_ctl_logintab.sh`, and the emulator, with Google's
    value at 1: -1 on Android 17, left alone on 14, and 1 again once the
    module is disabled. On Android 17 the emulator also gets a Wi-Fi with a
    pretend sign-in page: without the module Chrome opens it, with it the
    login app does, and shows it (run 51953033971). The login app in that
    image, taken apart, reads -1 as "never the browser". The test sends what
    a tap on the notification sends: taps had opened nothing with the module
    on, twice, for a reason not found. On the owner's Pixel 10 (2026-12-27,
    a build of this branch) the notification opens the login app, the page
    loads and the sign-in works. It always did there, with Google's flag at 0
    on 2026-12-22: so nothing is broken, but **a phone or Wi-Fi that would
    open the browser has not been seen.**
75. **A wake could be lost** (seen once, in the emulator on Android 14: a
    hotspot's rules came with the next poll, 30 s later). The supervisor ended
    its new sleep with SIGTERM when a wake had come since its last look, but
    just after the fork the child still has the supervisor's own traps, and
    the signal is lost: 591 of 600 in a trial with busybox. SIGKILL (`nap` in
    `daemon.sh`, `wake_daemon`): none of 1900. In the releases since r4, at
    least.
76. **Blocklists from a server at home on Android 17** (`625edaa`; found with
    item 68; in r8 without effect, as it needed the permission that item 81 took
    away; **done differently since item 84**). Downloads run as `nobody`, whom
    Android 17 keeps off local networks, on purpose. So a list whose own server
    is on one was downloaded as Unbound's user, with curl pinned to that one
    address. The emulator downloads one from a server on the host. Its first run failed on both, in the test: the check's
    own web server gave no length and ended TLS without saying so, which the newer
    curl takes for an answer cut short (`fbdbd41`). **Not tried on a phone.**
77. **The signature check when publishing** asks up to six times, over two and
    a half minutes (`3c05477`): GitHub may not serve yet what was attested a
    moment ago. Nothing that does not verify is published. `test_build.sh`
    runs that step of both workflows with a `gh` of its own.
78. **Two small clean-ups** (`32838d4`): the blocked-lookups tally and the
    spoofing scan read Unbound's log with the same functions (`ublog_pos` in
    `common.sh`), without a process while it has not grown; and a copy of a
    turned-off certificate that a full /data cut short no longer brings the
    certificate back.
79. **The code made easier to read** (`e269ad7` to `2be279f`). Names are words
    in full, a function's own variables are `local`, long functions are split
    at the steps their comments named, programs that stood in two places are
    one file (`customconf.awk`, `backup.awk`), and `docs/DEVELOPMENT.md` has
    "Finding your way": a map of the files, one tap followed through the code,
    how things are named, and traps. Behaviour is meant to be unchanged, and
    each step was held against the code before it: the shell renames undone
    gave the old text, C gave the same machine code, awk and the split
    functions the same output on hundreds to thousands of generated inputs,
    and every test file has as many checks as before. shellcheck reads
    `ctl.sh` and `lib/` as one program since, so a misspelled shared name is
    found. What this missed at first: `smoke.sh` reads two of the module's
    variables, by their former names, so most of its network DNS fallback
    checks failed in CI; `test_build.sh` looks for that now. And
    `test_login_kernel.sh` makes r7's `approute` by editing the source, whose
    line had changed; that part needs IPv6, so only CI and a virtual machine
    run it. Older items here may use a function's former name.
80. **The supervisor waiting for good for Unbound's pid** (seen once, as 39
    failures of `test_ctl_settings.sh` under load; in every release since r4).
    `ctl.sh` stops Unbound for a restart, compared the pid in
    `run/unbound.pid` with the one it had stopped and then removed the file;
    in between, the supervisor, woken by the end, could have written the next
    Unbound's pid there. It then waited for a file that never came: no
    filtering, or no DNS with falling back off, until the supervisor was
    started again. Now a stop leaves the file to a running supervisor, and one
    that finds no pid after a second looks for Unbound among its keeper's
    children (an empty file on a full /data too). `test_ctl_daemon.sh` has
    all three; the wait was shown with r7's code and is gone with the fix.
    Not known to have happened on a phone.
81. **Android 17 crashed whenever an app was removed** (2026-12-30; the owner's
    report, with the cause worked out). `localnet` gave Unbound's user its
    permission by making a block in Android's table that Android itself does
    not have. `BpfNetMaps` asks the kernel which blocks there are and its own
    copy what is in them: null, in the PackageManager thread, and
    `system_server` restarts. In r7 only. `localnet` never makes a block now
    and the supervisor takes r7's away as it starts. What items 68 and 76
    brought was gone with it on every Android 17 seen so far, until item 84. No
    test had removed an app: `smoke.sh` does now, twice,
    and at its very end once more with r7's block put back, which has to crash
    Android (if it does not, a note says so). Released in r8.
82. **Tests that failed for reasons of their own** (2026-12-30, on the way to
    r8). The emulator test waited 3 to 4 minutes for the health check to see
    that Unbound was cut off; a look just before that found nothing wrong kept
    it quiet for 5 (until 86), so it waits 7 now. The WebUI test of
    the blocklists went on before a switch's own message had come, and that
    message then covered the one it was looking for. On Android 14 one lookup
    over DNS-over-TLS, just after the fallback, failed twice in some 70 runs:
    that was a fault of the module's settings, see 85.
83. **Dependabot** (`.github/dependabot.yml`; the owner's idea): one pull
    request a month for the pinned GitHub Actions, which nothing kept up to
    date. Not for the libraries: it cannot read `versions.env` nor check
    signatures; `check-updates` does both.
84. **A DNS server at home on Android 17 again** (2026-12-30; the owner: "Is
    there a way to get a home dns to work like it was suppose to in Android 17
    without causing that bug?"). With it come back hotspot lookups over TCP (68)
    and blocklists from a server at home (76). See "Local networks on Android
    17" in `docs/DEVELOPMENT.md`; in short:
    - Android has a table of exceptions, too: this user may reach this address
      on this interface. `localnet` is written anew for it and writes nothing
      into the table of permissions any more. Unbound's user gets one for each
      server that the configuration names and for a hotspot's interface;
      `nobody` one for a list's server while that list downloads.
    - Android goes through that table by its keys alone. What an entry says it
      looks up in a copy of its own, as with the table of permissions, but
      only for `dumpsys`, which is ready for finding nothing there. Read in
      the branches `android17-release` and `android17-qpr2-release`, and in
      `service-connectivity.jar` of the owner's phone, which they sent (the
      code there comes through Google Play and is newer).
    - A hotspot's interface is opened for root, too. Without that more than
      half of the TCP lookups hung on the emulator: the filter looks once per
      connection, and that is root's until Unbound accepts it. With r7's
      permission that did not matter. Shown with the real Unbound behind the
      filter's own functions on Linux 6.18: of 40 questions sent right after
      connecting none was answered, with root's exception all were.
    - Should Android's system process crash while one is there, they go for
      good, until the owner presses "Allow again" on Home. Asked only once
      Android is back: a phone that shuts down ends that process and its log,
      too, and looked like a crash at first.
    - Seen on the Android 17 emulator: the server answers, also with Wi-Fi off
      and on, after an app was removed, after a hot install over r7's entry and
      after Android's system process was restarted; a blocklist from there
      downloads; a hotspot's device gets all its answers over TCP. With r7's
      entry put there on purpose, removing an app crashes Android as it did on
      the owner's phone: the exceptions go at once and stay away until allowed
      again.
    - On the owner's phone, the hotspot's exceptions work, and removing an app
      with them there does no harm (2026-12-31). A server at home has not been
      tried on a phone yet.
    - Other ways thought of, none tried: a file of the module's beside
      `/system/etc/permissions/platform.xml` that gives user 3003 the
      permission (needs the root manager's mounts and a reboot, and a second
      line for INTERNET); Unbound as a user below 1152, whose block Android
      always has; sockets that belong to root, whom the filter lets through.
85. **Lookups that went on failing after a dead spot** (2026-12-30; found
    through the emulator's check in 82; in every release so far). Unbound gave
    up on servers that did not answer meanwhile, for up to 15 minutes. Two lines
    in `unbound.conf`; see "Servers that do not answer" in
    `docs/DEVELOPMENT.md`.
    - Measured with the real Unbound 1.26.3 in network namespaces, with apps
      that ask as Android does. Unbound alone, seconds until names resolved
      after the network was back:
      - A DNS server at home (one or two in `custom.conf`): 22 to 44 s after a
        gap of one minute; none within 5 minutes after 2 minutes or more. Now 1
        to 11 s.
      - Recursive: sites that apps kept asking for, none within 5 minutes after
        gaps of 4 minutes or more (with two servers a site, 3); others at once.
        Now mostly at once, 12 s at most. These servers had IPv4 addresses only;
        for others see 89.
      - DNS-over-TLS, the emulator's sequence (cut off for 140 s, the network's
        DNS, back): 1 to 32 s, one run 42 s as in both failures on the emulator.
        Now 0.5 to 1 s. In the stored logs of 66 emulator runs: 10.6 s in the
        middle, 42 s at most. Where only one of IPv4 and IPv6 is dead: over a
        minute in three of four runs, now 6 s at most.
    - With a copy of the module's own check, which makes Unbound forget all
      that, and the fallback off, on a busy phone: DNS-over-TLS up to 58 s, now
      10; a server at home up to 48 s, now 9; Recursive up to 137 s, and one
      site not within 5 minutes, as most others worked, now 11 s. On a quiet
      one, with some four names a minute: a server at home up to 48 s, now 11;
      Recursive up to 46 s, now 3.
    - Shorter gaps (20 to 146 s, DNS-over-TLS) take as long as before, about 3 s
      on average.
    - Tried and left: 5 or 8 s (no faster, and nothing resolves with round trips
      of 2 or 3 s; 12 s is as good there as no limit); the limit without
      `infra-keep-probing` (12 s: nothing within a minute after a gap of 60 s; 5
      s: after one of 20 s); closing the stuck connections from outside, as `ss
      -K` does (as good over DNS-over-TLS, but not where one of IPv4 and IPv6 is
      dead).
    - What it costs: a site whose servers are all gone. With r8's settings,
      after some minutes 27 to 81 % of the lookups for one failed at once and
      the rest hung until the app gave up (some 20 s); now 92 to 100 % hang.
      Other sites are answered all the same. In a dead spot Unbound asks more:
      with Recursive and four apps that ask once a minute 130 packets a minute,
      not 24; a server at home, or apps that ask every five minutes, much the
      same as before.
    - Unbound could give a new question a connection of its own there. Nobody
      has told its authors; that is the owner's to decide.
86. **Networks that swallow DNS, told from dead spots** (2026-12-30; found while
    measuring 85). The health check looked at lookups that failed. Where packets
    to foreign DNS servers vanish, Unbound says nothing for minutes, so with
    Recursive, the default, r8 takes over 10 minutes to fall back to the
    network's servers, and with 85 alone, which never gives up, it hardly ever
    would. A dead spot of over two minutes on the other hand counted as such a
    network: Unbound was switched to servers that did not answer either, which
    empties its cache, and the redirect was held off until the next look, so
    lookups went unblocked just as the connection came back. See "A network that
    swallows DNS, a slow one, and a dead spot" in `docs/DEVELOPMENT.md`.
    - Seen with the module's own supervisor around the real Unbound 1.26.3 in
      network namespaces, one run each:
      - Foreign DNS swallowed: the network's servers used after 59 to 106 s (9
        runs: Recursive, DNS-over-TLS, a server at home). r8: 113 s (at home),
        119 s (DNS-over-TLS), 606 s (Recursive).
      - Foreign DNS refused: after 63 to 120 s (3 runs).
      - Dead spots of 100 and 240 s: nothing done, names resolve 1 to 5 s after
        them, 11 s with a server at home on a quiet phone. r8 after 240 s: with
        Recursive nothing resolved for the minute it was watched; the others
        held off after 131 and 134 s, emptied the cache on the way, and blocked
        again 12 and 15 s after the end.
      - Dead spots of 5 and 7 minutes: held off after 237 to 284 s, names
        resolve 1 to 5 s after the end, blocking again after 5 to 31 s.
      - Slow networks (a round trip of 0.8, 1 or 1.5 s) for 7 minutes: all 1383
        lookups answered, nothing done. Neither where apps asked for nothing but
        sites whose servers are gone.
    - Why one in five, and why records count: from runs of Unbound alone, each
      looked at from all 60 moments the look can come at. Over DNS-over-TLS the
      silence was found after 67 to 89 s in the middle, 118 s at the latest;
      none of 30 runs on slow networks (round trips of 0.3 to 3 s) was
      suspected. Without the records it was wrong there up to every time; with
      SERVFAIL taken for an answer it often saw no silence.
    - Every look asks the network's servers before it asks Unbound for the last
      time. The other way round, one dead spot of 5 minutes ended between the
      two: only the network's servers seemed to answer, so Unbound was switched
      to them for nothing, which emptied its cache. Four runs that ended around
      that moment kept it since.
    - On the way: when a check's result ("this network blocks encrypted DNS")
      came in the same pass as other DNS servers, the module looked at the
      network again for 20 s before it said so. The Android 14 emulator hit that
      once. The result comes first now.
87. **Local names off for minutes after Wi-Fi came back** (2026-12-30; the
    Android 17 emulator hit it once). Android makes a new Wi-Fi the default
    network only once it has checked it, often some seconds after the phone has
    its addresses there. So the module read the network on the pass that found
    new addresses and on the next one, 30 s later. But since 84 the passes come
    2 s apart while a network comes up: when Android took a little longer, both
    were over by then, and the network was not read again until a maintenance
    pass, up to 5 minutes later. It is read on each pass now until 30 s have
    gone by, whatever the look was for that found the new addresses. The same
    for the hidden server name (70), which would have stayed hidden on the next
    network as long. Hardly seen in r8, whose passes are 30 s apart unless
    something wakes the supervisor.
88. **Android 16 was not left alone** (2026-12-31; found by reading all of r9's
    changes once more, never released). Since 84 the module took the tables for
    the rule: with Android's list of local networks there, users are kept off
    them. But Android 16 has that list from the start, and all of 17's tables
    once Google Play has updated that part of Android, and keeps no user below
    10000 off (read in the branches `android16-release`, `-qpr1`, `-qpr2`,
    `android17-release` and `-qpr2`). So with a DNS server at home or a hotspot,
    the log and the diagnostics said for nothing that Unbound cannot be let past
    Android's filter; and after such an update there were exceptions that nobody
    needs, and with them the warning on Home should Android crash. The version
    of Android decides now (`keeps_users_off`), and CI has an emulator with
    Android 16.
89. **Recursive on networks without working IPv6** (2026-12-31; found by
    measuring 85 again with servers that have IPv6 addresses too, as most do,
    and by asking what `www.netbsd.org` had in 65; in every release so far).
    Unbound gives a lookup up after a number of tries, and spent them on
    addresses it could not reach. See "Name servers' IPv6 addresses, where IPv6
    does not work" in `docs/DEVELOPMENT.md`. Two limits in `unbound.conf`, IPv4
    first with Recursive, and the health check now has Unbound drop lookups that
    are stuck since a dead spot.
    - After a dead spot of 45, 100 or 240 s: the whole module around Unbound
      1.26.3 and a copy of the real DNS (25 sites, with their servers' answers,
      signatures and round trips) in network namespaces, and apps that ask as
      Android does. Until a site was there again:
      - No IPv6: 55 of 300 took 20 to 59 s. Now 374 of 375 are there within
        17 s, and one took 50 s.
      - IPv6 that gets nowhere: 15 of 300 took 20 to 86 s. Now 12 s at most.
      - Without the health check, most new sites never came back where there is
        no IPv6 (54 of 75 not within 2 minutes after a dead spot of 45 s).
      - The one left answered SERVFAIL all the while: most likely a key that
        Unbound could not get in the dead spot, which it holds against that zone
        for 60 s.
    - On a slow network without IPv6 (a small model internet, 1 or 1.5 s for
      each reply) no first lookup worked, and after some 75 s the module took it
      for a network that lets no DNS out and used its servers (6 of 6 runs). Now
      40 of 72 sites work at the first try and all within 47 s, and nothing is
      switched. With 0.3, 0.45 and 0.7 s more for each reply than usual (the
      real DNS, Unbound alone), 18, 44 and 67 % of the first lookups failed; now
      none, none and 21 %.
    - Where IPv6 gets nowhere, 6 % of the first lookups failed, and a site took
      1.7 s in the middle; now none and 0.5 s. Networks with IPv6, and those
      without that are not slow, are as before.
    - What it costs: where there is no IPv6 and the network lets no DNS out,
      lookups hang now instead of failing. So the module notices 10 to 15 s
      later, 78 to 128 s after it began (before: 66 to 117 s), on a quiet phone
      now and then a minute later. Most of that time goes by because lookups
      that worked just before count too. A look on every pass (30 s), not on
      every other, would halve it; not built.
    - Tried and left: 80 tries without IPv4 first, or 100 to 130 (no better, or
      worse where IPv6 gets nowhere); two tries per address (sites that never
      came back); a longest wait of 3 to 6 s in place of 12 (faster after dead
      spots, but servers count as gone where a round trip takes over a second);
      IPv6 off while the network has none (a reload at each change of network).
    - Unbound could hold packets it cannot send against the address. Nobody has
      told its authors; that is the owner's to decide, as in 85.

## What is left

### Decided by the owner

- **Repository description and topics** are set on GitHub (description:
  "Unbound DNS for rooted Android: recursive resolving with DNSSEC,
  optional DNS-over-TLS, blocklists and a WebUI."; topics: adblock,
  android, apatch, blocklist, dns, dns-over-tls, dnssec, kernelsu, magisk,
  privacy, root, unbound). Nothing left to decide.
- **Immutable releases** stay off: the owner decided not to turn the
  setting on. Do not enable it.

### Release provenance, checked by hand

- r4's zip and `update.json` verify from outside GitHub (2026-12-16):
  `gh attestation verify FILE --repo corruptnova/Unbound-DNS-Module` passes
  for each (add `--signer-workflow
  corruptnova/Unbound-DNS-Module/.github/workflows/release.yml` to require
  that workflow); one SLSA provenance attestation covers both, signed by
  `release.yml` on `refs/heads/main`, with the files' own digests. The
  publish job verifies both before it publishes (since r3).
- r6's (2026-12-23) too: zip and `update.json` attested for `2961d63` by the
  release workflow on `main`; a changed file is refused; the zip's files are
  those of that commit; `releases/latest` names v1.26.3-r6 (versionCode
  1260306).
- r5's (2026-12-17) too. Its `update.json` names v1.26.3-r5 (versionCode
  1260305) and its zip; the zip's `lib/redirect.sh` has the rule of item
  52. In this cloud environment `gh release download` is refused (it uses
  GraphQL); the assets download with
  `gh api -H 'Accept: application/octet-stream' repos/corruptnova/unbound-dns-module/releases/assets/ID`.

### Test gaps

- Hot install: the emulator runs `hotinstall.sh` the way KernelSU does
  (its busybox, stdin `/dev/null`, SIGPIPE ignored, 30 s at most) and
  checks the supervisor that takes over (item 50), but has no KernelSU:
  the manager's own part (the old folder moved aside, its timing) is only
  tried on the owner's phone.

### Hotspot: known only from Android's sources

Lookups over IPv4 are confirmed on a real hotspot, over UDP and TCP, and over
IPv6 with UDP (Pixel 10, Android 17, 2026-12-23 and 24; items 67 to 69), so the
tethering rule's priority and the tc rule before Android's fast path (seen at
priority 2) hold there. Not confirmed on a phone:

- The priority on older versions, a VPN on the phone, dnsmasq's uid 1052 (Android 10
  or 11 on; before, it may run as another user, and then its lookups go to
  5335 like any app's: filtered, but known encrypted DNS servers don't exist
  for devices that ask the phone).
- The fast path on other phones, and that Android adds IPv4 flows only once
  they were forwarded. Phones that forward in hardware the same way should
  behave alike; one that doesn't lets a device's own server past.
- "Block connections without VPN": whether Android then drops lookups that
  come in for Unbound.
- Installing r6 or older over this by hot install while a hotspot runs, with
  falling back off, may leave the rules until the next reboot.

### Open, not looked into further

- **Android's loopback protection.** Android 17's filter has a second check,
  between apps of different profiles over 127.0.0.1, off on the owner's phone
  (`map_netd_loopback_permission_enabled_map` is false). In the published
  source (android17-release) users below 10000, so Unbound's too, are let
  through; the phone's build is newer and its source not public. All DNS the
  module redirects goes over loopback, so look here first should a later
  Android break it for one profile or for all.
- DNS-over-TLS with no CA bundle fails closed: checked 2026-12-13 with
  Unbound 1.19.2 against a self-signed server, which it refused with and
  without `tls-cert-bundle`. So a phone with no bundle gets failing
  DNS-over-TLS, never unchecked.

### Review findings, fixed

Kept for reference, so they are not reported as new:
- **#4 / M2 (2026-12-05).** A `custom.conf` that sets something for the
  root that the fallback switch replaces (`custom_sets_root` in
  `fallback.sh`) makes `upstream_restore` reload Unbound instead
  (`reload_unbound fresh`); everyone else keeps the instant switch back.
- **M6 (2026-12-05).** `cmd_redirect` waits `look_timeout + 10`; a wake
  during a supervisor pass skips the next sleep (`_woken`, now the
  `run/wake` file); the line says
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
  takes them the other way round; the wake window was M6, fixed
  (`_woken`, now `run/wake`).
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
- A hot install from a version without fail closed: its old supervisor
  removes the redirect as it stops, so that first switch-over still has a
  gap.
- Fail closed on an IPv6-only network whose kernel has no IPv6 NAT: no DNS
  at all (the design accepted it); NAT64 discovery still passes.
- Fail closed, the log: the "kept" line comes after each failed start's
  own "redirect: on" (still once per outage). The WebUI's texts were put
  right in item 59.
- Apps' own encrypted DNS: names only, so an app that reaches a
  DNS-over-HTTPS server by its address still gets past. A list that also
  blocks Firefox's `use-application-dns.net`, with blocked names answering
  0.0.0.0, answers it 0.0.0.0 (the list's line comes later and wins), so
  Firefox keeps DNS-over-HTTPS on; but its provider's name does not resolve
  either, so it falls back to the phone's DNS, unless set to Max
  protection.
- Apps without blocking: Android's one DNS cache lets other apps reach a
  name such an app looked up until its answer runs out, and, with 0.0.0.0
  answers, gives such an app that answer for up to an hour ("doesn't exist"
  carries no SOA, so Android does not keep it). A phone whose maker makes
  Android send all lookups under one uid (`enforceDnsUid`) shows no effect.
  Apps sharing a uid are left out together. Off Wi-Fi, these apps' lookups
  of `home.arpa` and private reverse names go to the resolver.
- Wi-Fi login pages: what the Wi-Fi's server told the login app, other apps
  on that Wi-Fi get from Android's cache until it runs out, as without the
  module.
- DNS servers with a link-local IPv6 address: for up to a pass (30 s) after
  the phone joins a Wi-Fi, lookups to one fail at once. Apps without blocking
  cannot use them at all, so they have no DNS where there is no other.
- A fail-closed takeover waits 10 s for the new supervisor's start-up
  cleanup, then removes `run/takeover`; on a phone slower than that, the
  cleanup would drop the kept redirect for a moment. A stale marker is
  harmless (Stop removes the redirect).
- A VPN as the default network: its DNS servers are used, nothing special.
- A `custom.conf` setting its own `auto-trust-anchor-file`: both Unbounds
  may write it during a check.
- A network whose IPv6 server list keeps changing triggers a check every
  30 s.
- A Wi-Fi name containing ` lp{` could set its own network's servers (no
  gain for an attacker: whoever runs the network already picks them).
- `dumpsys` runs every 30 s while Unbound cannot resolve (and in a dead spot,
  held off, a question to the network's DNS servers with it), and, with local
  names on (the default), at every maintenance pass (5 min) and on each pass
  for 30 s after each change of the phone's addresses (87).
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
  lock, so no other fold or position change comes in between. Unbound
  itself does not take that lock: what it writes after the last scan is
  taken as a tail just before the emptying, then scanned, kept in the copy
  and its blocked lookups counted (PRs #23, #28). Only what it writes
  between taking that tail and the emptying is lost. If the lock stays
  busy for 10 s, the rotation waits for the next check.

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
- **Immutable releases (decided 2026-12-12: stay off).** Kept for reference. GitHub's docs say that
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
of these as safe to leave; none changes what a user gets in practice. The
rest of this list was done in items 54, 77 and 78.

- Tests: the checks that something does not happen yet (before a time
  bound) still follow a fixed sleep; they cannot wait longer without
  testing something else.
- Flaky tests: two release-gating flakes were fixed in the tests (the
  failed-unforward local-names test now waits for the prove call;
  `lock_holder` takes its lock with plain `mkdir`, never `-p`). One more
  failed once, only under heavy artificial load (3 parallel test_ctl runs
  plus 8 busy loops): "announced, DNSSEC on again: forwarded". Left alone;
  look at its wait first if it shows up on CI.

### Ideas suggested earlier, not started

From the session's suggestion lists; none is in the code yet:
- Offered to the owner on 2026-12-26 and 2026-12-31, none chosen yet:
  - Skip blocklists that have not changed since the last update. Each is
    downloaded whole every time, which costs mobile data and battery.
  - Remember the networks that block encrypted DNS by the server's name (70):
    each time the phone joins one, lookups fail for some seconds first.
  - Larger: settings per network, the names looked up most, a view of the
    hotspot's devices one by one.
- Blocklist merging already removes duplicates across lists and
  subdomains covered by a blocked parent. Per-list "adds N unique domains"
  was offered and declined.
- "Show what's blocked" is built as the Blocked lookups page (r17). Its
  Allow button was left out then at the owner's word; the design they
  approved for the tabs has one (item 66).

## How to work here

### Tests

```sh
sh tests/run.sh                    # all shell tests, ~21 min (busybox ash if present)
sh tests/run.sh test_ctl_cache.sh  # the files named; --except FILE... all but them
sh tests/run.sh -j 4               # 4 files at once (~6 min; CI runs one at a time)
node tests/webui/webui.test.cjs    # WebUI (Playwright)
shellcheck -S warning -x -P scripts scripts/*.sh tests/emulator/smoke.sh
shellcheck -S warning -s dash -x -a -P SCRIPTDIR module/ctl.sh     # with all of lib/, as one program
shellcheck -S warning -s dash -x -P SCRIPTDIR module/service.sh module/action.sh \
    module/uninstall.sh module/customize.sh module/hotinstall.sh module/lib/notify.sh \
    tests/*.sh tests/stubs/getprop tests/stubs/getevent tests/stubs/inotifyd tests/stubs/iptables \
    tests/stubs/iptables-save tests/stubs/settings tests/stubs/device_config tests/stubs/dumpsys \
    tests/stubs/cmd tests/stubs/bin/*
```

Counts on CI (run 50042680349, 2026-12-17, PR #41): blocklist 21, build 7,
cacheage 8, ctl 1264 (`test_ctl.sh` 376, fallback 88, localnames 134,
daemon 140, settings 205, cache 187, lifecycle 63, truststore 71),
dropexec 88, install 39, netcheck 61, signatures 10, live Unbound 79
(fewer where loopback has no `::1`), and the WebUI test passes. Every job
passed, the emulator included.

- The shell tests expect root (CI runs them with `sudo`). As another user
  about 39 `test_ctl*.sh` checks fail on file owners (Unbound's uid 3003)
  and on the supervisor starting; compare against a run of the old code
  rather than reading those as new failures.

- `tests/stubs/` fakes Android tools and the module's binaries
  (`tests/stubs/bin/unbound`, `unbound-control`, `dropexec`, `curl`). They
  are steered by files in `$STUB_STATE` (e.g. `start-fails N`, `max-zones`,
  `start-delay`, `probe`, `dns-servers`, `test-start-fails`); each stub's
  header comment lists its options.
- `module/` reads `UNBOUND_*` environment variables for timings and paths
  (`UNBOUND_POLL`, `UNBOUND_HEALTH`, `UNBOUND_PROBE_TIMEOUT`,
  `UNBOUND_START_TIMEOUT`, ...); the tests use them to run fast.
- `ctl.sh`'s tests are `test_ctl.sh` and the `test_ctl_*.sh` files after
  it (item 53), with `ctl_lib.sh` shared. Each copies `module/` at its
  start, so editing module files while it runs is safe; editing the test
  file or `ctl_lib.sh` is not (busybox reads a script as it goes).
- Their supervisors run under `sh` (dash on CI), except in the section
  "daemon: run by busybox ash, as on the phone" (`test_ctl_daemon.sh`).
  `UNBOUND_TEST_BUSYBOX=/path/to/busybox` runs that section with another
  busybox (a 1.38 build shows the signal bug of item 50). `sh` there is
  mksh, as Android's is, when it is installed.
- The Android emulator smoke test (`tests/emulator/smoke.sh`) runs only in
  CI (`build.yml`, job `emulator`, ~15 min). It runs under
  `set -uo pipefail`: `grep -c` exits 1 on a zero count, so compare counts
  as text, not via the exit status.
- Fix bugs test-first: write the check, watch it fail on the old code for
  the expected reason, then fix.

### CI and releases

- `ci` (push to any branch but main, manual) calls `build.yml`: versions,
  the tests in two parts, builds for three ABIs, package, emulator; the
  emulator runs beside the tests (item 53). About 18 min (test parts 13
  and 12 min, emulator 15 min from 3½ min in); 40 min before. A merge
  commit on main gets no run of its own; a release builds and tests main
  again before publishing. Since PR #26: no `pull_request` trigger (a PR
  from a branch here shows the push's checks; a PR from a fork gets no
  run), a new push cancels the branch's run still in progress
  (`concurrency`), and a push that changes only `docs/**`, `README.md` or
  `LICENSE` gets no run. `release` and `check-updates` are never
  cancelled.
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
  themselves (#6 to #29); they asked for r14 to be merged and released in
  one go, for r16 to be released straight from main, and for r17's bump to
  ride in its PR and be released once they merged it. They bumped and
  released r18 themselves.
- PRs #28 and #29 were made in the owner's own checkout on their computer,
  at their request, and pushed from there. That machine has no git
  identity set, so those commits were made as
  `corruptnova <1899147+corruptnova@users.noreply.github.com>` for each
  commit only (`git -c user.name=... -c user.email=...`), at the owner's
  word, without changing their git settings.
- They test on a Pixel 10 with FinaSU (hot install confirmed there).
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
  under a keeper subshell of it (which wakes it when Unbound ends),
  chrooted in `/data/adb/unbound`, as uid 3003, on
  `127.0.0.1@5335`; iptables redirects port 53 to it (`module/lib/redirect.sh`),
  and hotspot devices to port 5339 (`module/lib/hotspot.sh`).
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
  trust store bundle; see "Hardening" above). The Network card adds
  `netcheck` (the last check: `key=value` lines with `ca=`, one `server=`
  line per server; `netcheck.sh`). The supervisor's own: `daemon.pid`,
  `stop` (asked to stop), `wake` (look now), `daemon.sleep` (the pid of the
  sleep a wake cuts short) and `daemon.watch` (inotifyd's pid).
- After a hot install, `ctl.sh takeover` replaces the running supervisor
  of the old version with this one's (`hotinstall.sh`, run by the root
  manager); `service.sh` still starts it at every boot.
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
  `HIDE_SNI` (default 0) writes `tls-use-sni: no` for an encrypted
  resolver (a reload applies it; the WebUI greys it out under Recursive).
- Blocklists: `module/lib/blocklist.awk` parses any list format to
  `B`/`A` lines; `lists_merge` (`module/lib/lists.sh`) and
  `module/lib/merge.awk` dedupe across lists, drop subdomains of blocked
  names, and apply the allowlist and list exceptions.
- `src/dropexec.c` runs curl and `unbound-anchor` unprivileged, under fixed
  resource limits, and provides `probe` (one DNS question, asked again
  every second).
