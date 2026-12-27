#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): the cache kept across restarts, blocked lookups.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

# --- the cache kept across restarts -----------------------------------------------------
# The fake unbound-control dumps $STUB_STATE/ub.cached answers, answer I
# with 300 x I seconds left, and loads a dump by counting its answers.
cache_up() {    # a supervisor started, its Unbound answering, the redirect on
    log_mark="$(wc -l < "$D/log/module.log")"
    sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
    { wait_for 10 new_log_has "unbound: running" && wait_for 10 jump_present; } || fail "cache: up"
}
restart_wait() {    # a Restart, back once the new Unbound has loaded
    log_mark="$(wc -l < "$D/log/module.log")"
    ctl restart >/dev/null
    { wait_for 10 new_log_has "unbound: running" && wait_for 10 jump_present; } || fail "cache: restarted"
}
# aged_start AGE: stop (which saves), date the save AGE seconds back, start.
# The time in its first line counts, not the file's own (now, after sed):
# a file copied back from a backup is as old as its save.
aged_start() {
    ctl stop >/dev/null
    sed -i "1s/ saved [0-9]*\$/ saved $(( $(date +%s) - $1 ))/" "$D/run/cache.dump"
    cache_up
}
# loaded_in A B: how many loaded answers have a TTL from A to B.
loaded_in() { awk -v a="$1" -v b="$2" '/^msg /{ if ($7 >= a && $7 <= b) n++ } END { print n + 0 }' "$STUB_STATE/loaded"; }
cache_up
# A Restart keeps the cache: saved before the stop, loaded after the start.
echo 4 > "$STUB_STATE/ub.cached"
restart_wait
assert_eq "restart: cache kept" 4 "$(cat "$STUB_STATE/ub.cached")"
assert_eq "restart: saved file root's, 0600" "600 0" "$(stat -c '%a %u' "$D/run/cache.dump" 2>/dev/null)"
head -n 1 "$D/run/cache.dump" | grep -q '^# unbound [^ ]* saved [0-9][0-9]*$' && pass || fail "restart: the save's time in the file"
new_log_has "cache: 4 answers kept from 0 minutes ago" && pass || fail "restart: load logged"
# Ten minutes old: TTLs 600 lower (a start takes a second or two); 300 and 600 are gone.
echo 4 > "$STUB_STATE/ub.cached"; aged_start 600
assert_eq "10 minutes old: two kept" 2 "$(cat "$STUB_STATE/ub.cached")"
assert_eq "10 minutes old: aged" "1 1" "$(loaded_in 290 300) $(loaded_in 590 600)"
# A day old: nothing left to keep; Unbound runs as usual.
echo 4 > "$STUB_STATE/ub.cached"; aged_start 86400
assert_eq "a day old: nothing kept" 0 "$(cat "$STUB_STATE/ub.cached")"
new_log_has "cache: 0 answers kept from 1440 minutes ago" && pass || fail "a day old: logged"
# Saved "in the future" (the clock went back): not used, deleted.
echo 4 > "$STUB_STATE/ub.cached"; aged_start -3600
assert_eq "from the future: not loaded" 0 "$(cat "$STUB_STATE/ub.cached")"
[ ! -e "$D/run/cache.dump" ] && pass || fail "from the future: deleted"
new_log_has "cache: saved in the future (clock changed); not used" && pass || fail "from the future: logged"
# A saved cache Unbound refuses: deleted.
echo 4 > "$STUB_STATE/ub.cached"; touch "$STUB_STATE/load-refuses"
restart_wait
[ ! -e "$D/run/cache.dump" ] && pass || fail "refused: deleted"
new_log_has "cache: Unbound refused the saved cache; deleted it" && pass || fail "refused: logged"
rm -f "$STUB_STATE/load-refuses"
# A dump cut short (Unbound gone mid-way) never replaces a good file.
echo 3 > "$STUB_STATE/ub.cached"; restart_wait
cp "$D/run/cache.dump" "$TMP/cache.keep"; echo 5 > "$STUB_STATE/ub.cached"; touch "$STUB_STATE/dump-cut"
grep -q '^msg ' "$TMP/cache.keep" && pass || fail "cut-short dump: a saved cache to keep"
restart_wait
cmp -s "$TMP/cache.keep" "$D/run/cache.dump" && pass || fail "cut-short dump: the good file kept"
ls "$D"/run/cache.dump.tmp.* >/dev/null 2>&1 && fail "cut-short dump: nothing left over" || pass
rm -f "$STUB_STATE/dump-cut"
# Still starting (not answering): nothing to save, the file stays.
cp "$D/run/cache.dump" "$TMP/cache.keep"
grep -q '^msg ' "$TMP/cache.keep" && pass || fail "still starting: a saved cache to keep"
echo 10 > "$STUB_STATE/start-delay"; kill "$(cat "$STUB_STATE/unbound.pid")"; sleep 1
ctl restart >/dev/null
cmp -s "$TMP/cache.keep" "$D/run/cache.dump" && pass || fail "still starting: the file stays"
rm -f "$STUB_STATE/start-delay"
wait_for 20 jump_present || fail "still starting: back"
# An Unbound whose start has not loaded the saved cache (run/cache.loaded
# names another) never saves over it: it would replace it with an empty one.
cp "$D/run/cache.dump" "$TMP/cache.keep"; echo 1 > "$STUB_STATE/ub.cached"
( . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/cachesave.sh"
  echo 1 > "$RUN/cache.loaded.x"; mv -f "$RUN/cache.loaded" "$RUN/cache.loaded.keep"; mv -f "$RUN/cache.loaded.x" "$RUN/cache.loaded"
  cache_save; echo "rc=$?" > "$TMP/cs.rc"; mv -f "$RUN/cache.loaded.keep" "$RUN/cache.loaded" )
