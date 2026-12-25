# Hotspot devices get the blocking (design)

Approved by the owner on 2026-12-23, with approach 2: "doing it through
Unbound would be better. Hotspot's are generally passworded and aren't open
to untrusted devices." Devices with their own encrypted DNS are let through
("Yeah, let it through"). It builds on the WebUI with tabs.

## Intent

Devices on the phone's hotspot (Wi-Fi, USB, Bluetooth) should get the same
blocklists as the phone, without setting anything up on them, and none of
them should lose its internet over it.

## How it is with r6

- Tried by the owner, from a computer on the hotspot: `nslookup
  doubleclick.net 8.8.8.8` gives its addresses. A device with its own
  ordinary DNS server gets past.
- From Android's sources: a device is told to use the phone as its DNS
  server. Android runs dnsmasq for that, as a user of its own (`dns_tether`),
  and its lookups already go to Unbound like any app's.
- r6 answers "no such domain" for known encrypted DNS servers, and that
  reaches hotspot devices too. One with Private DNS set to such a name
  probably has no internet on the hotspot.

## Goals

- Every ordinary lookup of a hotspot device goes to Unbound: your lists,
  "Always block" and "Never block", the resolver you chose, the cache.
- A device's own encrypted DNS works, also with "Stop apps using their own
  encrypted DNS" on. That switch then means the phone's apps only. A name
  your own lists block stays blocked for hotspot devices.
- Only hotspot devices can reach Unbound: not the Wi-Fi or mobile network
  the phone itself is on.
- A switch turns it off.

## Not goals, and limits

- No list of devices and no rules per device. Unbound sees each device's
  address with this approach, so that could follow.
- "Record blocked lookups" records hotspot devices' blocked names among the
  phone's; its text says so.
- "Apps without blocking" does not apply to them.
- On a phone that cannot redirect IPv6 DNS (Home says so already), a
  device's own IPv6 DNS server gets past.

## What you see

Blocking, "How it blocks", a switch that applies at once, on by default:

> **Filter hotspot devices**
> Devices on your hotspot get your blocklists too. *More*
>
> Also when they have a DNS server of their own set, but not when they use
> encrypted DNS of their own. Off: they use the network's DNS, as without
> this module.

`ctl.sh diag` gets a `hotspot:` line: on or off, and the interfaces found.

## Approaches

1. Through Android's own dnsmasq: Unbound cannot tell devices apart.
   Proposed first; not picked.
2. **Straight to Unbound** (picked by the owner).
3. Only fix encrypted DNS, and add the switch: devices with 8.8.8.8 set by
   hand still get past.

## The design

- **The way in.** Unbound does not listen on the hotspot's address, which
  would need a new start whenever a hotspot comes or goes. The firewall
  hands port 53 of what comes in by the hotspot's interface to Unbound on
  the phone's loopback (nat PREROUTING, DNAT to 127.0.0.1 and ::1), whether
  the device asked the phone or a server of its own. The kernel needs leave
  for that: `route_localnet` on that interface (IPv4), and the route
  `approute linklocal` already makes (IPv6). What a device sends to 127.x
  itself is dropped, so `route_localnet` opens nothing else on the phone.
- **With a VPN on the phone,** Unbound's answers would follow Android's
  routing rule for the VPN into its tunnel (seen on all three kernels tried).
  A routing rule of ours (priority 5339) sends what comes from 127.0.0.1 and
  ::1 by Android's table for the hotspot's own networks (97) first.
- **A second port, 5339,** for hotspot devices. Both ports use the lists;
  only 5335 has the zones for encrypted DNS servers, which move into a view
  (`view-first: yes`). For Unbound to go by the port, the catch-all
  `access-control` lines give way to `interface-action` and `interface-view`
  (an address rule wins over the port's). The view for apps without blocking
  stays as it is. dnsmasq's own lookups go to 5339 too, so the first ones,
  before the rules for a new hotspot are there, are right as well.
- **IPv6 past the firewall:** Android forwards hotspot IPv6 in a fast path
  before the firewall sees it (tc, priority 2). A rule of ours at priority 1
  hands port 53 to the normal path. Only where that fast path is (Android
  sets it up on the hotspot's interface); without it nothing is needed.
- **Which interfaces:** those in Android's routing rules for tethering
  (priority 21000; 18000 on Android 11 and before). Looked at only while the
  phone forwards at all (`ip_forward`), so without a hotspot it costs one
  read of a file per pass. A change of `ip_forward` wakes the supervisor,
  which then looks every 2 s for a few passes, as Android sets up the rest
  just after it.
- **Unbound down or held off:** the rules come and go with the redirect.
  Without them dnsmasq answers, from the network's DNS, as for apps. With
  falling back off they stay, and hotspot devices' DNS fails like the apps'.
- **NAT64 discovery** (`ipv4only.arpa`) goes past Unbound, as for apps.
- **Port 853 (DNS-over-TLS)** of hotspot devices is not touched, as today.
- **Off:** none of these rules, and dnsmasq is let past the redirect. On
  Android 8 and 9, where dnsmasq may run as another user, its lookups then
  still go to Unbound, as with r6.
- `HOTSPOT` joins the settings, backup and restore included.

## Tests

- Real kernels, in network namespaces (as `test_apps_kernel.sh`): a device
  behind the phone, IPv4 and IPv6, UDP and TCP: asking the phone, asking
  8.8.8.8, asking an encrypted server; a VPN on the phone; the hotspot
  coming and going; the switch off; nothing from outside reaches 5335 or
  5339, and no device the rest of the phone's loopback.
- The live test with the real Unbound: the two ports and the view.
- `test_ctl_*`: the rules in place, repaired, removed; the setting; backup.
- WebUI: the switch.
- The emulator has no hotspot, so the owner's phone has the last word.

## Tried before building (2026-12-23)

In virtual machines with Linux 6.8, 5.4 and 4.15: a device's lookups over
IPv4 and IPv6, UDP and TCP, to the phone's address, its link-local one, and
servers of the device's own all reach a server on the phone's loopback, which
sees the device's address. The fast path is passed at priority 1 (6.8, 5.4).
A change of `ip_forward` can be watched. Not tried: a real hotspot, and phones
that forward in hardware.
