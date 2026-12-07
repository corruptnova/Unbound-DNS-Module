# Blocked lookups page: design

2026-12-07. Owner-requested; this document is for the owner's review
before any code is written.

## Intent

The owner wants to see which names the blocklists actually catch, on a
page of its own reached from the main screen (not in Settings).
Recording is a switch: off by default, and once on it stays on until
switched off, across restarts and reboots. The page says plainly what
having it on costs. There is no Allow button (the owner left it out; the
Allowlist card on the main screen stays as it is).

## Goals

- A "Blocked lookups" page, opened from an icon on the main screen's top
  bar next to the Settings gear.
- A switch, "Record blocked lookups", off by default, saved like a
  setting.
- A short blurb under the switch on the trade-offs of having it on.
- While on, every lookup Unbound answers from a blocking zone is
  recorded.
- A list with one row per blocked name, newest first: when it was last
  blocked, how many times, and the blocklist entry that caught it when
  that is not the name itself (`x.tracker.net` caught by `tracker.net`).
- A header with how many lookups were blocked since recording started or
  the list was last cleared, and a Clear button.
- Unbound's own messages stay readable: blocked-lookup lines never show
  in the Log card, the troubleshooting report, the error text of a failed
  start or settings change, or the older log copy.

## Non-goals

- An Allow button.
- Which app asked: every lookup reaches Unbound from the phone itself.
- Lookups that were not blocked.
- Switching itself off after a while.
- Graphs, history beyond the capped list, export.

## Anti-goals (a failure even if it works)

- Turning recording on or off restarts or reloads Unbound, or empties its
  cache.
- Anything new in the way Unbound is started or in its output path.
- Unbound's warnings and errors crowded out of the log, or a start or
  settings error reported as a blocked-lookup line.
- Anything recorded while the switch is off.

## Constraints (as the code and Unbound are today)

- Unbound logs to stderr, which the supervisor appends to `log/unbound.log`.
  `rotate_logs` (maintenance pass, every 5 minutes) copies it to
  `unbound.log.1` and empties it once it passes 512 KB.
- Unbound's `log-local-actions: yes` writes one line per local-zone answer,
  at any verbosity, in this form (`log-time-ascii: yes` is set):
  `Dec 07 12:04:31 unbound[4242:0] info: tracker.net. always_nxdomain 127.0.0.1@41234 x.tracker.net. A IN`.
  It logs every local-zone answer, not only blocks: the allowlist's
  `transparent` zones, Unbound's built-in zones (`localhost`, private
  reverse zones) and `custom.conf`'s own `local-data` too. Only the types
  the module blocks with, `always_nxdomain` and `always_null`, count as
  blocked.