assert_eq "not loaded: no save" "rc=1" "$(cat "$TMP/cs.rc")"
cmp -s "$TMP/cache.keep" "$D/run/cache.dump" && pass || fail "not loaded: the file stays"
ctl stop >/dev/null
# In the network DNS fallback: nothing saved (answers from the network's
# servers are not kept).
export UNBOUND_HEALTH=1 UNBOUND_HEALTH_RETRY=1
into_fallback
cp "$D/run/cache.dump" "$TMP/cache.keep"; echo 6 > "$STUB_STATE/ub.cached"
grep -q '^msg ' "$TMP/cache.keep" && pass || fail "fallback: a saved cache to keep"
ctl stop >/dev/null
cmp -s "$TMP/cache.keep" "$D/run/cache.dump" && pass || fail "fallback: nothing saved"
unset UNBOUND_HEALTH UNBOUND_HEALTH_RETRY
# No network DNS servers listed from here on: nothing for the local names.
echo 3 > "$STUB_STATE/probe"; rm -f "$STUB_STATE/ub.health" "$STUB_STATE/dns-servers"
# A crash: the next start loads the last periodic save.
log_mark="$(wc -l < "$D/log/module.log")"
UNBOUND_MAINT=2 UNBOUND_CACHE_SAVE=1 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
{ wait_for 10 new_log_has "unbound: running" && wait_for 10 jump_present; } || fail "crash: up"
_t0="$(stat -c %Y "$D/run/cache.dump" 2>/dev/null)"; echo 5 > "$STUB_STATE/ub.cached"
wait_for 10 eval '[ "$(stat -c %Y "$D/run/cache.dump" 2>/dev/null)" != "$_t0" ]' && pass || fail "periodic save"
log_mark="$(wc -l < "$D/log/module.log")"
kill -9 "$(cat "$STUB_STATE/unbound.pid")"
{ wait_for 15 new_log_has "unbound: running" && wait_for 10 jump_present; } || fail "crash: back"
assert_eq "crash: the last save loaded" 5 "$(cat "$STUB_STATE/ub.cached")"
# Unchanged since the last save: not written again.
_t1="$(stat -c %Y "$D/run/cache.dump")"; sleep 5; passes 1
assert_eq "periodic save skipped when nothing changed" "$_t1" "$(stat -c %Y "$D/run/cache.dump")"
# A stop whose save takes long: the SIGTERM sent after 3 s (stop_daemon)
# does not start the supervisor's cleanup over, so the cache is saved once.
ctl stop >/dev/null; cache_up
echo 5 > "$STUB_STATE/dump-delay"; _m="$(calls_mark)"
ctl stop >/dev/null
assert_eq "a stop's slow save: done once" 1 "$(calls_after "$_m" | grep -c '^unbound-control dump_cache$')"
assert_eq "a stop's slow save: whole" EOF "$(tail -n 1 "$D/run/cache.dump")"
# Forgotten where answers must not come back.
ctl stop >/dev/null; cache_up
echo 3 > "$STUB_STATE/ub.cached"; restart_wait
[ -e "$D/run/cache.dump" ] && pass || fail "forget: a saved cache first"
ctl cache-clear >/dev/null
[ ! -e "$D/run/cache.dump" ] && pass || fail "Clear DNS cache: saved cache deleted"
# Turned off: applied without touching Unbound; nothing saved or loaded then.
echo 3 > "$STUB_STATE/ub.cached"; restart_wait
_m="$(calls_mark)"
assert_contains "keep off: applied" '"applied":true' "$(ctl settings-apply CACHE_KEEP=0)"
[ ! -e "$D/run/cache.dump" ] && pass || fail "keep off: saved cache deleted"
calls_after "$_m" | grep -q '^unbound-control \(reload\|reload_keep_cache\|stop\)$' && fail "keep off: Unbound untouched" || pass
echo 3 > "$STUB_STATE/ub.cached"; restart_wait
[ ! -e "$D/run/cache.dump" ] && pass || fail "keep off: nothing saved at a stop"
cp "$TMP/cache.keep" "$D/run/cache.dump"; restart_wait     # a file left from before
assert_eq "keep off: nothing loaded" 0 "$(cat "$STUB_STATE/ub.cached")"
ctl settings-apply CACHE_KEEP=1 >/dev/null
# Rebind protection turned on: the saved cache goes, with a reload...
rm -f "$D/run/cache.dump"; echo 3 > "$STUB_STATE/ub.cached"; restart_wait
[ -e "$D/run/cache.dump" ] && pass || fail "rebind: a saved cache first"
ctl settings-apply REBIND_PROTECT=1 >/dev/null
[ ! -e "$D/run/cache.dump" ] && pass || fail "rebind on (reload): saved cache deleted"
ctl settings-apply REBIND_PROTECT=0 >/dev/null
# ...and with a restart (a list update under way), where the save before
# the stop would otherwise write the old answers back.
echo 3 > "$STUB_STATE/ub.cached"; restart_wait
sh -c 'mkdir -p "$1/run/update.lock"; echo $$ > "$1/run/update.lock/pid"; sleep 30; :' ctl.sh "$D" & _holder=$!
for _i in 1 2 3 4 5; do [ -f "$D/run/update.lock/pid" ] && break; sleep 1; done
log_mark="$(wc -l < "$D/log/module.log")"
assert_contains "rebind on (restart): applied" '"applied":true' "$(ctl settings-apply REBIND_PROTECT=1)"
kill "$_holder" 2>/dev/null; wait "$_holder" 2>/dev/null; rm -rf "$D/run/update.lock"
new_log_has "unbound: running" && pass || fail "rebind on (restart): restarted"
[ ! -e "$D/run/cache.dump" ] && pass || fail "rebind on (restart): no saved cache"
assert_eq "rebind on (restart): nothing loaded" 0 "$(cat "$STUB_STATE/ub.cached")"
ctl settings-apply REBIND_PROTECT=0 >/dev/null
# The troubleshooting report says what is saved.
echo 2 > "$STUB_STATE/ub.cached"; restart_wait
_dg="$(ctl diag)"
assert_contains "diag: a saved cache section" "== saved cache" "$_dg"
assert_contains "diag: its size and age" "saved cache: " "$_dg"
# A saved cache the ageing does not understand (a new Unbound's format,
# say): nothing loaded, the file deleted.
echo 3 > "$STUB_STATE/ub.cached"; ctl stop >/dev/null
sed -i 's/^END_RRSET_CACHE$/NEWTHING 1 2 3\nEND_RRSET_CACHE/' "$D/run/cache.dump"
cache_up
assert_eq "not understood: nothing loaded" 0 "$(cat "$STUB_STATE/ub.cached")"
[ ! -e "$D/run/cache.dump" ] && pass || fail "not understood: deleted"
new_log_has "cache: saved cache not understood; deleted it" && pass || fail "not understood: logged"
# Saved by another Unbound version (a module update): not used.
echo 3 > "$STUB_STATE/ub.cached"; restart_wait; ctl stop >/dev/null
cp "$MOD/bin/BUILDINFO" "$TMP/BUILDINFO.keep"
printf 'abi=x86_64\nunbound=9.9.9 openssl=3.5.9\n' > "$MOD/bin/BUILDINFO"
cache_up
assert_eq "another version: nothing loaded" 0 "$(cat "$STUB_STATE/ub.cached")"
[ ! -e "$D/run/cache.dump" ] && pass || fail "another version: deleted"
new_log_has "cache: saved by another Unbound version; not used" && pass || fail "another version: logged"
cp "$TMP/BUILDINFO.keep" "$MOD/bin/BUILDINFO"
# "Clear DNS cache" while Unbound is still starting (it cannot reload yet):
# the saved cache goes all the same.
echo 3 > "$STUB_STATE/ub.cached"; restart_wait
[ -e "$D/run/cache.dump" ] && pass || fail "clear while starting: a saved cache first"
echo 10 > "$STUB_STATE/start-delay"; kill "$(cat "$STUB_STATE/unbound.pid")"; sleep 1
ctl cache-clear >/dev/null 2>&1
[ ! -e "$D/run/cache.dump" ] && pass || fail "clear while starting: saved cache deleted"
rm -f "$STUB_STATE/start-delay"
wait_for 20 jump_present || fail "clear while starting: back"
# A saved time that is not a number: not understood, deleted.
echo 3 > "$STUB_STATE/ub.cached"; restart_wait; ctl stop >/dev/null
sed -i '1s/ saved [0-9]*$/ saved soon/' "$D/run/cache.dump"
cache_up
assert_eq "saved time not a number: nothing loaded" 0 "$(cat "$STUB_STATE/ub.cached")"
[ ! -e "$D/run/cache.dump" ] && pass || fail "saved time not a number: deleted"
# Unbound stopped on purpose while it loads (a Restart then): not a
# refusal; the saved cache stays for the next start.
echo 3 > "$STUB_STATE/ub.cached"; restart_wait
log_mark="$(wc -l < "$D/log/module.log")"; touch "$STUB_STATE/load-stopped"
ctl restart >/dev/null
wait_for 20 eval '[ ! -f "$STUB_STATE/load-stopped" ] && [ "$(cat "$STUB_STATE/ub.cached")" = 3 ]' \
    && pass || fail "stopped while loading: loaded at the next start"
