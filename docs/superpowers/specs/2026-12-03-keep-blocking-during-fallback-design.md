# Keep blocking during the network fallback: design

## Why

The health check (v1.26.2-r13) notices when Unbound runs but cannot resolve
on a network: Wi-Fi that lets DNS through only to its own servers (hotels,
schools, offices), a network that blocks DNS-over-TLS, or a badly wrong
clock. It then removes the redirect, so apps use the network's DNS directly.
Apps keep working, but **blocking stops** for as long as the user stays on
that network, which can be days on a work or school network.

Instead, the redirect should stay and Unbound should ask the network's own
DNS servers for what it does not block. Apps keep working and blocked names
stay blocked. The network sees the lookups, as it already does today.

## Goals

- While Unbound cannot resolve on a network, blocking keeps working.
- Back to normal resolving as soon as it works again, without apps noticing
  the checks.
- Never worse than today: wherever today's fallback gives apps DNS, the new
  one does too.

## Non-goals

- Blocking while Unbound is not running at all (nothing can block then).
- Changing how the failure is detected (counters, then a probe).
- Falling back to a public resolver: a network that allows only its own DNS
  servers blocks those too, and it would send lookups to a third party.
- A new setting. "Fall back to the network's DNS" (`NETWORK_FALLBACK`)
  covers both kinds of fallback.

## Anti-goals (a failure even if it works)

- Apps left without DNS where today's fallback would have given them DNS.
- Flapping between states, or failed lookups at every check.
- A second Unbound left running, or two processes writing `root.key`.
- Answers from the network's DNS (not checked with DNSSEC, possibly made
  up by a login portal) still served after normal resolving is back.

## How it works today

- `health_tick` (`module/lib/daemon.sh`) reads Unbound's counters every
  60 s. When most lookups that needed the network failed, it probes
  Unbound (`health_probe`: `dropexec probe` asks Unbound on port 5335 for a
  random name under `.com`, as the download user).
- If the probe fails and `dumpsys connectivity` shows a default network,
  `health_report` writes `run/bypass` (with `NETWORK_FALLBACK=1`) and the
  supervisor removes the redirect: "held off". With `NETWORK_FALLBACK=0` it
  only reports (`run/health.error`), and DNS fails.
- While held off, the probe is asked again after 30 s, then twice as long
  each time, up to every 5 minutes; at once on `ctl.sh redirect on`
  (`run/recheck`) and when a new Unbound starts. When it answers, the
  redirect comes back.
- The redirect exempts Unbound's own user (uid 3003) from port 53 and 853
  rules (`module/lib/redirect.sh`), so Unbound can reach any DNS server.
- Unbound is started from `module/conf/unbound.conf`, which includes
  `runtime.conf` (interface 127.0.0.1@5335, `do-ip6`), `options.conf` (from
  Settings: resolver, caches, DNSSEC, forwarders), `control.conf`,
  `blocklist.conf` and `custom.conf`. It runs chrooted in `/data/adb/unbound`
  as user `inet`, and keeps the trust anchor up to date in `var/root.key`
  (`auto-trust-anchor-file`).
- Users see the state in the module list (`module_status_line`), the WebUI
  status card (`app.js`, from `ctl.sh status`: `bypassed`, `health_error`),
  the Action button / `ctl.sh redirect on` ("redirect: held off"), and a
  notification ("Blocking is off on this network") once held off has lasted
  10 minutes.

## Constraints found

- **Live switching works in Unbound 1.26.2** (checked in its source,
  `daemon/remote.c`, and with a real Unbound 1.19.2):
  - `unbound-control forward_add +i . ADDR...` replaces the root forward
    (or adds one in recursive mode). (Erratum, found in review: `+i` adds
    no `domain-insecure: "."` while the root trust anchor is loaded, so
    the switch also sets `val-permissive-mode: yes`, and the way back sets
    it as configured.)
  - Back to recursive: `forward_remove +i .`.
  - Back to DNS-over-TLS: `forward_add +t . ADDR#NAME...` then
    `insecure_remove .`. `+t` is new since 1.19 (Ubuntu's 1.19.2 refuses
    it), so the host test cannot cover this path.
  - No restart and no blocklist reload; the cache and counters stay.
    (Erratum: any reload, such as a blocklist change or "Clear DNS cache",
    drops the switch, so the supervisor makes it again after each.)
  - `list_forwards` drops the TLS names, so the way back is built from the
    module's own settings (as `write_options_conf` does), not read back.
- **DNSSEC must be off while forwarding:** many routers strip DNSSEC data,
  and a wrong clock breaks validation anyway. Today's fallback has no
  checking either.
