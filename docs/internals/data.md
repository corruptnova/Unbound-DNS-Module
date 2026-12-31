# Lists, cache, certificates, backups, and who may do what

- [Blocklists](#blocklists)
- [Saved cache](#saved-cache), and the defence against spoofing
- [Blocked lookups](#blocked-lookups)
- [Trust store](#trust-store)
- [Backup and restore](#backup-and-restore)
- [Sandbox](#sandbox)

## Blocklists

Lists are downloaded, parsed (`lib/blocklist.awk`) and merged (`lib/merge.awk`)
into `blocklist.conf`, which Unbound reloads, keeping its cache.

- `blocklist.awk` turns any list format into `B` (block) and `A` (allow) lines.
  `lists_merge` in `lib/lists.sh`, with `merge.awk`, removes duplicates across
  lists, drops subdomains of blocked names, and applies the allowlist and the
  lists' own exceptions.
- **Mirrors.** `list_addresses` in `lib/lists.sh` gives the addresses a list can be had
  at: its own, the user's mirrors for it (`lists/mirrors.list`, up to five a list, in
  their order), then the ones built in. The first that has it is used.
  - Built in (`builtin_mirrors`), by the same path: for HaGeZi's lists on GitHub, and on
    jsDelivr, which has them from there, the build mirror and the GitLab copy that he
    names himself; for StevenBlack's, jsDelivr.
  - A mirror is asked once only, and an empty answer from one does not count. What is
    shown of a failure is why the list's own address failed. The list keeps that
    address; the mirror's host is `from=` in its `.meta`, and in the WebUI.
- **Only what has changed.** What a server says to tell versions apart (`ETag`, else
  `Last-Modified`) is kept in the list's `.meta` and sent along the next time
  (`_condition`). It answers "not modified" (304), and the list stays as it is.
  - Only to the address that said it, and only while the parsed list is there and was
    parsed by the same `blocklist.awk` (`parser=`).
  - Once a week a list is fetched whole all the same (`whole=`), in case a server says
    "not modified" forever.
  - `blocklist.made` holds what `blocklist.conf` was made from. If nothing of that has
    changed, it is not made again, and Unbound is not reloaded (`blocklist_current`).
- **Compressed.** curl asks for gzip and unpacks it, with Android's own `libz.so`. That
  takes 24 to 38 % of the size with every server the WebUI's lists are on but GitLab.
  The limit on a list's size (`RLIMIT_FSIZE`) counts what is written, so it holds for
  the unpacked list, too.
- The last blocklist Unbound loaded is kept. A new one it cannot load is replaced
  by it, and after three failed starts in a row the supervisor tries that one, then
  none, until the next list update.

**Limits**

- jsDelivr goes on handing out what it last had from GitHub, so a list added by that
  address may stay as it was on the day the account went.

## Saved cache

`lib/cachesave.sh` saves Unbound's `dump_cache` to `run/cache.dump` whenever
Unbound stops on purpose and every 30 minutes, and loads it at each start.

- Loading goes through `lib/cacheage.awk`, which lowers every TTL by the time since
  the save (`load_cache` restarts countdowns).
- The file's first line names the Unbound version and the save time; the file's own
  time is not used, as a copy from a backup changes it.
- A file from another Unbound version, or one the ageing does not understand, is
  deleted, not loaded.

**Against spoofing.** `unwanted-reply-threshold` (10 million) makes Unbound empty
its own cache and log "unwanted reply total reached threshold" when a spoofing
flood is seen. `unwanted_scan` looks for that text in the new lines of
`log/unbound.log` (position in `run/unwanted.pos`) at each maintenance pass, before
each save, before each load and before the log is rotated. On a hit it deletes the
saved cache and notes the time in `run/unwanted.last`.

## Blocked lookups

With `LOG_BLOCKED=1`, `ctl.sh` runs `unbound-control set_option
log-local-actions: yes` (no reload), so Unbound logs each lookup answered by a
local zone.

- The supervisor folds the new lines of `log/unbound.log` into the tally
  `log/blocked` through `lib/blocked.sh` and `lib/blocked.awk`, remembering its
  place in `run/blocked.pos`. Only `always_nxdomain` and `always_null` zones count,
  and the tally keeps the 500 most recently blocked names.
- A filter keeps these lines, and the other local-zone answers `log-local-actions`
  writes (not the `inform` types), out of every view of Unbound's log: the Log
  card, `diag`, the error text of a failed reload, `unbound.log.1`.
- Rotation folds the log into the tally first, under the same lock, again just
  before the log is emptied, and counts the blocked lines of the tail it keeps
  (past that fold, so none twice).
- `ctl.sh blocked` prints the tally as JSON and `blocked-clear` empties it.

**Limits**

- Blocked names stay in the live `unbound.log` until it is rotated, also after
  Clear or after switching the recording off (rotation counts and filters them out
  of the copy, `unbound.log.1`).
- Rotation folds, copies and empties `unbound.log` under the `blocked` lock, so no
  other fold or position change comes in between. Unbound itself does not take that
  lock: what it writes after the last scan is taken as a tail just before the
  emptying, then scanned, kept in the copy and its blocked lookups counted. Only
  what it writes between taking that tail and the emptying is lost. If the lock
  stays busy for 10 s, the rotation waits for the next check.

## Trust store

`lib/trust.sh` builds `run/ca.pem` from the first system store folder
(`/apex/com.android.conscrypt/cacerts`, else `/system/etc/security/cacerts`),
every file `<hash>.<n>`, less the certificates turned off in Android's settings.
Android keeps a DER copy of each of those in
`/data/misc/user/<n>/cacerts-removed/`, one folder per user, named like the store
file.

- **Rebuilt** when the names, sizes and times of those files change, or when
  `run/ca.pem` is not the file the last build wrote (`run/ca.stamp`: line 1 the
  inputs' fingerprint, line 2 the bundle's `cksum`; an old one-line stamp rebuilds
  once), never on a timer.
- **For Unbound,** the supervisor checks every maintenance pass (5 minutes) and
  installs the bundle (`ca_tick`). With DNS-over-TLS (not Recursive) it also
  restarts Unbound, not reloads it: a reload rebuilds Unbound's outgoing TLS
  context only when `tls-service-key` is set and its files changed, and a fast
  reload only when the `tls-cert-bundle` path changes, so a running Unbound would
  keep the old bundle.
- **The restart** takes the `apply` and `update` locks (busy: next pass), saves the
  cache and has the supervisor start Unbound the normal way, which loads it back.
  Before it, `options.conf` is written again if it lacks the `tls-cert-bundle` line
  (written while there was no copy).
- **Which one it runs with:** `run/ca.started` keeps the `cksum` of the bundle the
  running Unbound started with, so a DNS-over-TLS Unbound that started on an older
  copy (installed under Recursive, then switched by a reload) is restarted too. One
  that started with no copy (no `ca.started`) counts as stale once there is one.
- **Without any bundle** DNS-over-TLS fails closed: checked 2026-12-13 with Unbound
  1.19.2 against a self-signed server, which it refused with and without
  `tls-cert-bundle`. So a phone with no bundle gets failing DNS-over-TLS, never
  unchecked.

## Backup and restore

One text file in Download (`lib/backup.sh`; the format is in
`docs/superpowers/specs/2026-12-22-backup-restore-design.md`). Apps with file
access can write there, so it is data from outside.

- **Reading.** Root never opens it by path but has `dropexec read` do so as
  Android's media user (1023), into `run/restore.PID`. There `backup_read` checks
  every line with the functions that check the WebUI's input. What is not valid is
  left out and listed as a note in the preview, which also shows `custom.conf`'s
  lines. `backup-show` gives the file's checksum, and `backup-restore NAME ID`
  refuses another file.
- **With the storage full** it stops before anything is changed: `_backup_need_room`
  while reading, `backup_files` before the files are replaced. Going back moves the
  kept files, which needs no room.
- **The restore itself** is a settings change like the rest (`apply_with_rollback`),
  with the lists among the files that go back when Unbound does not come up. Locks:
  `apply`, then `update` while the files change, then `apps` for that list.
- **Mirrors** are in a section of their own (`[mirrors]`), each with its list's address,
  not with the id that `mirrors.list` has.
- **A new setting** is in the backup by being in `SETTING_KEYS`. Something else that
  is the owner's choice needs a section in `backup_write`, `backup_read` and
  `_restore_install` (an older module leaves an unknown section out, so the version
  number stays unless a section changes its meaning).

## Sandbox

Unbound runs chrooted in `/data/adb/unbound` as uid 3003 (`inet`), which may write
only `var/` (the trust anchor). Downloads and `unbound-anchor` run as uid 9999 with
only the `inet` group, through `dropexec`. Root never follows anything the Unbound
user could have placed.

`dropexec run` also gives the program fixed limits it cannot raise (soft and hard
alike, except CPU time):

| Limit | Value |
| --- | --- |
| `RLIMIT_CORE` | 0 (no core files) |
| `RLIMIT_CPU` | 120 s soft (SIGXCPU, exit status 152), 125 s hard (SIGKILL, in case SIGXCPU is ignored; with both at 120 Linux sends only SIGKILL, 137) |
| `RLIMIT_DATA` | 256 MiB |
| `RLIMIT_FSIZE` | 128 MiB (over it the program is killed: exit status 153) |
| `RLIMIT_NOFILE` | 128 |

There is no `RLIMIT_AS` (a program that maps its libraries needs more address space
than it uses) and no `RLIMIT_NPROC` (it counts every process of the user).
`limit_words` in `lists.sh` turns 152 and 153 into the messages shown for a failed
list download or trust anchor update.
