# Changelog

Notes for module revisions. Releases list the bundled versions on top of
these notes.

## v1.26.2-r13

- Fix: an exception in a downloaded or local list (adblock `@@||name^`)
  could undo your own block. Blocking `example.com` yourself while a list
  had `@@||example.com^` left it unblocked, and a list's exception for a
  name under one you block opened that name. Exceptions in lists still undo
  other lists' blocks, but never yours; your allowlist still wins over
  everything.
- A new blocklist Unbound cannot load is rolled back. `unbound-control
  reload` answers "ok" before Unbound reads anything, so a blocklist too big
  for the phone's memory made Unbound exit after the update had been
  reported as done. Unbound then failed every restart with that same
  blocklist, and DNS went unfiltered until it was made smaller. The module
  now waits until Unbound answers after loading a new blocklist; if it does
  not, the previous one goes back, Unbound is started again with it, and
  the WebUI says so until a blocklist loads. Such an update is reported as
  failed, but it is not retried within the hour with the same blocklist.
- Unbound also starts when its blocklist cannot be loaded. If Unbound does
  not start, the supervisor tries the last blocklist Unbound loaded (when a
  new one was written while Unbound was not running), then none at all
  (when even that no longer fits the memory free now, e.g. after a reboot),
  and the WebUI says which; the full blocklist is tried again with the next
  list update. Before, Unbound failed every restart and DNS went to the
  network unfiltered. If Unbound does not start without a blocklist either,
  something else is wrong: the blocklist stays as it was.
- Health check: Unbound can run and still fail every lookup it has not
  cached, on Wi-Fi that lets DNS through only to its own servers (some
  hotels, schools and offices), on one that blocks DNS-over-TLS, or with a
  badly wrong clock. Android still called the network working, as its own
  checks bypass the redirect, so apps got no DNS until the redirect was
  turned off by hand. The supervisor now reads Unbound's counters once a
  minute; when most lookups that needed the network failed, it asks Unbound
  for a name it cannot have cached (`dropexec probe`, as an unprivileged
  user). If that fails too and Android has a network, the redirect is held
  off, so apps use the network's DNS without blocking, and the WebUI says
  so. It comes back once Unbound answers again: asked after 30 seconds, then
  less often, up to every 5 minutes, or at once with `ctl.sh redirect on`.
  A new setting, "Fall back to the network's DNS" (on by default), turns
  this off: DNS then fails on such a network, and the WebUI says why.
- The root manager's module list shows the module's status in front of its
  description, for example "[Running · Recursive (on this phone) · 312,456
  domains blocked]". It also says when DNS is not filtered or something
  failed: Unbound not running, the redirect off or held off, a blocklist
  that did not load, or a failed list update. Before, only the WebUI showed
  these. `module.prop` is only written when the status changes, and once
  the module is disabled its description is back as installed.
- Notifications for lasting problems: when Unbound keeps failing to start,
  cannot resolve names on a network for 10 minutes, cannot load the
  blocklist, or a list has failed to download for a day, Android shows a
  notification. Each problem is posted once while it lasts, and the same
  one not again within 6 hours. Root modules have no app of their own, so
  it comes from the Shell app (`cmd notification post`, run as the shell
  user), and it stays until swiped away. Android 10 and later. A new
  setting, "Notify about lasting problems" (on by default), turns it off,
  without restarting Unbound.

## v1.26.2-r11

- Fix: removing a folder another user can write (`dropexec clear`) could
  be made to fail for good by that user, which left "Update trust anchor"
  failing until the folder was deleted by hand and kept
  `/data/adb/unbound` after uninstalling. It gave up on a folder the user
  had made unreadable or read-only, and on folders nested more than 64
  deep. Such folders now get their owner's rights back first, and folders
  are emptied by moving what they hold up instead of walking into them,
  so any depth works with a few file descriptors. Only a process that
  keeps adding entries while it runs can still make it fail, and a
  restart ends that.

## v1.26.2-r10

