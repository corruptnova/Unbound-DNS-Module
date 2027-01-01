# The supervisor, settings and the WebUI

- [Shell](#shell)
- [Supervisor](#supervisor)
- [Settings](#settings) and [custom.conf](#customconf)
- [WebUI](#webui)
- [Files](#files), and [what is in run/](#what-is-in-run)

## Shell

Every script runs under the root manager's busybox ash, whatever started it.

- `ctl.sh` switches to it by itself. The WebUI starts it with `/system/bin/sh`,
  and `sh` on `PATH` (which `nohup` runs) is Android's own mksh. That one reads
  some patterns otherwise: an unquoted `|` is an alternative there.
- To know what it runs under, `ctl.sh` looks at `/proc/$$/exe`, not at a
  variable. An inherited one once kept a supervisor started by a hot install
  under mksh, where a loop never ended.

## Supervisor

`ctl.sh daemon` (`daemon_main` in `lib/daemon.sh`) starts Unbound and keeps
everything around it in step. It looks at everything once every 30 s: a pass. A
command that changes something wakes it for one at once. Every 5 minutes a pass is
a *maintenance pass*, which also looks at what rarely changes.

- **What it looks after:** the redirect, the health check, the status line in
  `module.prop`, notifications, scheduled list refreshes, statistics and the
  saved cache. `service.sh` starts it at boot.
- **Unbound** runs in the foreground, chrooted in `/data/adb/unbound`, as uid
  3003, on `127.0.0.1@5335`. A keeper, a child of the supervisor, starts it,
  waits for it, and wakes the supervisor when it ends.
- **Waking it.** The WebUI and the Action button run `ctl.sh` commands. These
  write `run/wake` and cut short the sleep between two passes.
- **No signal handlers while it runs.** Once a signal with a trap has arrived,
  busybox 1.38's ash goes round forever in `read` at full CPU. That is what the
  keeper is for. SIGUSR1 (how older versions wake it) is ignored, and SIGTERM
  has it exec a fresh shell in the same process for its cleanup (`ctl.sh
  daemon-exit`).
- **After a hot install** (an update without a reboot) `ctl.sh takeover`
  replaces the old version's supervisor with this one's. `hotinstall.sh`, run
  by the root manager, calls it.

**Locks** in `run/` keep list updates and settings changes from running at once.

- A lock is a folder holding its holder's pid. A waiter takes it over only when
  the holder is gone (no live `ctl.sh` with that pid, or no pid for 10 s), one
  waiter at a time.
- Whoever writes the pid file (with noclobber) holds the lock, not whoever ran
  `mkdir`: the uutils `mkdir` before 0.11 says it made a folder that another
  made at the same moment.

## Settings

A change rewrites the generated config and has the running Unbound reload it,
keeping its cache. If Unbound refuses it, the old config comes back, and the
WebUI shows Unbound's reason.

- `lib/settings.sh` has every setting (`SETTING_KEYS`): its default, what it may
  be, and what it writes. `apply_reload` in `ctl.sh` applies a change.
- Unbound is restarted instead when it is not answering, when it would listen
  elsewhere, or while a list update runs.
- Some settings leave Unbound's config alone:
  - `NOTIFY` and `CACHE_KEEP` (both on) are read by the supervisor and `ctl.sh`
    only.
  - `NETWORK_FALLBACK` (on) is for both fallbacks. Changing it wakes the
    supervisor and asks for a health recheck.
  - `LOG_BLOCKED` (off) is set with `unbound-control set_option
    log-local-actions`.
  - `LOCAL_NAMES` (on) is applied with `forward_add`: see
    [Local network names](home-network.md#local-network-names).
- Turning rebind protection on, or changing its exceptions, empties the cache.
  The exceptions are `REBIND_ALLOW`, a comma-separated line in `settings.conf`.
  Each is a `private-domain` in `options.conf`, written also with the switch
  off, for `private-address` lines in `custom.conf`.

### custom.conf

The user's own lines for Unbound. It is refused when saved, and left out if
edited by hand, when it sets one of these: `username`, `chroot`, `directory`,
`pidfile`, `logfile`, `do-daemonize`, `port`, `interface` (or
`interface-automatic`, `interface-automatic-ports`), `include`,
`include-toplevel` or `remote-control`. `unbound.conf` also sets the ones that
take a single value again after it. After an edit by hand, run `ctl.sh restart`.

## WebUI

One page, `module/webroot/index.html`. Every tab, and every page of one, is a
`section` in it; `nav.js` shows the one named after `#` (`settings/dns`).

- **Back** goes up, not through every tab looked at: the history holds Home, a
  tab and a page of it at most.
- **One script per tab,** each in a function scope: `file://` loads no ES
  modules, and there is no build step.
- **Reading.** In `common.js`, `live` has one reader per kind of state
  (`status`, `network`, `blocked`, `lists`, `settings`). Each is a root command,
  so it says on which pages it is needed and how often, and is read only there,
  one at a time. The tabs draw from it (`live.status.draw(fn)`).
- **Doing.** `act()` runs what applies at once, in turn, and reads anew
  afterwards.
- **Settings with an Apply button** are one form over several pages
  (`settings.js`). When the settings are read anew, only fields without a change
  of their own follow.
- **A new setting** needs one control with its key as `name`: under
  `#settings-form`, with the key in `KEYS`, or elsewhere with `setNow()`. A test
  counts them.

## Files

All under `/data/adb/unbound`:

| File | What |
| --- | --- |
| `settings.conf`, `custom.conf`, `forwarders.list`, `lists/` | what the user configured (`lists/mirrors.list`: each list's mirrors) |
| `unbound.conf`, `options.conf`, `runtime.conf`, `blocklist.conf` | generated (`blocklist.made`: what the last was made from) |
| `hidename.known` | [networks remembered](networks.md#networks-remembered) for blocking encrypted DNS by the server's name; for root only |
| `var/root.key` | the trust anchor, the only file the Unbound user writes |
| `run/` | root only: pids, locks, flags, the control socket, the saved cache (below) |
| `log/` | the module's and Unbound's logs, and `blocked`, the record of looked-up blocked names |
| `localnet.off` | when and why Android 17's exceptions are off ([local networks](home-network.md#local-networks-on-android-17)) |

Removing the module deletes the folder, restores Private DNS, and lets Android
choose again where sign-in pages open.

### What is in run/

The files that say something. Beside them there are `NAME.lock` folders (locks),
`NAME.failed` (this failed; keeps it from being logged on every pass) and
short-lived working files.

| Subject | Files |
| --- | --- |
| The supervisor | `daemon.pid`; `wake`: look now; `daemon.sleep`: pid of the sleep that a wake cuts short; `daemon.watch`: inotifyd's pid; `stop`: asked to stop; `restart`: start Unbound again at once; `takeover`: a hot install is changing supervisors |
| Unbound | `unbound.pid`; `unbound.listen`: where it listens and sends from (`listen_changed`); `unbound.stopped`: the pid that was stopped on purpose; `start_error`: why it did not start; `settings.reloaded`: settings were applied by a reload; `custom.refused`: which locked option `custom.conf` sets |
| Blocklist | `blocklist.good` (and `.count`): the last one Unbound loaded; `blocklist.starting`: the one it is starting with, so it is not up yet; `blocklist.held`: put aside while a start without it is tried; `blocklist.error`: what the WebUI says about it |
| Saved cache | `cache.dump`: the first line is `# unbound VERSION saved EPOCH`; `cache.loaded`: the pid that loaded it, the only one that saves; `cache.max`: the most the cache may grow to |
| Reading Unbound's log | `blocked.pos`, `unwanted.pos`: how far it was read for the blocked lookups and for signs of spoofing; `unwanted.last`: when there was one |
| Health and fallback | `health.error`: what is wrong, as shown; `bypass`: the redirect is held off; `recheck`: look again at once; `netdns`: `PID ADDR...` while Unbound asks the network's DNS servers; `reloaded`: a reload dropped that; `test-unbound.pid`, `test-unbound.log` |
| The network | `netcheck`: the last check, as `key=value` lines and one `server=` line per server; `netcheck.new`: one has just ended; `hidename`: `NET on` or `NET blocked`; `hidename.look`: a network has just come up; `hidename.forget`: this one is not to be remembered; `localnames`: what is forwarded to the network's DNS, or why nothing is; `localnames.want`: the setting as last applied; `localnames.reload`: all of it is to be made again |
| Firewall and routing | `redirect.v6`: how IPv6 DNS is handled (`blocked`, `unsupported`, ...); `redirect.asked`, `redirect.seen`: `ctl.sh` waits for a pass; `exempt.uids`: whom the rules let past; `nat64.iptables`, `dot.iptables` (and `.ip6tables`): how that rule went; `hotspot`: the interfaces that have rules; `apps.rules`, `login.rules`, `linklocal`: there may be rules of ours; `apps.changed`; `apps.kernel`, `apps.old`: whether this kernel can tell apps apart |
| Android 17 | `localnet`: something is open; `localnet.servers`: which servers may be at home; `localnet.look`: the network has just changed; `localnet.download`: open for a list's download |
| Certificates | `ca.pem`: the bundle; `ca.stamp`: what it was made from; `ca.info`: the counts shown; `ca.unmatched`: removed ones that are not in the system's store; `ca.started`: checksum of the one Unbound started with |
