#!/bin/sh
# ctl.sh against the stubs (ctl_lib.sh): certificates turned off in Android's settings.
. "${TESTS_DIR:-$(dirname "$0")}/ctl_lib.sh"
ctl_fixture

# --- trust store: certificates turned off in Android's settings are left out ------------
# The system store ($SYSTEM_STORE here) has one file per certificate; "removed" copies
# (DER, one folder per Android user) mark the ones turned off.
if ! command -v openssl >/dev/null 2>&1; then
    echo "note: no openssl; the trust store checks are skipped"
else
SYSTEM_STORE="$TMP/cacerts"; USER_CERTS="$TMP/misc"; TMISC=""
mkdir -p "$SYSTEM_STORE" "$USER_CERTS/0/cacerts-removed" "$USER_CERTS/0/cacerts-added" "$USER_CERTS/10/cacerts-removed"
tctl() { UNBOUND_CA_BUNDLE='' UNBOUND_CA_STORES="$TMP/nostore $SYSTEM_STORE" UNBOUND_MISC_USER="${TMISC:-$USER_CERTS}" sh "$MOD/ctl.sh" "$@"; }
mkcert() { openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout /dev/null -subj "/CN=$1" -days 30 -out "$2" 2>/dev/null; }
chash() { openssl x509 -noout -subject_hash_old -in "$1"; }
store() { { openssl x509 -in "$1"; openssl x509 -noout -text -in "$1"; } > "$SYSTEM_STORE/$(chash "$1").$2"; }
der() { openssl x509 -outform DER -in "$1"; }
in_bundle() {    # FILE CERT: the certificate's body is in FILE
    _body="$(openssl x509 -in "$2" | grep -v -- '-----' | tr -d '\n')"
    case "$(tr -d '\n' < "$1")" in *"$_body"*) return 0 ;; esac
    return 1
}
turn_off() { der "$1" > "$USER_CERTS/0/cacerts-removed/$(chash "$1").0"; }    # a certificate turned off for user 0
reloads() { grep -c '^unbound-control reload_keep_cache' "$STUB_STATE/calls.log"; }
unmatched() { tail -n +"$((log_mark + 1))" "$DATA/log/module.log" | grep -c 'was not found in the system store'; }
CERTS="$TMP/trust"; mkdir -p "$CERTS"
for n in Alpha Beta Gamma Elsewhere Foxtrot Golf Juliett Kilo Lima Mike November; do mkcert "$n" "$CERTS/$n.pem"; done
mkcert Alpha "$CERTS/Alpha2.pem"
ALPHA="$CERTS/Alpha.pem"; ALPHA2="$CERTS/Alpha2.pem"; BETA="$CERTS/Beta.pem"; GAMMA="$CERTS/Gamma.pem"; ELSEWHERE="$CERTS/Elsewhere.pem"
FOXTROT="$CERTS/Foxtrot.pem"; GOLF="$CERTS/Golf.pem"; JULIETT="$CERTS/Juliett.pem"; KILO="$CERTS/Kilo.pem"; LIMA="$CERTS/Lima.pem"
MIKE="$CERTS/Mike.pem"; NOVEMBER="$CERTS/November.pem"
store "$ALPHA" 0; store "$ALPHA2" 1; store "$BETA" 0; store "$GAMMA" 0
rm -f "$DATA/run/ca.pem" "$DATA/run/ca.stamp" "$DATA/run/ca.info" "$DATA/run/ca.unmatched"
log_mark="$(wc -l < "$DATA/log/module.log")"
tctl update-lists --force >/dev/null 2>&1
all_there=1; for c in "$ALPHA" "$ALPHA2" "$BETA" "$GAMMA"; do in_bundle "$DATA/run/ca.pem" "$c" || all_there=0; done
[ "$all_there" = 1 ] && pass || fail "trust: every store certificate (the .1 file too)"

