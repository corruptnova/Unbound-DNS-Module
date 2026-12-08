# Local network names: design

2026-12-07. For the owner's review before any code is written.

## Intent

The module is used by people whose routers serve names for the devices on
their network: a printer, a NAS, the router's own admin page. Without the
module, Android sends those lookups to the router and they work. With the
module, they go to Unbound, which either answers "does not exist" itself
or asks the internet, which doesn't know them either. The owner has no
local names of their own; this is for everyone else.

The aim: names that work on the phone without the module keep working
with it, with no setup and no new way to get hurt. On by default, with a
Settings switch to turn it off (the owner's choice).

## Goals

- On Wi-Fi and Ethernet, lookups for local names go to the network's own
  DNS servers (normally the router):
  - the fixed names `lan`, `home.arpa`, `internal`, `home`, `localdomain`
    and everything under them;
  - reverse lookups of private addresses: `10.in-addr.arpa`,
    `16.172.in-addr.arpa` to `31.172.in-addr.arpa`, `168.192.in-addr.arpa`,
    and `d.f.ip6.arpa` (fd00::/8);
  - the domain the network announces (`Domains:` in Android's link
    details), only when the public internet proves, with DNSSEC, that the
    name does not exist.
- Answers for these names are not rejected by DNSSEC and, with rebind
  protection on, keep their local addresses.
- On mobile data, on a VPN as the default network, or with no network,
  nothing is forwarded: these names behave as they do today.
- A new setting, on by default, with a switch on the Settings page.
- Switching networks never reloads or restarts Unbound.

## Non-goals

- `.local` names: Android 13+ resolves them by multicast, which never
  reaches Unbound.
- Company domains under real public names (`corp.example.com`): never
  forwarded automatically. Users who need one can add a `forward-zone` in
  `custom.conf`.
- A list of local names the user can edit in the WebUI.
- Showing local names on the Blocked lookups page (they are not blocked).

## Anti-goals (a failure even if it works)

- A network can make the module send a real internet name (`google.com`,
  `bank.example`) to its own DNS servers, or switch DNSSEC off for one.
- Private reverse lookups leak to the internet's servers when the
  feature is off or on mobile data (Unbound's built-in protection today).
- Local names keep going to a network the phone has left.
- A reload or restart of Unbound on every network change (the memory spike
  of reading the whole blocklist again).

## Constraints (as the code and Unbound are today)

- Unbound's built-in local zones answer `home.arpa` and the private
  reverse zones itself ("does not exist"), which keeps those lookups off
  the internet. The config options that lift them (`unblock-lan-zones`,
  a `nodefault` zone) apply at start or reload, and would lift them on
  mobile data too. `unbound-control local_zone_remove ZONE` and
  `local_zone ZONE static` lift and restore one such zone while Unbound
  runs (the builder checks this on 1.26.2).
- `unbound-control forward_add +i ZONE ADDR...` and `forward_remove +i ZONE`
  change forwarding while Unbound runs; `+i` also turns DNSSEC off for
  that zone only. The network DNS fallback already uses this for `.`
  (`upstream_network`, `upstream_restore` in `module/lib/fallback.sh`).
- A reload drops every runtime forward. The fallback already redoes its
  own after a reload (`netdns_reloaded`, then `netdns_reapply` in the
  supervisor).
- `private-domain:` (rebind protection's exceptions) is read at start or
  reload. `set_option` may store it without the resolver using it; the
  builder checks this on Unbound 1.26.2.
- `netdns_read` (`fallback.sh`) reads the default network's DNS servers
  from `dumpsys connectivity`. The same line carries the network's
  transports (`Transports: WIFI`) and its announced domains (`Domains:`).
  Today it runs only while Unbound cannot resolve. `dumpsys` is a heavy
  call, and the supervisor's passes (every 30 s) are kept free of extra
  processes when nothing changed.
- With the network DNS fallback active, everything is already forwarded to
  the network's servers; switching back (`upstream_restore`) must not
  remove the local-name forwards.

## Approaches

1. **Forward the local names at runtime (picked by the owner).** On a
   network change, `forward_add +i` each local zone to the network's DNS
   servers; `forward_remove` them when the network goes away or isn't
   Wi-Fi/Ethernet. Unbound's built-in zones for `home.arpa` and the
   private reverse zones are lifted only while forwarding. Builds on the
   fallback's tested mechanism; no reload on network changes; works on
   every kernel; the DNSSEC check of the announced domain fits naturally.
2. **Skip Unbound in the redirect** for these names, by matching them in
   the packet with the kernel's string match (as for `ipv4only.arpa`).
   Follows Android's own server choice, but some kernels lack the match,
   suffix matching on packet bytes is fiddly, private reverse zones are
   awkward to match, and the domain check would need rules made on the fly.
3. **Write the router's address into the config and reload** on each
   network change. Ruled out: a reload re-reads the whole blocklist, and
   network changes are frequent.

## Design

### The setting

- `LOCAL_NAMES`, `0`/`1`, default `1`, in `SETTING_KEYS`.
- Settings page, "Network and blocking" card: switch "Ask the network for
  local names", blurb: "Names like printer.lan or nas.home.arpa go to your
  Wi-Fi's own DNS server, as they would without this module. Only names
  that can't exist on the internet."
- `options.conf`: a `private-domain:` line per fixed name, whatever this
  setting says, and whether rebind protection is on in Settings or not (it
  may be set in `custom.conf` instead; without `private-address` lines the
  line does nothing). It only lets local addresses through for names that,
  when not forwarded, never get an answer anyway, so the switch never
  needs a reload.
- Like `NOTIFY`, `CACHE_KEEP` and `LOG_BLOCKED`, changing it does not
  reload Unbound: it is saved and the supervisor is woken to apply or
  remove the forwards at once.

### Knowing the network

- `netdns_read` also returns the default network's transports and
  announced domains.
- The supervisor reads it when the network may have changed, not on every
  pass: when a cheap fingerprint read with shell builtins changes (the
  phone's addresses, e.g. `/proc/net/if_inet6` and the IPv4 local
  addresses), and at least every maintenance pass (5 min) as a safety
  net. The builder picks the fingerprint and shows it changes on a
  Wi-Fi switch on the emulator.
- The result (servers, transport, accepted domain) is kept in
  `run/localnames` so a reload's re-apply and `ctl.sh diag` can read it.

### Applying

- Wi-Fi or Ethernet with servers: `forward_add +i` for every local zone and
  the accepted announced domain, to those servers (at most four, IPv6 only
  when `ipv6_upstream`, as `netdns_read` already filters); then, for
  `home.arpa` and each private reverse zone, `local_zone_remove` (lift the
  built-in answer). A static zone beats a forward, so this order leaves no
  moment, and no failed call, in which a zone is open to the internet.
- Anything else: `local_zone ZONE static` to restore each built-in zone
  lifted before; then `forward_remove +i` for each zone added before.
- A zone the custom.conf in use sets up itself (a `forward-zone` or
  `stub-zone` named for it, a `local-zone` or a `domain-insecure` for it)
  is left alone: not forwarded, lifted, removed or restored.
- On every change, and when the default network's id changes: `flush_zone`
  for each local zone, so answers from the previous network's router are
  not served on the next, even if its servers have the same addresses.
- Only when something changed (servers, transport, accepted domain);
  after an Unbound reload (the same signal `netdns_reloaded` sets); and
  never in a way that touches `.`.
- Each change is logged once: "local names: asking 192.168.1.1 for lan,
  home.arpa, ..." / "local names: off (mobile data)".

### The announced domain

- Taken from `Domains:`; each candidate must be a plain name (letters,
  digits, `-`, `.`), at most 4 labels, not `.`, not an `arpa` name.
- Accepted only when the running Unbound, with DNSSEC on, answers
  "does not exist" for it with a validated (secure) answer. With DNSSEC
  off in settings, no announced domain is accepted; the fixed names still
  work.
- The result is cached per (network, domain) until the network changes,
  so the check runs once per network, not every pass.
- With rebind protection on: if `private-domain` cannot be added while
  Unbound runs (see Constraints), the accepted domain is written to
  `options.conf` and Unbound is reloaded once for that network. That is
  the only reload this feature ever causes, and only for users with
  rebind protection on whose network announces such a domain.

### Interplay

- The network DNS fallback forwards `.` to the same servers; local zones
  stay as they are. `upstream_restore` leaves them alone.
- The blocklist still applies to local names (local zones answer before
  forwarding), so a blocked name stays blocked.
- `ctl.sh diag` gets a "local names" line: on/off, the servers in use, the
  zones forwarded, and the announced domain with whether it was accepted.

### Tests (test-first)

- `test_ctl.sh` with the `dumpsys` stub (new options for the transport and
  `Domains:`):
  - on Wi-Fi: `forward_add +i lan.` (and the others) to the stub's
    servers;
  - on mobile data or no network: `forward_remove`;
  - a network change: re-applied, no reload;
  - after a reload: re-applied;
  - fallback in and out: local forwards kept;
  - setting off: removed, `options.conf` without the start options;
  - an announced `google.com`: never forwarded; an announced name the
    stub Unbound reports as proven non-existent: forwarded.
- `test_unbound_live.sh`: a real Unbound with the start options and a
  runtime `forward_add +i lan.` to a local test server answers
  `printer.lan` with a private address, with rebind protection on and
  DNSSEC on; a private reverse lookup reaches the test server; the
  announced-domain check run against the real internet for `lan` (proven
  non-existent) and `example.com` (exists).
- WebUI test: the switch on Settings, on by default.
- Emulator: the emulator's Wi-Fi DNS server answers nothing local, so check
  only that the forwards follow the network and that ordinary lookups
  still work.

### Docs

A feature line in the README and a line on the Settings section; a
CHANGELOG line under Unreleased; a paragraph in `docs/DEVELOPMENT.md`; the
new state file and setting in `docs/HANDOFF.md`.

## Left to the builder

- The network-change fingerprint.
- How to make the DNSSEC check (a query through the running Unbound that
  reports the answer code and whether it validated; `dropexec probe`
  could report the AD bit).
- Whether `private-domain` works at run time on 1.26.2, and that
  `local_zone_remove` / `local_zone ... static` lift and restore the
  built-in zones there.

## Calls made in this design (not discussed with the owner)

- The fixed names: `lan`, `home.arpa`, `internal`, `home`, `localdomain`.
  `fritz.box` is left to the DNSSEC check of the announced domain (whether
  it passes depends on whether the name exists publicly; the live test
  will show).
- Reverse zones: RFC 1918 and fd00::/8 only (not 100.64.0.0/10, which is
  the carrier's, nor link-local).
- Wi-Fi and Ethernet only; a VPN as the default network is left alone.
- The switch applies without a reload; the fixed names' `private-domain`
  lines are always in `options.conf` (changed after the final review: also
  with rebind protection off in Settings, for rebind protection set in
  `custom.conf`).
- The blocklist still applies to local names.
