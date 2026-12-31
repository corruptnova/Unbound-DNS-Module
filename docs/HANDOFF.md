# Handoff: where the work stands, and what is left

For whoever works on this repository next. Updated 2026-12-31.

| To find out | Read |
| --- | --- |
| what the module does | [README.md](../README.md) |
| how to build, test and release it, and how it works | [DEVELOPMENT.md](DEVELOPMENT.md) |
| what was done and why, with what was measured | [HISTORY.md](HISTORY.md), by item number |

Keep this file short: when something is finished, it moves to `HISTORY.md` as the
next item.

## Where things stand

- **Released:** v1.26.3-r8 (2026-12-30), the urgent fix for r7, which crashed
  Android 17 whenever an app was removed (item 81). r7 is pulled: a pre-release
  with a warning and no zip. It may be deleted.
- **Ready: v1.26.3-r9** (items 84 to 89, PR #59, merged 2026-12-31). DNS servers at
  home on Android 17 again, lookups back soon after a dead spot, networks that
  swallow DNS noticed, and Recursive on networks without working IPv6. The release
  commit, `b4eb16d`, is on the working branch and passed CI. It waits for the
  owner's "publish r9"; until then `main` stays at r8. Anything but documentation
  on that branch after `b4eb16d` is not part of r9.
- **Started, nothing built yet:** two ideas the owner picked on 2026-12-31. Known so
  far:
  - *Skip blocklists that have not changed.* Every list server tried answers "not
    modified" to an `ETag` (OISD, StevenBlack, GitLab, adaway, someonewhocares). But
    OISD and HaGeZi change several times a day, so a daily update finds a new one
    each time; StevenBlack changes about every four days. Compressed downloads would
    save more, 62 to 76 %: the module's curl is built without zlib.
  - *Remember networks that block encrypted DNS by the server's name* (item 70 has
    how that is found out today). In `dumpsys connectivity`, the default network's
    line names the Wi-Fi (`SSID: "..."` after `nc{`, seen on Android 14 and 17), and
    for mobile data the access point (`extra:`).
- **GitHub blocks HaGeZi's repository** since 2026-12-31, not for the first time (in
  August for about two days). Three of the six lists the WebUI offers do not download
  meanwhile. Phones keep their last copy, and say so after a day. His GitLab mirror has
  them:
  `https://gitlab.com/hagezi/mirror/-/raw/main/dns-blocklists/wildcard/pro.txt`.
- **Branches:** `main`, and the working branch
  `claude/unbound-dns-kernelsu-module-0d5kfl`. No scheduled tasks are running.

### On the owner's phone

A Pixel 10 with Android 17, kernel 6.12 and FinaSU. They use DNS servers of their
own, not Recursive.

**Works there** (the numbers are items in `HISTORY.md`)

- Hot install, with an idle supervisor after it (50).
- Hotspot devices: IPv4 over UDP and TCP, IPv6 over UDP (67 to 69).
- Removing an app while the hotspot's exception is there (84). r7 crashed there.
- The server's name hidden by itself on a real network, and sent again elsewhere
  (70).
- Sign-in pages in Android's login app (74), and the tabs (66).
- One radio wake-up in a couple of hours, since the rule of item 52.

**Not tried, or not heard about**

- A DNS server or a blocklist at home (84). They will set one up some day; don't ask
  before.
- Dead spots, networks that swallow DNS, and Recursive without IPv6 (85, 86, 89).
  Those were measured in network namespaces only.
- The notification that a network blocks encrypted DNS (70).
- The hotspot: a device with Private DNS, turning it off and on, a VPN on the phone.
- The tabs: Back in the root manager, the keyboard, the bar next to the gesture bar
  (66).
- A router with an `fe80::` DNS server (65).

## What is left

**For the owner to decide**

- "Publish r9".
- Whether to tell Unbound's authors what was found: a new question joins a connection
  that is still being set up (85), packets that cannot be sent are not held against
  an address, and 200 packets a lookup are too few where IPv6 gets nowhere (89).

**Ideas, not started**

- Look at Unbound's health on every pass (30 s), not on every other: a network that
  blocks DNS would be noticed in about half the time (89).
- Larger: settings per network, the names looked up most, a view of the hotspot's
  devices one by one.
- Declined: how many domains each list adds.

**Not checked**

- Hot install in a real KernelSU: the emulator runs `hotinstall.sh` the way KernelSU
  does (its busybox, stdin `/dev/null`, SIGPIPE ignored, 30 s at most) and checks the
  supervisor that takes over (50). But the manager's own part, the old folder moved
  aside and its timing, is only tried on the owner's phone.
- Parts of the hotspot that are [known only from Android's
  sources](internals/hotspot.md#not-confirmed-on-a-phone).
- [Android's loopback protection](internals/home-network.md#limits): look there first
  should a later Android break all redirected DNS.

**Before you report a bug,** look under "Limits" on the page of that subject
([contents](DEVELOPMENT.md#how-it-works)), and in `HISTORY.md` under "Looked at and
left alone" and "Review findings, fixed".

## How to work here

**The owner's word**

- Nothing goes on `main` and nothing is released without it. They merge pull requests
  themselves. Open one only when asked.
- Never raise `MODULE_REVISION` in a pull request that they may merge before they want
  the release: the daily job publishes whatever version `main` names.
- The daily job stays as it is, and GitHub's "immutable releases" stay off. Both are
  decided.
- Larger features get a design first (`docs/superpowers/specs/`), which they read.

**Writing**

- For users: plain and short. A changelog entry is a line or two about what changed for
  them; the how and why go in the commit message.
- Commit messages: a short imperative subject, then prose, ending with only the
  `Co-Authored-By` line. No links to a session, in commits or pull requests.
- To the owner: short replies, and one report when something is finished, not one per CI
  job.

**In an agent's cloud session**

- For GitHub only `gh api` (REST) works, not `gh pr`, `gh release download` or GraphQL.
  A release's files: `gh api -H 'Accept: application/octet-stream'
  repos/corruptnova/unbound-dns-module/releases/assets/ID`.
- It can start the release workflow, but not push a tag or edit a release (403).
- No emulator runs there, and there is no IPv6: `test_login_kernel.sh` fails 17 of its
  62 checks, and others leave their IPv6 parts out with a note.
- `test_ctl_localnames.sh` once failed under heavy load at "announced, DNSSEC on again:
  forwarded". If that shows up on CI, look at its wait first.