new_log_has "cache: Unbound refused" && fail "stopped while loading: not a refusal" || pass
wait_for 10 jump_present || fail "stopped while loading: back"
# Rebind protection turned on, the supervisor saving just before the
# reload empties Unbound's cache: that save does not stay either.
touch "$STUB_STATE/reload-saves"
ctl settings-apply REBIND_PROTECT=1 >/dev/null
[ ! -f "$STUB_STATE/reload-saves" ] && pass || fail "rebind on: saved during the apply"
[ ! -e "$D/run/cache.dump" ] && pass || fail "rebind on: a save just before the reload deleted"
ctl settings-apply REBIND_PROTECT=0 >/dev/null
# A save under way when the saved cache is forgotten (Clear DNS cache) ends
# first: it never lands after.
sh -c 'mkdir -p "$1/run/cachesave.lock"; echo $$ > "$1/run/cachesave.lock/pid"; sleep 3; echo x > "$1/run/cache.dump"; rm -rf "$1/run/cachesave.lock"' ctl.sh "$D" & _holder=$!
for _i in 1 2 3 4 5; do [ -f "$D/run/cachesave.lock/pid" ] && break; sleep 1; done
ctl cache-clear >/dev/null 2>&1
wait "$_holder"
[ ! -e "$D/run/cache.dump" ] && pass || fail "a save under way ends before the saved cache is forgotten"
ctl stop >/dev/null
# Unbound's spoofing defence: when it empties its own cache, the saved copy
# goes too (a poisoned answer must not come back at the next start).
ub_warn() { echo 'Dec 10 12:00:00 unbound[4242:1] warning: unwanted reply total reached threshold (10000000) you may be under attack. defensive action: clearing the cache' >> "$D/log/unbound.log"; }
warn_count() { grep -c 'emptied its cache after a flood of unwanted replies' "$D/log/module.log"; }
rm -f "$D/run/unwanted.pos" "$D/run/unwanted.last" "$D/run/cache.dump"
cache_up
echo 4 > "$STUB_STATE/ub.cached"; restart_wait
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: a saved cache first"
ub_warn; ctl stop >/dev/null
[ ! -e "$D/run/cache.dump" ] && pass || fail "spoofing: the stop's save deletes the saved cache"
assert_eq "spoofing: logged" 1 "$(warn_count)"
new_log_has "spoofing attempt; the saved copy is deleted too" && pass || fail "spoofing: the line says the saved copy went"
case "$(cat "$D/run/unwanted.last" 2>/dev/null)" in ''|*[!0-9]*) fail "spoofing: the time kept" ;; *) pass ;; esac
# Once: the same line is not found again.
cache_up; ctl stop >/dev/null
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: once: saved again"
assert_eq "spoofing: once: logged once" 1 "$(warn_count)"
# Other warnings do not count.
echo 'Dec 10 12:00:01 unbound[4242:1] warning: something else' >> "$D/log/unbound.log"
cache_up; ctl stop >/dev/null
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: other lines do not delete"
# The start's load: the warning came while the supervisor was not looking.
ub_warn; cache_up
[ ! -e "$D/run/cache.dump" ] && pass || fail "spoofing: the start's load deletes the saved cache"
new_log_has "cache: [0-9]* answers kept" && fail "spoofing: no load" || pass
assert_eq "spoofing: the start's load: logged" 2 "$(warn_count)"
# A log that shrank (emptied by hand): scanned from its start again.
ctl stop >/dev/null
echo 999999 > "$D/run/unwanted.pos"; : > "$D/log/unbound.log"; ub_warn
cache_up
[ ! -e "$D/run/cache.dump" ] && pass || fail "spoofing: a shrunk log: deleted"
assert_eq "spoofing: a shrunk log: logged" 3 "$(warn_count)"
# A position that is no number (the file damaged): scanned from the start.
ctl stop >/dev/null; cache_up; ctl stop >/dev/null
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: a damaged position: a saved cache first"
echo 12ab > "$D/run/unwanted.pos"; : > "$D/log/unbound.log"; ub_warn
_ul_i="$(stat -c %i "$D/run/unwanted.last")"
cache_up
[ "$(stat -c %i "$D/run/unwanted.last")" != "$_ul_i" ] && pass || fail "spoofing: the time replaced whole, never half-written"
[ ! -e "$D/run/cache.dump" ] && pass || fail "spoofing: a damaged position: deleted"
assert_eq "spoofing: a damaged position: logged" 4 "$(warn_count)"
case "$(cat "$D/run/unwanted.pos" 2>/dev/null)" in ''|*[!0-9]*) fail "spoofing: a damaged position: a number again" ;; *) pass ;; esac
# A half-written warning waits for its newline.
ctl stop >/dev/null; cache_up
echo 4 > "$STUB_STATE/ub.cached"; restart_wait
printf 'Dec 10 12:00:00 unbound[4242:1] warning: unwanted reply total reached thr' >> "$D/log/unbound.log"
restart_wait
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: half a warning: nothing yet"
printf 'eshold (10000000) you may be under attack. defensive action: clearing the cache\n' >> "$D/log/unbound.log"
ctl stop >/dev/null
[ ! -e "$D/run/cache.dump" ] && pass || fail "spoofing: half a warning, then whole: deleted"
assert_eq "spoofing: half a warning: logged" 5 "$(warn_count)"
# Lines rotated away are still found: the log is replaced in one step, the
# warning last, so no maintenance pass comes between.
cache_up; echo 4 > "$STUB_STATE/ub.cached"; ctl stop >/dev/null
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: rotation: a saved cache first"
rm -f "$D/log/unbound.log.1" "$D/run/unwanted.pos"; : > "$D/log/unbound.log"
log_mark="$(wc -l < "$D/log/module.log")"
UNBOUND_POLL=1 UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
{ wait_for 10 new_log_has "unbound: running" && wait_for 10 jump_present; } || fail "spoofing: rotation: up"
{
    _n=0; while [ "$_n" -lt 9000 ]; do echo "Dec 10 12:00:00 unbound[4242:0] info: ordinary filler line number $_n padding padding"; _n=$((_n + 1)); done
    echo 'Dec 10 12:00:00 unbound[4242:1] warning: unwanted reply total reached threshold (10000000) you may be under attack. defensive action: clearing the cache'
} > "$D/log/unbound.log.new"
mv -f "$D/log/unbound.log.new" "$D/log/unbound.log"
wait_for 10 test -f "$D/log/unbound.log.1" && pass || fail "spoofing: rotation: log rotated"
wait_for 10 test ! -e "$D/run/cache.dump" && pass || fail "spoofing: rotated lines: saved cache deleted"
assert_eq "spoofing: rotated lines: logged" 6 "$(warn_count)"
# A scan that cannot take its lock is not "nothing found": a start does not
# load the saved cache unscanned, and a rotation waits for the next pass.
ctl stop >/dev/null 2>&1
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1" "$D/run/unwanted.pos"
cache_up; echo 4 > "$STUB_STATE/ub.cached"; ctl stop >/dev/null
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: busy: a saved cache first"
: > "$D/log/unbound.log"
lock_holder unwanted
log_mark="$(wc -l < "$D/log/module.log")"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 40 new_log_has "the saved cache is not loaded" && pass || fail "spoofing: busy: the start gave up on the scan and said so"
release_holder unwanted
wait_for 10 jump_present || fail "spoofing: busy: up"
new_log_has "cache: [0-9]* answers kept" && fail "spoofing: busy: no load unscanned" || pass
[ -e "$D/run/cache.dump" ] && pass || fail "spoofing: busy: the saved cache stays"
ctl stop >/dev/null 2>&1
# Busy with no saved cache: nothing is said about loading one.
rm -f "$D/run/cache.dump"; : > "$D/log/unbound.log"
lock_holder unwanted
log_mark="$(wc -l < "$D/log/module.log")"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 40 jump_present || fail "spoofing: busy, nothing saved: up"
release_holder unwanted
new_log_has "the saved cache is not loaded" && fail "spoofing: busy, nothing saved: no word on loading it" || pass
ctl stop >/dev/null 2>&1
# Keeping the cache off: no saved copy to delete, and the line says none.
ctl settings-apply CACHE_KEEP=0 >/dev/null
rm -f "$D/run/cache.dump"; ub_warn
log_mark="$(wc -l < "$D/log/module.log")"
cache_up; ctl stop >/dev/null 2>&1
new_log_has "emptied its cache after a flood of unwanted replies, a sign of a spoofing attempt" && pass || fail "spoofing: keep off: the flood logged"
new_log_has "saved copy is deleted" && fail "spoofing: keep off: no saved copy said to go" || pass
ctl settings-apply CACHE_KEEP=1 >/dev/null
# A log over 512 KiB is not rotated while the scan cannot have its lock.
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1" "$D/run/unwanted.pos"; : > "$D/log/unbound.log"
UNBOUND_POLL=1 UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present || fail "spoofing: busy rotation: up"
lock_holder unwanted
{ _n=0; while [ "$_n" -lt 9000 ]; do echo "Dec 10 12:00:00 unbound[4242:0] info: ordinary filler line number $_n padding padding"; _n=$((_n + 1)); done; } > "$D/log/unbound.log.new"
mv -f "$D/log/unbound.log.new" "$D/log/unbound.log"
wait_for 20 test -f "$D/log/unbound.log.1" && fail "spoofing: busy: not rotated while the lock is held" || pass
release_holder unwanted
wait_for 15 test -f "$D/log/unbound.log.1" && pass || fail "spoofing: busy: rotated once the lock is free"
ctl stop >/dev/null 2>&1
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1"
# A warning Unbound writes after the last scan but before the log is emptied
# (copy, then empty) is still found, and kept in the rotated copy.
rm -f "$D/run/unwanted.pos" "$D/run/unwanted.last" "$D/log/unbound.log.1"
{ _n=0; while [ "$_n" -lt 9000 ]; do echo "Dec 10 12:00:00 unbound[4242:0] info: ordinary filler line number $_n padding padding"; _n=$((_n + 1)); done; } > "$D/log/unbound.log"
log_mark="$(wc -l < "$D/log/module.log")"
(
    . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/blocked.sh"; . "$MOD/lib/cachesave.sh"
    # Right after the second scan is when the warning arrives.
    eval "$(sed -n '/^_unwanted_scan_locked() {/,/^}/p' "$MOD/lib/cachesave.sh" | sed 's/^_unwanted_scan_locked()/_real_scan()/')"
    _sc=0
    _unwanted_scan_locked() {
        _real_scan; _r=$?
        _sc=$((_sc + 1))
        [ "$_sc" = 2 ] && ub_warn
        return "$_r"
    }
    rotate_logs
)
grep -q 'unwanted reply total reached threshold' "$D/log/unbound.log.1" && pass || fail "spoofing: a late warning: kept in the rotated copy"
new_log_has "emptied its cache after a flood of unwanted replies" && pass || fail "spoofing: a late warning: found"
case "$(cat "$D/run/unwanted.last" 2>/dev/null)" in ''|*[!0-9]*) fail "spoofing: a late warning: the time kept" ;; *) pass ;; esac
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1" "$D/run/unwanted.pos"
# A log that has not grown is not read, nor its position written again.
printf 'Dec 10 12:00:00 unbound[4242:0] info: a line\n' > "$D/log/unbound.log"
_n="$(
    . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/blocked.sh"; . "$MOD/lib/cachesave.sh"
    unwanted_scan
    for _c in cat head tail mv grep; do eval "$_c() { echo $_c >> '$TMP/ran'; command $_c \"\$@\"; }"; done
    unwanted_scan; echo "$? $(cat "$D/run/unwanted.pos")"
)"
assert_eq "spoofing: the log as before: nothing found, the position as it was" "1 45" "$_n"
assert_eq "spoofing: the log as before: not read" "cat" "$(cat "$TMP/ran" 2>/dev/null)"
rm -f "$D/log/unbound.log" "$D/run/unwanted.pos"
# The troubleshooting report.
assert_contains "diag: spoofing defence" "spoofing defence: Unbound emptied its cache after a flood of unwanted replies" "$(ctl diag)"
ctl stop >/dev/null 2>&1
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1" "$D/run/unwanted.pos" "$D/run/unwanted.last"
# Left over from saves cut short (the phone shut down): gone when the
# supervisor starts; one a live process is writing stays.
sh -c 'exit 0' & _dead=$!; wait "$_dead"
: > "$D/run/cache.dump.tmp.$_dead"; : > "$D/run/cache.dump.tmp.$$"
: > "$D/run/unwanted.tmp.$_dead"; : > "$D/run/unwanted.tmp.$$"
cache_up
[ ! -e "$D/run/cache.dump.tmp.$_dead" ] && pass || fail "a cut-short save's leftover deleted"
[ -e "$D/run/cache.dump.tmp.$$" ] && pass || fail "a save under way left alone"
[ ! -e "$D/run/unwanted.tmp.$_dead" ] && pass || fail "a cut-short spoofing scan's leftover deleted"
[ -e "$D/run/unwanted.tmp.$$" ] && pass || fail "a spoofing scan under way left alone"
rm -f "$D/run/cache.dump.tmp.$$" "$D/run/unwanted.tmp.$$"
ctl stop >/dev/null
# A start that fails leaves no mark of an earlier Unbound: one that gets
# its pid later (pids repeat across reboots) must not save before loading.
cp "$D/custom.conf" "$TMP/custom.keep"; echo "BROKEN" >> "$D/custom.conf"
echo 4242 > "$D/run/cache.loaded"
log_mark="$(wc -l < "$D/log/module.log")"
sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 15 new_log_has "unbound: failed to start" || fail "stale mark: a failed start"
[ ! -e "$D/run/cache.loaded" ] && pass || fail "stale mark: gone after a failed start"
ctl stop >/dev/null; cp "$TMP/custom.keep" "$D/custom.conf"
# The troubleshooting report, with the saved cache gone mid-way or from
# before this format: still a report.
cache_up; echo 2 > "$STUB_STATE/ub.cached"; ctl stop >/dev/null
sed -i '1s/ saved [0-9]*$//' "$D/run/cache.dump"
_dg="$(ctl diag)"
assert_contains "diag: a saved cache of unknown age" "bytes, age unknown" "$_dg"
assert_contains "diag: to its end" "== unbound log" "$_dg"
rm -f "$D/run/cache.dump"; echo 0 > "$STUB_STATE/ub.cached"

