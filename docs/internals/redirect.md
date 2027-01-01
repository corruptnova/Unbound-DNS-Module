# How the phone's DNS reaches Unbound

- [Redirect](#redirect): the firewall rules, and [Private DNS](#private-dns)
- [DNS servers with a link-local IPv6 address](#dns-servers-with-a-link-local-ipv6-address)
- [Fail closed](#fail-closed): what happens while Unbound is down

Who is treated otherwise: [some apps](apps.md), and [a hotspot's
devices](hotspot.md).

## Redirect

iptables sends every UDP and TCP query to port 53 to Unbound on 127.0.0.1:5335
(and [::1]:5335, with ip6tables, where the kernel has IPv6 NAT). The redirect
exists only while Unbound answers.

- **So that nothing bypasses it,** outgoing port 853 (DNS-over-TLS and QUIC) is
  rejected, and Private DNS is turned off. For IPv6 this is so also where the
  kernel has no IPv6 NAT, as it is a filter-table rule.
- **Exempt** are Unbound itself; the single question `ipv4only.arpa`, which
  Android asks to start 464XLAT on IPv6-only networks; and
  [Android's Wi-Fi login app](apps.md#wi-fi-login-pages).
- **By uid,** the rules also let past the sockets that Android's network stack
  and the login app open themselves. Their ordinary lookups are sent by
  Android's resolver, whose sockets that match does not see
  ([why](apps.md#apps-without-blocking)). So Android's check whether a network
  works asks Unbound. Past it, Android could stay on a Wi-Fi on which Unbound
  cannot resolve, instead of moving to mobile data.
- **Rules another app removes** are put back: the IPv4 redirect at each pass, the
  rest at maintenance passes. A chain emptied with its jump left in place counts
  as removed, as it would let everything through (`_in_place` in `redirect.sh`,
  read from `iptables-save`, which takes no lock).
- **The login app's uid,** one per user, is read from its device-encrypted
  folder (`/data/user_de/N/PKG`): at boot the supervisor starts before the first
  unlock, while the names in `/data/data` and `/data/user/N` are still
  encrypted. A maintenance pass rebuilds the rules when the exempt uids change
  (`exempt_changed`, against `run/exempt.uids`).

### Private DNS

The supervisor sets it to Off once after each boot, keeps the value it had
(`PRIVATE_DNS_SAVED`), and puts that back when the module is disabled or
removed. If it is turned on meanwhile it stays on, and the WebUI says to set it
to Off (`_network_all_good` in `netcheck.sh`, `PRIVATE_DNS` in `home.js`).

- **With a server's name** Android asks no other server. It is refused port 853, so
  lookups fail (Android 14 and 16), and Android reports a problem with the connection.
- **On Automatic** Android tries port 853 of the network's own servers, is
  refused, and goes back to ordinary lookups, which Unbound gets.
- **Around Unbound** they go where Android's resolver uses DNS over HTTP/3 (UDP
  port 443):
  - Android 17 asks for the server's address for that (DDR, RFC 9462: the name
    `_dns.` and the server's). So there lookups go around Unbound with every
    server that has one and whose name Unbound answers. Seen on the emulator with
    `one.one.one.one`; `dumpsys dnsresolver` then lists `1.1.1.1:443`.
  - Every version knows Google's addresses and some of Cloudflare's. Their names,
    `dns.google` and `cloudflare-dns.com`, do not exist while apps' own encrypted
    DNS is stopped. But on Automatic it is enough that the network hands out one of
    these addresses, such as 8.8.8.8 (from Android's source,
    `PrivateDnsConfiguration.h` in DnsResolver; not tried).

Android's resolver looks into its own cache before any of that: a name looked up
a moment ago resolves all the same.

## DNS servers with a link-local IPv6 address

Some routers announce themselves as `fe80::1`. Lookups to such an address need a
route of ours to reach Unbound (`redirect_linklocal`, `approute linklocal`).

Why: connecting to one ties the socket to the interface (`%wlan0`). The redirect
turns the destination into `::1`, and the kernel looks for the route again. For
`::1` it then takes only one through that same interface: not the one on `lo`,
but the default route, out to the router (unencrypted, and unanswered). So:

- Each interface with a link-local address gets a second `local ::1` route
  (table `local`). Unbound sees the lookup come from the interface's own
  address, and its answer finds the way back. The kernel drops what comes from
  the network for `::1`, so nothing on the phone becomes reachable by this.
- The route goes when the interface does, at each new Wi-Fi, and comes back on
  the next pass (30 s). In between, a rule (priority 5338, "to `::1`:
  unreachable") has such a lookup fail at once: it stays on the phone, and
  Android asks the network's next server.
- [Apps without blocking](apps.md#apps-without-blocking): their lookups could
  not be told from others' (they come from the same address), so they fail at
  once, and Android asks the next server. These are rules to `fe80::/10`, port
  53, for each of their uids, only while IPv6 is redirected. The Wi-Fi login
  app's fail too, whatever the IPv6 server's address: see
  [Wi-Fi login pages](apps.md#wi-fi-login-pages).

**Limits**

- A socket that is not connected (`sendto`) still gets no answer from there.
  Android's resolver connects its sockets.
- For up to a pass (30 s) after the phone joins a Wi-Fi, lookups to such a
  server fail at once.
- Apps without blocking cannot use these servers at all, so they have no DNS
  where there is no other.

## Fail closed

With the fallback setting off (`NETWORK_FALLBACK=0`), DNS also fails while
Unbound is not running: the supervisor keeps the redirect instead of removing
it, so nothing goes to the network's DNS.

- `fail_closed` in `daemon.sh`. It also applies the redirect at its start,
  before Unbound answers. Logged once per outage: `redirect: kept while Unbound
  is not running (falling back is off)`.
- **Without IPv6 NAT** the filter-table chain `UNBOUND_DNS6` rejects IPv6 DNS
  (`run/redirect.v6` holds `blocked`, `ctl status` says `"ipv6":"blocked"`). A
  failed build is remembered in `run/v6.failed`, logged once and retried on
  maintenance passes.
- **A hot install's** takeover keeps the redirect too (`run/takeover`, `all_down
  keep`).
- **No gap when rules are rebuilt.** A chain already in place, its jump live, is
  never emptied: the new rules go in after the old ones, which are then deleted
  from the last up (`_chain_open` and `_chain_close` in `redirect.sh`).
- Stop, a disabled or removed module and `REDIRECT=0` (the Action button) still
  remove everything.

**Limits** (accepted on purpose)

- A hot install from a version without fail closed: its old supervisor removes
  the redirect as it stops, so that first switch-over still has a gap.
- An IPv6-only network whose kernel has no IPv6 NAT: no DNS at all (the design
  accepted it). NAT64 discovery still passes.
- In the log, the "kept" line comes after each failed start's own "redirect: on"
  (still once per outage).
- A takeover waits 10 s for the new supervisor's start-up cleanup, then removes
  `run/takeover`. On a phone slower than that, the cleanup would drop the kept
  redirect for a moment. A stale marker is harmless (Stop removes the redirect).
