# Stop apps using their own encrypted DNS (design)

Short design, approved by the owner on 2026-12-22 ("Names only, on by
default, go ahead"). Item 5 of the idea list.

## Intent

Apps and browsers with their own DNS-over-HTTPS (DoH) skip Unbound, its
blocking and its DNSSEC, and the README lists it as a known hole. DNS over
TLS and QUIC (port 853) is already rejected and Android's Private DNS is
turned off; DoH runs on port 443 like any web traffic, so it can only be
caught by the server's name or address. Chrome needs no setting for it:
in its default "automatic" mode it switches to DoH by itself when the
network's DNS server is a known provider (a router set to 1.1.1.1, a
carrier using 8.8.8.8).

## Goals

- A Settings switch, "Stop apps using their own encrypted DNS", on by
  default (also for those who update: the setting is new).
- On: Unbound answers "no such domain" for a list of known DoH servers'
  names, and for Firefox's signal name `use-application-dns.net` (which
  makes Firefox turn off DoH it had turned on by default). Browsers in
  automatic mode then fall back to the phone's normal DNS: Unbound.
- Your allowlist wins: an allowed name, or a name under an allowed one, is
  not blocked; an allowed name under a listed one is let through.
- The Blocked lookups page shows these names when recording is on, so you
  can see which app tried.

## Non-goals and anti-goals

- No blocking by IP address (the owner chose names only): apps that dial a
  DoH server's address directly still get past. HTTPS to those addresses
  (the 1.1.1.1 website, the module's own clock check) keeps working.
- No downloaded list: it ships in the module and is updated with releases.
- Not a failure if Chrome in "Secure DNS: custom provider" mode stops
  loading pages: that mode never falls back; turning it off (or the
  switch) is the user's choice. The switch's text says so.
- Normal browsing must not break: the list holds DoH servers' names only,
  never a provider's main site or any name used for something else.

## Approaches

1. **Names only** (picked by the owner): no answer for DoH servers' names.
   Nothing breaks; apps using an address directly get past.
2. Names plus addresses: also reject port 443 to known DoH addresses.
   Closes that gap, but can break apps without a fallback and blocks
   HTTPS to those addresses (the module's own 1.1.1.1 clock check would
   need an exception).

Where the names go (my call, a builder decision): in `options.conf`, which
`write_options_conf` rewrites at every start and every settings change, as
`local-zone: "NAME." always_nxdomain`. Updates get the list at their first
start, the switch is an ordinary settings reload (no blocklist rebuild),
and the "domains blocked" count stays the lists' own. Unbound takes a name
that a list also blocks with a warning, the later definition (the list's)
winning: still blocked. The other way, through the blocklist merge
(`merge.awk`, a new tag), would need a blocklist rebuild for each switch
change and at the first start after an update.

## The design

- Setting `BLOCK_DOH`, 0 or 1, default 1, in `SETTING_KEYS`, defaults and
  validation (`settings.sh`), restored by Restore all defaults.
- The list: `module/conf/doh.list`, one name per line, `#` comments, each
  name blocking itself and every name under it. It holds the providers
  Chrome, Edge, Firefox and Android ship (Google, Cloudflare, Quad9,
  CleanBrowsing, OpenDNS, NextDNS, Comcast, CIRA, AdGuard, Control D, ...)
  and other well-known public DoH services, each a DNS-only name (for
  example `dns.google`, `cloudflare-dns.com`, `dns.quad9.net`, not
  `google.com` or `quad9.net`), plus `use-application-dns.net`.
- `write_options_conf`, with the switch on: one `always_nxdomain` zone per
  listed name, whatever "Blocked names answer" says (Firefox needs "no
  such domain", not 0.0.0.0), skipping names the allowlist covers (the
  name or a parent allowed), and a `transparent` zone for each allowed
  name under a listed one.
- Settings page, Network and blocking: the switch, with the text "Answers
  'no such domain' for known DNS-over-HTTPS servers, so browsers and apps
  use Unbound. Off: apps with their own encrypted DNS, such as Chrome's
  Secure DNS, skip Unbound and its blocking." (wording to settle in the
  plan).
- An allowlist change (`list_edit`, then `lists_rebuild` and its reload)
  rewrites `options.conf` before that reload, so an allowed DoH name works
  at once.
- `ctl diag` prints `options.conf` line by line: it shows one line with the
  number of DoH names blocked instead of each of their zones.
- README: the "bypasses Unbound" note says what the switch does and what
  it cannot do (apps using an address); the Settings list gains the
  switch; "Nothing is blocked until you do" keeps true for your lists.
  CHANGELOG one line; DEVELOPMENT.md a paragraph; HANDOFF an item.

## Left to the builder

- The list's exact contents, each name checked against its provider's
  documentation, and kept to DNS-only names.
- The switch's final wording, in the plain style of the other switches.
- Tests: `options.conf` with the switch on and off, the allowlist cases,
  the setting's default and validation, the WebUI switch; and with the
  real Unbound in the live test, that a listed name and the canary get
  "no such domain" with "Blocked names answer" set to 0.0.0.0.
