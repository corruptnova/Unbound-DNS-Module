# Unbound DNS for KernelSU

A KernelSU module (also works with Magisk and APatch) that runs
[Unbound](https://nlnetlabs.nl/projects/unbound/) on your phone as a private,
DNSSEC-validating resolver for every app, with blocklists and a WebUI. A new
release is published whenever Unbound or one of its libraries updates.

## Features

- **Private resolver:** resolves names itself by default, or forwards them
  encrypted (DNS-over-TLS) to Cloudflare, Quad9, ControlD or your own servers.
- **Every app:** all of the phone's DNS goes to Unbound. Android's Private
  DNS is turned off while the module runs and comes back when you remove it.
  Browsers and apps with their own encrypted DNS (DNS-over-HTTPS), such as
  Chrome's, are made to use Unbound too: known DNS-over-HTTPS servers don't
  exist for them.
- **Devices on your hotspot** get your blocklists too, also those with a DNS
  server of their own set (8.8.8.8). Encrypted DNS of their own is let
  through. One switch turns this off.
- **Blocklists:** lists in hosts, domain, adblock, dnsmasq or Unbound format,
  plus domains you always or never block. A blocked domain includes its
  subdomains, and your own entries always win. An update fetches only lists that
  have changed, from a mirror if a list's own server doesn't have it.
- **DNS keeps working:** if Unbound stops, the phone uses its normal DNS until
  Unbound is back (with falling back to the network's DNS off, DNS fails
  instead). A blocklist too big for the phone's memory is set aside, and the
  WebUI says so.
- **Wi-Fi that blocks outside DNS** (some hotels, schools, offices): Unbound
  asks the network's own DNS servers instead and keeps blocking, without
  DNSSEC, until it can resolve on its own again.
- **Names on your own network** (`printer.lan`, `nas.home.arpa`) go to the
  Wi-Fi's own DNS server, only while on Wi-Fi or Ethernet and only for names
  that can't exist on the internet.
- **Cache kept across restarts and reboots.**
- **Blocked lookups:** optionally see which names were blocked (off by default).
- **Apps without blocking:** leave out an app that breaks when something is
  blocked. Its lookups still go through Unbound, encrypted if you chose that.
- **Wi-Fi login pages** ("Sign in to network"): Android's login app, and only
  it, asks that Wi-Fi's own DNS server (Android 11 and kernel 4.17 or later).
  Newer Android versions can open the page in the browser instead, where it
  may not load: on Android 15 and later, the module keeps it in the login app.
- **IPv6-only carriers** keep working. (On a kernel that can't redirect IPv6
  DNS, with falling back to the network's DNS off, DNS fails instead.)

## Install

1. Download the zip from [Releases](../../releases/latest) and install it in
   your root manager.
2. Choose a resolver when asked (Vol+ = next, Vol− = choose; no key for 10 s
   keeps Recursive or your current choice). On KernelSU v3.3.2 or newer,
   KernelSU-Next it starts right away; on Magisk and APatch,
   reboot.
3. Add blocklists in the WebUI. Apart from apps' own encrypted DNS servers,
   nothing is blocked until you do.

**Check a download.** GitHub shows a SHA-256 for each file on the release
page; compare it with your copy. Or, with the GitHub CLI, check that the
release was built from this repository:
`gh attestation verify unbound-dns-vX.zip --repo corruptnova/Unbound-DNS-Module`.
Releases published before this check carry no attestation, so for those
`gh attestation verify` reports none (HTTP 404); compare the SHA-256 instead.

Requirements: Android 8.0+ on arm64-v8a, armeabi-v7a or x86_64. Magisk users
need a WebUI host app such as KsuWebUI or MMRL.

## Use

**WebUI** (KernelSU manager → Modules → Unbound DNS):

- **Home:** the status and the redirect switch, how many lookups there were,
  the network you are on (tap it for details and the encrypted DNS check),
  and what was blocked last, while recording is on.
- **Blocking:**
  - Blocklists: add, switch on and off, update now, how often to update. Tap
    a list to see its address, give it mirrors, or remove it.
  - "Always block" and "Never block", for your own domains. "Never block"
    wins over the lists and over "Always block" for the same name.
  - "Apps without blocking", "Stop apps using their own encrypted DNS" (on),
    "Filter hotspot devices" (on), and what blocked names answer ("no such domain" or 0.0.0.0).
- **Activity:** record which names are blocked and how often, and allow one
  with a tap; statistics and Clear DNS cache; the logs with a diagnostics
  report.
- **Settings** (used after Apply; what Unbound can't run with is undone):
  - **DNS servers:** recursive, or an encrypted forwarder, yours included.
    Some networks block encrypted DNS by the server's name: the module then
    hides the name on that network by itself, and remembers the network for the
    next time. Or you can hide it everywhere.
  - **Privacy and security:** validate DNSSEC (on), log failures but don't
    block, update or reset the trust anchor; query-name minimisation;
    DNS-rebinding protection (no private or local addresses, such as
    127.0.0.1, in answers from the internet), with exceptions for domains
    that should have them, such as your own NAS's.
  - **Networks:** use IPv6 to reach DNS servers; ask the network for local
    names; fall back to the network's DNS (off: DNS fails on such Wi-Fi
    until Unbound can resolve, and also while Unbound is not running).
  - **Cache and speed:** the cache's size; how long answers are kept at least
    and at most; refresh popular names before they expire; answer from
    expired cache on slow links; keep the cache across restarts; threads.
  - Notify about lasting problems.
  - **Backup:** see below.
  - **Advanced:** log level; your own Unbound settings (`custom.conf`; the
    few that would undo the module's protection are refused, and the WebUI
    says which); restore all defaults.

What you change under Blocking and Activity applies at once.

**Module list:** your root manager shows the module's status in front of its
description, for example `[Running · Recursive (on this phone) · 312,456
domains blocked]`. It also shows when DNS isn't filtered or something
failed, such as `Network DNS fallback` (blocking goes on through the
network's DNS servers) or `Cannot resolve on this network` (with the
fallback turned off), or `DNS is blocked` (Unbound is not running with
the fallback turned off).

**Notifications** (Android 10+, from the Shell app): when a problem lasts,
such as Unbound failing to start, DNS failing on a network for 10 minutes,
a blocklist that didn't load, or a list failing to download for a day; and
as soon as it is clear that a network blocks encrypted DNS. Settings can turn
them off.

**Action button:** turns the redirect off and on, for example when a hotel
Wi-Fi's login page doesn't load.

**Command line** (as root; `sh /data/adb/modules/unbound-dns/ctl.sh help`
lists everything):

```sh
ctl.sh status
ctl.sh block-add '*.example.com'
ctl.sh app-add com.example.app   # leave an app out of the blocking
ctl.sh set refresh_hours 12   # how often lists refresh, 1 to 168 hours (24 by default)
ctl.sh backup-save            # to Download; backups, backup-show and backup-restore NAME
ctl.sh rebuild                # after adding files to /data/adb/unbound/lists/local/
```

**Backup:** Settings → Backup saves your settings, servers, lists and their
mirrors, allowlist, blocklist, apps without blocking and `custom.conf` to a text
file in the phone's Download folder, and restores one from there. Removing the module
deletes all of these, so save one first, and copy it off the phone before a
factory reset. The file isn't encrypted and has your server names in it (a
NextDNS ID, for example).

## Troubleshooting

Run `ctl.sh diag`, or open Activity → Log → Diagnostics in the WebUI and tap Copy, and
paste the report into a bug report.

## Good to know

- **Recursive isn't encrypted.** Your network can see the names you look up,
  but no single DNS company gets all of them. A forwarder is the opposite.
- **Apps with their own DNS-over-HTTPS** (Chrome's "Use secure DNS", for
  one) are made to use Unbound: with "Stop apps using their own encrypted
  DNS" on, Unbound answers "no such domain" for known DNS-over-HTTPS
  servers, and browsers fall back to the phone's DNS. An app that reaches
  such a server by its IP address still gets past. Chrome set to a custom
  secure DNS provider doesn't fall back: pages stop loading until you turn
  that off in Chrome. Allowing a server's name lets that one through.
- **Apps without blocking share answers with the rest.** Android keeps one
  DNS cache for all apps: once such an app has looked up a blocked name,
  other apps reach it too until that answer runs out, usually minutes. The
  other way round, with blocked names answering 0.0.0.0, such an app can get
  that answer for up to an hour. Needs Android 11 or later with
  kernel 4.17 or later; apps that run as
  part of Android can't be chosen; a resolver that blocks by itself (Quad9,
  NextDNS) still does. On a network whose only DNS server has a link-local
  IPv6 address (`fe80::...`), these apps can't look anything up.
