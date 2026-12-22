# Apps without blocking (design)

Short design, approved by the owner on 2026-12-22 ("A": skip only the
blocking). Item 6 of the idea list.

## Intent

Some apps (banking, games) break when a name they need is blocked. Finding
and allowing that name is slow, and allows it for every app. Leave chosen
apps out of the blocking instead, and only out of that.

## Goals

- A page in Settings, "Apps without blocking": search, and a switch per app.
- An app on it skips the blocklists, your own blocklist and "Stop apps using
  their own encrypted DNS". Its lookups still go through Unbound: the
  resolver chosen (encrypted, if so), DNSSEC, the cache, home network names.
- For every user of the phone, and followed when an app is installed again
  or a user is added (as the Wi-Fi login app, HANDOFF item 58).
- A change applies at once.

## Non-goals, limits (said on the page or in the README)

- Android keeps one DNS cache for all apps: after such an app looked up a
  blocked name, other apps reach it too until that answer expires. With
  blocked names answering 0.0.0.0, such an app can get that answer from the
  cache for up to an hour ("doesn't exist" answers are not cached there).
- Before Android 11 lookups are all sent under one uid: no effect there.
- Port 853 (DNS-over-TLS) stays blocked for these apps, and a resolver that
  blocks by itself (NextDNS, Quad9) still does.
- Apps that run as part of Android (uid below 10000) cannot be chosen: the
  rule would cover everything sharing that uid.
- Off Wi-Fi, these apps' lookups of home-network names (`home.arpa`, private
  reverse zones) go to the resolver instead of being answered here.

## Approaches

1. **Through Unbound, without the lists** (picked by the owner): keeps
   encryption and DNSSEC.
2. Past Unbound, as the Wi-Fi login app: the network's DNS, unencrypted.
3. A second Unbound without lists: like 1, but twice the memory; dropped.

How 1 works (checked with Unbound 1.19.2): Unbound listens on a second
loopback port, 5337, whose queries it answers from a view without the lists
(`interface-view`). The firewall sends the chosen apps' port 53 there,
matched by uid, ahead of the rule for everyone. The view applies only when
no `access-control` matches the client, so `unbound.conf`'s "allow all"
becomes an `interface-action: ... allow` per listening address. Clients on
127.0.0.1 match Unbound's built-in loopback rule first and stay blocked on
that port too: dialling it is no way around the lists.

The port is always open, apps or not: no restart when the first app is
chosen, nothing to order, and it costs two sockets per address.

## The design

- `lists/apps.list`: package names, one per line, sorted.
- `ctl.sh apps` (JSON: installed apps, which are chosen, chosen ones no
  longer installed, the Android version), `app-add PACKAGE`,
  `app-remove PACKAGE`.
- Rules: in `UNBOUND_DNS`, after the exempt uids and NAT64 discovery, a
  REDIRECT to 5337 per uid (UDP and TCP). Uids are read as the login app's
  are. A change is applied by the supervisor's next pass, woken for it,
  over the rules in place.
- The page shows names and icons where the root manager offers them
  (KernelSU's `getPackagesInfo`), package names elsewhere.
- A `custom.conf` with its own `access-control` for the phone's addresses
  turns the feature off (the lists apply): noted in DEVELOPMENT.
