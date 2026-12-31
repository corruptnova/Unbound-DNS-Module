# Development

Building, testing and releasing the module, and how it works inside. The
README is for people using the module; this is for people changing it.
`docs/HANDOFF.md` has the state of the work and the open findings.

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
  reach a server at home on Android 17, which keeps programs off local
  networks.

Every source tarball must carry a good release signature from its project's
key in `keys/` (see `keys/README.md`) and match the sha256 pinned in
`versions.env`. GitHub Actions are pinned to commit hashes.

## Testing

```sh
sh tests/run.sh                  # every tests/test_*.sh, under BusyBox ash when present
sh tests/run.sh test_ctl_cache.sh            # only the files named
sh tests/run.sh --except test_ctl.sh         # all but the files named
sh tests/run.sh -j 4                         # 4 files at once (CI runs one at a time)
node tests/webui/webui.test.cjs  # the WebUI, in Chromium (Playwright)
node tests/webui/part-home.cjs light         # one part of it, light or dark
```

- `tests/test_ctl*.sh` (about 20 minutes in all; the files can run at the
  same time) run `ctl.sh` and the supervisor against fakes of Android's
  tools and the module's binaries in `tests/stubs/`, steered by files in
  `$STUB_STATE`. They share `tests/ctl_lib.sh`: the set-up, the helpers
  more than one file uses, and `ctl_fixture`, which starts every file but
  `test_ctl.sh` from what that file's first sections leave (the module set
  up, a blocklist loaded). A section that needs more than that belongs in
  the file of the section that leaves it. A check that something never
  happens waits for whole supervisor passes (`passes`), not only for a
  fixed time, so a slow machine cannot pass it unchecked. One section of
  `test_ctl_daemon.sh` runs the supervisor under busybox ash, as on the
  phone; `UNBOUND_TEST_BUSYBOX` names another busybox for it (a busybox
  1.38 build, say).
- `tests/webui/part-*.cjs` click through the pages against the real `ctl.sh`
  and those fakes, each in both colour schemes with a phone and a browser of
  its own (`harness.cjs`); `webui.test.cjs` runs them side by side, and
  `--screenshots DIR` keeps a picture of every page.
- `tests/test_unbound_live.sh` runs the shipped config with the build
  host's real Unbound (CI's is older than the bundled one).
