# Blocklist updates: mirrors, nothing fetched twice, compressed (design)

**A proposal; nothing of it is built yet,** except HaGeZi's built-in mirrors (item
90 in `docs/HISTORY.md`). The owner picked "skip blocklists that have not changed" on
2026-12-31, and raised mirrors in the WebUI the same day, when GitHub had suspended
HaGeZi's account.

## Intent

- A list keeps coming when its server is gone, without waiting for a new version of
  the module.
- Updates cost less mobile data and battery.

## What was measured (2026-12-31)

| List | A download | Compressed | Changes |
| --- | --- | --- | --- |
| OISD small | 1.6 MB | 0.6 MB | several times a day |
| OISD big | 5.0 MB | 1.7 MB | several times a day |
| HaGeZi Pro | 5.4 MB | 1.7 MB | several times a day |
| StevenBlack | 2.6 MB | 0.6 MB | about every four days |

- Every server tried answers "not modified" when asked with the `ETag` it gave
  before: OISD, GitHub, HaGeZi's mirrors, adaway, someonewhocares. Nothing is sent
  then. It works together with compression.
- So with a daily update, "only if changed" saves nothing for OISD and HaGeZi, and
  three downloads of four for StevenBlack. Compression saves 62 to 76 % of each.
- Reading HaGeZi Pro takes 2.2 s of computing on a PC, making the blocklist 0.3 s. A
  checksum of all of it takes 0.02 s.

## 1. Mirrors

Tap a list to see its address, and below it the addresses to ask in turn if that
fails:

```
StevenBlack hosts                       [on]
85,360 domains · updated 2 h ago

raw.githubusercontent.com/StevenBlack/…
If that fails, ask in this order:
  my.server/hosts.txt             [Remove]
  cdn.jsdelivr.net/gh/Steven…     built in
[ https://…            ]      [Add mirror]
```

- The user's own go first, in the order they were added, then the built-in ones. At
  most five of one's own for a list, `https` only, checked as a list's address is.
- Built in: HaGeZi's (there already), and StevenBlack's copy on jsDelivr, compared on
  2026-12-31: the same 85,360 domains. None was found for OISD.
- Adding one to a list whose last download failed fetches the list at once.
- `lists/mirrors.list`, a line `ID<TAB>ADDRESS` for each. Not in `sources.list`: older
  versions of the module read that with four fields.
- `ctl.sh list-mirror-add ID ADDRESS` and `list-mirror-remove ID ADDRESS`. Removing a
  list takes its mirrors along. In the backup: a section `[mirrors]`, with the list's
  address in place of its id.
- What a mirror hands out is taken for the list: whether it is the same one is for the
  user to know.

## 2. Nothing fetched twice

- The `ETag` (or the date) an address gave is kept in the list's `.meta`, with the
  address and a checksum of `blocklist.awk`. It is sent along next time only when all
  of these still fit and the parsed copy is there.
- "Not modified": the copy stays and counts as updated now. The log says "has not
  changed".
- At least once a week a list is fetched whole, in case a server says "not modified"
  forever.
- When nothing that goes into `blocklist.conf` has changed (a checksum of the enabled
  lists, local files, the user's own domains, the answer for blocked names and the two
  awk programs), it is not made again and Unbound is not reloaded.
- "Update now" works the same way.

## 3. Compressed

- curl is built with zlib, and asks for `gzip`. The library is Android's own
  (`libz.so`, which the NDK lets programs use), so nothing new is bundled or has to be
  kept up to date.
- The unpacked size stays limited: 128 MiB for the file, by `dropexec`.
- A server that does not compress (GitLab) sends the list as it is, as today.

## Approaches

- **All three** (this one). Mirrors alone would do for the outage; "only if changed"
  alone would save most people nothing.
- Reading the date at the top of a list instead of an `ETag`: every list writes it
  differently, and it costs a part of the download.
- Fetching only what changed inside a list: no server offers that.

## Limits

- An `ETag` lets a list's server recognise the phone at the next update. It sees the
  phone's address anyway; the weekly whole download starts it anew.
- jsDelivr goes on handing out an old copy when GitHub no longer has the list.

## Tests

- The fake curl answers "not modified", and leaves an address out (it does already).
  Supervisor tests: nothing rebuilt or reloaded; the parser changed; a week has gone by;
  one of two lists changed; a mirror whose `ETag` is another.
- Backup and restore with mirrors, and by an older version.
- The WebUI: adding, removing, a list that fails.
- On the emulators: a compressed download with Android's own zlib, and a second update
  that fetches nothing.
