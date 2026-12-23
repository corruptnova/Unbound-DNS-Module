# Hotspot devices get the blocking (design)

**Not approved yet.** Written 2026-12-23 while the WebUI with tabs is tried
out; it builds on that WebUI. The owner asked for "the hotspot filtering"
and decided that devices with their own encrypted DNS are let through
("Yeah, let it through").

## Intent

Devices on the phone's hotspot (Wi-Fi, USB, Bluetooth) should get the same
blocklists as the phone, without setting anything up on them, and none of
them should lose its internet over it.

## How it is today (r6)

From Android's sources, **not tried on a real hotspot yet**:

- A device is told to use the phone as its DNS server. Android runs dnsmasq
  for that, under a user of its own (`dns_tether`), and its lookups leave
  like any app's: they already go to Unbound and are blocked.
- A device with its own ordinary DNS server (8.8.8.8 set by hand) gets past.
- r6 answers "no such domain" for known encrypted DNS servers, and that
  reaches hotspot devices too. One with Private DNS set to such a name
  probably has no internet on the hotspot.

## Goals

- Every ordinary lookup of a hotspot device goes to Unbound: your lists,
  "Always block" and "Never block", the resolver you chose, the cache.
- A device's own encrypted DNS works, also with "Stop apps using their own
  encrypted DNS" on. That switch then means the phone's apps only. A name
  your own lists block stays blocked for hotspot devices.
- Nothing new can be reached from outside: Unbound goes on listening on the
  phone only.
- A switch turns it off.

## Not goals, and limits

- No list of devices, and no rules per device: dnsmasq asks for all of them,
  so Unbound cannot tell them apart. "Record blocked lookups" records their
  blocked names among the phone's; its text will say so.
- "Apps without blocking" does not apply to them.
- A device with its own DNS server is covered up to half a minute after the
  hotspot starts (the module looks every 30 seconds). Devices that ask the
  phone, so nearly all, are covered from the first lookup.
- On a phone that cannot redirect IPv6 DNS (Home says so already), a
  device's own IPv6 DNS server gets past.

## What you see

Blocking, "How it blocks", a switch that applies at once, on by default:

> **Filter hotspot devices**
> Devices on your hotspot get your blocklists too. *More*
>
> Also when they have their own DNS server set (up to half a minute after the
> hotspot starts), but not when they use encrypted DNS of their own. Off: they
> use the network's DNS, as without this module.

`ctl.sh diag` gets a `hotspot:` line: on or off, and the interfaces found.

## Approaches

1. **Through Android's own dnsmasq** (recommended). It stays in between, and
   port 53 of devices with their own server is turned back to it. Unbound
   opens nothing to the hotspot, and when Unbound is down or a network needs
   its own DNS, hotspot devices follow the phone without rules of their own.
   Price: devices cannot be told apart.
2. **Straight to Unbound.** It would listen on the hotspot's address. Devices
   could be told apart later, but Unbound becomes reachable from other
   devices, needs a new start whenever a hotspot comes or goes, and every
   fallback has to be built a second time.
3. **Only fix encrypted DNS, and add the switch.** Smallest: no rules for
   forwarded traffic. Devices with 8.8.8.8 set by hand still get past.

## The design (approach 1)

- **A second port for dnsmasq's lookups**, 5338, on the phone's own loopback
  like 5335. In the redirect, `dns_tether`'s port 53 goes there, the rest to
  5335 as today. Both use the lists; only 5335 has the zones for encrypted
  DNS servers, which move into a view (`view-first: yes`).
  Tried with Unbound 1.19.2 over IPv4: `dns.google` "no such domain" on the
  first port and answered on the second, a blocked name blocked on both, also
  one that is in both sets. For Unbound to go by the port, the catch-all
  `access-control` lines give way to `interface-action` and `interface-view`
  (an address rule wins over the port's). The view for apps without blocking
  stays as it is.
- **Devices with their own server:** a chain of ours in nat PREROUTING, only
  for the interfaces of a running hotspot, sends port 53 (UDP and TCP) to
  dnsmasq on the phone. Lookups that go to the phone anyway are left alone.
  The interfaces come from Android's own routing rules for tethering
  (priority 21000; 18000 on Android 11), looked at on each pass.
- **IPv6 past the firewall:** Android forwards hotspot IPv6 in a fast path
  before the firewall sees it (tc, priority 2). A rule of ours at priority 1
  on the same interfaces hands port 53 to the normal path. Without `tc` or
  the kernel's part for it, this is left out and `diag` says so.
- **Port 853 (DNS-over-TLS)** of hotspot devices is not touched, as today.
- **Off:** `dns_tether` is let past the redirect like Android's network
  service, and the other two rules are not made.
- The rules come and go with the redirect: set after it, removed before it,
  checked and repaired as it is, gone when the module is removed. With no
  hotspot there is nothing but the one line for `dns_tether`.
- `HOTSPOT` joins the settings, backup and restore included.
- An update needs Unbound to start anew once, for the new port. A hot install
  does that already; the plan checks it.

## To find out first, before the rest is built

1. On a real hotspot, that r6 behaves as "How it is today" says. From a
   computer on the phone's hotspot:
   `nslookup doubleclick.net` (expected: no such domain) and
   `nslookup doubleclick.net 8.8.8.8` (expected: an address).
2. Which user dnsmasq has before Android 11, where the sources read
   differently. If it cannot be told from others there, hotspot devices stay
   as they are today on those versions.
3. That the phone has `tc` and its kernel takes the priority 1 rule.

## Tests

- Real kernel, in network namespaces (as `test_apps_kernel.sh`): a "device"
  behind the "phone", IPv4 and IPv6: asking the phone, asking 8.8.8.8, asking
  an encrypted server; the hotspot coming and going; switch off; nothing of
  the hotspot reaches 5335 or 5338.
- The live test with the real Unbound: the two ports and the view.
- `test_ctl_*`: the rules in place, repaired, removed; the setting; backup.
- WebUI: the switch.
- The emulator has no hotspot, so the owner's phone has the last word.