- `tests/test_cacheage.sh` checks the cache ageing on Unbound's dump format.
- `tests/emulator/smoke.sh` runs the built zip with the bundled Unbound on
  Android emulators in CI: Android 14; 17, for its packet filter ("Local
  networks on Android 17", below); and 16, which has some of that already.
- CI also runs shellcheck; see `.github/workflows/build.yml` for the exact
  command. It runs the tests in two jobs at once: part 1 the files in
  `PART1` (with shellcheck and the WebUI test), part 2 every other file,
  so a new test file runs there. The emulator test runs beside them, once
  the zip is built. Each architecture's binaries are reused from an
  earlier run when nothing that goes into them changed
  (`scripts/build-inputs.sh`: the pinned versions but not
  `MODULE_REVISION`, the build scripts, `src/*.c`, the keys) on
  the same runner image; a release builds them all from source.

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
changes only what differs. So a new feature that follows the network, or must survive something
else changing it, is a tick of its own, not code in the command that turns it
on.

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
  the line; `tests/emulator/smoke.sh` has `has` for that.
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

## Releases

- **ci** runs on every push except to `main` (a pull request from a fork gets
  no run): lint, tests, builds for all three architectures, and the emulator
  test. What reaches `main` has passed on its branch, and a release builds
  and tests it again before publishing.
- **Dependabot** (`.github/dependabot.yml`) opens one pull request a month
  with new versions of the GitHub Actions. Its branch gets a `ci` run like any
  other. That run does not use `actions/attest-build-provenance`: a new
  version of it runs for the first time when a release is published. The
  libraries are not Dependabot's: that is **check-updates**.
- **check-updates** runs daily on `main`. It pins new upstream versions
  whose signatures check out, then builds, tests and publishes a release.
  A release signed with an unknown key stops it until `keys/` is updated.
- **release** publishes the version in `versions.env`, with the notes from
  that version's `CHANGELOG.md` section. It runs when a
  `v<unbound>-r<revision>` tag is pushed, or by hand from the Actions tab.
  After script-only changes, bump `MODULE_REVISION` and rename
  `## Unreleased` in `CHANGELOG.md` first.
- Both publish jobs (**release** and **check-updates**) attest the zip and
  `update.json` with `actions/attest-build-provenance`, then run
  `gh attestation verify` on each of the two for this repository. If one
  fails, the job fails and nothing is published. Nothing runs these steps
  before a release, so after the next one, verify both by hand.

## How it works

**Shell.** Every script runs under the root manager's busybox ash.
`ctl.sh` switches to it whatever started it: the WebUI uses
`/system/bin/sh`, and `sh` on `PATH` (which `nohup` runs) is Android's own
mksh, which reads some patterns otherwise (an unquoted `|` is an
alternative there). It looks at `/proc/$$/exe`; an inherited variable once
kept a supervisor started by a hot install under mksh, where a loop never
ended.

**Supervisor.** `ctl.sh daemon`, started at boot by `service.sh`, runs
Unbound and keeps everything else in step: the redirect, the
health check, the status line in `module.prop`, notifications, scheduled
list refreshes, statistics and the saved cache. The WebUI and the Action
button run `ctl.sh` commands, which wake it: a `run/wake` file, and the
sleep it waits for between passes cut short. It keeps no signal handlers
while it runs, as busybox 1.38's ash, once a signal with a trap has
arrived, goes round forever in `read` at full CPU. So Unbound is started by
a keeper, the supervisor's child, that waits for it and wakes the
supervisor when it ends; SIGUSR1 (how versions before wake it) is ignored;
and SIGTERM has it exec a fresh shell in the same process for its cleanup
(`ctl.sh daemon-exit`). Locks in `run/` keep list
updates and settings changes from running at once. A lock is a folder
holding its holder's pid; a waiter takes it over only when the holder is
gone (no live `ctl.sh` with that pid, or no pid for 10 s), one waiter at a
time. Whoever writes the pid file (with noclobber) holds the lock, not
whoever ran `mkdir`: the uutils `mkdir` before 0.11 says it made a folder
that another made at the same moment.

**Redirect.** iptables (and ip6tables where the kernel has IPv6 NAT)
redirect every UDP and TCP query to port 53 to Unbound on 127.0.0.1:5335
(and [::1]:5335). Outgoing port 853 (DNS-over-TLS and QUIC) is rejected,
for IPv6 also where the kernel has no IPv6 NAT (it is a filter-table rule),
and Private DNS is turned off, so nothing quietly bypasses it. Exempt:
Unbound itself, the single question `ipv4only.arpa` that Android asks to
start 464XLAT on IPv6-only networks, and Android's Wi-Fi login app (below).
The rules also let past the sockets that Android's network stack and the
login app open themselves, by uid; their ordinary lookups are sent by
Android's resolver, whose sockets that match does not see (below). So
Android's check whether a network works asks Unbound: past it, Android could
stay on a Wi-Fi on which Unbound cannot resolve instead of moving to mobile
data. The redirect exists only while Unbound answers. Rules
another app removes are put back: the IPv4 redirect at each pass, the rest
at maintenance passes. A chain emptied with its jump left in place counts as
removed, as it would let everything through (`_in_place` in `redirect.sh`,
read from `iptables-save`, which takes no lock). The login app's uid, one
per user, is read from its device-encrypted folder (`/data/user_de/N/PKG`):
at boot the supervisor starts before the first unlock, while the names in
`/data/data` and `/data/user/N` are still encrypted. A maintenance pass
rebuilds the rules when the exempt uids change (`exempt_changed`, against
`run/exempt.uids`).

**DNS servers with a link-local IPv6 address** (`redirect_linklocal`,
`approute linklocal`). Some routers announce themselves as `fe80::1`.
Connecting to such an address ties the socket to the interface (`%wlan0`).
The redirect turns the destination into `::1`; the kernel then looks for the
route again, and for `::1` takes only one through that same interface: not the
one on `lo`, but the default route, out to the router (unencrypted, and
unanswered). So:

- Each interface with a link-local address gets a second `local ::1` route
  (table `local`). Unbound sees the lookup come from the interface's own
  address, and its answer finds the way back. The kernel drops what comes from
  the network for `::1`, so nothing on the phone becomes reachable by this.
- The route goes when the interface does, at each new Wi-Fi, and comes back on
  the next pass (30 s). In between, a rule (priority 5338, "to `::1`:
  unreachable") has such a lookup fail at once: it stays on the phone, and
  Android asks the network's next server.
- Apps without blocking: their lookups could not be told from others' (they
  come from the same address), so they fail at once (rules to `fe80::/10`,
  port 53, for each of their uids, only while IPv6 is redirected), and Android
  asks the next server. The Wi-Fi login app's fail too, whatever the IPv6
  server's address: see "Wi-Fi login pages".
- A socket that is not connected (`sendto`) still gets no answer from there.
  Android's resolver connects its sockets.

**Apps' own encrypted DNS.** DNS-over-HTTPS runs on port 443 like any web
traffic, so it is caught by the server's name: with `BLOCK_DOH=1` (the
default) `doh_zones` in `settings.sh` writes an `always_nxdomain` zone for
each name in `conf/doh.list` (and all under it) into `options.conf`, in the
view `phone`, which only port 5335 has (hotspot devices, below, keep their
encrypted DNS), whatever "blocked names answer" says: Firefox turns its default DoH off only
on "no such domain" for `use-application-dns.net`. Browsers in automatic
mode then fall back to the phone's DNS. `options.conf` is rewritten at
every start and settings change, so an update has the zones at its first
start and the switch is an ordinary settings reload; the blocklist count
stays the lists'. The allowlist wins: a listed name it covers is left out,
a name it allows under a listed one gets a `transparent` zone. The view
answers before the lists do, so a name you block under such an allowed one is
in it as well, and a change to either list rewrites `options.conf` before its
reload. Apps that reach a server by its address still get
past (names only, the owner's choice).

**Apps without blocking** (`lib/apps.sh`, `src/approute.c`). Android's
resolver (netd) opens a lookup's socket as root and then hands it to the app
that asked with `fchown` (Android 11 and later). The firewall's `owner`
match looks at who opened a socket, so it never sees the app; policy
routing (`uidrange`) looks at who owns it now. For each uid of the packages
in `lists/apps.list` (each user's copy, read as the login app's are) there
is a routing rule, priority 5337: its port 53 looks in table 533753, which
holds one route, "local, and the source address is 127.53.53.7" (`::1` for
IPv6). The firewall then redirects the lookup to 5335 like any other, and
Unbound answers these two addresses from the view `apps` (`runtime.conf`),
which has none of the lists nor `options.conf`'s DNS-over-HTTPS zones. A
view shows nothing of the global local zones, `local-data` in `custom.conf`
included; Unbound's built-in ones are its own, but for the home network's,
left out (`nodefault`) so that these names go where `localnames.sh` forwards
them.

- The rules are only there with the redirect: set after it, removed before
  it (without it, they would lead to nothing). Android's network service
  empties the routing rules when it restarts; a maintenance pass puts ours
  back.
- `approute` sets them over netlink, because Android's own `ip` cannot match
  a port. A kernel before 4.17 cannot either, and takes such a rule for one
  about all of the app's traffic: `approute check` finds that out (by
  setting one that matches nobody and reading it back), and the page says so.
