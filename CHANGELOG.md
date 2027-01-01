# Changelog

Notes for module revisions. Releases list the bundled versions on top of
these notes. Keep each entry to a line or two about what changed for the
user; the how and why belong in the commit message.

## v1.26.3-r10

- New: give any blocklist mirrors of your own (Blocking, tap a list). They are asked, in your order, when the list's own address does not have it, before the mirrors the module knows for HaGeZi's lists and StevenBlack's. Backups keep them.
- New: a blocklist that has not changed is not downloaded again, and what is downloaded is compressed: about a third of the size. When no list has changed, Unbound is left alone, too.
- New: the module remembers networks that block encrypted DNS by the server's name, and hides the name there from the start, without lookups failing for a minute or two first. It checks each time whether that is still needed, and "This network" has a button to forget one.
- Fix: removing a blocklist while the phone's storage was full could lose all of your blocklists.
- Fix: with Private DNS set in Android's settings, the WebUI said that DNS goes around Unbound. In fact the module blocks Private DNS, so lookups fail until you set it to Off. It says so now.
- Unbound's log no longer shows two harmless lines about missing time zone data.

## v1.26.3-r9

- Fix: HaGeZi's blocklists download again. GitHub has suspended his account, so the module takes them from the mirrors he names whenever GitHub does not have them. Your lists stay as you set them.
- On Android 17, Unbound can again use any DNS server on your home network, hotspot devices get answers over TCP, and blocklists on a server at home download. This uses exceptions that Android has for the purpose; other apps get none.
- Should Android crash while such an exception is there, the module takes them out and leaves them out, until you press "Allow again" on Home.
- Fix: after a few minutes in a dead spot, lookups could go on failing for minutes although the connection was back. They now work again within seconds. Blocking stays on; only after more than about four minutes can it take up to half a minute to come back.
- Fix: with Recursive, lookups could fail on networks without working IPv6: often on a slow connection, for up to a minute after a dead spot, and now and then the first time you opened a site.
- On a network that ignores outside DNS servers without a word, the module now switches to the network's own DNS within about two minutes. With Recursive that took over 10 minutes, and hardly anything loaded until then.

## v1.26.3-r8

- **Fix: on Android 17, the phone restarted its interface (a soft reboot) every time an app was removed while the module was running.** r7 did this: please update.
- This takes back what r7 added on Android 17: Unbound can use a DNS server on your home network only if your Wi-Fi hands it out, hotspot devices get no answer to lookups over TCP, and blocklists on a server in your own network can't be downloaded.
- Fix: "Sign in to network" pages could fail to load on a Wi-Fi that also has IPv6 DNS servers. Android's login app now asks that Wi-Fi's IPv4 DNS server there, not Unbound.
- "Sign in to network" pages always open in Android's login app, not in the browser, where they could fail to load (Android 15 and later; undone when you turn the redirect off or remove the module).
- Rebinding protection takes exceptions: domains that may point to local addresses, such as your NAS's or `plex.direct` (Settings, Privacy and security).
- Fix: rarely, Unbound did not come back after a settings change or a restart from the WebUI, until the phone was restarted.
- Fix: a certificate you turned off in Android's settings could be trusted again if the phone's storage ran full at the wrong moment.
- Fix: now and then the module took up to 30 seconds to notice that a hotspot started, or that you had turned the module or the redirect off.

## v1.26.3-r7