der "$ALPHA2" > "$USER_CERTS/0/cacerts-removed/$(chash "$ALPHA").0"
openssl x509 -in "$BETA" > "$USER_CERTS/10/cacerts-removed/$(chash "$BETA").0"
der "$GAMMA" > "$USER_CERTS/0/cacerts-added/$(chash "$GAMMA").0"
der "$ELSEWHERE" > "$USER_CERTS/0/cacerts-removed/$(chash "$ELSEWHERE").0"
tctl update-lists --force >/dev/null 2>&1
in_bundle "$DATA/run/ca.pem" "$ALPHA" && pass || fail "trust: removals: A stays"
in_bundle "$DATA/run/ca.pem" "$ALPHA2" && fail "trust: removals: A2 (DER, user 0) is left out" || pass
in_bundle "$DATA/run/ca.pem" "$BETA" && fail "trust: removals: B (PEM, user 10) is left out" || pass
in_bundle "$DATA/run/ca.pem" "$GAMMA" && pass || fail "trust: removals: C (an added copy is no removal) stays"
assert_eq "trust: removals: the unmatched one logged" 1 "$(unmatched)"
assert_contains "trust: removals: diag" "trust store: 2 certificates, 2 turned off in Android settings left out" "$(tctl diag)"
# Once: a new fingerprint (the file touched) logs nothing again.
touch -t 202001010000 "$USER_CERTS/0/cacerts-removed/$(chash "$ELSEWHERE").0"
tctl update-lists --force >/dev/null 2>&1
assert_eq "trust: unmatched logged once" 1 "$(unmatched)"