- **The network's DNS servers** are in `dumpsys connectivity`. On the
  Android 14 emulator, the default network's `NetworkAgentInfo{network{100}
  ...}` line has `lp{{... DnsAddresses: [ /10.0.2.3,/10.0.2.4 ] ...}}`;
  `[10.0.2.3]` (no slash) also appears in the same dump. Older Android
  versions may differ; there is no other source without a privileged API.
- **While Unbound forwards, probing Unbound only tests the forwarding.** It
  cannot show that normal resolving works again. Hence the test Unbound
  (below).

## Approaches

1. **Switch back to test.** At each check, Unbound returns to normal for
   the probe, then forwards again if it still fails. Little code, but names
   not cached can fail for up to 10 s at every check (at least every
   5 minutes).
2. **A separate test Unbound (picked).** At each check, start a small second
   Unbound with the user's settings but no blocklist and no control socket,
   ask it, stop it. Apps never notice, and it tests exactly the user's
   settings (resolver, DNSSEC, TLS, `custom.conf`). More code, and about
   8 MB of memory for a few seconds per check. It is the same `unbound`
   program the module ships, started with another config file, so the zip
   does not grow (measured with Unbound 1.19.2 and no blocklist: ready in
   16 ms, 8 MB of its own memory; the program's 9 MB of code is shared with
   the main Unbound).
3. Dropped: restarting Unbound into a fallback configuration (drops the
   cache, reloads the blocklist, and a big blocklist can fail to load), and
   probing the upstream directly without Unbound (cannot see DNSSEC or
   clock failures, so it would flap).

The user picked 2.

## Design

### Three states

| State | Redirect | Unbound asks | Shown as |
|---|---|---|---|
| Normal | on | its configured upstream | as today |
| **Network DNS fallback** (new) | on | the network's DNS servers, no DNSSEC | see below |
| Held off (today's, last resort) | off | its configured upstream | as today |

With `NETWORK_FALLBACK=0`, neither fallback is used, as today.

### Entering a fallback

When `health_tick` today would hold the redirect off (probe failed, Android
has a network, `NETWORK_FALLBACK=1`):

1. Read the network's DNS servers (below). None found: held off.
2. Switch Unbound to them (`forward_add +i .`) and probe Unbound as today.
3. It answers: **network DNS fallback**. It does not: switch Unbound
   back to its configured upstream and hold off.

Any `unbound-control` call that fails counts as "it does not answer". On
entering the new state, the counter baselines are set to the current
counts, so the failures that led here do not count against forwarding.

### Checking whether normal resolving is back

The same schedule as today (30 s, doubling up to 5 minutes; at once on
`ctl.sh redirect on`, after a new Unbound starts, and on a network change),
in both fallback states. Each check asks the **test Unbound**, not the
main one:

- It answers: switch the main Unbound back to its configured upstream,
  flush its cache, back to normal ("health: Unbound resolves again").
- It does not, and the state is held off: try entering "through the
  network's DNS" again (steps 1 to 3 above), since the network's servers may
  be known or answering now.
- It does not, and the state is network DNS fallback: stay.

The cache is flushed on the way back (`flush_zone .`, plus `flush_bogus`
and `flush_negative`) because answers from the network's DNS were not
checked, and login portals answer every name with their own address until
signed in. It costs a cold cache once per episode.

### During the network DNS fallback

- **Network changes:** on each 30-second pass, read the default network
  and its DNS servers (one `dumpsys connectivity`, only in the two fallback
  states). If they changed, check at once: the new network may resolve
  normally; if not, Unbound is switched to the new servers.
- **The network's DNS fails too:** the counters keep running. When most
  lookups fail again, probe the main Unbound; if it does not answer, switch
  it back to its configured upstream and hold off.
- **Unbound restarts** (settings change, crash): the new Unbound starts with
  its configured upstream. The check that follows a new start (as today)
  finds normal resolving still failing and switches it again.
- **No network at all:** nothing changes (today's rule: falling back would
  not help).

### The network's DNS servers

From `dumpsys connectivity`: the number after `Active default network:`,
then the `DnsAddresses: [...]` inside that network's `NetworkAgentInfo`
line. Accept both `[ /a,/b ]` and `[a]`. Keep IPv4 addresses, and IPv6 ones
when `do-ip6` is on. At most four. If the format is not recognised, there
are no servers, and the result is held off, which is today's behaviour.

### The test Unbound

- Its own config file in `/data/adb/unbound` (readable by `inet`, written
  by root at each check), from the shipped `unbound.conf` with:
  - interface `127.0.0.1@5336` (and `::1@5336` when the main one has it),
    the same `do-ip6`;
  - `options.conf`, and `custom.conf` when the main one uses it;
  - no `control.conf`, no `blocklist.conf`;
  - `trust-anchor-file` pointing to a copy of `root.key` made by root
    (read with `ub_read`), instead of `auto-trust-anchor-file`, so it never
    writes `var/root.key`.
- Started like the main one (`unbound -d -c FILE`, as root; it chroots and
  drops to `inet`), asked with `dropexec probe` on port 5336, then stopped
  and waited for. A start that takes over 10 s counts as "not resolving",
  and it is stopped.
- It must never outlive the check, including when the supervisor stops in
  the middle of one.
- Its output goes to a file in `run/` that holds only the last check's, so
  a failing test start can be seen in diagnostics without filling
  `unbound.log`.

### What users see

The user wants the fallback to be loud: nothing may read as "all fine"
while it is on.

- **Module list:** the fallback leads, with a warning sign:
  `[⚠ Network DNS fallback · Unbound cannot resolve here · 312,456 domains
  still blocked]`.
- **Held off says that blocking is off:** today's `[Using the network's DNS
  · Unbound cannot resolve on this network]` does not say it, and it must be
  louder than the new state: `[⚠ Not blocking · Unbound cannot resolve on
  this network, so apps use the network's DNS]`.
- **Every problem state gets the warning sign:** not running, DNS failing
  (fallback off), a blocklist that did not load, and the two fallbacks.
  Not "Redirect off", which the user chose.
- **WebUI status card:** title "Network DNS fallback", warning color.
  Text: "Unbound cannot resolve names on this network (...), so the
  network's DNS servers answer. Blocking still works, but DNSSEC is off and
  the network sees your lookups."
- **`ctl.sh status`:** a new field for this state and the servers in use;
  `bypassed` keeps meaning held off.
- **Action button / `ctl.sh redirect on`:** "redirect: on, network DNS
  fallback (Unbound cannot resolve here)".
- **Notifications:** this state is posted too, once it has lasted 10
  minutes, like the others: "Network DNS fallback", "Unbound cannot resolve
  names on this network, so the network's DNS servers answer. Blocking still
  works, but DNSSEC is off and the network sees your lookups." Held off
  keeps "Blocking is off on this network". Going from one fallback to the
  other is a new problem, so it is posted again.
- **Settings:** "Fall back to the network's DNS" gets a new description:
  "When Unbound cannot resolve names on a network (...), it asks the
  network's DNS servers instead, still blocking but without DNSSEC; if those
  fail too, apps use the network's DNS without blocking. Off: DNS fails
  instead."
- **README and CHANGELOG:** one or two lines each.

### Tests

- **`tests/test_ctl.sh` with stubs:** `dumpsys` gives `DnsAddresses` for
  the active network; `unbound-control` handles `forward_add`,
  `forward_remove`, `insecure_remove` and the flushes, and keeps the
  current root forward in a state file; the fake `unbound` keeps a separate
  pid file for the test instance; `dropexec probe` answers per port, so a
  test can fail normal resolving while forwarding works. Cases:
  - entering the new state with the parsed servers; redirect stays; the
    status, module list and WebUI text; the notification after 10 minutes;
  - the warning sign on every problem state, not on "Redirect off";
  - no servers found, or forwarding fails too: held off, as today;
  - checks use the test Unbound and leave the main one alone; the test
    Unbound is always stopped;
  - back to normal for recursive and for a DNS-over-TLS preset, cache
    flushed;
  - a network change checks at once and switches to new servers;
  - an Unbound restart in the new state switches it again;
  - `NETWORK_FALLBACK=0`: no fallback of either kind;
  - the test Unbound's config: no blocklist, no control, read-only anchor.
- **`tests/test_unbound_live.sh` (real Unbound on the CI host):** the test
  config starts and answers without blocklist or control socket;
  `forward_add +i .` and `forward_remove +i .` on the real binary.
- **Emulator smoke test (Android 14):** cut Unbound off from every DNS
  server except the emulator's (10.0.2.3/10.0.2.4). Expect the new state:
  the redirect stays, a name on the user's blocklist is still blocked, an
  ordinary name resolves, the module list says so. Then lift the cut and
  expect normal. The existing check (cut everything) must still end in held
  off.

## Calls I made (correct any)

- The cache is flushed when normal resolving is back.
- The same setting (`NETWORK_FALLBACK`) covers both fallbacks; no new
  setting.
- The network's DNS is re-read every 30 seconds while in a fallback.
- The wording above, the warning sign on every problem state, and held
  off's new module-list text.

## Left to the builder

File names, the `ctl.sh status` field names, log lines, how `health_tick`
is split up, and the test Unbound's exact timeouts. Whether link-local IPv6
DNS servers (`fe80::1%wlan0`) work as forwarders; if not, leave them out.
