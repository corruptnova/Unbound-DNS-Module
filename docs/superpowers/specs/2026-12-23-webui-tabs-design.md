# WebUI with tabs (design)

Asked for by the owner on 2026-12-23: the WebUI "did its job when there were
less features, but now it has become way too cluttered and disjointed".
Layout picked the same day from mockups: "A, but make the nav bar floating".
Waiting for the owner's approval of this document.

## Intent

Each feature was added where there was room. The main page is status, network,
lists and logs in one scroll; Settings is 4,600 px of long explanations (five
and a half screens). What belongs together is apart: the allowlist is on the
main page, "Apps without blocking" inside Settings, "Blocked lookups" behind an
icon without a label. The next features need a place that is easy to guess.

## Goals

- Four tabs in a floating bar: Home, Blocking, Activity, Settings.
- Home fits on one screen when all is well.
- Every setting has a one-line explanation; the full text is behind "More".
- Everything there is today can still be done. No setting changes its meaning
  or its default, and `ctl.sh` keeps its commands.
- One new thing: "Allow" next to a blocked name.

## Non-goals

- Hotspot filtering: its own design; its switch goes on the Blocking tab.
- New colours or a new style: the Material 3 colours, switches and fields stay.
- Drawing under the phone's gesture bar (KernelSU's edge-to-edge mode). The
  root managers keep that strip free by default, and the bar floats above it.

## Approaches

1. **Four tabs, floating bar** (picked by the owner).
2. One home page with a menu: simpler, but back to Home for every change of
   area, and the menu grows with each feature.
3. Shorten the two pages as they are: the least work, and full again soon.

How to build 1: **one page** holding all tabs, not a file per tab. The bar
stays still, a tab opens at once, and unsaved settings survive a look at
another tab. With a file per tab, each tap would load the page anew.

## Where everything goes

| Today | New place |
|---|---|
| Status, its explanation, Turn on/off, warnings | Home (a switch instead of the button) |
| Queries, Blocked, From cache | Home, and Activity › Numbers |
| DNS cache, Cached answers, Memory, Uptime, IPv6 DNS, Reset, Clear DNS cache | Activity › Numbers |
| Network card | Home: one row (the dot, the line, what Unbound asks), which opens "This network": details, notes, encrypted DNS check with its fix, recent events |
| Blocklists, their switches | Blocking. A tap on a list shows its address and Remove |
| Add a list, custom address | Blocking › Add a list |
| Refresh interval, Update now, last update | Blocking, under the lists |
| My blocklist | Blocking › Always block |
| Allowlist | Blocking › Never block |
| Apps without blocking | Blocking › Apps without blocking |
| Stop apps using their own encrypted DNS | Blocking |
| Blocked names answer | Blocking |
| Blocked lookups: recording, names, Clear | Activity › Blocked; the three latest also on Home while recording is on |
| Module log, Unbound log, Diagnostics, Copy | Activity › Log |
| Resolver, custom servers, Hide server name | Settings › DNS servers |
| DNSSEC, log failures only, trust anchor, query-name minimisation, rebinding protection | Settings › Privacy and security |
| IPv6 to DNS servers, local names, fall back to the network's DNS | Settings › Networks |
| Cache size and times, prefetch, expired answers, keep the cache, threads | Settings › Cache and speed |
| Notify about lasting problems | Settings, a switch in the list itself |
| Backup | Settings › Backup |
| custom.conf, log level, Restore all defaults | Settings › Advanced |
| Module and Unbound version, `/data/adb/unbound` | Settings › About |

Each row of the Settings list shows what is set now ("Custom · 4 servers").

## How it behaves

**The bar.** A rounded bar, centred, at most 360 px wide, 12 px above the
bottom edge (above the gesture bar where the page reaches under it). It is
always there and doesn't hide while scrolling; the page passes under it and
fades out below it. Every page ends with enough room that its last control can
be scrolled clear of the bar. While the keyboard is open the bar is hidden, or
it would sit on top of the field being typed in.

**Back.** From a page to its tab, from a tab to Home, from Home out of the
WebUI. Tapping the tab you are on goes to its first page, then to the top.

**When a change applies.** Home, Blocking and Activity: at once, as the lists,
the apps and the recording switch do today. This is new for "Stop apps using
their own encrypted DNS" and "Blocked names answer". Settings: with Apply, as
today, so several changes make one reload.

**Unsaved settings.** The Apply bar floats above the tabs on every Settings
page and counts the changes of all of them. On another tab it is hidden, the
changes are kept, and the Settings tab has a dot. An at-once change on another
tab must not reset them: after it, only the changed key is taken over into what
counts as saved.

**Allow.** In Activity › Blocked, each name has "Allow". It adds exactly that
name (with its subdomains, as every allowlist entry) by `allow-add`, which wins
over lists and over "Always block". The button then reads "Allowed"; another
tap takes it back (`allow-remove`). A name that is allowed because a parent is
shows "Allowed" without a button. As in `merge.awk`, the closest entry decides:
a name in "Always block" under an allowed parent is still blocked, so it still
has "Allow".

**Custom servers.** A list, one row per server; a tap opens its address and
name for editing, with Remove. "Add a server" opens an empty one. "Edit as
text" shows today's text box, for pasting several at once. Checked by `ctl.sh`
on Apply, as today (at most eight).

**Status and warnings.** Home keeps every state and every warning of today,
word for word, except in the good state, where the sentence becomes the
resolver's name. With recording off, the Blocked number reads "Off" and opens
Activity.

**Reading the state.** Each read is a root command on the phone, so only what
is on screen is read: status on Home, Blocking and Activity › Numbers (every 3
s), the network on Home and This network (15 s), blocked names where they are
shown (5 s), the rest when its page opens.

## Texts

The one-line texts are written for this; nothing of today's explanations is
lost, as they become the "More" text. "More" opens in place, below the line.
"Allowlist" and "My blocklist" are called "Never block" and "Always block" in
the WebUI and the README; the files, commands and logs keep their names.

## Construction

- `index.html` holds all pages as sections; `settings.html`, `blocked.html` and
  `apps.html` go. The address after `#` says which page shows.
- One script per tab next to `common.js` and a small one for tabs and Back.
  Plain scripts, each in its own scope: ES modules don't load from `file://`,
  which the tests use.
- Still no build step, no framework, nothing fetched from outside, and text
  from lists, backups and logs is only ever inserted as text.

## Tests

- Every check in `tests/webui/webui.test.cjs` stays and moves with its feature.
- New: each setting of `ctl.sh settings` has exactly one control; tabs and
  Back; unsaved settings across tabs and across an at-once change; Allow and
  taking it back, also over a name in "Always block"; the server list and its
  text form; the last control of every page clears the bar; the bar is hidden
  while typing; no sideways scrolling at 320 px and with large text; light and
  dark pictures of every page.
- The suite is split in parts that run side by side; it takes two minutes in
  one piece now.
- On the owner's phone, which no test here covers: Back in the root manager,
  the keyboard, and the bar next to the gesture bar.

## Order of work

1. The single page, the tabs and Back, with today's cards moved as they are.
2. Home and This network. 3. Blocking. 4. Activity with Allow.
5. Settings, its pages and texts. 6. README, docs, final review.

It ships as one release, not in between: half of it would be more confusing
than what there is.