- New WebUI with four tabs: Home, Blocking, Activity and Settings. Each setting has a short explanation, the full one is behind "More", and custom servers are a list.
- New: "Allow" beside each blocked name in Activity stops it from being blocked.
- New: "Filter hotspot devices" (on by default): devices on the phone's hotspot get your blocklists also when they have a DNS server of their own set. Their own encrypted DNS works; in r6, a device with Private DNS set to a known server could be without internet on the hotspot.
- New: on a network that blocks encrypted DNS by the server's name, the module now hides the name by itself, on that network only, so your lookups stay encrypted. "Hide server name" in Settings hides it everywhere. NextDNS and ControlD need the name, so they don't answer on such a network.
- New: if a network still blocks encrypted DNS after that, or blocks it altogether, you get a notification right away, and the module list and the Network card say so.
- The Network card's check no longer blames the network when it is your DNS server that doesn't answer. If all your servers are one provider's and none answers, it also tries Cloudflare (1.1.1.1).
- Fix: with "Fall back to the network's DNS" off, the Network card said "all good" while lookups failed.
- Fix: on Android 17, Unbound couldn't use a custom DNS server on your home network, unless it is the one your Wi-Fi hands out: Android asks for a permission there now. The module gives Unbound that permission while it runs.
- "Allowlist" and "My blocklist" are now called "Never block" and "Always block". "Stop apps using their own encrypted DNS" and what blocked names answer apply at once.

## v1.26.3-r6

- New: "Backup" in Settings saves your settings, servers, lists, allowlist, blocklist, apps without blocking and custom.conf to a file in Download, and restores them from it.
- New: "Apps without blocking" in Settings: choose apps that skip your blocklists, for those that break when something is blocked. Their lookups still go through Unbound, to the resolver you chose. Needs Android 11 and kernel 4.17 or later.
- New: "Stop apps using their own encrypted DNS" (on by default): browsers and apps with their own DNS-over-HTTPS, such as Chrome, use Unbound instead, as Unbound answers "no such domain" for known DNS-over-HTTPS servers.
- Fix: "Sign in to network" pages on Wi-Fi could fail to load, or take minutes. Android's login app now asks that Wi-Fi's own DNS server, often the only one that knows the page; other apps' lookups still go to Unbound. Needs Android 11 and kernel 4.17 or later.
- Fix: on Wi-Fi whose router names itself as the DNS server by a link-local IPv6 address (`fe80::...`), lookups sent there timed out, and went to the router unencrypted instead of to Unbound. They now reach Unbound.
- Fix: with the phone's storage full, a change to your allowlist or blocklist could empty the list, and a settings change that didn't work out could damage the files it was meant to put back. Both are now refused before anything changes.
- Fix: a `custom.conf` written in unusual ways could still set options the module keeps to itself.
- The module log no longer says a saved cache was deleted, or not loaded, when there was none.
- Fix: `ctl.sh` run by hand with the manager's busybox (`busybox sh ctl.sh ...`) used Android's own awk, sed and the rest instead of busybox's.
- Fix: on phones whose kernel can't redirect IPv6 DNS, apps could use encrypted DNS (DNS-over-TLS) over IPv6 to get around Unbound. It is blocked there too now.
- Fix: if another app emptied the module's firewall rules but left them hooked in, DNS went around Unbound until the next restart. The module now notices and puts them back, as it does when they are removed.
- With "Fall back to the network's DNS" off, the WebUI no longer says "Protecting all DNS" while Unbound starts (lookups fail until it answers), says why IPv6 DNS is blocked, and the Network card's line says DNS is blocked.

## v1.26.3-r5

- Fix: with encrypted DNS (DNS-over-TLS), each of Unbound's connections could keep waking the phone for minutes after it ended: the module's block on other apps' encrypted DNS also stopped the phone's last reply to the server, which then kept sending again.

## v1.26.3-r4