- A rule without the redirect leaves the app without any DNS, so none may
  outlive it: each pass without the redirect removes what is left
  (`run/apps.rules`, `run/login.rules` say there may be some), a repair that
  fails takes everything away, and where `approute` fails or is gone (an older
  version installed over this one) Android's `ip` removes them by priority
  and table. While apps are chosen, the IPv6 jump is looked at on every pass.
- With no app chosen nothing is asked of the kernel at all.
- Only the supervisor changes the rules: `app-add` marks `run/apps.changed`,
  wakes it and waits for its pass. Uids below 10000 (Android's own, shared)
  never get a rule.
- No protection against an app that wants past the lists: one that asks
  Unbound from 127.53.53.7, or over `::1`, is answered without them. It
  could as well bring its own encrypted DNS.
- An app that sends its own DNS packets from a socket bound to the phone's
  network address keeps that address, and the lists.
- The page takes names and icons from the manager (`getPackagesInfo`,
  `ksu://icon/`) where it has them.

`test_apps_kernel.sh` checks all this on a real kernel, in a network
namespace, with sockets opened and handed over as netd does.

**Hotspot devices** (`lib/hotspot.sh`; `HOTSPOT=1`, the default). Android
tells these devices to ask the phone, where its own DNS server (dnsmasq, uid
1052) forwards to the network's: lookups from the phone, which the redirect
takes. For devices with a DNS server of their own, and so that all of them
get the same answers, port 53 of what comes in by the hotspot's interfaces
goes to Unbound itself, on a second port, 5339. It has the lists, but not the
view `phone`, so these devices' own encrypted DNS works. dnsmasq's lookups are redirected to 5339 too, so a device
that comes before the rules, or a kernel without them, is still filtered.

- The interfaces: those with a routing rule of Android's for tethering
  (`iif`, priority 21000; 18000 up to Android 11), while
  `/proc/sys/net/ipv4/ip_forward` is 1. inotifyd watches that file, which
  Android writes as a hotspot starts and ends, and wakes the supervisor;
  after a change it looks again every 2 s, five times.
- Unbound listens on loopback only. IPv4: nat PREROUTING sends the lookup to
  127.0.0.1:5339, and the interface gets `route_localnet`, without which the
  kernel drops it. That would let a device talk to everything on the phone's
  127.0.0.1, so mangle PREROUTING first drops what it sends to or from
  127.0.0.0/8 itself; no mangle table, no IPv4 rules. IPv6: to [::1]:5339,
  by the interface's `local ::1` route (`redirect_linklocal`, above).
- Unbound's answers leave from 127.0.0.1 and ::1, and a VPN on the phone
  takes what the phone's own sockets send. Routing rules (priority 5339)
  send what comes from these addresses to the tables Android has for the
  hotspot's networks, read from its own rules for what leaves by these
  interfaces (`oif`): 97, "local_network", and since Android 17 one of each
  interface's own (97 is empty there).
- Since Android 13 its firewall drops what leaves the phone from ::1
  (`fw_OUTPUT`), and an answer gets the address the device asked only after
  the firewall. ip6tables filter OUTPUT first lets those answers out (from
  port 5339, `--ctstate DNAT`); where that rule cannot be had, no IPv6 rules.
- Android forwards IPv6 in tc, before the firewall (priority 2). A tc rule of
  priority 1 has port 53 leave that path. IPv4 needs none: Android adds an
  IPv4 flow only once it was forwarded, and these are not.
- All of it goes before the redirect goes, and `route_localnet` back to 0
  where we set it. With `HOTSPOT=0` dnsmasq is let past instead.
- Unbound's ports refuse nobody by address (`interface-action`, an
  `access-control` for loopback only): what reaches them came through these
  rules. An `access-control` for everyone would go before the port's view.

`test_hotspot_kernel.sh` (a real kernel: a device in a network of its own,
Android's routing rules of either kind, its firewall rule for ::1, a VPN, the
fast path) and `test_ctl_hotspot.sh` (the
supervisor) test it.

**Local networks on Android 17** (`lib/localnet.sh`, `src/localnet.c`). Its
packet filter (`bpf/progs/netd.c`, `is_local_network_access_blocked`) lets a
socket exchange packets with a local network, the Wi-Fi's or a hotspot's,
only if its user is root or `system`, holds ACCESS_LOCAL_NETWORK, or has an
exception for that address. Android 16 let every user below 10000 through.
The DNS servers a network announces stay open to everyone, on ports 53 and
853 (`addLocalDnsesToBpfMap` in ConnectivityService), so local names and the
fallback need nothing more. But Unbound's user, 3003, holds nothing: it can't
ask a DNS server at home that the network doesn't announce, and hotspot
devices' lookups over TCP hang. (UDP ones work, as root opened that socket; a
TCP connection belongs to whoever accepted it.) Nor can a blocklist be
downloaded from a server at home: downloads run as `nobody`.

- **Exceptions** are in a BPF table of Android's,
  `/sys/fs/bpf/netd_shared/map_netd_local_net_uid_host_allowlist_map`: this
  user may reach this address, or everything, on this interface. Android makes
  them for an app whose owner picked a device for it, and lets nobody else ask
  for one (`allowLocalNetAccess` refuses all but `system_server`). So
  `localnet open UID WHAT...` writes them: it looks up where each address is
  off limits (`map_netd_local_net_access_map`), makes those exceptions, and
  takes any other of that user's away.
- **Before Android 17 nothing of this is done**, whatever tables there are
  (`keeps_users_off` asks for the version). Android 16 has the list of local
  networks from the start, and every one of these tables once Google Play has
  updated that part of Android. But its filter keeps no user below 10000 off,
  and the updated one asks these tables on Android 17 alone.