- `unbound-control set_option log-local-actions: yes|no` switches it while
  Unbound runs (it is in Unbound 1.26.2's `config_set_option`); a start
  takes it from the config files.
- `custom.conf` is included after `options.conf`, so a `custom.conf` that
  sets `log-local-actions` wins at a start.
- BusyBox ash and awk on the phone. State and logs are root-only (`run/`,
  `log/`).

## Approaches

1. **Read straight from Unbound's log** when the page opens. The least
   code, but on a busy phone the blocked lines push Unbound's warnings and
   errors out of the 512 KB log within minutes; the list's history is
   whatever is left in that log; Clear could only hide lines.
2. **The module keeps its own tally (picked by the owner).** Unbound still
   writes the lines; the module folds them into a small list of its own
   and keeps them out of everything that shows Unbound's log. History
   outlasts log rotation, Clear really empties it, and Unbound's messages
   stay readable. More code: remembering how far it has read, and the
   log being rotated.
3. **Split Unbound's output as it starts** (ruled out): switching would
   need a restart, and a new process would sit in Unbound's output path;
   if it stopped, Unbound could crash.

## Design

### The setting

- New setting `LOG_BLOCKED`, `0` or `1`, default `0`, in `SETTING_KEYS`
  (`module/lib/settings.sh`). "Restore all defaults" turns it off.
- `options.conf` gets `log-local-actions: yes` while it is `1`, so a start
  keeps recording on.
- The page's switch calls `ctl.sh settings-apply LOG_BLOCKED=0|1`. Like
  `NOTIFY` and `CACHE_KEEP`, it takes the path that does not reload
  Unbound: save, rewrite `options.conf`, then, if Unbound is running,
  `set_option log-local-actions: yes|no` on it. If Unbound is not running
  (or `set_option` fails), the setting is still saved and the next start
  uses it, and the result says so, as for other settings.
- The switch lives only on the Blocked lookups page, not on Settings.
- Turning it on starts reading the log from its current end, so nothing
  logged before the switch (by a `custom.conf` that sets the option, say)
  is recorded.

### The tally

- A root-only file in `log/` holding, per name: the name, the blocklist
  entry that caught it, how many times, and when it was last blocked;
  plus when recording started or was last cleared, and the total.
- At most 500 names; the least recently blocked go first.
- Folding: read `unbound.log` from the remembered position; if the file
  is now shorter than that, it was rotated, so read it from the start;
  keep only lines whose zone type is `always_nxdomain` or `always_null`;
  merge them into the tally; write it to a temp file and rename it into
  place; remember the new position. Under its own lock, as the supervisor
  and `ctl.sh` both fold.
- When: in each supervisor pass (about every 30 s) when the log has grown;
  in `rotate_logs` just before it rotates, so nothing is lost; and each
  time the page reads the list.
- Only while `LOG_BLOCKED` is `1`. Switching off keeps the list until
  Clear.

### Keeping Unbound's log readable

One helper filters out blocked-lookup lines (the same zone-type match),
used by:
- `ctl.sh log unbound` (the Log card) and `ctl.sh diag`;
- `ublog_since`, which gives the error text of a failed start or reload
  (otherwise a blocked lookup logged during a reload could be reported as
  why it failed);
- `rotate_logs`, which writes `unbound.log.1` without them.

The live `unbound.log` still holds them until it is rotated; with
recording on it fills faster, so it rotates more often.

### Commands

- `ctl.sh blocked`: folds, then prints the list as JSON: whether recording
  is on, since when, the total, and the names, newest first.
- `ctl.sh blocked-clear`: empties the list, starts "since" now, and moves
  the remembered position to the end of the log.

### The page

```
← Blocked lookups
  ┌──────────────────────────────────────────────┐
  │ Record blocked lookups               [ on ]  │
  │ Off by default. While on, every blocked      │
  │ lookup is written to the phone's storage: a  │
  │ little more wear and battery, and a record   │
  │ of the blocked names this phone looked up,   │
  │ kept until you clear it. It can't tell which │
  │ app asked.                                   │
  └──────────────────────────────────────────────┘
  ┌──────────────────────────────────────────────┐
  │ 412 blocked since 12:01            [Clear]   │
  │ 12:04:31  ads.example.com              ×14   │
  │ 12:04:30  x.tracker.net                 ×2   │
  │           caught by tracker.net              │
  │ 12:03:58  metrics.app.example           ×1   │
  └──────────────────────────────────────────────┘
```

- `blocked.html` and `blocked.js`, with the shared `common.js` and
  `style.css`, laid out like the Settings page (back link, cards).
- The main page's top bar gets a second icon button next to the gear.
- Empty list: "Recording is off." when off, "Nothing blocked yet." when
  on.
- Clear asks once more ("Tap again to clear"), like Reset statistics.
- While the page is open and visible, it reads the list every 5 seconds,
  one read at a time.

### Tests (test-first)

- `test_ctl.sh`: the setting in `options.conf`; switching sends
  `set_option` with no reload or restart; folding from log lines in the
  real format (counts, newest first, the catching entry, only the two
  block types, the 500 cap, across a rotation, nothing while off,
  nothing logged before switching on); Clear; the Log card, diag, the
  older log copy and a failed start's or reload's error text without
  blocked lines.
- `test_unbound_live.sh`: a real Unbound with `set_option
  log-local-actions: yes`, a lookup of a blocked name, and the module's
  parser reading that line (pins the format).
- WebUI test: the icon opens the page; the switch applies the setting;
  rows render; Clear.
- Emulator: switch on, look up a name on the own blocklist, see it in
  `ctl.sh blocked`; switch off.

### Docs

One line in the README's features and the WebUI section; a line under
`## Unreleased` in `CHANGELOG.md`; a paragraph in `docs/DEVELOPMENT.md`.

## Left to the builder

- The tally file's format and the JSON field names.
- The icon on the top bar.
- How the time is kept: Unbound's log time has no year, so showing it as
  logged and ordering by the order folded is enough. "Since" may show a
  date when it is not today.
- Removing the tally file with the rest of the module's data at
  uninstall.

## Calls made in this design (not discussed with the owner)

- The list is kept when recording is switched off, until Clear.
- 500 names at most.
- The switch goes through `settings-apply`, so "Restore all defaults"
  turns it off.
- The page refreshes every 5 seconds while open.
- One row per name, not one per lookup.
