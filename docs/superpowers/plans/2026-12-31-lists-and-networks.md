# r10: blocklist updates, and networks remembered (plan)

Designs, approved by the owner on 2026-12-31 ("Yes to all"):
`../specs/2026-12-31-blocklist-updates-design.md` and
`../specs/2026-12-31-remember-networks-design.md`. Built in one session, each task
test-first and committed by itself. Nothing of it goes into r9.

**Everywhere:** busybox ash; names and comments as `docs/DEVELOPMENT.md` says; plain
wording in the WebUI; an older version of the module must cope with every file left
behind; no name of a network in the log, the diagnostics or a backup.

## 1. Mirrors

- `lib/common.sh`: `MIRRORS="$LISTS/mirrors.list"` (`ID<TAB>ADDRESS`), `MIRRORS_MAX=5`,
  `json_items` (stdin; `json_lines FILE` uses it).
- `lib/lists.sh`: `list_addresses ID URL` (own address, `list_mirrors ID`,
  `builtin_mirrors URL`; no address twice), `mirror_add`, `mirror_remove`;
  `source_remove` takes a list's mirrors along. Built in: HaGeZi's, StevenBlack's on
  jsDelivr.
- `ctl.sh`: `list-mirror-add ID ADDRESS`, `list-mirror-remove ID ADDRESS`;
  `lists`: `"mirrors":[...],"built_in":[...]` per list. A mirror for a list whose last
  download failed starts an update in the background.
- `lib/backup.sh`, `backup.awk`: `[mirrors]`, `LIST-ADDRESS<TAB>MIRROR`.
- WebUI: below a list's address, as sketched in the design. A field being typed in is
  not drawn anew.
- Tests: `test_ctl.sh`, `test_ctl_backup.sh`, `part-blocking.cjs`.

## 2. Only what changed

- `lib/lists.sh`: `_download_from` sends `If-None-Match` (or `If-Modified-Since`) when
  `.meta` fits: `address=`, `parser=`, `whole=` less than a week ago
  (`UNBOUND_LISTS_WHOLE`), and the parsed copy is there. Returns 3 for "not modified".
- `_inputs`: a checksum of all that `blocklist.conf` is made from, kept in
  `blocklist.made` with `blocklist_id`. `lists_update` leaves the blocklist and Unbound
  alone when both still fit.
- Tests: the fake curl keeps an `ETag` per file (`www/NAME.etag`) and answers 304.

## 3. Compressed

- `scripts/build.sh`: curl `--with-zlib` (Android's `libz.so`), `--compressed` in
  `_download_from`. `test_build.sh`; the emulator asks `curl -V` for `libz` and downloads.

## 4. Networks remembered

- `lib/fallback.sh`: `netdns_read` also sets `$net_name` (`wifi NAME`, `mobile APN` or
  nothing).
- `lib/hidename.sh`: `hidename.known` (`DAY<TAB>KIND NAME`), `hidename_know`,
  `hidename_known`, `hidename_forget`; `hidename_tick` hides on a known network and sends
  again elsewhere; one check per join, `hidename_recheck`.
- `lib/daemon.sh`: `rt_tables` watched while there is a known network; `notify.sh`.
- `ctl.sh`: `network-forget`; `network`: `"remembered"`. WebUI: "This network".
- Tests: `test_ctl_hidename.sh`, `test_netcheck.sh`, `part-home.cjs`, the emulator.

## Afterwards

Docs (`internals/data.md`, `internals/networks.md`, README, `## Unreleased` in
CHANGELOG, HISTORY items 91 to 94), the whole suite, CI on three Androids, a test zip
for the owner.
