# Servers and names on the local network

- [Local networks on Android 17](#local-networks-on-android-17): letting Unbound
  reach a server at home, and what must never be done for it
- [Local network names](#local-network-names): `printer.lan` and the like

## Local networks on Android 17

Android 17 keeps programs off local networks, Unbound included. The module makes
exceptions for just the servers Unbound needs, in a table Android has for that
(`lib/localnet.sh`, `src/localnet.c`).

**The rule.** Android 17's packet filter (`bpf/progs/netd.c`,
`is_local_network_access_blocked`) lets a socket exchange packets with a local
network, the Wi-Fi's or a hotspot's, only if its user is root or `system`, holds
ACCESS_LOCAL_NETWORK, or has an exception for that address. Android 16 let every
user below 10000 through. The DNS servers a network announces stay open to
everyone, on ports 53 and 853 (`addLocalDnsesToBpfMap` in ConnectivityService), so
local names and the fallback need nothing more.

**What breaks without exceptions.** Unbound's user, 3003, holds nothing:

- It can't ask a DNS server at home that the network doesn't announce.
- Hotspot devices' lookups over TCP hang. (UDP ones work, as root opened that
  socket; a TCP connection belongs to whoever accepted it.)
- Nor can a blocklist be downloaded from a server at home: downloads run as
  `nobody`.

### Never make a block in the table of permissions

`map_netd_uid_permission_chunk_map` says who holds what: blocks of 1152 users, 7
bits each, 9 users in a 64-bit word. **r7 made a block there, and the phone
restarted its interface whenever an app was removed.**

- Android goes by a copy of its own of this table, as of the one with the
  exceptions below (both are a `SingleWriterBpfMap`). Of this one it needs what is
  in it: for a block that it did not make it gets null, and
  `BpfNetMaps.forEachUidPermission` dies of that on every removal of an app;
  `system_server` goes with it.
- 3003 is in block 2 (2304 to 3455), which Android doesn't have, so r7 made one.
- `localnet clear`, at the supervisor's start, takes that block away: after an
  update without a reboot it could still be there.

### The exceptions

They are in a BPF table of Android's,
`/sys/fs/bpf/netd_shared/map_netd_local_net_uid_host_allowlist_map`: this user may
reach this address, or everything, on this interface. Android makes them for an
app whose owner picked a device for it, and lets nobody else ask for one
(`allowLocalNetAccess` refuses all but `system_server`). So `localnet open UID
WHAT...` writes them: it looks up where each address is off limits
(`map_netd_local_net_access_map`), makes those exceptions, and takes any other of
that user's away.

- **Before Android 17 nothing of this is done**, whatever tables there are
  (`keeps_users_off` asks for the version). Android 16 has the list of local
  networks from the start, and every one of these tables once Google Play has
  updated that part of Android. But its filter keeps no user below 10000 off, and
  the updated one asks these tables on Android 17 alone.
- **What is open for Unbound** (3003): each server that may be on a local network
  and that the configuration names by address (`localnet_servers`, whenever
  `unbound.conf` is written: the user's servers in the settings, and
  `forward-addr`, `stub-addr`, `primary` and `master` in `custom.conf`), and a
  hotspot's interface while `hotspot.sh` has rules for it.
- **What is open for downloads** (`nobody`): a list's server while that list
  downloads (`home_server_open`; its curl is told to use that address for that
  host).
- **A hotspot's interface is opened for root, too,** though the filter lets root
  pass anyway. A device's connection belongs to root, who opened the port, until
  Unbound accepts it. The filter looks only once whether there is an exception for
  a connection, for whoever owns it at that moment, and goes by that from then on
  (`is_local_net_access_allowed_cached`). If the device's question came in before
  Unbound had accepted, it found none, and held back Unbound's answer: on the
  emulator more than half of these lookups hung.

**When.** Android deletes what is there for a network that ends, and all of it as
its system process starts. So the supervisor runs `localnet open` on each pass
while something is open.

- Away from home, where nothing it wants is off limits, it runs it only when the
  network has changed, and at maintenance.
- netd rewrites `/data/misc/net/rt_tables` as a network comes up or goes.
  `inotifyd` watches it if Unbound has a server at home, and the supervisor then
  looks every 2 seconds for a while, as Android fills its list of what is off
  limits a moment later.
- Unbound is told to forget who did not answer (`flush_infra all`) when something
  was opened.

### The safety net

While an exception is there, the supervisor keeps an eye on Android's system
process. Once that has ended, the exceptions go at once.

- When there is one again, Android's log tells whether the old one crashed (a
  fatal exception, a fatal signal or the watchdog, with its pid). Not before: a
  phone that shuts down ends that process, too, and soon after its log.
