# Network card

## Why

On one Wi-Fi network encrypted DNS failed because a firewall cut every TLS
hello that named a DNS provider (SNI). Finding that took a diagnostic
report and three hand-run curl commands. The WebUI should say it in plain
words: what network the phone is on, what Unbound is asking right now, and,
when encrypted DNS fails, why.

## What the user sees

A card on the main page, under the status card, collapsed by default (the
open/closed state is remembered in localStorage). Collapsed, it is one line:
a coloured dot and `<network type> · <the one thing that matters>`, such as
"Wi-Fi · all good", "Wi-Fi · network's DNS: encrypted DNS blocked by name",
"Mobile data · sign in to this network". Open, it shows:

- **Connected to**: network type (Wi-Fi, Mobile data, Ethernet, plus VPN),
  the network's DNS servers, notes (IPv6-only with NAT64, sign-in page,
  not validated by Android).
- **Unbound asks**: its own upstream (Recursive or the encrypted servers),
  or the network's DNS (fallback since HH:MM), or nothing (not blocking),
  and what the settings ask for when that differs.
- **Encrypted DNS check** (encrypted resolvers): per server, whether port
  853 connects, whether TLS completes with the server's name and without
  it, whether the certificate is valid; the phone's clock against a
  server's; a verdict in one sentence; a button when there is a fix (turn
  on Hide server name). "Check now" runs it again.
- **Local names**: the line the diagnostics already print.
- **Recent**: the last network, health, redirect and resolver events from
  module.log, newest first, at most 8.
- Warnings that apply: Private DNS on (it bypasses Unbound), a VPN.

## How

- `lib/netcheck.sh`, `ctl.sh netcheck` (runs the check, prints JSON) and
  `ctl.sh network` (everything above as JSON, including the summary line).
- The check runs curl as Unbound's user (which the module's own port-853
  block exempts), up to two servers (one per TLS name, IPv4 first), with
  the CA bundle on fd 3: with the name (SNI, certificate checked), and,
  when that fails or Hide server name is on, without it. Classified by
  curl's exit status and its connect/TLS times: ok, cut, port, cert.
- Clock: the Date header of https://1.1.1.1/ (certificate not checked, as
  a wrong clock fails it); more than 5 minutes off is "wrong".
- Verdicts, in order: clock, ok, sni (with name fails, without works), port
  (nothing connects), intercept (certificate not valid), fail.
- The supervisor starts the check in the background when it switches to
  the network's DNS or holds the redirect off with an encrypted resolver.
  The result records the network id; one for another network is shown as
  from an earlier network.
