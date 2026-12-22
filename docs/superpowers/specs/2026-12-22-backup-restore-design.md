# Backup and restore: design

Item 7 of the idea list. Approved by the owner on 2026-12-22.

## What it does

Settings gets a "Backup" card. "Save a backup" writes everything the owner
chose in this module to one text file in the phone's Download folder.
Backups found there are listed; opening one shows what is in it, and
"Restore" (a second tap confirms) puts it in place of what the phone has.

For a new phone, a factory reset, or a removal of the module, which deletes
`/data/adb/unbound`. Nothing is saved automatically, at removal either.

## In the file

`unbound-dns-backup-YYYYMMDD-HHMMSS.txt`, plain text, one section after
another, `[end]` as the last line (a file cut short is refused):

```
# Backup of the Unbound DNS module. To restore it: the module's WebUI,
# Settings, Backup, with this file in the phone's Download folder.
unbound-dns-backup 1
saved=1798040000
module=v1.26.3-r1
[settings]
RESOLVER=custom
REFRESH_HOURS=24
[servers]
45.90.28.0@853#abc123.dns.nextdns.io
[lists]
1<TAB>HaGeZi Pro<TAB>https://...
[allow]
[block]
[apps]
[custom.conf]
<base64>
[local-list NAME]
<base64>
[end]
```

Every setting is written with the value in use, so a default that changes
in a later version does not change what is restored. Not in it: downloaded
lists (the new phone downloads them), the DNS cache, statistics, recorded
blocked lookups, logs, the trust anchor, whether the redirect is on, and
Android's saved Private DNS mode.

Files in `lists/local` are included up to 32 MB together; one that does not
fit, or whose name is not plain (letters, digits, spaces and `._()+-`, no
dot first), is left out and named in the answer.

## Restoring

The file replaces what is there: settings not in it go to their defaults,
and an empty section empties that list. What this version does not
understand (an unknown setting or section, a value or line that is not
valid, a custom.conf that sets what the module keeps for itself) is left
out, and the preview says so before anything changes. Refused as a whole: a
file that is not a backup, is cut short, is over 64 MB or comes from a newer
file version, and one that chooses custom servers but has no usable one.

The change goes the way every settings change does: files kept aside,
new ones in, blocklist rebuilt, Unbound reloads; when Unbound does not come
up with it, everything goes back, lists included. Lists the phone has no
copy of are then downloaded in the background.

## Safety

The Download folder is writable by apps with file access. So:

- Root never opens a file there by itself: `dropexec read` opens it as
  Android's media user, never through a link, only a plain file, at most
  64 MB, into `run/`. All checks are made on that copy.
- Every line is checked by the same functions as what the WebUI sends.
- The preview gives the file's checksum and Restore sends it back: a file
  swapped after the preview is refused.
- Saving creates the file with noclobber (never through a link, never over
  a file that is there) and compares it afterwards.
- The file is not encrypted. It holds nothing the owner looked up, but it
  does hold their server names (a NextDNS ID, say). The card says so.

## Not done

No encryption, no automatic backups, no choice of single sections, no other
folder: the file can be edited by hand, moved and shared with any file app.
