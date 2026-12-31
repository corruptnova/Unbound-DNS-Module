# Apps

- [Apps' own encrypted DNS](#apps-own-encrypted-dns): kept from bypassing Unbound
- [Apps without blocking](#apps-without-blocking): chosen by the user
- [Wi-Fi login pages](#wi-fi-login-pages): Android's login app asks the Wi-Fi's
  own DNS server

## Apps' own encrypted DNS

DNS-over-HTTPS runs on port 443 like any web traffic, so it is caught by the
server's name: known servers "do not exist". Browsers in automatic mode then
fall back to the phone's DNS.

- With `BLOCK_DOH=1` (the default) `doh_zones` in `settings.sh` writes an
  `always_nxdomain` zone for each name in `conf/doh.list` (and all under it) into
  `options.conf`. It is always "no such domain", whatever "blocked names answer"
  says: Firefox turns its default DoH off only on that answer for
  `use-application-dns.net`.
- The zones are in the view `phone`, which only port 5335 has. [Hotspot
  devices](hotspot.md) keep their encrypted DNS.
- `options.conf` is rewritten at every start and settings change. So an update
  has the zones at its first start, and the switch is an ordinary settings
  reload. The blocklist count stays the lists'.
- **The allowlist wins:** a listed name it covers is left out, and a name it
  allows under a listed one gets a `transparent` zone. The view answers before
  the lists do, so a name you block under such an allowed one is in it as well,
  and a change to either list rewrites `options.conf` before its reload.

**Limits** (names only: the owner's choice)

- Apps that reach a DNS-over-HTTPS server by its address still get past.
- A list that also blocks Firefox's `use-application-dns.net`, with blocked names
  answering 0.0.0.0, answers it 0.0.0.0 (the list's line comes later and wins),
  so Firefox keeps DNS-over-HTTPS on. But its provider's name does not resolve
  either, so it falls back to the phone's DNS, unless set to Max protection.

## Apps without blocking

Lookups of the apps in `lists/apps.list` are answered without the blocklists
(`lib/apps.sh`, `src/approute.c`). They are told apart by policy routing, as the
firewall cannot.

**How.** Android's resolver (netd) opens a lookup's socket as root and then
hands it to the app that asked with `fchown` (Android 11 and later). The
firewall's `owner` match looks at who opened a socket, so it never sees the app;
policy routing (`uidrange`) looks at who owns it now.

1. For each uid of these packages (each user's copy, read as the login app's
   are) there is a routing rule, priority 5337: its port 53 looks in table
   533753. That holds one route: "local, and the source address is 127.53.53.7"
   (`::1` for IPv6).
2. The firewall then redirects the lookup to 5335 like any other.
3. Unbound answers these two addresses from the view `apps` (`runtime.conf`),
   which has none of the lists, nor `options.conf`'s DNS-over-HTTPS zones.

A view shows nothing of the global local zones, `local-data` in `custom.conf`
included. Unbound's built-in ones are its own, but for the home network's: those
are left out (`nodefault`), so that these names go where `localnames.sh` forwards
them.

**The rules**

- They are only there with the redirect: set after it, removed before it
  (without it, they would lead to nothing). Android's network service empties the
  routing rules when it restarts; a maintenance pass puts ours back.
- `approute` sets them over netlink, because Android's own `ip` cannot match a
  port. A kernel before 4.17 cannot either, and takes such a rule for one about
  all of the app's traffic. `approute check` finds that out, by setting one that
  matches nobody and reading it back, and the page says so.
- **A rule without the redirect** leaves the app without any DNS, so none may
  outlive it. Each pass without the redirect removes what is left
  (`run/apps.rules`, `run/login.rules` say there may be some). A repair that
  fails takes everything away. Where `approute` fails or is gone (an older
  version installed over this one), Android's `ip` removes them by priority and
  table. While apps are chosen, the IPv6 jump is looked at on every pass.
- With no app chosen, nothing is asked of the kernel at all.
- Only the supervisor changes the rules: `app-add` marks `run/apps.changed`,
  wakes it and waits for its pass. Uids below 10000 (Android's own, shared) never
  get a rule.
- The page takes names and icons from the manager (`getPackagesInfo`,
  `ksu://icon/`) where it has them.

**Limits**

- No protection against an app that wants past the lists: one that asks Unbound
  from 127.53.53.7, or over `::1`, is answered without them. It could as well
  bring its own encrypted DNS.
- An app that sends its own DNS packets from a socket bound to the phone's
  network address keeps that address, and the lists.
- Android's one DNS cache lets other apps reach a name such an app looked up
  until its answer runs out. With 0.0.0.0 answers it also gives such an app that
  answer, for up to an hour ("doesn't exist" carries no SOA, so Android does not
  keep it).
- A phone whose maker makes Android send all lookups under one uid
  (`enforceDnsUid`) shows no effect. Apps sharing a uid are left out together.
- Off Wi-Fi, these apps' lookups of `home.arpa` and private reverse names go to
  the resolver.

`test_apps_kernel.sh` checks all this on a real kernel, in a network namespace,
with sockets opened and handed over as netd does.

## Wi-Fi login pages

Often only the Wi-Fi's own DNS server knows the page to sign in on. So the
lookups of Android's login app go past Unbound, to the server Android asks on the
network it asks on (`lib/login.sh`, `src/approute.c`). IPv4 servers only.

**How.** As for [apps without blocking](#apps-without-blocking), a routing rule
per uid (priority 5336, table 533754) has them sent from an address of ours,
203.0.113.53. It has to be one that may leave the phone, so not from
127.0.0.0/8: `approute` makes it local with a route in the `local` table, and no
interface shows it. Then:

- mangle `UNBOUND_LOGIN`, from OUTPUT, sets mark bit 21 on what comes from there
  and was opened by root (netd) or the login app, or has no socket any more (a
  connection's last packets; without them the server keeps it open).
- When a packet's mark changes the kernel routes it again, by the rest of the
  mark, with which netd chose the network. That second look must not end at our
  rule again, so the rule leaves out what has the bit (`fwmark 0/0x200000`).
  Without that it only works because no kernel so far looks at the uid then;
  since 5.15 it does look at the port. netd does not use bit 21.
- nat `UNBOUND_DNS` returns what has the address and the bit, before the
  redirect. An app may use the address but cannot set a mark, so it ends at
  Unbound; so does the login app when the marking rules are lost.
- nat `UNBOUND_LOGIN`, from POSTROUTING, gives it the network's own address.

**Over IPv6** there is no such way: the kernel takes no source address there that
no interface has, and one on an interface can be seen by apps. Android lists a
Wi-Fi's IPv6 servers before its IPv4 ones (`IpClient.assembleLinkProperties`) and
stops at the first answer (`res_send.cpp`), so on a Wi-Fi with both, the login
app would always get Unbound's.

- While IPv6 is redirected, its lookups to any IPv6 server therefore fail at once
  (a rule per uid, priority 5336, port 53: unreachable), and Android goes on to
  the IPv4 server.
- On a Wi-Fi that hands out IPv6 servers alone, the login app then gets no
  answer.
- Without IPv6 NAT nothing is redirected, and it asks the IPv6 server itself.

**The page stays in the login app.** Since Android 16 it can open in the default
browser instead (a "custom tab"): when Google turned that on for the phone or for
everyone, or the Wi-Fi asks for it. The lookups would be the browser's then, and
go to Unbound.

- So while DNS is redirected the module has Android's flag for it at -1, which is
  "off in any case" to the login app (`isFeatureNotChickenedOut` in
  `CaptivePortalLoginActivity`): `device_config override captive_portal_login
  captive_portal_custom_tabs -1` (`logintab_*` in `lib/login.sh`).
- An override, which Android has since 15, is the phone's own value: Google's are
  kept beside it and count again after `clear_override`. That is done when the
  redirect is turned off, on Stop, and when the module is disabled or removed.
- `LOGIN_TAB_OFF` in `settings.conf` notes that the override is ours; someone
  else's stays, and is not taken back. Android's rescue mode can empty such
  values, so maintenance passes look again (one short call).

**In and out.** They go in after the redirect, the routing rules last, and out
before it, the routing rules first. `login_sync` looks at them on maintenance
passes and after a repair, and `redirect_apply` rebuilds them. Where the kernel
cannot do it the login app stays on Unbound, as every app: its page then loads
once the network DNS fallback starts, or never with falling back off.

**Limits**

- Android's DNS cache is one per network, for all apps: what the Wi-Fi's server
  told the login app, other apps get from there until it runs out (the server
  says how long) or the phone leaves that Wi-Fi. That is so without the module
  too. Android never empties it after a sign-in, and offers no command for it.

`test_login_kernel.sh` (a real kernel, two networks chosen by mark, each with its
own server) and `test_ctl_login.sh` (the supervisor) test it.