- Security: root no longer removes folders another user can write with
  `rm -rf`: the trust anchor check's work folder (the download user's) and
  anything left in `var/` (Unbound's user), also at uninstall. `rm -rf`
  checks an entry and then opens it again by path, so a process of that
  user could swap a folder for a link in between and make root delete files
  elsewhere, such as other modules. Such folders are now emptied with that
  user's rights through file descriptors, never following links (`dropexec
  clear`), and root only removes the empty folder.
- WebUI: no more freezing while a setting is applied. The page ran every
  command through the root manager's `ksu.exec`, which holds the page until
  the command ends, so applying settings (which restarts Unbound) froze it
  for seconds and the "Applying…" window only flashed up at the end, which
  invited pressing again. Where the manager has `ksu.spawn` (KernelSU and
  its forks), commands now run in the background and the page stays live;
  elsewhere the busy state is drawn before the command starts. Buttons and
  switches on the main page no longer take presses while something runs.
- WebUI: a "Clear DNS cache" button (`ctl.sh cache-clear`), and the DNS
  cache in the statistics: its size now out of its limit (e.g. "2.1 of 24
  MB") and the number of cached answers, as Unbound reports them. The
  memory tile, which was always Unbound's live memory use (cache,
  blocklist and everything else), is now called "Memory in use".

## v1.26.2-r9

- New look: the WebUI follows Material Design 3 (Material You), in light
  and dark: top app bar with icon buttons, a status card coloured by state,
  M3 switches, radio rows, outlined fields, segmented log tabs, snackbars
  and a bottom bar for unsaved settings. Everything is still local; nothing
  is loaded from the internet.
- Security: the trust anchor check ("Update trust anchor"), which fetches
  data from the internet and parses it, no longer runs as root.
  `unbound-anchor` now runs as an unprivileged user with only network
  access, like list downloads, in a folder of its own; the module reads its
  result back with that user's rights (refusing links) before installing it.
- Security: `custom.conf` can no longer undo where Unbound runs. Desktop
  guides often set `username: ""` or `chroot: ""`; with those, Unbound kept
  root and the whole filesystem, and the only check was that it still
  started. A `custom.conf` that sets `username`, `chroot`, `directory`,
  `pidfile`, `logfile` (files Unbound would open as root), `do-daemonize`,
  `port`, `interface` (Unbound allows every source, safe only on loopback),
  `include` or `remote-control` is now refused when saved, and left out with
  a warning in the WebUI when edited by hand. The module's own values for
  these are also set again after `custom.conf`. If your `custom.conf` has
  such lines, remove them; until then it is not used.
- Fix: a blocklist update started from the WebUI ran inside the root
  manager app's cgroups, so Android killed or froze it along with the app;
  its lock then stayed, and once Android reused its process id for another
  program the WebUI showed "Updating blocklists…" for good. Updates and the
  supervisor now move out of the app's cgroups first, and a lock counts only
  while its holder is still the module's script.
- Fix: the Action button could report "redirect: on" right after turning
  it off, while the rules were already being removed.

## v1.26.2-r8

Security hardening (nothing here was known to be exploited; each closes a
way a future Unbound or curl bug could have been turned into root):

- Root no longer trusts anything the Unbound user can change. Unbound's
  folder (`var/`) now holds only `root.key`. The logs moved to the root-only
  `/data/adb/unbound/log/`, and the control socket to `run/`. Root reads
  `root.key` with Unbound's rights, refusing links, and installs a new one
  by renaming it into place, never following what is there. Before, a
  planted link could make root write, chown or move files outside the
  folder. Old logs are carried over.
- Blocklist downloads no longer run as root. curl runs as an unprivileged
  user ("nobody") through a small new helper, `dropexec`, that drops
  privileges for good.
- The NAT64 discovery exemption only lets through a query for exactly
  `ipv4only.arpa`. Before, any DNS packet containing those bytes skipped
  Unbound and the blocklists.
- Builds and automatic updates check each source tarball's release
  signature against the project's pinned key (NLnet Labs, OpenSSL, expat's
  and curl's maintainers), not only a checksum. A release signed with any
  other key stops the update. GitHub Actions are pinned to commit hashes.

- Much lighter on battery: the supervisor no longer checks everything every
  10 seconds. It reacts at once when Unbound exits or a setting changes,
  checks for stop/disable every 30 seconds without starting any process,
  and runs the firewall rule check, list refresh check and statistics
  snapshot every 5 minutes (about 25 times less CPU in testing).
- Disabling or removing the module in the manager takes effect at once: the
  folder is watched with inotifyd, which costs nothing while idle. Where
  inotifyd is missing, the module checks every 10 seconds.
- If another app or service removes the redirect's firewall rule, it is put
  back within 30 seconds instead of 5 minutes. The IPv6 and DoT-blocking
  rules are now checked too, every 5 minutes.
- Plays well with firewall apps: the checks read the rules with
  iptables-save, which takes no lock, so another app's iptables commands
  are never made to wait or fail. Only the module's own rules that are
  actually gone are put back; other apps' chains and rules, and their order,
  are never touched.
- Fix: restarting Unbound could leave the status showing it as stopped.

## v1.26.2-r7

- When Unbound cannot start, its error stays visible in the WebUI while the
  module retries, instead of briefly disappearing at each attempt.

## v1.26.2-r6

- Query and cache statistics keep counting across Unbound restarts, list
  updates and reboots ("Counted since …", with a Reset button).

## v1.26.2-r5

- Settings page: the root trust anchor status reads the file Unbound writes
  while tracking keys (it showed "No root key found" after the first run).
- The DNS redirect counts as active only once all its rules are in place.

## v1.26.2-r4

- My blocklist: block any domain and its subdomains (`*.example.com` works).
- Settings page: resolver (recursive or DNS-over-TLS to Cloudflare, Quad9,
  ControlD or your own servers), cache, threads, DNSSEC and trust anchor,
  privacy options, blocked-name answer, log level, custom.conf editor.
  Unsuccessful changes are rolled back automatically.
- The installer asks which resolver to use (volume keys, 10 s, default
  recursive).
- Ships `unbound-anchor` for the trust-anchor update button.

## v1.26.2-r3

- IPv6-only mobile networks: Android's NAT64 discovery reaches the carrier,
  so IPv4-only services (GitHub, Proton Mail, Klarna, ...) work.
- Diagnostics view in the WebUI (Log → Diagnostics).