- **What is open.** For 3003: each server that may be on a local network and
  that the configuration names by address (`localnet_servers`, whenever
  `unbound.conf` is written: your own servers in the settings, and
  `forward-addr`, `stub-addr`, `primary` and `master` in `custom.conf`), and a
  hotspot's interface while `hotspot.sh` has rules for it. For `nobody`: a
  list's server while that list downloads (`home_server_open`; its curl is
  told to use that address for that host). Not covered: a server that
  `custom.conf` names by host name, and a list's server at home known only by
  a public IPv6 address.
- **A hotspot's interface is opened for root, too,** though the filter lets
  root pass anyway. A device's connection belongs to root, who opened the port,
  until Unbound accepts it. The filter looks only once whether there is an
  exception for a connection, for whoever owns it at that moment, and goes by
  that from then on (`is_local_net_access_allowed_cached`). If the device's
  question came in before Unbound had accepted, it found none, and held back
  Unbound's answer: on the emulator more than half of these lookups hung.
- **When.** Android deletes what is there for a network that ends, and all of
  it as its system process starts. So the supervisor runs `localnet open` on
  each pass while something is open. Away from home, where nothing it wants is
  off limits, it runs it only when the network has changed, and at maintenance.
  netd rewrites `/data/misc/net/rt_tables` as a network comes up or goes:
  `inotifyd` watches it if Unbound has a server at home, and the supervisor then
  looks every 2 seconds for a while, as Android fills its list of what is off
  limits a moment later. Unbound is told to forget who did not answer
  (`flush_infra all`) when something was opened.
- **The safety net.** While an exception is there, the supervisor keeps an eye
  on Android's system process. Once that has ended, the exceptions go at once.
  When there is one again, Android's log tells whether the old one crashed (a
  fatal exception, a fatal signal or the watchdog, with its pid). Not before: a
  phone that shuts down ends that process, too, and soon after its log. If it
  crashed, or the log can't be read, `/data/adb/unbound/localnet.off` says when
  and why, and there are no exceptions from then on, reboots and updates
  included, until the owner presses "Allow again" on Home (`ctl.sh
  localnet-allow`). A restart on purpose logs nothing of the kind, and they come
  back.
- **Why exceptions don't crash Android.** It goes through that table only when
  a network ends (`removeLocalNetHostAllowlistForInterface`), looks at each
  key's interface, and deletes by key. The keys come from the kernel; what an
  entry says comes from a copy of Android's own, which has none of ours. Only
  `dumpsys connectivity trafficcontroller` looks at that, and is ready for
  it: it prints "Entry is deleted while dumping" for each of ours. This was
  read in the branches `android17-release` and `android17-qpr2-release`, and in
  the code of the owner's phone: phones get newer versions through Google Play
  (`/apex/com.android.tethering/javalib/service-connectivity.jar`).
- **Never make a block in the table of permissions,**
  `map_netd_uid_permission_chunk_map` (who holds what: blocks of 1152 users, 7
  bits each, 9 users in a 64-bit word). Android has a copy of this one, too
  (both are a `SingleWriterBpfMap`), but here it needs what is in it: for a
  block that it did not make it gets null, and
  `BpfNetMaps.forEachUidPermission` dies of that on every removal of an app;
  `system_server` goes with it. 3003 is in block 2 (2304 to 3455), which
  Android doesn't have, so r7 made one: the phone restarted its interface
  whenever an app was removed. `localnet clear`, at the supervisor's start,
  takes that block away: after an update without a reboot it could still be
  there.

