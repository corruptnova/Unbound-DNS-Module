# Hotspot devices

With `HOTSPOT=1` (the default) devices on the phone's hotspot get the user's
blocklists too, also when they have a DNS server of their own set
(`lib/hotspot.sh`). Their own encrypted DNS works.

**How.** Android tells these devices to ask the phone, where its own DNS server
(dnsmasq, uid 1052) forwards to the network's: lookups from the phone, which
[the redirect](redirect.md) takes. For devices with a DNS server of their own,
and so that all of them get the same answers, port 53 of what comes in by the
hotspot's interfaces goes to Unbound itself, on a second port, 5339. That port
has the lists, but not the view `phone`, so these devices' own encrypted DNS
works. dnsmasq's lookups are redirected to 5339 too, so a device that comes
before the rules, or a kernel without them, is still filtered.

- **The interfaces:** those with a routing rule of Android's for tethering
  (`iif`, priority 21000; 18000 up to Android 11), while
  `/proc/sys/net/ipv4/ip_forward` is 1. inotifyd watches that file, which Android
  writes as a hotspot starts and ends, and wakes the supervisor; after a change
  it looks again every 2 s, five times.
- **IPv4 in.** Unbound listens on loopback only. nat PREROUTING sends the lookup
  to 127.0.0.1:5339, and the interface gets `route_localnet`, without which the
  kernel drops it. That would let a device talk to everything on the phone's
  127.0.0.1, so mangle PREROUTING first drops what it sends to or from
  127.0.0.0/8 itself; no mangle table, no IPv4 rules.
- **IPv6 in:** to [::1]:5339, by the interface's `local ::1` route
  ([`redirect_linklocal`](redirect.md#dns-servers-with-a-link-local-ipv6-address)).
- **The answers' way out.** They leave from 127.0.0.1 and ::1, and a VPN on the
  phone takes what the phone's own sockets send. Routing rules (priority 5339)
  send what comes from these addresses to the tables Android has for the
  hotspot's networks, read from its own rules for what leaves by these interfaces
  (`oif`): 97, "local_network", and since Android 17 one of each interface's own
  (97 is empty there).
- **Android's firewall.** Since Android 13 it drops what leaves the phone from
  ::1 (`fw_OUTPUT`), and an answer gets the address the device asked only after
  the firewall. ip6tables filter OUTPUT first lets those answers out (from port
  5339, `--ctstate DNAT`); where that rule cannot be had, no IPv6 rules.
- **Android's fast path.** It forwards IPv6 in tc, before the firewall (priority
  2). A tc rule of priority 1 has port 53 leave that path. IPv4 needs none:
  Android adds an IPv4 flow only once it was forwarded, and these are not.
- **On Android 17** the hotspot's interface needs an exception from its packet
  filter: see [local
  networks](home-network.md#local-networks-on-android-17).
- **Going away.** All of it goes before the redirect goes, and `route_localnet`
  back to 0 where we set it. With `HOTSPOT=0` dnsmasq is let past instead.
- Unbound's ports refuse nobody by address (`interface-action`, an
  `access-control` for loopback only): what reaches them came through these
  rules. An `access-control` for everyone would go before the port's view.

`test_hotspot_kernel.sh` (a real kernel: a device in a network of its own,
Android's routing rules of either kind, its firewall rule for ::1, a VPN, the
fast path) and `test_ctl_hotspot.sh` (the supervisor) test it.

## Not confirmed on a phone

Lookups over IPv4 are confirmed on a real hotspot, over UDP and TCP, and over
IPv6 with UDP (Pixel 10, Android 17, 2026-12-23 and 24), and so is a PC's own
encrypted DNS (2027-01-01). So the tethering rule's priority and the tc rule
before Android's fast path (seen at priority 2) hold there. Known only from
Android's sources, or from tests:

- A device's Private DNS (port 853; the test on a real kernel lets it through).
- The priority on older versions, a VPN on the phone, and dnsmasq's uid 1052
  (Android 10 or 11 on; before, it may run as another user, and then its lookups
  go to 5335 like any app's: filtered, but known encrypted DNS servers don't
  exist for devices that ask the phone).
- The fast path on other phones, and that Android adds IPv4 flows only once they
  were forwarded. Phones that forward in hardware the same way should behave
  alike; one that doesn't lets a device's own server past.
- "Block connections without VPN": whether Android then drops lookups that come
  in for Unbound.
- Installing r6 or older over this by hot install while a hotspot runs, with
  falling back off, may leave the rules until the next reboot.