- If it crashed, or the log can't be read, `/data/adb/unbound/localnet.off` says
  when and why. There are no exceptions from then on, reboots and updates
  included, until the owner presses "Allow again" on Home (`ctl.sh
  localnet-allow`).
- A restart on purpose logs nothing of the kind, and they come back.

**Why exceptions don't crash Android.** It goes through that table only when a
network ends (`removeLocalNetHostAllowlistForInterface`), looks at each key's
interface, and deletes by key. The keys come from the kernel; what an entry says
comes from a copy of Android's own, which has none of ours. Only `dumpsys
connectivity trafficcontroller` looks at that, and is ready for it: it prints
"Entry is deleted while dumping" for each of ours. This was read in the branches
`android17-release` and `android17-qpr2-release`, and in the code of the owner's
phone: phones get newer versions through Google Play
(`/apex/com.android.tethering/javalib/service-connectivity.jar`).

### Limits

- Not covered: a server that `custom.conf` names by host name, and a list's server
  at home known only by a public IPv6 address.
- **Android's loopback protection, not looked into further.** Android 17's filter
  has a second check, between apps of different profiles over 127.0.0.1, off on
  the owner's phone (`map_netd_loopback_permission_enabled_map` is false). In the
  published source (android17-release) users below 10000, so Unbound's too, are
  let through; the phone's build is newer and its source not public. All DNS the
  module redirects goes over loopback, so look here first should a later Android
  break it for one profile or for all.

### Tests

`test_localnet_kernel.sh` (real tables, and the filter's own rules),
`test_ctl_localnet.sh` (the supervisor) and the emulator on Android 17.

There, the runner is the server at home: a DNS server and a list server at
10.0.2.2, which the Wi-Fi does not announce. It turns Wi-Fi off and on, runs a
hotspot, and installs and removes an app, also after a hot install over r7's
block, and checks that `system_server` lives. Its last steps restart Android's
system process on purpose, and then crash it the way r7 did, by putting r7's block
back and removing the app: the exceptions have to come back after the first, and
to stay away after the second. (Should an Android live through r7's block one day,
the test says so in a note.)

## Local network names

With `LOCAL_NAMES=1` (the default), on Wi-Fi or Ethernet but not a VPN, names of
devices at home go to the network's own DNS servers, at most four of them
(`lib/localnames.sh`).

- **Which names:** `lan.`, `home.arpa.`, `internal.`, `home.`, `localdomain.` and
  the private reverse zones.
- **A domain the network announces** (DHCP domain) is forwarded too, only if
  `dropexec prove` asks the running Unbound and gets NXDOMAIN with the AD bit:
  DNSSEC then proves the name does not exist publicly.
- **At runtime,** with `unbound-control forward_add`, so changing the setting never
  reloads Unbound. Each change flushes the local zones from the cache.

**Unbound's own zones.** Its own `home.arpa.` and private reverse zones would
answer first, so they are lifted (`local_zone_remove`, put back with `local_zone
... static`) while the forward is there. The order is fail-closed: forward first,
then lift; put the zones back before the forward goes.

**Reloads.** What is applied is kept in `run/localnames`, and the supervisor
redoes it after a reload, which drops it. Each reload also marks
`run/localnames.reload` before it starts, and nothing is lifted while that is
there. The marker is checked again after each lift: if it appeared meanwhile, the
reload may have landed first, so the zone is put back until the supervisor's next
pass makes every zone again.

**`custom.conf` wins.** A zone that it sets up itself (a `forward-zone` or
`stub-zone` of that name, a `local-zone` or `domain-insecure` for it:
`custom_zones` in `lib/fallback.sh`) is left alone: never forwarded, lifted or put
back, so it goes where `custom.conf` says on every network.

**Rebind protection.** `options.conf` always lists the fixed zones as
`private-domain`, so their local addresses get through rebind protection, whether
it is on in Settings or set with `private-address` lines in `custom.conf` (without
those, the lines do nothing); with it on in Settings, also each announced domain
that is forwarded. Reverse answers need no such line. They are lines in
`options.conf` because `unbound-control set_option private-domain` has no effect
while Unbound runs.

**Limits**

- They leave a VPN alone only when Android lists `VPN` among the default network's
  transports. These are read from the last ` nc{[ Transports: ` on its `dumpsys`
  line, so the search domains a VPN app sets cannot pass for them; text Android
  prints after them inside `nc{}` still could. A real internet name still needs
  the DNSSEC proof.
- They do not notice `unblock-lan-zones` in `custom.conf`, a forward of a parent
  zone (such as `in-addr.arpa.`), or an `auth-zone` for a local zone: only what
  `custom_zones` finds is left alone. On Wi-Fi the module's forwards win for those
  zones; off it, zones unblocked in `custom.conf` answer "does not exist" until
  the next reload (fails closed). How an `auth-zone` and the runtime forward
  interact was not checked.