# --- blocked lookups ------------------------------------------------------------------
ctl stop >/dev/null 2>&1
rm -f "$D/log/unbound.log" "$D/log/blocked" "$D/run/blocked.pos"; mkdir -p "$D/log"
# blocked_line NAME ZONE [TYPE] [TIME]: a line as Unbound's log-local-actions writes it.
blocked_line() { printf '%s unbound[4242:0] info: %s. %s 127.0.0.1@41234 %s. A IN\n' \
    "${4:-Dec 07 12:04:31}" "$2" "${3:-always_nxdomain}" "$1" >> "$D/log/unbound.log"; }
assert_contains "blocked: off by default" '"LOG_BLOCKED":"0"' "$(ctl settings)"
assert_fails "blocked: LOG_BLOCKED=2 rejected" ctl settings-apply LOG_BLOCKED=2
blocked_line a.example a.example; blocked_line b.example b.example
bj="$(ctl blocked)"
assert_json "blocked json (off)" "$bj"
assert_contains "blocked: off" '"on":false' "$bj"
assert_contains "blocked: nothing while off" '"names":[]' "$bj"
assert_ok "blocked: turn on" ctl settings-apply LOG_BLOCKED=1
bj="$(ctl blocked)"
assert_contains "blocked: on" '"on":true' "$bj"
assert_contains "blocked: earlier lines not counted" '"total":0' "$bj"
blocked_line ads.example.com ads.example.com; blocked_line ads.example.com ads.example.com
blocked_line ads.example.com ads.example.com
blocked_line x.tracker.net tracker.net always_null "Dec 07 12:05:00"
bj="$(ctl blocked)"
assert_json "blocked json" "$bj"
assert_contains "blocked: newest first" '"names":[{"name":"x.tracker.net","zone":"tracker.net","count":1,"last":"Dec 07 12:05:00"}' "$bj"
assert_contains "blocked: counted" '"name":"ads.example.com","zone":"ads.example.com","count":3' "$bj"
assert_contains "blocked: total" '"total":4' "$bj"
blocked_line ok.ads.example.com ok.ads.example.com transparent
blocked_line localhost localhost static
bj="$(ctl blocked)"
assert_not_contains "blocked: transparent not a block" 'ok.ads.example.com' "$bj"
assert_not_contains "blocked: static not a block" '"localhost"' "$bj"
assert_contains "blocked: total unchanged" '"total":4' "$bj"
printf 'Dec 07 12:06:00 unbound[4242:0] info: half.example. always_nxdomain 127.0.0.1@1 half.ex' >> "$D/log/unbound.log"
assert_not_contains "blocked: cut line waits" 'half.' "$(ctl blocked)"
printf 'ample. A IN\n' >> "$D/log/unbound.log"
bj="$(ctl blocked)"
assert_contains "blocked: finished line counted once" '"name":"half.example","zone":"half.example","count":1' "$bj"
blocked_line 'we\\"ird\\032.example' weird.example
assert_json "blocked json with escapes" "$(ctl blocked)"
printf '[1796600000] unbound[4242:0] info: epoch.example. always_nxdomain 127.0.0.1@1 epoch.example. A IN\n' >> "$D/log/unbound.log"
assert_contains "blocked: epoch log time" '"name":"epoch.example"' "$(ctl blocked)"
cp "$D/log/unbound.log" "$D/log/unbound.log.1"; : > "$D/log/unbound.log"
blocked_line rot.example rot.example; blocked_line rot.example rot.example
assert_contains "blocked: after rotation" '"name":"rot.example","zone":"rot.example","count":2' "$(ctl blocked)"
n=1; while [ "$n" -le 510 ]; do blocked_line "cap$n.example" cap.example; n=$((n + 1)); done
bj="$(ctl blocked)"
assert_json "blocked json at the cap" "$bj"
assert_eq "blocked: at most 500 names" 500 "$(printf '%s' "$bj" | grep -o '"name"' | wc -l | tr -d ' ')"
assert_not_contains "blocked: oldest dropped" '"cap10.example"' "$bj"
assert_contains "blocked: first kept" '"cap11.example"' "$bj"
assert_contains "blocked: last kept" '"cap510.example"' "$bj"
bt="$(ls -ln "$D/log/blocked")"
case "$bt" in -rw-------\ *\ 0\ *) pass ;; *) fail "blocked: tally is root's, mode 600 ($bt)" ;; esac
blocked_line gone.example gone.example
assert_ok "blocked: clear" ctl blocked-clear
bj="$(ctl blocked)"
assert_contains "blocked: cleared total" '"total":0' "$bj"
assert_contains "blocked: cleared names" '"names":[]' "$bj"
since="$(printf '%s' "$bj" | sed 's/.*"since":\([0-9]*\).*/\1/')"
[ $(( $(date +%s) - since )) -le 5 ] && pass || fail "blocked: since is now ($since)"
blocked_line new.example new.example
assert_not_contains "blocked: pre-clear line not counted" 'gone.example' "$(ctl blocked)"
assert_contains "blocked: post-clear line counted" '"name":"new.example"' "$(ctl blocked)"
blocked_line late.example late.example
assert_ok "blocked: turn off" ctl settings-apply LOG_BLOCKED=0
assert_contains "blocked: switching off keeps the latest lookups" '"name":"late.example"' "$(ctl blocked)"
blocked_line after.example after.example
bj="$(ctl blocked)"
assert_contains "blocked: list kept when off" '"name":"new.example"' "$bj"
assert_not_contains "blocked: nothing counted when off" 'after.example' "$bj"
assert_contains "blocked: reported off" '"on":false' "$bj"
# The switch applies at once: options.conf for the next start, set_option for the running one.
assert_contains "blocked: on, Unbound down: saved only" '"applied":false' "$(ctl settings-apply LOG_BLOCKED=1)"
assert_contains "blocked: options.conf has the line" 'log-local-actions: yes' "$(cat "$D/options.conf")"
ctl settings-apply LOG_BLOCKED=0 >/dev/null
assert_not_contains "blocked: options.conf without it when off" 'log-local-actions' "$(cat "$D/options.conf")"
cache_up
_m="$(calls_mark)"; _ub="$(cat "$STUB_STATE/unbound.pid")"
assert_contains "blocked: on, applied at once" '"applied":true' "$(ctl settings-apply LOG_BLOCKED=1)"
_c="$(calls_after "$_m")"
assert_contains "blocked: set_option yes" 'unbound-control set_option log-local-actions: yes' "$_c"
assert_not_contains "blocked: no reload (on)" 'reload' "$_c"
assert_not_contains "blocked: no stop (on)" 'stop' "$_c"
assert_eq "blocked: same Unbound (on)" "$_ub" "$(cat "$STUB_STATE/unbound.pid")"
assert_contains "blocked: options.conf has the line (running)" 'log-local-actions: yes' "$(cat "$D/options.conf")"
_m="$(calls_mark)"
assert_contains "blocked: off, applied at once" '"applied":true' "$(ctl settings-apply LOG_BLOCKED=0)"
_c="$(calls_after "$_m")"
assert_contains "blocked: set_option no" 'unbound-control set_option log-local-actions: no' "$_c"
assert_not_contains "blocked: no reload (off)" 'reload' "$_c"
assert_not_contains "blocked: no stop (off)" 'stop' "$_c"
assert_eq "blocked: same Unbound (off)" "$_ub" "$(cat "$STUB_STATE/unbound.pid")"
assert_not_contains "blocked: options.conf without it (running)" 'log-local-actions' "$(cat "$D/options.conf")"
# Unbound still starting (alive, not answering yet): the switch waits for it, then reaches it.
echo 3 > "$STUB_STATE/start-delay"; kill "$(cat "$STUB_STATE/unbound.pid")"; sleep 1
_m="$(calls_mark)"
assert_contains "blocked: on while Unbound starts: applied" '"applied":true' "$(ctl settings-apply LOG_BLOCKED=1)"
_c="$(calls_after "$_m")"
assert_eq "blocked: on while Unbound starts: set_option sent once" 1 "$(printf '%s\n' "$_c" | grep -c 'set_option log-local-actions: yes')"
rm -f "$STUB_STATE/start-delay"
wait_for 10 jump_present || fail "blocked: Unbound back after the starting test"
_m="$(calls_mark)"
assert_contains "blocked: with another setting, applied" '"applied":true' "$(ctl settings-apply LOG_BLOCKED=1 PREFETCH=0)"
assert_contains "blocked: another setting reloads" 'reload' "$(calls_after "$_m")"
assert_contains "blocked: options.conf has the line (with reload)" 'log-local-actions: yes' "$(cat "$D/options.conf")"
ctl settings-apply LOG_BLOCKED=1 >/dev/null
blocked_line reset.example reset.example
ctl settings-reset >/dev/null
assert_contains "blocked: reset keeps the latest lookups" '"name":"reset.example"' "$(ctl blocked)"
assert_contains "blocked: reset turns it off" '"LOG_BLOCKED":"0"' "$(ctl settings)"
assert_not_contains "blocked: reset, no line" 'log-local-actions' "$(cat "$D/options.conf")"
# Blocked lines stay out of every view of Unbound's log.
for _lb in 1 0; do
    ctl settings-apply LOG_BLOCKED=$_lb >/dev/null
    : > "$D/log/unbound.log"
    blocked_line v1.example v1.example; echo 'error: x' >> "$D/log/unbound.log"
    blocked_line v2.example v2.example always_null
    blocked_line v3.example v3.example transparent
    blocked_line localhost localhost static
    blocked_line v4.example v4.example inform
    _o="$(ctl log unbound 200)"
    assert_contains "blocked: log view keeps errors (LOG_BLOCKED=$_lb)" 'error: x' "$_o"
    assert_not_contains "blocked: log view without blocked lines (LOG_BLOCKED=$_lb)" 'always_' "$_o"
    assert_not_contains "blocked: log view without transparent lines (LOG_BLOCKED=$_lb)" ' transparent ' "$_o"
    assert_not_contains "blocked: log view without static lines (LOG_BLOCKED=$_lb)" ' static ' "$_o"
    assert_contains "blocked: log view keeps inform lines (LOG_BLOCKED=$_lb)" ' inform ' "$_o"
    _o="$(ctl diag)"
    assert_contains "blocked: diag keeps errors (LOG_BLOCKED=$_lb)" 'error: x' "$_o"
    assert_not_contains "blocked: diag without blocked lines (LOG_BLOCKED=$_lb)" 'always_' "$_o"
    assert_not_contains "blocked: diag without transparent lines (LOG_BLOCKED=$_lb)" ' transparent ' "$_o"
