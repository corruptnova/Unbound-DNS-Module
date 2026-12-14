# Fail closed when "Fall back to the network's DNS" is off

Short design, 2026-12-13. The owner approved the approach and this design
in conversation ("one switch").

## Why

Someone who chose Unbound (most of all with an encrypted resolver) so that
the network never sees their lookups may prefer DNS to fail for a moment
rather than leak a lookup in plain text. The Settings switch "Fall back to
the network's DNS" already says "Off: DNS fails instead", but today that
holds only while Unbound runs and cannot resolve.

## How it works today

- **Unbound runs but cannot resolve** (`health_report` in `daemon.sh`):
  switch on, it forwards to the network's DNS servers (network DNS
  fallback), and if those fail too the redirect is held off; switch off,
  the redirect stays and DNS fails. This part already fails closed.
- **Unbound not running** (a crash, a start that keeps failing such as a
  broken `custom.conf`, and the seconds of every restart: settings that
  restart it, a new certificate bundle with DNS-over-TLS, a hot install's
  takeover; and at the supervisor's start until Unbound first answers): the
  supervisor removes the redirect (`daemon_main`, "redirect: removed because
  Unbound is not running"), so apps use the network's DNS in plain text,
  whatever the switch says.
- **IPv6 on a kernel without IPv6 NAT** (`redirect_apply`): IPv6 DNS is
  never redirected, failure or not.
- **Always, by design:** the exempt uids (Unbound, Android's network check
  `1073`, the captive portal sign-in app) and the NAT64 discovery name
  `ipv4only.arpa` use the network's DNS. Apps' DNS-over-TLS (port 853) is
  already rejected.

## Goals

With the switch off, and the module on with its redirect on, apps' DNS
never reaches the network's servers:

1. **Unbound not running:** the redirect stays in place; at the
   supervisor's start it goes in before Unbound first answers. Nothing
   listens on port 5335 then, so lookups fail at once (connection refused)
   instead of going out. Unbound is restarted as today.
2. **IPv6 without NAT:** IPv6 DNS (udp and tcp port 53) is rejected for
   all but the exempt uids, so it cannot go around Unbound. On an IPv6-only
   network with such a kernel that means no DNS: that is what "off" means.
3. **What you see:** the module list and the WebUI's status say DNS is
   blocked because Unbound is not running and falling back is off, e.g.
   "⚠ Not running · DNS is blocked until Unbound runs (falling back is
   off)". The notification for lasting problems works as today.
4. **The switch's text** ends "Off: DNS fails instead, also while Unbound
   is not running."
5. **Switching it** takes effect without Unbound running: turned on while
   Unbound is down, the kept redirect goes at the next pass; the IPv6 block
   is added or removed. Unbound's own config does not use the setting, so
   changing it need not reload Unbound.

## Non-goals

- The exemptions above stay. This is about apps' lookups.
- No new setting, and no change while the switch is on (the default).

## Anti-goals

- **Locked out.** The way out always works and restores normal DNS as
  today: the WebUI (it needs no DNS), the Action button (redirect off),
  Stop, and disabling or removing the module.
- **Any change for people with the switch on.** On behaves exactly as now.

## Approaches

1. **Extend the existing switch (picked).** Off means never, also while
   Unbound is down. One switch, and it matches what "off" already says.
2. **A separate "fail closed" switch.** Would allow "use the network's DNS
   when encrypted DNS is blocked, but never during a restart", an odd thing
   to want, and two switches to explain. Dropped.
3. **Reject port 53 while Unbound is down** instead of keeping the
   redirect. Same effect (nothing answers), more rules to add and remove.
   Keeping the redirect is simpler; the builder may still choose this if
   keeping it turns out awkward.

## Decided

- One switch, `NETWORK_FALLBACK`; its default stays on (1).
- Off: the redirect is kept while Unbound is down, and applied at the
  supervisor's start before Unbound answers (applying it at the start is
  my call, in the same spirit: "never" includes boot; the owner may
  correct it).
- Off: IPv6 DNS rejected where IPv6 NAT is missing.
- A hot install's takeover keeps the redirect across the switch-over when
  the switch is off.

## Left to the builder

- Where exactly in `daemon_main` and `redirect.sh`; how the IPv6 reject is
  built (a filter-table chain with the exempt uids first, as
  `UNBOUND_DOT` does); what `ctl.sh status` adds for the WebUI; making the
  setting apply without a reload (`NO_RESTART` in `settings.js` and the
  backend's no-reload keys).
- Tests: `test_ctl.sh` (Unbound killed or failing to start with the switch
  off and on; the IPv6-without-NAT stub; the switch flipped while Unbound is
  down; the takeover), the WebUI test, and an emulator stage. The emulator
  has no IPv6 NAT, so it can check the IPv6 reject; with the switch off,
  killing Unbound must make lookups fail rather than go out, and they must
  work again once it is back. The existing "DNS keeps working with a broken
  config" stage stays for the switch on.
- Docs: README (the setting), `docs/DEVELOPMENT.md`, CHANGELOG
  (`## Unreleased`), the handoff.
