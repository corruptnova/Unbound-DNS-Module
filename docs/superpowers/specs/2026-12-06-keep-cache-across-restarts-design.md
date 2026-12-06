# Keep the DNS cache across restarts and reboots: design

## Why

Unbound's cache lives in memory, so every reboot, Restart or crash starts
it empty, and the first lookups after that each wait for the network. The
owner wants the cache to build up and hold. Settings changes already keep
it (`2026-12-06-keep-cache-on-settings-change-design.md`); this covers the
rest.

## Goals

- After a reboot, a Restart, a restart for settings or a crash, Unbound
  starts with the answers it had, less those that expired meanwhile.
- No answer is ever served past its lifetime because it was saved.
- A setting, on by default, turns it off; off leaves nothing on disk.

## Non-goals

- Keeping answers that had already expired (the ones "Answer from expired
  cache" could serve). Unbound's dump leaves them out.
- Saving DNSSEC key or delegation state beyond what the cache dump holds.
- Showing the saved cache in the WebUI.

## Anti-goals (a failure even if it works)

- An answer served after its lifetime, after a long power-off or a clock
  change.
- Answers from the network's DNS servers (the network DNS fallback, not
  checked with DNSSEC) brought back after a restart.
- Answers kept after "Clear DNS cache", or after rebind protection is
  turned on.
- A file the Unbound user (or anyone but root) can write being loaded:
  Unbound trusts the DNSSEC marks in it.
- A start held up noticeably, or flash wear from saving all the time.

## What Unbound does (checked in 1.26.2's source and with 1.19.2 here)

- `unbound-control dump_cache` prints the cache as text: `START_RRSET_CACHE`,
  for each record set a line `;rrset [nsec_apex] TTL RRCOUNT RRSIGCOUNT
  TRUST SECURITY` followed by its records and signatures (zone-file lines,
  the second field a TTL), `END_RRSET_CACHE`, `START_MSG_CACHE`, for each
  answer a line `msg NAME CLASS TYPE FLAGS QDCOUNT TTL SECURITY AN NS AR
  EDE` followed by one line per record set it uses, `END_MSG_CACHE`, `EOF`.
  TTLs are what is left; expired entries are left out
  (`daemon/cachedump.c`).
- `unbound-control load_cache` reads that from its standard input and
  restarts every countdown: a TTL left of 300 s is 300 s from the load.
- An answer whose record sets are missing or expired is skipped on load
  ("not all references satisfied").
- Measured here: a 2.9 MB cache (5,000 answers) made a 1 MB file, loaded
  in 0.23 s, and answered with the upstream server gone.
- The blocklist is consulted before the cache, so a name blocked since the
  save stays blocked. With DNSSEC turned on, answers saved unchecked are
  checked before they are served.

## Approaches

- **A. Save Unbound's own dump and load it back, aged (picked).** Full
  answers back at once, no network traffic. Costs an ageing pass and
  trusting the file's DNSSEC marks (root-only file).
- B. Save only the names and look them up again at start. Nothing stale,
  nothing trusted, but hundreds to thousands of lookups at every start
  (data, battery), and warm only once they are done.
- C. Save and load without ageing, and drop a file older than a few
  minutes. Simpler, but a long power-off or a sudden one (the last save up
  to 30 minutes old) leaves nothing to load.
- Unbound's `cachedb` module needs a Redis server on the phone; it does
  not fit.

## Design

### The setting

`CACHE_KEEP`, 0 or 1, default 1, in `SETTING_KEYS` with the other on/off
settings (`module/lib/settings.sh`). The supervisor and `ctl.sh` read it, not
Unbound, so changing it saves without touching Unbound, as `NOTIFY` does
(`_do_settings_apply` in `ctl.sh`, `NO_RESTART` in `settings.js`).
Turning it off deletes the saved file. On the settings page, in the cache
card after "Answer from expired cache on slow links":

- Label: "Keep the cache across restarts"
- Hint: "Saved to the phone (root only) and loaded at start, so lookups
  after a reboot are fast."

### The file

`run/cache.dump`, root's, 0600, in the root-only `run/`: only root writes
there. Its first line, `# unbound VERSION saved EPOCH`, says when the save
began (changed after review from the file's modification time, which a
copy from a backup changes). Written to a temporary
file of the writing process's own (`ctl.sh` and the supervisor can both
save) and renamed into place, and only when the dump ends with the `EOF`
line, so a cut-short dump never replaces a good one. Phone caches stay
small (a few MB, see the cache-size measurements of 2026-12-06), so there
is no size limit; a file is about a third of the cache's size.

