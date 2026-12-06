# Keep the DNS cache when settings change: design

## Why

Saving a setting restarts Unbound, and a restart empties its DNS cache.
The owner sees the cache grow and then drop back, and wants it kept
through settings changes first. Keeping it across reboots comes after,
with its own design (saving the cache to a file and loading it back).

A restart has a second cost: the redirect comes off while the new Unbound
starts, so for those seconds apps use the network's DNS and bypass the
blocklist.

## Goals

- Saving settings, custom.conf, a settings reset or a new trust anchor
  keeps the cache, wherever Unbound's own rules allow it.
- The redirect stays on through a settings change.
- A change Unbound cannot load is still rolled back, with the reason shown,
  as today.

## Non-goals

- Keeping the cache across reboots or `ctl.sh restart` (the next design).
- Changing which settings exist or what they do.

## Anti-goals (a failure even if it works)

- A settings change that leaves Unbound dead, or running settings the user
  did not save.
- Answers kept that a new setting would have refused: private addresses
  for public names after rebind protection is turned on.
- The module list or WebUI showing the old resolver after a change.

## What Unbound does (checked in 1.26.2's source)

- `reload_keep_cache` re-reads the whole configuration in the same process
  and keeps the cache. If the cache size or the number of threads changed,
  Unbound empties it itself ("cannot reuse caches due to critical config
  change", `daemon/daemon.c` line 1354). The module sets
  `so-reuseport: no`, so a new thread count needs no new socket.
- A reload does not open new listening addresses (checked earlier with a
  real Unbound): only a start does.
- With DNSSEC turned on, answers cached unchecked are checked before they
  are served (`daemon/worker.c` line 861). The blocklist is consulted
  before the cache (line 1857 against 1991).
- A reload zeroes Unbound's counters and drops the network DNS fallback's
  switch; the module already handles both for list updates
  (`stats_bank`, `netdns_reloaded`).

## Approaches

- **A. Reload instead of restart (picked).** While Unbound runs, a
  settings change reloads it, keeping the cache; Unbound decides when it
  cannot. A restart only where a reload cannot do the job.
- B. Keep restarting, but save the cache before and load it after. Same
  mechanism as the reboot design, but needs answer ageing from the start,
  still bypasses the blocklist during each change, and writes to storage
  each time.
- C. Reload only for settings on a "safe" list. Duplicates Unbound's own
  check, and the cache would survive some changes and not others for
  reasons the user cannot see.

## Design

`apply_with_rollback` (`module/ctl.sh`), which settings-apply,
settings-reset, custom-set and the trust anchor install all go through:

1. Write the generated files as now (`regenerate`), noting whether the
   `interface:` lines of `runtime.conf` changed.
2. Supervisor not running: saved only, as now.
3. Unbound running and answering, and the listening addresses unchanged:
   save the counters (`stats_bank`), then `reload_unbound`, which keeps the
   cache, or `reload_unbound fresh` when rebind protection was just turned
   on. By its result:
   - **0, loaded:** applied. Then, as a start does today: keep the
     blocklist just loaded as the last good one (`blocklist_keep
     blocklist.good`, as `lists_rebuild` does after its reload); drop
     `run/cache.max` (the cache's limit may have changed); if a health
     problem is reported (`run/health.error`), ask again at once
     (`run/recheck`); and have the module list show the new resolver.
   - **1, Unbound did not survive it:** roll back as today: restore the
     files, write them again, restart, and report "Not applied: …" with
     what Unbound logged during the reload.
   - **2, Unbound was not up or was restarted meanwhile:** the restart path,
     as today.
4. Anything else (Unbound not running or still starting, the listening
   addresses changed, or the rollback above): restart as today
   (`restart_unbound_wait failfast`).

Settings only the supervisor reads (`NOTIFY`) still save without touching
Unbound. `ctl.sh restart` and the Restart button still restart.

The WebUI's busy texts drop "Unbound is restarting" ("Applying…",
"Saving custom.conf…", "Restoring defaults…"). The README is unchanged: a
hand edit of `custom.conf` is still followed by `ctl.sh restart`.

CHANGELOG (Unreleased): "Saving settings no longer empties the DNS cache,
and apps no longer bypass the blocklist while they apply."

## Calls made in this design (for the owner to check)

- Turning rebind protection on empties the cache (plain reload). Turning
  it off, and every other setting, keeps it.
- A custom.conf change keeps the cache; "Clear DNS cache" is there for a
  clean start.
- A resolver change or a new trust anchor keeps the cache: the answers are
  still valid DNS data.

## Tests

Test first, as usual.

- `tests/test_ctl.sh` with the stubs: a settings change while Unbound runs
  reloads with `reload_keep_cache` and keeps the cache, the counters and
  the Unbound process, and never takes the redirect off; rebind protection
  turned on reloads with a plain reload; a change Unbound cannot load on a
  reload (the fake `unbound-control` must die then, as the fake `unbound`
  does on BROKEN) is rolled back with the reason shown and Unbound running;
  Unbound not running, or `::1` appearing on loopback, still restarts; the
  module list shows the new resolver; a block answer change keeps the new
  blocklist as the last good one; a health problem is asked about again.
  Tests that expect a restart on a settings change are updated.
- `tests/test_unbound_live.sh` (real Unbound): an options change with
  `reload_keep_cache` keeps the cached answers, and a cache size change
  empties them, which is the Unbound behaviour this relies on.
- The emulator test's settings switches (Quad9 and back) keep working; its
  "survive the restart" wording follows.

## Left to the builder

- How the supervisor learns to show the new resolver after a reload (it is
  set only at a start today).
- How to pick Unbound's reason for a failed reload out of `unbound.log`
  (the start path does it with a byte mark; the same works here).