- **Hotspot devices** are filtered while the redirect is on, on a Wi-Fi, USB
  or Bluetooth hotspot. What still gets past: encrypted DNS of their own (a
  phone's Private DNS, a browser's secure DNS), a VPN on the device, and, on
  kernels that can't redirect IPv6 DNS, an IPv6 DNS server set on the device.
  "Apps without blocking" is about the phone's own apps only.
- **Android 17 keeps programs off local networks.** The module makes
  exceptions for Unbound alone: for the DNS servers at home that your settings
  or `custom.conf` name by address, for the hotspot's devices, and for a
  blocklist on a server at home while it downloads. After you connect to your
  Wi-Fi, a server there can be out of reach for a few seconds. Should Android
  itself crash while there is such an exception, the module makes none any
  more, and Home has a button to allow them again.
- **A Wi-Fi's login page shares answers too,** as on any Android phone: what
  that Wi-Fi's DNS server told the login app stays in the same cache, so other
  apps can get those few names' answers from it, until they run out or you
  leave that Wi-Fi.
- **Certificates you turn off in Android's settings** are not trusted for list
  downloads or for DNS-over-TLS either. With DNS-over-TLS, Unbound restarts
  once to pick the change up. While it restarts, the phone uses the
  network's own DNS, unencrypted and without blocking, as at any restart
  (with falling back to the network's DNS off, DNS fails instead); the saved
  cache keeps its answers.
- **Some kernels can't redirect IPv6 DNS.** The WebUI says so, and DNS keeps
  working (with falling back to the network's DNS off, IPv6 DNS fails
  instead, so an IPv6-only network has no DNS).
- **Memory:** about 400 bytes per blocked domain (250,000 domains ≈ 100 MB).
  "Memory in use" is all Unbound uses now; "DNS cache" is the part holding
  answers, out of the most the cache size allows.
- **Clear DNS cache** empties Unbound's cache; Android keeps recent answers a
  little longer.
- **Use one DNS blocker at a time.** Other DNS modules and VPN-based blockers
  conflict with this one.
- **The clock must be roughly right** for DNSSEC.
- **Mullvad isn't offered:** its public DNS closed on 2 November 2026.

Removing the module deletes its settings and lists.

## Building

See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) for building, testing,
releases and how the module works.

## License

MIT (`LICENSE`). The zip includes the licenses of Unbound, OpenSSL, expat,
libevent and curl.