### Saving

A save asks the running Unbound for `dump_cache`. It is skipped when the
setting is off, when Unbound does not answer, and while in the network
DNS fallback (`run/netdns` exists).

It happens:
- before Unbound is stopped on purpose (`stop_unbound`): Restart, a
  restart for settings, Stop, the module being disabled, the supervisor
  stopping at shutdown;
- every 30 minutes from the supervisor's 5-minute maintenance pass, when
  the number of cached answers (`msg.cache.count`) differs from the last
  save. `UNBOUND_CACHE_SAVE` (seconds, default 1800) sets the interval for
  tests.

### Loading

Right after a start answers (`start_unbound`), before the supervisor puts
the redirect back:

1. Setting off, or no file: nothing.
2. Age = now minus the file's modification time. A negative age (the
   clock went back) deletes the file and loads nothing, logged.
3. The ageing pass (an awk script in `module/lib/`, like `merge.awk`)
   subtracts the age from every TTL: the `;rrset` line's, each record and
   signature line's second field (never below 0), and each `msg` line's
   TTL. A record set whose `;rrset` TTL drops to 0 or below is left out
   with its record and signature lines (RRCOUNT + RRSIGCOUNT of them); an
   answer whose TTL does is left out with its AN + NS + AR reference
   lines. Every other line passes through unchanged.
4. The result goes to `unbound-control load_cache`. If Unbound refuses it,
   the file is deleted and that is logged.
5. Logged: "cache: N answers kept from M minutes ago".

The file stays after loading; the next save replaces it.

### Forgetting

The saved file is deleted whenever answers must not come back:
- "Clear DNS cache";
- rebind protection turned on, whether the change reloads Unbound or
  restarts it. On the restart path the save before the stop is skipped
  too, or it would write the old private answers back;
- `CACHE_KEEP` turned off;
- a negative age or a file Unbound refuses (above).

The end of the network DNS fallback with a custom root (a plain reload)
leaves the file alone: nothing is saved during the fallback, so the file
holds no answers from the network's servers.

### Elsewhere

- `ctl.sh diag` says whether a saved cache exists, its size and age.
- CHANGELOG (Unreleased): "The DNS cache is kept across restarts and
  reboots (Settings → Cache → Keep the cache across restarts)."
- README: one line in the feature list.

## Tests

Test first.

- The fake `unbound-control` gains `dump_cache` (a small dump built from
  `$STUB_STATE/ub.cached`, every TTL 3600) and `load_cache` (keeps what it
  read in `$STUB_STATE/loaded`, sets `ub.cached` to its answer count, and
  refuses input that does not end with `EOF`).
- `tests/test_ctl.sh`:
  - a Restart keeps the cache: saved before the stop, loaded after the
    start;
  - an age of 10 minutes (the file's time set back) lowers every TTL by
    600, and drops what had less left;
  - a file from the future is deleted, not loaded;
  - nothing is saved while in the network DNS fallback;
  - "Clear DNS cache", rebind protection on and `CACHE_KEEP=0` delete the
    file, and `CACHE_KEEP` changes do not reload Unbound;
  - rebind protection turned on while Unbound is still starting (the
    restart path): no file afterwards, nothing loaded;
  - the periodic save, with a short `UNBOUND_CACHE_SAVE`, skips an
    unchanged cache;
  - a refused load deletes the file;
  - the file is root's and 0600.
- `tests/test_unbound_live.sh` (real Unbound): dump, age by more than the
  shortest TTL, load into a fresh Unbound with no upstream; the longer
  answer is served with its TTL lowered by the age, the shorter one is
  gone.
- WebUI test: the new toggle saves `CACHE_KEEP=0` without restarting
  Unbound.

## Calls made in this design (for the owner to check)

- Saves every 30 minutes, skipped when the number of cached answers has
  not changed, plus at every stop on purpose.
- No size limit on the file (phone caches stay small).
- The setting's label and hint text above.
- Answers that had already expired are not kept (Unbound's dump leaves
  them out), so "Answer from expired cache" has nothing from before a
  restart.

## Left to the builder

- Where the save and load functions live (a new `module/lib/` file, as
  `fallback.sh` is for the fallback, is the expected place).
- The awk details of the ageing pass, beyond the fields named above.