- Fix: after an update without a reboot, the module ran under Android's own shell instead of the root manager's busybox, where it could keep one CPU core busy until the next reboot, stop following changes (settings, Wi-Fi to mobile data), and leave Unbound running when stopped.
- The module no longer handles signals while it runs, so it also works with busybox 1.38, whose shell then went round at full CPU.
- Fix: the Action button could say the redirect was still on after turning it off, when the module was putting back rules another app had removed at that moment.
- Fix: Local names turned off just after Unbound reloaded (Clear DNS cache, a settings change or a list update) could stay on, local names still asked of the router, until its next change.
- With "Fall back to the network's DNS" off, DNS now also fails while Unbound is not running, instead of going to the network's DNS; IPv6 DNS that cannot be redirected is blocked too.
- No reboot needed on KernelSU v3.3.2+, KernelSU-Next and FinaSU: a new install or an update starts right away (an update replaces the running version; apps use the network's DNS for those few seconds, or, with falling back to the network's DNS off, DNS fails for them instead). Magisk and APatch still need a reboot.
- Fix: when the phone's certificates could not be read, the Network card's check blamed the network for blocking encrypted DNS by the server's name and suggested Hide server name. It now checks without them and says the certificates could not be checked.
- Fix: blocked lookups logged at the moment Unbound's log was rotated were not counted on the Blocked lookups page.
- The Network card's encrypted DNS check now says that it also contacts 1.1.1.1 (Cloudflare), to check the phone's clock.
- Fix: two actions started at the same moment (a settings change and the Action button, say) could both run at once, and one change could be lost.
- DNS-rebinding protection now also drops local addresses (127.0.0.0/8, 0.0.0.0/8, ::1, ::) from public answers, so a website can no longer point a name at services running on the phone itself.

## v1.26.3-r3

- New setting, Hide server name (Settings → Resolver): for networks that block encrypted DNS by the server's name. The certificate is still checked. Works with Cloudflare and Quad9, not ControlD.
- When encrypted DNS cannot resolve on a network, the notice now says the network may be blocking it, and suggests Hide server name or Recursive.
- A Network card on the main page: one line saying what matters (collapsed by default); open, it shows the network, what Unbound asks right now, recent events, and an encrypted DNS check that tells you why encrypted DNS fails (blocked port, blocked server name, intercepted connections or a wrong clock), with a button for Hide server name when it helps. It also flags a likely cache poisoning attempt.
- Fix: switching from Recursive to an encrypted resolver could leave DNS-over-TLS failing certificate checks until the next restart, when Unbound had started before the phone's certificates were copied.
- Fix: a spoofing warning Unbound logged at the moment its log was rotated could be missed, so a saved cache from before the flood could come back.
- Leftovers of interrupted spoofing scans are cleaned up at start.
- Releases verify the attestation of update.json as well as the zip.

## v1.26.3-r2

- Unbound is built with libevent: with 2 or more threads it no longer logs "too many file descriptors requested" at every start and reload, or cuts its outgoing ports.
- Downloads and trust anchor updates run with fixed limits (CPU, memory, file size, open files); going over one says so instead of "download failed".
- Certificates turned off in Android's settings are no longer trusted for list downloads or DNS-over-TLS. With DNS-over-TLS, Unbound restarts once to pick up the change.
- Unbound's spoofing defence is on. When it empties its cache after a flood of unwanted replies, the saved cache is deleted too.
- Releases carry a build attestation; see "Check a download" in the README.
- Fix: clearing the DNS cache while the network changed could briefly send a home.arpa or private reverse lookup to the internet.

## v1.26.2-r18

- Names on your own network (printer.lan, nas.home.arpa) work again on Wi-Fi; on by default, in Settings.

## v1.26.2-r17

- A Blocked lookups page (from the main screen) can record which names are
  blocked; off by default.
- While recording, the main page shows how many lookups were blocked.
- Fix: the sections of the Settings page had no space between them.

## v1.26.2-r16

- The DNS cache is kept across restarts and reboots (Settings → Cache →
  Keep the cache across restarts).
- Saving settings no longer empties the DNS cache, and apps no longer
  bypass the blocklist while they apply.
- Fix: settings saved while Unbound was still starting are applied, not
  rolled back as "Not applied".
- Fix: turning the redirect on or off during a slow health check takes
  effect as soon as the check ends, not up to 30 s later, and the Action
  button then says how it ended.
- Fix: with "Use IPv6 to reach DNS servers" off, DNS lookups sent over
  IPv6 went unanswered (on IPv6-only networks, all of them).
- Fix: changing "Blocked names answer" while a long list update runs is
  undone cleanly when it cannot wait any longer, with a note to try again.
- Fix: Wi-Fi login pages work for every user on the phone, not only the
  first one.
- A custom DNS server with an impossible address or port is refused when
  you save it, instead of failing when Unbound loads it.
