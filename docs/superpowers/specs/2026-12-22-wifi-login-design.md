# Wi-Fi login pages (design)

Approved by the owner on 2026-12-22: the login app past Unbound, Android's
network check left on it. Builds on `approute` ("Apps without blocking").

## Intent

"Sign in to network" opens a page whose name often only that Wi-Fi's own DNS
server knows. The module meant to let Android's login app past the redirect
by its uid, but the firewall never sees that uid (HANDOFF item 61), so its
lookups end at Unbound:

- With mobile data on, Unbound works over that, the fallback never starts,
  and a name only the Wi-Fi knows does not exist.
- Without mobile data the page loads once the fallback starts, after a
  minute or two; with falling back off, never.

## Goals

- The login app's lookups reach the DNS server Android asks, on the network
  it asks on, at once, whatever Unbound does.
- Every other app's lookups stay on Unbound, falling back off included (but
  see Android's DNS cache below).
- If a part of it is missing, the lookup goes to Unbound, as today.

## Non-goals, limits

- **Android's network check** (uid 1073) stays on Unbound. Past it, Android
  could keep a Wi-Fi on which Unbound cannot resolve instead of moving to
  mobile data. The catch: without mobile data and with falling back off, the
  sign-in prompt may not appear unless the check's answer is in the cache.
- IPv4 DNS servers only. IPv6 would need an address on the phone that apps
  can see, and IPv6 NAT. (Since 2026-12-26 the login app's IPv6 lookups fail
  at once, so that Android asks the IPv4 server where there is one.)
- Android 11 and Linux 4.17 or later, as `approute`; before, as today.
- **The page in the browser.** On Android 16 the login app may open the page
  as a custom tab of the default browser, on the Wi-Fi's network
  (`CaptivePortalLoginActivity`, flag `captive_portal_custom_tabs` in
  `captive_portal_login`: off unless Google turns it on; from QPR2 also when
  the Wi-Fi's captive portal API asks for it). The lookups are the browser's
  then and go to Unbound, as today. "Use classic view" in the tab's menu
  (QPR2) opens the page in the login app. Found while building this. To cover
  it, the browser's uid would need the same rules, but only for the network
  that wants a sign-in, so the module would have to know at once which one
  that is. (Since then the page is kept in the login app:
  `2026-12-26-login-page-in-browser-design.md`.)
- **Android's DNS cache** is one per network, for all apps. What the Wi-Fi's
  server told the login app, other apps on that Wi-Fi get from there until it
  runs out, as on a phone without the module.
- The login app's lookups are not encrypted and not filtered: the Wi-Fi's
  server is the one that knows the page.

## How

For each uid of the login app (every user's copy, uid 10000 or more):

1. Routing rule, priority 5336 (before the apps' 5337): its port 53 looks in
   table 533754, whose one route is "local, source address 203.0.113.53".
   That address (from a range for examples, on no network) is made local
   by a route in the `local` table, so no interface shows it.
2. mangle, `UNBOUND_LOGIN` from OUTPUT: what comes from that address and was
   opened by root (Android's resolver) or by the login app, or has no socket
   any more (a connection's last packets), gets mark bit 21, which Android
   leaves unused. A changed mark makes the kernel choose the route again, now
   by the mark Android's resolver set for that network; the rule in 1 leaves
   out what has the bit.
3. nat, `UNBOUND_DNS`: what has both the address and the bit returns, before
   the redirect.
4. nat, `UNBOUND_LOGIN` from POSTROUTING: the same gets the network's own
   address (MASQUERADE).

Why the bit in 3: an app may use the address, but not set a mark, so it ends
at Unbound; and if 2 is lost, so does the login app, as today.

Set after the redirect in the order 4, 2, 1; removed before it, 1 first.
Checked on maintenance passes and after a repair. `lib/login.sh`:
`login_sync [rebuild]`, `login_clear`. `approute set|list login`.

## Tests

- `test_login_kernel.sh`: real kernel, a Wi-Fi and mobile data each with its
  own DNS server, routed by mark as netd does, falling back not involved.
- `test_ctl_lifecycle.sh`: order, rebuild, repair, removal, an old kernel.
- Emulator: the login app's uid resolves a blocked name while another app
  does not, and resolves while Unbound is down with falling back off.
- By hand: a real login page.
