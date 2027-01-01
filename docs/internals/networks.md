# When a network gets in the way

What happens when Unbound cannot resolve, and how the module tells why.

- [Health check and network DNS fallback](#health-check-and-network-dns-fallback)
- [A network that swallows DNS, a slow one, and a dead spot](#a-network-that-swallows-dns-a-slow-one-and-a-dead-spot)
- [Servers that do not answer](#servers-that-do-not-answer): two settings in
  `unbound.conf`
- [Name servers' IPv6 addresses, where IPv6 does not work](#name-servers-ipv6-addresses-where-ipv6-does-not-work):
  two more
- [Hide server name](#hide-server-name), [hiding it by itself](#hiding-the-name-by-itself), and
  [networks remembered](#networks-remembered)
- [Network page](#network-page), and the check behind it

## Health check and network DNS fallback

While the redirect is on, the supervisor looks at Unbound's counters every
minute. If Unbound cannot resolve, it is switched to the network's own DNS
servers, and goes on blocking.

1. **Suspicion** (`health_suspect`): most lookups fail, or hardly any gets an
   answer.
2. **The question:** Unbound is asked for a random `.com` name it cannot have
   cached (`dropexec probe`, one DNS question, asked again every second).
3. **The switch,** if Unbound cannot answer and Android has a network:
   `unbound-control forward_add` to the network's servers, with DNSSEC failures
   let through.
4. **The way back:** a second, short-lived "test" Unbound on port 5336 checks from
   time to time whether the main one could resolve on its own again.

If the network's servers fail too, the redirect is held off (`run/bypass`), so
apps use the network's DNS without blocking. With the fallback setting off, DNS
fails on such a network until Unbound can resolve. The reason shown
(`health_why`) depends on the resolver: with DNS-over-TLS it says the network may
block encrypted DNS.

**The commands.** `upstream_network` is `forward_add +i . ADDRS` and `set_option
val-permissive-mode: yes`. `upstream_restore` is `forward_remove +i .`
(Recursive), or `forward_add +t . ...` and `insecure_remove .` (DNS-over-TLS),
then the DNSSEC setting, then flushes. A reload undoes the switch, so the
supervisor makes it again (`netdns_reloaded`, `netdns_reapply`).

**Limits**

- A VPN as the default network: its DNS servers are used, nothing special.
- A `custom.conf` setting its own `auto-trust-anchor-file`: both Unbounds may
  write it during a check.
- A network whose IPv6 server list keeps changing triggers a check every 30 s.
- A Wi-Fi name containing ` lp{` could set its own network's servers (no gain for
  an attacker: whoever runs the network already picks them).
- `dumpsys` runs every 30 s while Unbound cannot resolve (and in a dead spot, held
  off, a question to the network's DNS servers with it), and, with local names on
  (the default), at every maintenance pass (5 min) and on each pass for 30 s after
  each change of the phone's addresses. Every 30 s too while a
  [remembered](#networks-remembered) Wi-Fi is connected but not in use.

## A network that swallows DNS, a slow one, and a dead spot

All three look alike from inside Unbound: it asks, and nothing comes. What to do
differs, so the health check tells them apart.

| | What it is | What is done |
| --- | --- | --- |
| Swallows DNS | drops what goes to foreign DNS servers, without a word | switch to the network's servers |
| Slow | answers come, but late | nothing |
| Dead spot | nothing gets through at all, for a while | wait; hold the redirect off only after three looks in a row |

**Noticing it.** Where foreign DNS is dropped without a word, lookups do not
fail, they get no answer: Unbound goes on asking for minutes. So `health_suspect`
also compares the lookups with the replies to them
(`total.num.recursivereplies`, less the SERVFAILs, which are counted there too):
one in five or less is trouble.

**Not for a slow network.** Few replies are counted there as well, because
Unbound does not send one that took it longer than `discard-timeout` (1.9 s); the
app asks again and gets it from the cache. But the records arrive, and
`rrset.cache.count` grows: then it is no trouble. Without that second look every
slow network would be suspected.

**Telling a dead spot** (`_health_confirm`). It asks the network's own servers
itself (`health_ask_network`; as Unbound's user, whom the redirect leaves alone).

- If they answer and Unbound does not, it falls back at the first look.
- If nobody answers, the redirect is held off only after three looks in a row,
  and Unbound is not switched to those servers: that, and back, empties its cache.
  (In the fallback one such look is enough: there it asks those servers already.)
- Every look asks the network's servers before it asks Unbound for the last time.
  The other way round, a connection that comes back in between looks like a
  network that lets lookups through to its own servers only.
- While the redirect is held off nothing is blocked, so the network's servers are
  asked again every 30 s, and as soon as one answers, Unbound is looked at again.
- Where Android names none that Unbound can use (link-local ones only, say), they
  cannot tell: then lookups that fail count as a network that refuses them, at the
  first look, and lookups without an answer as a dead spot.

## Servers that do not answer

After a dead spot, lookups could go on failing long after the network was back.
Two lines in `unbound.conf` keep that to seconds: `infra-cache-max-rtt: 12000`
(it waits 12 s at most) and `infra-keep-probing: yes` (a server that seems down is
tried again and again, one question at a time).

**Why it happened.** Unbound waits twice as long for a server each time it does
not answer, by default up to two minutes, and then does not ask it at all until
what it knows of the server runs out (`infra-host-ttl`, 15 minutes). In a dead
spot, where packets vanish without an error, that happens to every server it
tries: the only ones there are where it forwards (encrypted DNS, a DNS server at
home), those of the sites that apps keep asking for with Recursive.

- Over DNS-over-TLS a connection keeps the limit it was started with, too:
  `flush_infra` does not close it, and new questions for that server join it while
  it is still being set up.
- The health check makes Unbound forget all that, but only once it has found
  trouble, and it looks once a minute.

**What it costs.** A server that answers is always preferred, so one that is down
for good costs nothing while another of the same site answers. A site whose
servers are all gone does cost something: lookups for it always wait until the
app gives up (some 20 s), while Unbound with its own limits says SERVFAIL at once
after some minutes.

**Before changing them**

- Never the limit alone: servers would be given up after less than a minute in a
  dead spot instead of some minutes.
- Why 12 s: from there on Unbound asks a server only one question at a time
  anyway, versions before 1.23 do not try again with a lower limit, and with 8 s
  nothing resolves over DNS-over-TLS on a network that needs 3 s for a round trip
  (it takes three of them until the first answer).
- `tests/test_unbound_live.sh` pauses a DNS-over-TLS server until Unbound counts
  it as down, and lets it go on. To try this by hand, packets must vanish on their
  way in (`iptables` in `INPUT`): what is dropped on the way out, UDP reports at
  once, and Unbound does not count what it could not even send. So no network at
  all (airplane mode) does no harm, and the emulator's `cut_unbound_except` is no
  dead spot for Recursive.

## Name servers' IPv6 addresses, where IPv6 does not work

With Recursive, lookups failed on networks without working IPv6: Unbound gives a
lookup up after a number of tries, and spent them on addresses it could not
reach. Now `unbound.conf` allows more tries (`max-sent-count: 80`,
`max-global-quota: 1000`), and Recursive asks IPv4 addresses first (`prefer-ip4`,
in `options.conf`).

**Why it happened.** Most name servers have an IPv4 and an IPv6 address. Unbound
picks one of those within 400 ms of the best, and takes 376 ms for one it knows
nothing of.

- **No IPv6:** a packet to an IPv6 address cannot be sent, so nothing is ever
  known of it. Once Unbound waits longer than 776 ms for each IPv4 address of a
  zone, because of timeouts in a dead spot or because the network is slow (its
  first guess is three times the first round trip), only the IPv6 ones are left:
  it tries each five times, 65 times in all for `.com`. But by default it gives a
  lookup up after 32 tries. New names then failed until the health check made
  Unbound forget all that, and on a slow network soon again after it.
- **IPv6 that gets nowhere:** the tries count, and add up. With those for the
  servers' own names and for DNSSEC, some sites need more than the 200 that
  Unbound allows a lookup in all, and if those run out while a zone's keys are
  looked up, every lookup in that zone fails for a minute.

**IPv4 first** is safe: nearly every server has such an address, IPv6-only
networks mostly bring IPv4 along (464XLAT), and where they do not, IPv6 is still
tried. Not for encrypted DNS, whose few servers are the user's choice.

**Stuck lookups are dropped.** One from a dead spot can now go on for a minute or
more after it, asking dead addresses for up to 12 s each, and new questions for
the same name wait for it. So before the health check asks Unbound for the last
time, Unbound drops the lookups it is working on (`flush_requestlist` in
`health_probe`); the apps ask again.

Ubuntu 24.04's Unbound, which the tests run, does not know `max-global-quota`
(`for_host_unbound` in `tests/lib.sh`).

## Hide server name

Some networks let port 853 through but cut any TLS connection whose hello names a
known DNS server (SNI). `HIDE_SNI=1` stops sending the name: `tls-use-sni: no` in
`options.conf`, applied by a reload, for encrypted resolvers only (the WebUI
greys it out under Recursive).

- Unbound still checks the certificate against the name after `#`.
- Cloudflare and Quad9 present a valid certificate without SNI. ControlD refuses
  the connection, and NextDNS-style servers that pick the account by name fail.
- To check a network by hand, as root (exit 35 means the name was cut off):
  `$BIN/dropexec run 3003 3003 3003 $BIN/curl -sk -o /dev/null --connect-to
  dns.quad9.net:853:9.9.9.9:853 https://dns.quad9.net:853/`, then the same with
  `example.com` as the name.

### Hiding the name by itself

`HIDE_SNI=0` does not mean the name is always sent. Where a network blocks by it,
the module finds that out, and hides it on that network (`lib/hidename.sh`).

1. The health check finds that Unbound cannot resolve with an encrypted resolver.
   It switches to the network's DNS as usual and starts `netcheck`.
2. The end of that check (`run/netcheck.new`) wakes the supervisor
   (`hidename_act`). Where the check blames the name (`sni`) or could not tell
   (`fail`, `intercept`), the test Unbound is asked without it
   (`test_unbound_check hide`, `test-options.conf`).
3. If that resolves, `run/hidename` holds `NET on`, `write_options_conf` writes
   `tls-use-sni: no`, and Unbound is reloaded, its cache kept.

It is a guess that is proven, not a setting. It ends on another network
(`hidename_tick`, noticed as local names notice one), when Unbound cannot resolve
with it either (`hidename_failed`), when a check reaches a server with its name, at a
new supervisor, and when the user hides the name or chooses Recursive.

**Where hiding does not help,** or nothing connects (`port`), the file holds `NET
blocked`: the network blocks encrypted DNS. That is only said where something else
works there (1.1.1.1 told the time over HTTPS, or the network's DNS answers) and
the network does not wait for a sign-in. It goes in the status, the module list
and the Network page, and as a notification at once (`dotblocked` in
`problem_tick`, without the ten minutes the others wait).

Each failing look starts a new check, but a check that ends never starts a look of
its own, so they cannot chase each other.

Tests: `tests/test_ctl_hidename.sh`; `tests/test_unbound_live.sh` puts a real
Unbound behind `tests/snicut.py`, which cuts TLS by the name; the emulator does it
with `iptables -m string`.

### Networks remembered

Finding that out takes a minute or two, in which lookups fail. So a network where
hiding the name helped is noted in `hidename.known`, and the next time the name is
hidden there at once (`_hidename_recall`), by a reload that keeps the cache.

- **Told apart by name** (`$net_name`, from the default network's line in `dumpsys
  connectivity`), as Android numbers networks anew at each connection: a Wi-Fi's name
  (`SSID: "..."`; on Android 8 `extra: "..."`), or mobile data's access point (`extra:
  ...`). Ethernet, VPNs and a Wi-Fi whose name Android does not print are not
  remembered.
- **Noticed fast.** netd rewrites `rt_tables` as a network comes up. inotifyd watches
  it, and `notify.sh` wakes the supervisor if any network is remembered (or a DNS server
  may be [at home](home-network.md#local-networks-on-android-17)). It then looks every 2
  seconds, five times, and on each pass for 30 s after the phone's addresses changed.
- **A Wi-Fi that waits for a sign-in** is connected, but Android goes on using mobile
  data. Nothing tells when that changes, so while a remembered Wi-Fi is among the other
  networks (`$net_others`) it is looked at every 10 s for five minutes, then on each
  pass. If lookups look like trouble before that, `hidename_suspect` looks at once.
  Mobile data among them does not count: Android can keep it in the background all day.
- **Otherwise it does not look.** Each look is a `dumpsys connectivity`, so on a
  remembered network in use, or far from any, there is none between two changes but on
  maintenance passes.
- **Is it still so?** Ten seconds later the network is checked, once for each
  connection, and not before a sign-in. The supervisor gets up for that, and the end of
  the check wakes it. If a server is reached with its name, the name is sent again and the
  network forgotten; not forgotten while a VPN is on, as the check may have gone through
  that. The user's own "Check now" counts as well.
- **Forgotten** also when hiding the name does not help there any more, and by the
  button on "This network" (`ctl.sh network-forget`: the supervisor does it on its next
  pass). At most 20 are kept, and none that was not met for a year.

**Where the names are.** They tell where someone has been: only root can read the file,
and they are in no log, no diagnostics (which say how many there are) and no backup.
Keep it that way.

**Limits**

- Anyone can give a Wi-Fi the same name. What that brings about is a hidden name, as
  any network can today by cutting connections; the certificate is still checked.
- A Wi-Fi's name that itself contains ` SSID: "` is known by what follows it.
- With Hide server name on, nothing is learned, as nothing fails.
- Networks that block port 853 altogether are not remembered: to begin there with the
  network's own DNS would give up encryption without having tried.

Tests: `tests/test_ctl_known.sh`; the emulators leave such a Wi-Fi and come back.

## Network page

`ctl.sh network` gives the WebUI's Home and "This network" everything as JSON,
including the one line on Home (`summary`). It comes from `dumpsys connectivity`
(`netdns_read` also reads the default network's transports and capabilities),
`run/netdns` and `run/bypass`, `module.log` and the last check.

**The check,** `ctl.sh netcheck` (`lib/netcheck.sh`), tries the encrypted servers
the way the check by hand above does, as Unbound's user, with the CA bundle on fd
3 and no ALPN (as a DNS-over-TLS client):

- At most two servers, of two providers (the last two parts of the TLS name; IPv4
  first), with the name and, when that fails or the name is hidden, without it.
- Where all servers are one provider's and none gets through, 1.1.1.1 is tried too
  (`control=`): if that works, it is the server that does not answer, not the
  network that blocks (verdict `servers`).
- With no bundle the name is still sent but no certificate checked (`ca=0`,
  `"certs":false`, said in the verdict's text).
- Plus the phone's clock against the Date header of https://1.1.1.1/.

It writes `run/netcheck` with the network id, and the page ignores a check from
another network. The supervisor starts it in the background at each look that
finds Unbound cannot resolve with an encrypted resolver, and acts on what it says
([above](#hiding-the-name-by-itself)). Tests: `tests/test_netcheck.sh` (fake curl
answers per host from `$STUB_STATE/tls/HOST`).