- The WebUI no longer piles up status checks when the phone is slow to
  answer them.
- Sturdier: config files are replaced in one step, two custom.conf saves
  at once can't mix, and downloads get none of root's other open files.

## v1.26.2-r15

- Fix: Unbound failing to start once (as when memory is short for a moment
  at boot) no longer drops the blocklist until the next list update. The
  blocklist is set aside only after three failed starts in a row.
- Fix: after the network DNS fallback, settings in `custom.conf` for the
  root (its own forward zone, `domain-insecure: "."` or
  `val-permissive-mode`) come back at once, not only when Unbound restarts.
- Lighter on the phone: the WebUI's status (read every 3 seconds while it
  is open) and the supervisor's checks start fewer processes.
- After an unclean stop, apps get the network's DNS back as soon as the
  module starts again, not only once the old Unbound has stopped.
- Removed the cleanup for the SELinux test builds, which were never
  released.

## v1.26.2-r14

- Health check: where Unbound cannot resolve, it now asks the network's DNS
  servers and keeps blocking, instead of letting apps bypass it. The module
  list, WebUI and a notification say so; if the network's DNS fails too, it
  falls back as before.
- Fix: the health check could miss an answer Unbound took over 2 seconds
  to find (as right after a network outage) and wrongly decide it could
  not resolve.
- Fix: turning notifications on while a problem lasts now posts it.

## v1.26.2-r13

- Fix: a list's exception (`@@||example.com^`) no longer undoes your own
  block.
- A new blocklist Unbound cannot load (usually too big for the phone's
  memory) is rolled back instead of leaving DNS unfiltered. If Unbound
  still does not start, it runs with an older blocklist or none until the
  next list update; the WebUI says which.
- Health check: where Unbound cannot resolve (Wi-Fi that allows only its
  own DNS servers, DNS-over-TLS blocked, a badly wrong clock), apps use the
  network's DNS, without blocking, until it can again. Settings → "Fall
  back to the network's DNS" turns this off.
- The root manager's module list shows the status, e.g. "[Running ·
  Recursive (on this phone) · 312,456 domains blocked]", and says when
  blocking is off or something failed.
- Notifications when a problem lasts: Unbound not starting, not resolving
  for 10 minutes, a blocklist that did not load, a list failing for a day.
  They come from the Shell app (Android 10+). Settings → "Notify about
  lasting problems" turns them off.

## v1.26.2-r11

- Fix: "Update trust anchor" could fail for good, and `/data/adb/unbound`
  stay after uninstalling, when a folder the download user left behind was
  unreadable or nested very deep.

## v1.26.2-r10

- Security: root no longer removes folders another user can write with
  `rm -rf`, which that user could trick into deleting files elsewhere.
- WebUI: no more freezing while settings are applied (on KernelSU and its
  forks).
- WebUI: a "Clear DNS cache" button, and the cache's size and number of
  answers in the statistics. The memory tile is now "Memory in use".

## v1.26.2-r9

- New look: Material Design 3, light and dark.
- Security: the trust anchor check no longer runs as root.
- Security: `custom.conf` can no longer change where or as whom Unbound
  runs (`username`, `chroot`, `directory`, `pidfile`, `logfile`,
  `do-daemonize`, `port`, `interface`, `include`, `remote-control`). If
  yours sets any of these, remove them; until then it is not used.
- Fix: a list update started from the WebUI could be killed with the
  manager app and leave "Updating blocklists…" showing for good.
- Fix: the Action button could report "redirect: on" right after turning
  it off.

## v1.26.2-r8

- Security hardening (nothing known to be exploited): root no longer
  trusts files the Unbound user can change, list downloads run as an
  unprivileged user (`dropexec`), the NAT64 exemption lets through only
  `ipv4only.arpa`, and every source tarball's signature is checked against
  a pinned key.
- Much lighter on battery: about 25 times less CPU.
- Disabling or removing the module in the manager takes effect at once.
- Firewall rules removed by another app are put back within 30 seconds;
  other apps' rules are never touched.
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