done
ctl settings-reset >/dev/null 2>&1
# A refused setting shows Unbound's error, not the blocked line logged after it
# (the supervisor of the tests above is still running).
ctl settings-apply LOG_BLOCKED=1 >/dev/null
echo 'cache-max-ttl: 999' > "$STUB_STATE/fail-if"; touch "$STUB_STATE/log-after-error"
_o="$(ctl settings-apply CACHE_MAX_TTL=999 2>&1)"
assert_contains "blocked: refused setting shows the error" 'value out of range' "$_o"
assert_not_contains "blocked: refused setting without blocked line" 'always_nxdomain' "$_o"
rm -f "$STUB_STATE/fail-if" "$STUB_STATE/log-after-error"
ctl stop >/dev/null 2>&1
ctl settings-reset >/dev/null 2>&1; rm -f "$D/log/unbound.log" "$D/log/blocked" "$D/run/blocked.pos"
# The supervisor folds by itself.
ctl settings-apply LOG_BLOCKED=1 >/dev/null
: > "$D/log/unbound.log"
blocked_has() { grep -q "$1" "$D/log/blocked" 2>/dev/null; }
UNBOUND_POLL=1 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
blocked_line pass.example pass.example
wait_for 5 blocked_has pass.example && pass || fail "blocked: supervisor folds each pass"
ctl stop >/dev/null 2>&1
wait_for 10 daemon_gone
# Rotation keeps everything but the blocked lines, and counts them first.
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1" "$D/log/blocked" "$D/run/blocked.pos"
: > "$D/log/unbound.log"
UNBOUND_POLL=1 UNBOUND_MAINT=2 sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
wait_for 10 jump_present
# The marker lines first: a rotation can then never come between them and the filler.
blocked_line big.example big.example; echo 'error: keep me' >> "$D/log/unbound.log"
_n=0; while [ "$_n" -lt 9000 ]; do echo "Dec 07 12:00:00 unbound[4242:0] info: ordinary filler line number $_n padding padding"; _n=$((_n + 1)); done >> "$D/log/unbound.log"
wait_for 10 test -f "$D/log/unbound.log.1" && pass || fail "blocked: log rotated"
assert_contains "blocked: rotated copy keeps other lines" 'keep me' "$(cat "$D/log/unbound.log.1")"
assert_not_contains "blocked: rotated copy without blocked lines" 'always_nxdomain' "$(cat "$D/log/unbound.log.1")"
assert_contains "blocked: counted before rotating" 'big.example' "$(ctl blocked)"
ctl stop >/dev/null 2>&1
wait_for 10 daemon_gone
# Blocked lookups Unbound logs while the log is rotated (after the first
# count, before the log is emptied) are counted, each once: none goes with
# the lines left out of the copy, and none is counted twice.
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1" "$D/run/blocked.pos" "$D/run/unwanted.pos"
{ _n=0; while [ "$_n" -lt 9000 ]; do echo "Dec 07 12:00:00 unbound[4242:0] info: ordinary filler line number $_n padding padding"; _n=$((_n + 1)); done; } > "$D/log/unbound.log"
(
    . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/blocked.sh"; . "$MOD/lib/cachesave.sh"
    eval "$(sed -n '/^_unwanted_scan_locked() {/,/^}/p' "$MOD/lib/cachesave.sh" | sed 's/^_unwanted_scan_locked()/_real_scan()/')"
    eval "$(sed -n '/^_blocked_fold() {/,/^}/p' "$MOD/lib/blocked.sh" | sed 's/^_blocked_fold()/_real_fold()/')"
    # One before the copy, one after the last scan, one after the last count.
    _sc=0; _fc=0
    _unwanted_scan_locked() {
        _real_scan; _r=$?
        _sc=$((_sc + 1))
        case "$_sc" in 1) blocked_line early.example early.example ;; 2) blocked_line mid.example mid.example ;; esac
        return "$_r"
    }
    _blocked_fold() {
        _real_fold
        _fc=$((_fc + 1))
        [ "$_fc" = 2 ] && blocked_line late.example late.example
        return 0
    }
    rotate_logs
)
bj="$(ctl blocked)"
for _x in early mid late; do
    assert_contains "blocked: logged during rotation: $_x counted once" "\"name\":\"$_x.example\",\"zone\":\"$_x.example\",\"count\":1" "$bj"