`test_localnet_kernel.sh` (real tables, and the filter's own rules),
`test_ctl_localnet.sh` (the supervisor) and the emulator on Android 17 test it.
There, the runner is the server at home: a DNS server and a list server at
10.0.2.2, which the Wi-Fi does not announce. It turns Wi-Fi off and on, runs
a hotspot, and installs and removes an app, also after a hot install over r7's
block, and checks that `system_server` lives. Its last steps restart Android's
system process on purpose, and then crash it the way r7 did, by putting r7's
block back and removing the app: the exceptions have to come back after the
first, and to stay away after the second. (Should an Android live through
r7's block one day, the test says so in a note.)

**Wi-Fi login pages** (`lib/login.sh`, `src/approute.c`). Often only the
Wi-Fi's own DNS server knows the page to sign in on, so the login app's
lookups go past Unbound, to the server Android asks on the network it asks
on; IPv4 servers only (IPv6: below). As above, a routing rule per uid (priority 5336,
table 533754) has them sent from an address of ours, 203.0.113.53. It has to
be one that may leave the phone, so not from 127.0.0.0/8: `approute` makes
it local with a route in the `local` table, and no interface shows it. Then:

- mangle `UNBOUND_LOGIN`, from OUTPUT, sets mark bit 21 on what comes from
  there and was opened by root (netd) or the login app, or has no socket any
  more (a connection's last packets; without them the server keeps it open).
  When a packet's mark changes the kernel routes it again, by the rest of
  the mark, with which netd chose the network. That second look must not end
  at our rule again, so the rule leaves out what has the bit (`fwmark
  0/0x200000`). Without that it only works because no kernel so far looks at
  the uid then; since 5.15 it does look at the port. netd does not use bit 21.
- nat `UNBOUND_DNS` returns what has the address and the bit, before the
  redirect. An app may use the address but cannot set a mark, so it ends at
  Unbound; so does the login app when the marking rules are lost.
- nat `UNBOUND_LOGIN`, from POSTROUTING, gives it the network's own address.

Over IPv6 there is no such way: the kernel takes no source address there that
no interface has, and one on an interface can be seen by apps. Android lists a
Wi-Fi's IPv6 servers before its IPv4 ones (`IpClient.assembleLinkProperties`)
and stops at the first answer (`res_send.cpp`), so on a Wi-Fi with both, the
login app would always get Unbound's. While IPv6 is redirected, its lookups to
any IPv6 server therefore fail at once (a rule per uid, priority 5336, port 53:
unreachable), and Android goes on to the IPv4 server. On a Wi-Fi that hands out
IPv6 servers alone, the login app then gets no answer. Without IPv6 NAT nothing
is redirected, and it asks the IPv6 server itself.

Since Android 16 the page can open in the default browser instead (a "custom
tab"): when Google turned that on for the phone or for everyone, or the Wi-Fi
asks for it. The lookups would be the browser's then, and go to Unbound. So
while DNS is redirected the module has Android's flag for it at -1, which is
"off in any case" to the login app (`isFeatureNotChickenedOut` in
`CaptivePortalLoginActivity`): `device_config override captive_portal_login
captive_portal_custom_tabs -1` (`logintab_*` in `lib/login.sh`). An override,
which Android has since 15, is the phone's own value: Google's are kept beside
it and count again after `clear_override`, which is done when the redirect is
turned off, on Stop, and when the module is disabled or removed.
`LOGIN_TAB_OFF` in `settings.conf` notes that the override is ours; someone
else's stays, and is not taken back. Android's rescue mode can empty such
values, so maintenance passes look again (one short call).

Android's DNS cache is one per network, for all apps: what the Wi-Fi's server
told the login app, other apps get from there until it runs out (the server
says how long) or the phone leaves that Wi-Fi. That is so without the module
too. Android never empties it after a sign-in, and offers no command for it.

They go in after the redirect, the routing rules last, and out before it, the
routing rules first. `login_sync` looks at them on maintenance passes and
after a repair, and `redirect_apply` rebuilds them. Where the kernel cannot do
it the login app stays on Unbound, as every app: its page then loads once
the network DNS fallback starts, or never with falling back off.
`test_login_kernel.sh` (a real kernel, two networks chosen by mark, each with
its own server) and `test_ctl_login.sh` (the supervisor) test it.

**Backup and restore.** `lib/backup.sh`. One text file in Download (its
format is in `docs/superpowers/specs/2026-12-22-backup-restore-design.md`).
Apps with file access can write there, so it is data from outside: root
never opens it by path but has `dropexec read` do so as Android's media user
(1023), into `run/restore.PID`, where `backup_read` checks every line with
the functions that check the WebUI's input. What is not valid is left out
and listed as a note in the preview, which also shows `custom.conf`'s lines;
`backup-show` gives the file's checksum and `backup-restore NAME ID` refuses
another file. With the storage full it stops before anything is changed:
`_backup_need_room` while reading, `backup_files` before the files are replaced, and
going back moves the kept files, which needs no room. The restore itself is a
settings change like the rest (`apply_with_rollback`), with the lists among
the files that go back when Unbound does not come up. Locks: `apply`, then
`update` while the files change, then `apps` for that list. A new setting is
in the backup by being in `SETTING_KEYS`; something else that is the
owner's choice needs a section in `backup_write`, `backup_read` and
`_restore_install` (an older module leaves an unknown section out, so the
version number stays unless a section changes its meaning).

**Sandbox.** Unbound runs chrooted in `/data/adb/unbound` as uid 3003
(`inet`), which may write only `var/` (the trust anchor). Downloads and
`unbound-anchor` run as uid 9999 with only the `inet` group, through
`dropexec`. Root never follows anything the Unbound user could have placed.
`dropexec run` also gives the program fixed limits it cannot raise (soft and
hard alike, except CPU time):

| Limit | Value |
| --- | --- |
| `RLIMIT_CORE` | 0 (no core files) |
| `RLIMIT_CPU` | 120 s soft (SIGXCPU, exit status 152), 125 s hard (SIGKILL, in case SIGXCPU is ignored; with both at 120 Linux sends only SIGKILL, 137) |
| `RLIMIT_DATA` | 256 MiB |
| `RLIMIT_FSIZE` | 128 MiB (over it the program is killed: exit status 153) |
| `RLIMIT_NOFILE` | 128 |

There is no `RLIMIT_AS` (a program that maps its libraries needs more
address space than it uses) and no `RLIMIT_NPROC` (it counts every process of
the user). `limit_words` in `lists.sh` turns 152 and 153 into the messages
shown for a failed list download or trust anchor update.

A `custom.conf` that sets `username`, `chroot`, `directory`, `pidfile`,
`logfile`, `do-daemonize`, `port`, `interface` (or `interface-automatic`,
`interface-automatic-ports`), `include`, `include-toplevel` or
`remote-control` is refused when saved and left out if edited by hand, and
`unbound.conf` sets the scalar ones again after it. After a hand edit of
`custom.conf`, run `ctl.sh restart`.

**Settings.** A change rewrites the generated config and has the running
Unbound reload it, keeping the cache (`apply_reload` in `ctl.sh`); it
restarts Unbound instead when it is not answering, when it would listen
elsewhere, or while a list update runs. A change Unbound cannot load is
rolled back, with Unbound's reason shown. Turning rebind protection on, or
changing its exceptions (`REBIND_ALLOW`, a comma-separated line in
`settings.conf`; a `private-domain` each in `options.conf`, written also with
the switch off, for `private-address` lines in `custom.conf`), empties the
cache.

**Health check and network DNS fallback.** While the redirect is on, the
supervisor reads Unbound's counters every minute. When most lookups fail, or
hardly any gets an answer (`health_suspect`), it asks Unbound for a random
`.com` name it cannot have cached (`dropexec probe`). If Unbound cannot answer
and Android has a network, Unbound is switched to the network's own DNS servers
(`unbound-control forward_add`, DNSSEC failures let through) and keeps blocking.
A second, short-lived "test" Unbound on port 5336 checks from time to time
whether the main one could resolve on its own again. If the network's servers
fail too, the redirect is held off, so apps use the network's DNS without
blocking. With the fallback setting off, DNS fails on such a network until
Unbound can resolve. The reason shown (`health_why`) depends on the
resolver: with DNS-over-TLS it says the network may block encrypted DNS.

**A network that swallows DNS, a slow one, and a dead spot.** Where a network
drops foreign DNS without a word, lookups do not fail, they get no answer:
Unbound goes on asking for minutes. So `health_suspect` also compares the
lookups with the replies to them (`total.num.recursivereplies`, less the
SERVFAILs, which are counted there too): one in five or less is trouble. On a
slow network few replies are counted as well, because Unbound does not send one
that took it longer than `discard-timeout` (1.9 s); the app asks again and gets
it from the cache. But the records arrive, and `rrset.cache.count` grows: then
it is no trouble. Without that second look every slow network would be
suspected.

A dead spot looks the same as a network that swallows DNS, and falling back is
no use there. `_health_confirm` tells them apart: it asks the network's own
servers itself (`health_ask_network`; as Unbound's user, whom the redirect
leaves alone). If they answer and Unbound does not, it falls back at the first
look. If nobody answers, the redirect is held off only after three looks in a
row, and Unbound is not switched to those servers: that, and back, empties its
cache. (In the fallback one such look is enough: there it asks those servers
already.) Every look asks the network's servers before it asks Unbound for the
last time. The other way round, a connection that comes back in between looks
like a network that lets lookups through to its own servers only.
While the redirect is held off nothing is blocked, so the network's servers are
asked again every 30 s, and as soon as one answers, Unbound is looked at again.
Where Android names none that Unbound can use (link-local ones only, say), they
cannot tell: then lookups that fail count as a network that refuses them, at the
first look, and lookups without an answer as a dead spot.

**Servers that do not answer.** Unbound waits twice as long for a server each
time it does not answer, by default up to two minutes, and then does not ask it
at all until what it knows of the server runs out (`infra-host-ttl`, 15
minutes). In a dead spot, where packets vanish without an error, that happens to
every server it tries: the only ones there are where it forwards (encrypted DNS,
a DNS server at home), those of the sites that apps keep asking for with
Recursive. Lookups then went on failing long after the network was back. Over
DNS-over-TLS a connection keeps the limit it was started with, too:
`flush_infra` does not close it, and new questions for that server join it while
it is still being set up. The health check makes Unbound forget all that, but
only once it has found trouble, and it looks once a minute.

So `unbound.conf` says `infra-cache-max-rtt: 12000` (it waits 12 s at most) and
`infra-keep-probing: yes` (a server that seems down is tried again and again,
one question at a time). A server that answers is always preferred, so one that
is down for good costs nothing while another of the same site answers. A site
whose servers are all gone does cost something: lookups for it always wait until
the app gives up (some 20 s), while Unbound with its own limits says SERVFAIL at
once after some minutes. Never the limit alone: servers would be given up
after less than a minute in a dead spot instead of some minutes. Why 12 s: from
there on Unbound asks a server only one question at a time anyway, versions
before 1.23 do not try again with a lower limit, and with 8 s nothing resolves
over DNS-over-TLS on a network that needs 3 s for a round trip (it takes three
of them until the first answer). `tests/test_unbound_live.sh` pauses a
DNS-over-TLS server until Unbound counts it as down, and lets it go on. To try
this by hand, packets must vanish on their way in (`iptables` in `INPUT`): what
is dropped on the way out, UDP reports at once, and Unbound does not count what
it could not even send. So no network at all (airplane mode) does no harm, and
the emulator's `cut_unbound_except` is no dead spot for Recursive.

**Name servers' IPv6 addresses, where IPv6 does not work.** Most name servers
have an IPv4 and an IPv6 address. Unbound picks one of those within 400 ms of
the best, and takes 376 ms for one it knows nothing of. On a network without
IPv6, a packet to an IPv6 address cannot be sent, so nothing is ever known of
it. Once Unbound waits longer than 776 ms for each IPv4 address of a zone,
because of timeouts in a dead spot or because the network is slow (its first
guess is three times the first round trip), only the IPv6 ones are left: it
tries each five times, 65 times in all for `.com`. But by default it gives a
lookup up after 32 tries (`max-sent-count`). With Recursive, new names then
failed until the health check made Unbound forget all that, and on a slow
network soon again after it. Where IPv6 is there but gets nowhere, the tries
count, and add up: with those for the servers' own names and for DNSSEC, some
sites need more than the 200 that Unbound allows a lookup in all
(`max-global-quota`), and if those run out while a zone's keys are looked up,
every lookup in that zone fails for a minute.

So `unbound.conf` allows 80 and 1000, and Recursive asks IPv4 addresses first
(`prefer-ip4`, in `options.conf`): nearly every server has one, IPv6-only
networks mostly bring IPv4 along (464XLAT), and where they do not, IPv6 is still
tried. Not for encrypted DNS, whose few servers are your choice. A lookup from a
dead spot can now go on for a minute or more after it, asking dead addresses for
up to 12 s each, and new questions for the same name wait for it. So before the
health check asks Unbound for the last time, Unbound drops the lookups it is
working on (`flush_requestlist` in `health_probe`); the apps ask again. Ubuntu
24.04's Unbound, which the tests run, does not know `max-global-quota`
(`for_host_unbound` in `tests/lib.sh`).

**Fail closed.** With the fallback setting off (`NETWORK_FALLBACK=0`), DNS
also fails while Unbound is not running. The supervisor then keeps the
redirect instead of removing it (`fail_closed` in `daemon.sh`; logged once
per outage: `redirect: kept while Unbound is not running (falling back is
off)`), and applies it at its start, before Unbound answers. Where IPv6 NAT
is missing, IPv6 DNS is rejected by the filter-table chain `UNBOUND_DNS6`
(`run/redirect.v6` holds `blocked`, `ctl status` says `"ipv6":"blocked"`);
a failed build is remembered in `run/v6.failed`, logged once and retried on
maintenance passes. A hot install's takeover keeps the redirect too
(`run/takeover`, `all_down keep`). A chain already in place, its jump live,
is never emptied to be rebuilt: the new rules go in after the old ones,
which are then deleted from the last up (`_chain_open` and `_chain_close` in
`redirect.sh`). Stop, a disabled or removed module and `REDIRECT=0` (the
Action button) still remove everything. Changing the switch does not reload
Unbound: it wakes the supervisor and asks for a health recheck.

**Hide server name.** Some networks let port 853 through but cut any TLS
connection whose hello names a known DNS server (SNI). `HIDE_SNI=1` writes
`tls-use-sni: no` to `options.conf` (encrypted resolvers only). Unbound
still checks the certificate against the name after `#`. Cloudflare and
Quad9 present a valid certificate without SNI; ControlD refuses the
connection, and NextDNS-style servers that pick the account by name fail.
To check a network by hand, as root (exit 35 means the name was cut off):
`$BIN/dropexec run 3003 3003 3003 $BIN/curl -sk -o /dev/null
--connect-to dns.quad9.net:853:9.9.9.9:853 https://dns.quad9.net:853/`,
then the same with `example.com` as the name.

**Hiding the name by itself** (`lib/hidename.sh`). `HIDE_SNI=0` does not mean
the name is always sent. When the health check finds that Unbound cannot
resolve with an encrypted resolver, it switches to the network's DNS as usual
and starts `netcheck`; the end of that check (`run/netcheck.new`) wakes the
supervisor (`hidename_act`). Where the check blames the name (`sni`) or could
not tell (`fail`, `intercept`), the test Unbound is asked without it
(`test_unbound_check hide`, `test-options.conf`), and if that resolves,
`run/hidename` holds `NET on`, `write_options_conf` writes `tls-use-sni: no`
and Unbound is reloaded, its cache kept. It is a guess that is proven, not a
setting: it ends on another network (`hidename_tick`, noticed as local names
notice one), when Unbound cannot resolve with it either (`hidename_failed`),
at a new supervisor, and when the user hides the name or chooses Recursive.
Where hiding does not help, or nothing connects (`port`), the file holds
`NET blocked`: the network blocks encrypted DNS. That is only said where
something else works there (1.1.1.1 told the time over HTTPS, or the
network's DNS answers) and the network does not wait for a sign-in; it goes in
the status, the module list and the Network page, and as a notification at
once (`dotblocked` in `problem_tick`, without the ten minutes the others
wait). Each failing look starts a new check, but a check that ends never
starts a look of its own, so they cannot chase each other. Tests:
`tests/test_ctl_hidename.sh`; `tests/test_unbound_live.sh` puts a real Unbound
behind `tests/snicut.py`, which cuts TLS by the name; the emulator does it
with `iptables -m string`.

**WebUI.** One page, `module/webroot/index.html`: every tab and every page of
one is a `section` in it, and `nav.js` shows the one named after `#`
(`settings/dns`). The history holds Home, a tab and a page of it at most, so
Back goes up, not through every tab looked at. Each tab has a script of its
own in a function scope (`file://` loads no ES modules, and there is no build
step). In `common.js`, `live` has one reader per kind of state (`status`,
`network`, `blocked`, `lists`, `settings`): each is a root command, so it
says on which pages it is needed and how often, and is read only there, one
at a time; the tabs draw from it (`live.status.draw(fn)`). `act()` runs what
applies at once, in turn, and reads anew afterwards. Settings with an Apply
button are one form over several pages (`settings.js`); when the settings are
read anew, only fields without a change of their own follow. A new setting
needs one control with its key as `name`: under `#settings-form`, with the
key in `KEYS`, or elsewhere with `setNow()` (a test counts them).

**Network page.** `ctl.sh network` gives the WebUI's Home and "This network"
everything as JSON, including the one line on Home (`summary`), from
`dumpsys connectivity` (`netdns_read` also reads the default network's
transports and capabilities), run/netdns and run/bypass, module.log and
the last check. `ctl.sh netcheck` (`lib/netcheck.sh`) checks the
encrypted servers the way the by-hand check above does, as Unbound's
user with the CA bundle on fd 3 and no ALPN (as a DNS-over-TLS client):
at most two servers, of two providers (the last two parts of the TLS name;
IPv4 first), with the name and, when that fails or the name is hidden,
without it. Where all servers are one provider's and none gets through,
1.1.1.1 is tried too (`control=`): if that works, it is the server that does
not answer, not the network that blocks (verdict `servers`). With no bundle the
name is still sent but no certificate checked (`ca=0`, `"certs":false`,
said in the verdict's text). Plus the phone's clock against the Date header of
https://1.1.1.1/. It writes run/netcheck with the network id, and the
page ignores a check from another network. The supervisor starts it in
the background at each look that finds Unbound cannot resolve with an
encrypted resolver, and acts on what it says (see above). Tests: `tests/test_netcheck.sh` (fake curl answers
per host from `$STUB_STATE/tls/HOST`).

**Local network names.** With `LOCAL_NAMES=1`, on Wi-Fi or Ethernet (not
VPN), the supervisor sends the local zones (`lan.`, `home.arpa.`,
`internal.`, `home.`, `localdomain.` and the private reverse zones) to the
network's DNS servers (`lib/localnames.sh`, at most four of them). It
does this at runtime with `unbound-control forward_add`, so changing the
setting never reloads Unbound. Unbound's own `home.arpa.` and private
reverse zones would answer first, so they are lifted (`local_zone_remove`,
put back with `local_zone ... static`) while the forward is there. The
order is fail-closed: forward first, then lift; put the zones back before
the forward goes. What is applied is kept in `run/localnames`, and the
supervisor redoes it after a reload, which drops it. Each reload also
marks `run/localnames.reload` before it starts, and nothing is lifted
while that is there. The marker is checked again after each lift: if it
appeared meanwhile, the reload may have landed first, so the zone is put
back until the supervisor's next pass makes every zone again. A domain the network announces (DHCP domain) is
forwarded too, only if `dropexec prove` asks the running Unbound and gets
NXDOMAIN with the AD bit: DNSSEC then proves the name does not exist
publicly. Each change flushes the local zones from the cache. A zone that
`custom.conf` sets up itself (a `forward-zone` or `stub-zone` of that
name, a `local-zone` or `domain-insecure` for it: `custom_zones` in
`lib/fallback.sh`) is left alone: never forwarded, lifted or put back, so
it goes where `custom.conf` says on every network. `options.conf` always
lists the fixed zones as `private-domain`, so their local addresses get
through rebind protection, whether it is on in Settings or set with
`private-address` lines in `custom.conf` (without those, the lines do
nothing); with it on in Settings, also each announced domain that is
forwarded. Reverse answers need no such line. They are lines in
`options.conf` because `unbound-control set_option private-domain` has no
effect while Unbound runs.

**Blocklists.** Lists are downloaded, parsed (`lib/blocklist.awk`) and
merged (`lib/merge.awk`) into `blocklist.conf`, which Unbound reloads,
keeping its cache. The last blocklist Unbound loaded is kept; a new one it
cannot load is replaced by it, and after three failed starts in a row the
supervisor tries that one, then none, until the next list update.

**Saved cache.** `lib/cachesave.sh` saves Unbound's `dump_cache` to
`run/cache.dump` whenever Unbound stops on purpose and every 30 minutes,
and loads it at each start through `lib/cacheage.awk`, which lowers every
TTL by the time since the save (`load_cache` restarts countdowns). The
file's first line names the Unbound version and the save time; the file's
own time is not used, as a copy from a backup changes it. A file from
another Unbound version, or one the ageing does not understand, is
deleted, not loaded. `unwanted-reply-threshold` (10 million) makes Unbound
empty its own cache and log "unwanted reply total reached threshold" when
a spoofing flood is seen; `unwanted_scan` looks for that text in the new
lines of `log/unbound.log` (position in `run/unwanted.pos`) at each
maintenance pass, before each save, before each load and before the log is
rotated, and on a hit deletes the saved cache and notes the time in
`run/unwanted.last`.

**Blocked lookups.** With `LOG_BLOCKED=1`, `ctl.sh` runs
`unbound-control set_option log-local-actions: yes` (no reload), so Unbound
logs each lookup answered by a local zone. The supervisor folds the new
lines of `log/unbound.log` into the tally `log/blocked` through
`lib/blocked.sh` and `lib/blocked.awk`, remembering its place in
`run/blocked.pos`; only `always_nxdomain` and `always_null` zones count, and
the tally keeps the 500 most recently blocked names. A filter keeps these
lines, and the other local-zone answers `log-local-actions` writes (not the
`inform` types), out of every view of Unbound's log (the Log card, `diag`,
the error text of a failed reload, `unbound.log.1`). Rotation folds the log
into the tally first, under the same lock, again just before the log is
emptied, and counts the blocked lines of the tail it keeps (past that
fold, so none twice). `ctl.sh blocked` prints the
tally as JSON and `blocked-clear` empties it.

**Trust store.** `lib/trust.sh` builds `run/ca.pem` from the first system
store folder (`/apex/com.android.conscrypt/cacerts`, else
`/system/etc/security/cacerts`), every file `<hash>.<n>`, less the
certificates turned off in Android's settings: Android keeps a DER copy of
each in `/data/misc/user/<n>/cacerts-removed/`, one folder per user, named
like the store file. The bundle is rebuilt when the names, sizes and times
of those files change, or when `run/ca.pem` is not the file the last build
wrote (`run/ca.stamp`: line 1 the inputs' fingerprint, line 2 the bundle's
`cksum`; an old one-line stamp rebuilds once), never on a timer. The supervisor
checks every maintenance pass (5 minutes) and installs the bundle for
Unbound (`ca_tick`). With DNS-over-TLS (not recursive) it also restarts
Unbound, not reloads it: a reload rebuilds Unbound's outgoing TLS context
only when `tls-service-key` is set and its files changed, and a fast reload
only when the `tls-cert-bundle` path changes, so a running Unbound would
keep the old bundle. The restart takes the `apply` and `update` locks (busy: next pass),
saves the cache and has the supervisor start Unbound the normal way, which
loads it back. `run/ca.started` keeps the `cksum` of the bundle the running
Unbound started with, so a DNS-over-TLS Unbound that started on an older copy
(installed under recursive, then switched by a reload) is restarted too;
one that started with no copy (no `ca.started`) counts as stale once there
is one. Before the restart, `options.conf` is written again if it lacks the
`tls-cert-bundle` line (written while there was no copy).

**Files** (all under `/data/adb/unbound`):
- `settings.conf`, `custom.conf`, `forwarders.list` and `lists/`: what the
  user configured;
- `unbound.conf`, `options.conf`, `runtime.conf`, `blocklist.conf`:
  generated;
- `var/root.key`: the trust anchor, the only file the Unbound user writes;
- `run/`: root-only state (pids, locks, flags, the control socket, the
  saved cache);
- `log/`: the module's and Unbound's logs, and `blocked`, the record of
  looked-up blocked names.

Removing the module deletes the folder, restores Private DNS, and lets Android
choose again where sign-in pages open.