# A bundle written by an older release's supervisor (every certificate, the
# turned-off ones too) is not the file the stamp describes: rebuilt.
cat "$SYSTEM_STORE"/*.[0-9] > "$DATA/run/ca.pem"
in_bundle "$DATA/run/ca.pem" "$BETA" && pass || fail "trust: old-style bundle: B is back in (test setup)"
tctl update-lists --force >/dev/null 2>&1
in_bundle "$DATA/run/ca.pem" "$ALPHA2" && fail "trust: old-style bundle: A2 left out again" || pass
in_bundle "$DATA/run/ca.pem" "$BETA" && fail "trust: old-style bundle: B left out again" || pass
in_bundle "$DATA/run/ca.pem" "$GAMMA" && pass || fail "trust: old-style bundle: C stays"
assert_eq "trust: the stamp holds the fingerprint and the bundle's checksum" 2 "$(wc -l < "$DATA/run/ca.stamp")"
# An old one-line stamp counts as different: one rebuild, a two-line stamp.
head -n 1 "$DATA/run/ca.stamp" > "$DATA/run/ca.stamp.old"; mv -f "$DATA/run/ca.stamp.old" "$DATA/run/ca.stamp"
_ino="$(ls -i "$DATA/run/ca.pem")"
tctl update-lists --force >/dev/null 2>&1
[ "$(ls -i "$DATA/run/ca.pem")" != "$_ino" ] && pass || fail "trust: a one-line stamp: rebuilt"
assert_eq "trust: a one-line stamp: a two-line stamp after" 2 "$(wc -l < "$DATA/run/ca.stamp")"
_ino="$(ls -i "$DATA/run/ca.pem")"
tctl update-lists --force >/dev/null 2>&1
[ "$(ls -i "$DATA/run/ca.pem")" = "$_ino" ] && pass || fail "trust: nothing changed: not rebuilt"

# Inputs that cannot be read never fail the bundle.
TMISC="$TMP/nomisc"
tctl update-lists --force >/dev/null 2>&1
all_there=1; for c in "$ALPHA" "$ALPHA2" "$BETA" "$GAMMA"; do in_bundle "$DATA/run/ca.pem" "$c" || all_there=0; done
[ "$all_there" = 1 ] && pass || fail "trust: unreadable inputs: no removal folder, all four in"
TMISC=""
head -c 200 /dev/urandom > "$USER_CERTS/0/cacerts-removed/$(chash "$ALPHA").5"
tctl update-lists --force >/dev/null 2>&1
in_bundle "$DATA/run/ca.pem" "$ALPHA" && in_bundle "$DATA/run/ca.pem" "$GAMMA" && pass || fail "trust: unreadable inputs: a removed file of random bytes"
printf -- '-----BEGIN CERTIFICATE-----\n!!notbase64!!\n-----END CERTIFICATE-----\n' > "$SYSTEM_STORE/$(chash "$ELSEWHERE").0"
tctl update-lists --force >/dev/null 2>&1
grep -q 'notbase64' "$DATA/run/ca.pem" && pass || fail "trust: unreadable inputs: a store file that cannot be decoded is kept"
rm -f "$USER_CERTS/0/cacerts-removed/$(chash "$ALPHA").5" "$SYSTEM_STORE/$(chash "$ELSEWHERE").0" "$USER_CERTS/0/cacerts-removed/$(chash "$ELSEWHERE").0"

# A build that fails to write the whole bundle keeps the old bundle and
# stamp (a full /data must not leave a short one in place).
cp "$DATA/run/ca.pem" "$TMP/ca.before"; cp "$DATA/run/ca.stamp" "$TMP/stamp.before"
store "$FOXTROT" 9; mv "$SYSTEM_STORE/$(chash "$FOXTROT").9" "$SYSTEM_STORE/00000000.9"
_out="$( UNBOUND_CA_BUNDLE='' UNBOUND_CA_STORES="$SYSTEM_STORE" UNBOUND_MISC_USER="$USER_CERTS"
    . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/trust.sh"
    cat() { case "$1" in *00000000.9) return 1 ;; esac; command cat "$@"; }
    ca_bundle )"
assert_eq "trust: a failed build: the old bundle is printed" "$DATA/run/ca.pem" "$_out"
cmp -s "$TMP/ca.before" "$DATA/run/ca.pem" && pass || fail "trust: a failed build: the old bundle kept"
cmp -s "$TMP/stamp.before" "$DATA/run/ca.stamp" && pass || fail "trust: a failed build: the stamp kept"
assert_eq "trust: a failed build: no work folder left" "" "$(ls -d "$DATA"/run/ca.work.* 2>/dev/null)"
rm -f "$SYSTEM_STORE/00000000.9"
# A turned-off certificate's copy that is cut short (a full /data, with room
# again a moment later) matches nothing in the store: no bundle then, or that
# certificate would be trusted again until something else changes.
touch -t 202002020000 "$USER_CERTS/0/cacerts-removed/$(chash "$ALPHA").0"
_out="$( UNBOUND_CA_BUNDLE='' UNBOUND_CA_STORES="$SYSTEM_STORE" UNBOUND_MISC_USER="$USER_CERTS"
    . "$MOD/lib/common.sh"; . "$MOD/lib/settings.sh"; . "$MOD/lib/daemon.sh"; . "$MOD/lib/trust.sh"
    eval "$(sed -n '/^_ca_der() {/,/^}/p' "$MOD/lib/trust.sh" | sed 's/^_ca_der()/_real_der()/')"
    _ca_der() { if [ -e "$TMP/was-cut" ]; then _real_der "$1"; else true > "$TMP/was-cut"; _real_der "$1" | head -c 100; fi; }
    ca_bundle )"
[ -e "$TMP/was-cut" ] && pass || fail "trust: a copy cut short: the test cut one"
assert_eq "trust: a copy cut short: the old bundle is printed" "$DATA/run/ca.pem" "$_out"
in_bundle "$DATA/run/ca.pem" "$ALPHA2" && fail "trust: a copy cut short: A2 stays left out" || pass
cmp -s "$TMP/stamp.before" "$DATA/run/ca.stamp" && pass || fail "trust: a copy cut short: the stamp kept, so it is built again"
tctl update-lists --force >/dev/null 2>&1
cmp -s "$TMP/stamp.before" "$DATA/run/ca.stamp" && fail "trust: a copy cut short: built the next time" || pass
in_bundle "$DATA/run/ca.pem" "$ALPHA2" && fail "trust: a copy cut short: A2 left out of that too" || pass
# One build at a time (the trust lock): a build waits for another's end,
# and clears the work folders a killed one left.
mkdir -p "$DATA/run/ca.work.99999"
lock_holder trust
cp "$DATA/run/ca.stamp" "$TMP/stamp.before"
touch -t 202002030000 "$USER_CERTS/0/cacerts-removed/$(chash "$ALPHA").0"
tctl update-lists --force >/dev/null 2>&1 & update_pid=$!
sleep 3
cmp -s "$TMP/stamp.before" "$DATA/run/ca.stamp" && pass || fail "trust: lock: nothing built while the holder has the lock"
release_holder trust
wait "$update_pid"
cmp -s "$TMP/stamp.before" "$DATA/run/ca.stamp" && fail "trust: lock: built after the release" || pass
assert_eq "trust: lock: the stale work folder removed" "" "$(ls -d "$DATA"/run/ca.work.* 2>/dev/null)"

# The supervisor picks up a change within a pass; with DNS-over-TLS it
# restarts Unbound (a reload does not make it read the bundle again).
store "$FOXTROT" 0; store "$GOLF" 0; store "$JULIETT" 0; store "$KILO" 0; store "$LIMA" 0; store "$MIKE" 0; store "$NOVEMBER" 0
ctl_stop_trust() { tctl stop >/dev/null 2>&1; }
tdaemon() {
    log_mark="$(wc -l < "$DATA/log/module.log")"
    UNBOUND_CA_BUNDLE='' UNBOUND_CA_STORES="${TSTORES:-$TMP/nostore $SYSTEM_STORE}" UNBOUND_MISC_USER="$USER_CERTS" UNBOUND_POLL=1 UNBOUND_MAINT=2 UNBOUND_CACHE_SAVE=1 \
        sh "$MOD/ctl.sh" daemon >/dev/null 2>&1 &
    { wait_for 10 new_log_has "unbound: running" && wait_for 10 jump_present; } || fail "trust: the supervisor is up"
}
lacks() { ! in_bundle "$DATA/ca.pem" "$1"; }
tctl settings-apply RESOLVER=quad9 >/dev/null
tdaemon
assert_eq "trust: the start's bundle is the copy" "$(cksum < "$DATA/ca.pem")" "$(cat "$DATA/run/ca.started" 2>/dev/null)"
echo 7 > "$STUB_STATE/ub.cached"
in_bundle "$DATA/ca.pem" "$FOXTROT" && pass || fail "trust: DoT: the chroot copy holds F at first"
r0="$(reloads)"; starts() { grep -c 'unbound: running' "$DATA/log/module.log"; }; s0="$(starts)"
# The restart's lines only: the first start (tdaemon) logged its own load.
log_mark="$(wc -l < "$DATA/log/module.log")"
turn_off "$FOXTROT"
wait_for 10 lacks "$FOXTROT" && pass || fail "trust: DoT: the chroot copy lacks F within 10 s"
wait_for 20 eval '[ "$(starts)" = "$((s0 + 1))" ]' && pass || fail "trust: DoT: Unbound started again"
wait_for 10 jump_present || fail "trust: DoT: the redirect back"
assert_eq "trust: DoT: no reload for it" "$r0" "$(reloads)"
assert_eq "trust: DoT: the saved cache loaded back" 7 "$(cat "$STUB_STATE/ub.cached")"
new_log_has "cache: 7 answers kept" && pass || fail "trust: DoT: the load logged"
new_log_has "trust: restarting Unbound so DNS-over-TLS uses the new bundle" && pass || fail "trust: DoT: logged"
sleep 6; passes 1
assert_eq "trust: DoT: one restart only" "$((s0 + 1))" "$(starts)"

# A list update rebuilds run/ca.pem first (its own download already trusts
# without G); the supervisor then finds the chroot copy behind and restarts
# once.
s1="$(starts)"
turn_off "$GOLF"
rm -f "$STUB_STATE/curl.cacert"
tctl update-lists --force >/dev/null 2>&1
[ -s "$STUB_STATE/curl.cacert" ] && ! in_bundle "$STUB_STATE/curl.cacert" "$GOLF" && pass \
    || fail "trust: a list update: its download's bundle lacks G"
wait_for 10 lacks "$GOLF" && pass || fail "trust: after a list update: the chroot copy lacks G within 10 s"
sleep 8; passes 1
assert_eq "trust: after a list update: one restart (the update's own reload is no start)" "$((s1 + 1))" "$(starts)"
wait_for 10 jump_present

# While a list update holds its lock, nothing is installed or restarted.
lock_holder update
s2="$(starts)"
turn_off "$JULIETT"
sleep 5; passes 1
assert_eq "trust: list update running: no restart" "$s2" "$(starts)"
in_bundle "$DATA/ca.pem" "$JULIETT" && pass || fail "trust: list update running: the chroot copy unchanged"
release_holder update
wait_for 10 lacks "$JULIETT" && pass || fail "trust: after the list update: the chroot copy lacks J within 10 s"
wait_for 20 eval '[ "$(starts)" = "$((s2 + 1))" ]' && pass || fail "trust: after the list update: one restart"
wait_for 10 jump_present

# A settings change under way (the apply lock) holds the restart off too:
# its stop would save the cache from before the change, and the start load
# it back.
lock_holder apply
s6="$(starts)"
turn_off "$MIKE"
sleep 5; passes 1
assert_eq "trust: settings change running: no restart" "$s6" "$(starts)"
in_bundle "$DATA/ca.pem" "$MIKE" && pass || fail "trust: settings change running: the chroot copy unchanged"
release_holder apply
wait_for 10 lacks "$MIKE" && pass || fail "trust: after the settings change: the chroot copy lacks M within 10 s"
wait_for 20 eval '[ "$(starts)" = "$((s6 + 1))" ]' && pass || fail "trust: after the settings change: one restart"
wait_for 10 jump_present
sleep 3; passes 1
assert_eq "trust: after the settings change: still one restart" "$((s6 + 1))" "$(starts)"
[ ! -e "$DATA/run/apply.lock" ] && [ ! -e "$DATA/run/update.lock" ] && pass || fail "trust: both locks released"

# A copy that cannot be installed: no "updated" line, no restart; the next
# pass tries again.
mkdir "$DATA/ca.pem.tmp"    # the copy lands inside it; the rename fails (POSIX mv never puts a folder over a file)
log_mark="$(wc -l < "$DATA/log/module.log")"; s7="$(starts)"
turn_off "$NOVEMBER"
sleep 5; passes 1
new_log_has "trust: certificate bundle updated" && fail "trust: install failed: no 'updated' line" || pass
assert_eq "trust: install failed: no restart" "$s7" "$(starts)"
in_bundle "$DATA/ca.pem" "$NOVEMBER" && pass || fail "trust: install failed: the chroot copy unchanged"
[ ! -e "$DATA/run/update.lock" ] && [ ! -e "$DATA/run/apply.lock" ] && pass || fail "trust: install failed: both locks released"
rm -rf "$DATA/ca.pem.tmp"
wait_for 10 lacks "$NOVEMBER" && pass || fail "trust: install works again: the chroot copy lacks N within 10 s"
wait_for 20 eval '[ "$(starts)" = "$((s7 + 1))" ]' && pass || fail "trust: install works again: one restart"
wait_for 10 jump_present

tctl settings-apply RESOLVER=recursive >/dev/null
sleep 3
r3="$(reloads)"; s3="$(starts)"
turn_off "$KILO"
wait_for 10 lacks "$KILO" && pass || fail "trust: recursive: the chroot copy lacks K within 10 s"
sleep 4; passes 1
assert_eq "trust: recursive: no reload" "$r3" "$(reloads)"
assert_eq "trust: recursive: no restart" "$s3" "$(starts)"

# The copy installed under the recursive resolver (no restart then) is not
# what a DNS-over-TLS Unbound has read: switching to it by a reload (which
# keeps the old TLS context) is followed by one restart.
log_mark="$(wc -l < "$DATA/log/module.log")"; s5="$(starts)"
tctl settings-apply RESOLVER=quad9 >/dev/null
wait_for 20 eval '[ "$(starts)" = "$((s5 + 1))" ]' && pass || fail "trust: switched to DoT with a stale copy: Unbound restarted"
assert_eq "trust: switched to DoT: one restart line" 1 "$(new_log_count 'trust: restarting')"
new_log_has "trust: certificate bundle updated" && fail "trust: switched to DoT: no new 'updated' line" || pass
wait_for 10 jump_present
assert_eq "trust: the new start's bundle is the copy" "$(cksum < "$DATA/ca.pem")" "$(cat "$DATA/run/ca.started" 2>/dev/null)"
sleep 4; passes 1
assert_eq "trust: switched to DoT: still one restart" "$((s5 + 1))" "$(starts)"

# An Unbound that started with no copy at all (Android's store not found
# yet), under the recursive resolver: once the store is there and the copy
# installed, a switch to DNS-over-TLS by a reload is followed by one restart.
LATER="$TMP/later-store"
nocopy_daemon() {    # RESOLVER: a supervisor started with no store and no copy
    ctl_stop_trust; wait_for 10 daemon_gone
    tctl settings-apply "RESOLVER=$1" >/dev/null
    rm -rf "$LATER"; mkdir -p "$LATER"
    rm -f "$DATA/ca.pem" "$DATA/run/ca.pem" "$DATA/run/ca.stamp" "$DATA/run/ca.started"
    TSTORES="$LATER" tdaemon
}
nocopy_daemon recursive
[ ! -e "$DATA/run/ca.started" ] && [ ! -e "$DATA/ca.pem" ] && pass || fail "trust: no store: the start read no bundle"
cp "$SYSTEM_STORE"/* "$LATER/"
wait_for 10 test -s "$DATA/ca.pem" && pass || fail "trust: no store: the copy installed once the store is there"
wait_for 10 jump_present
log_mark="$(wc -l < "$DATA/log/module.log")"; s9="$(starts)"
tctl settings-apply RESOLVER=quad9 >/dev/null
wait_for 20 eval '[ "$(starts)" = "$((s9 + 1))" ]' && pass || fail "trust: started without a copy, switched to DoT: Unbound restarted"
wait_for 10 jump_present
assert_eq "trust: started without a copy: now started with it" "$(cksum < "$DATA/ca.pem")" "$(cat "$DATA/run/ca.started" 2>/dev/null)"

# The same with DNS-over-TLS from the start: options.conf, written while
# there was no copy, has no tls-cert-bundle line; the restart for the copy
# writes it first, or DNS-over-TLS could not check any certificate.
nocopy_daemon quad9
assert_not_contains "trust: no copy: options.conf without the bundle (test setup)" "tls-cert-bundle" "$(cat "$DATA/options.conf")"
s10="$(starts)"
cp "$SYSTEM_STORE"/* "$LATER/"
wait_for 20 eval '[ "$(starts)" = "$((s10 + 1))" ]' && pass || fail "trust: copy installed: Unbound restarted"
assert_contains "trust: copy installed: options.conf names the bundle" "tls-cert-bundle: \"$DATA/ca.pem\"" "$(cat "$DATA/options.conf")"
wait_for 10 jump_present
ctl_stop_trust; wait_for 10 daemon_gone
tdaemon

# Unbound down: the copy is installed, no reload.
cp "$DATA/custom.conf" "$TMP/custom.keep"; echo "BROKEN" >> "$DATA/custom.conf"
log_mark="$(wc -l < "$DATA/log/module.log")"
kill "$(cat "$STUB_STATE/unbound.pid")" 2>/dev/null
wait_for 15 new_log_has "unbound: failed to start" || fail "trust: Unbound down: a failed start"
r4="$(reloads)"
turn_off "$LIMA"
wait_for 10 lacks "$LIMA" && pass || fail "trust: Unbound down: the chroot copy lacks L within 10 s"
assert_eq "trust: Unbound down: no reload" "$r4" "$(reloads)"
new_log_has "trust: restarting" && fail "trust: Unbound down: no restart" || pass
ctl_stop_trust; cp "$TMP/custom.keep" "$DATA/custom.conf"
wait_for 10 daemon_gone
tctl settings-apply RESOLVER=recursive >/dev/null
fi

done_testing