done
assert_not_contains "blocked: logged during rotation: not in the copy" 'always_nxdomain' "$(cat "$D/log/unbound.log.1")"
rm -f "$D/log/unbound.log" "$D/log/unbound.log.1"
# The main page's Blocked tile: the total from the status, and whether
# recording is on (the tile asks for it when off).
ctl settings-apply LOG_BLOCKED=0 >/dev/null
st="$(ctl status)"
assert_json "status with recording off: JSON" "$st"
assert_contains "status: recording off" '"blocked_recording":false' "$st"
ctl settings-apply LOG_BLOCKED=1 >/dev/null; ctl blocked-clear >/dev/null
blocked_line tile.example tile.example; blocked_line tile2.example tile2.example; blocked_line tile.example tile.example
ctl blocked >/dev/null      # a fold, as the supervisor does every pass
st="$(ctl status)"
assert_json "status with recording on: JSON" "$st"
assert_contains "status: recording on" '"blocked_recording":true' "$st"
assert_contains "status: lookups blocked" '"blocked_lookups":3,' "$st"
assert_contains "status: since when" "\"blocked_since\":$(head -n 1 "$D/log/blocked" | cut -f 2)," "$st"
rm -f "$D/log/blocked"
assert_contains "status: no record yet" '"blocked_lookups":0,' "$(ctl status)"
ctl settings-reset >/dev/null 2>&1; rm -f "$D/log/unbound.log" "$D/log/unbound.log.1"

done_testing
