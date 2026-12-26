#!/bin/sh
# customize.sh / uninstall.sh as the root manager runs them.
. "${TESTS_DIR:-$(dirname "$0")}/lib.sh"

export UNBOUND_DATA="$TMP/data" UNBOUND_NO_BUSYBOX_REEXEC=1 UNBOUND_INSTALL_TIMEOUT=2
export STUB_STATE="$TMP/state" PATH="$TESTS_DIR/stubs:$PATH"
mkdir -p "$STUB_STATE"

# Minimal stand-ins for the installer's helper functions.
ui_print() { echo "$1" >> "$TMP/ui.log"; }
abort() { echo "ABORT: $1" >> "$TMP/ui.log"; exit 1; }
set_perm() { chmod "$4" "$1"; }
set_perm_recursive() { find "$1" -type d -exec chmod "$4" {} +; find "$1" -type f -exec chmod "$5" {} +; }

stage() {
    MODPATH="$TMP/modpath"
    rm -rf "$MODPATH"; cp -R "$REPO_DIR/module" "$MODPATH"
    for abi in arm64-v8a armeabi-v7a x86_64; do
        mkdir -p "$MODPATH/bin/$abi"
        for b in unbound unbound-control unbound-anchor curl dropexec approute localnet; do
            printf '#!/bin/sh\necho %s-%s\n' "$abi" "$b" > "$MODPATH/bin/$abi/$b"
            # Some managers' unzip drops the execute bit (seen with FinaSU).
            chmod 0644 "$MODPATH/bin/$abi/$b"
        done
    done
}

stage
ARCH=arm64 API=34
( . "$MODPATH/customize.sh" ) && pass || fail "customize.sh arm64"
assert_eq "arm64 binary selected" "arm64-v8a-unbound" "$("$MODPATH/bin/unbound")"
[ -d "$MODPATH/bin/x86_64" ] && fail "other ABIs removed" || pass
[ -x "$MODPATH/ctl.sh" ] && pass || fail "ctl.sh executable"
[ -f "$UNBOUND_DATA/unbound.conf" ] && pass || fail "data dir prepared"

stage
ARCH=x64 API=30
( . "$MODPATH/customize.sh" ) && pass || fail "customize.sh x64"
assert_eq "x86_64 binary selected" "x86_64-curl" "$("$MODPATH/bin/curl")"

stage
ARCH=arm64 API=25
: > "$TMP/ui.log"
( . "$MODPATH/customize.sh" ) && fail "API 25 must abort" || pass
assert_contains "API abort message" "API 26" "$(cat "$TMP/ui.log")"

stage
ARCH=riscv64 API=34
( . "$MODPATH/customize.sh" ) && fail "unknown arch must abort" || pass

# --- resolver choice with the volume keys -----------------------------------------
resolver_now() { sed -n 's/^RESOLVER=//p' "$UNBOUND_DATA/settings.conf" 2>/dev/null; }

# Fresh install, Vol+ twice then Vol-: Recursive -> Cloudflare -> Quad9, chosen.
rm -rf "$UNBOUND_DATA"
stage; ARCH=arm64 API=34; : > "$TMP/ui.log"
printf 'up\nrelease\nup\ndown\n' > "$STUB_STATE/events"
( . "$MODPATH/customize.sh" ) && pass || fail "customize with key presses"
assert_eq "vol keys chose quad9" "quad9" "$(resolver_now)"
assert_contains "choice confirmed" "Resolver: Quad9" "$(cat "$TMP/ui.log")"

# Update, no key pressed: the current choice is kept, not reset to recursive.
stage; : > "$TMP/ui.log"; : > "$STUB_STATE/events"
UNBOUND_MODDIR="$MODPATH" sh "$MODPATH/ctl.sh" settings-apply RESOLVER=controld >/dev/null
( . "$MODPATH/customize.sh" ) && pass || fail "customize timing out"
assert_eq "update keeps controld" "controld" "$(resolver_now)"
assert_contains "timeout message" "Keeping ControlD" "$(cat "$TMP/ui.log")"

# Fresh install, no key pressed: recursive.
rm -rf "$UNBOUND_DATA"
stage; : > "$TMP/ui.log"; : > "$STUB_STATE/events"
( . "$MODPATH/customize.sh" ) && pass || fail "customize fresh timeout"
assert_eq "fresh install defaults to recursive" "" "$(resolver_now)"
assert_contains "recursive kept" "Keeping Recursive" "$(cat "$TMP/ui.log")"

# Vol+ moved to an option but nothing chosen: still the default.
stage; : > "$TMP/ui.log"; printf 'up\n' > "$STUB_STATE/events"
( . "$MODPATH/customize.sh" ) && pass || fail "customize browse then timeout"
assert_eq "browsing alone does not choose" "" "$(resolver_now)"

# No getevent (e.g. a manager without input access): no question asked.
stage; : > "$TMP/ui.log"
( PATH=/usr/bin:/bin; . "$MODPATH/customize.sh" ) && pass || fail "customize without getevent"
assert_not_contains "no prompt without getevent" "Vol+" "$(cat "$TMP/ui.log")"

# --- hot install (KernelSU, KernelSU-Next, FinaSU): no reboot -----------------------
# hot_vars: the two variables customize.sh leaves for the installer.
hot_vars() {
    ( . "$MODPATH/customize.sh" >/dev/null
      printf '%s|%s' "${MODULE_HOT_INSTALL_REQUEST:-}" "${MODULE_HOT_RUN_SCRIPT:-}" )
}
stage; ARCH=arm64 API=34; : > "$TMP/ui.log"; : > "$STUB_STATE/events"
assert_eq "hot install asked for" "true|hotinstall.sh" \
    "$(BOOTMODE=true KSU_HAS_HOT_INSTALL=true hot_vars)"
assert_contains "hot install: no reboot text" "Unbound starts now: no reboot needed." "$(cat "$TMP/ui.log")"
assert_contains "hot install: reboot if asked" "(If KernelSU asks for a reboot, reboot.)" "$(cat "$TMP/ui.log")"
assert_not_contains "hot install: no after-reboot text" "After reboot" "$(cat "$TMP/ui.log")"
[ -x "$MODPATH/hotinstall.sh" ] && pass || fail "hotinstall.sh executable"

# Magisk, APatch or an older KernelSU: no hot install, reboot as before.
stage; : > "$TMP/ui.log"
assert_eq "no hot install without KSU_HAS_HOT_INSTALL" "|" "$(BOOTMODE=true hot_vars)"
assert_contains "reboot text without hot install" "After reboot" "$(cat "$TMP/ui.log")"
assert_not_contains "no no-reboot text without hot install" "no reboot needed" "$(cat "$TMP/ui.log")"

# Installed from recovery: nothing is running to take over.
stage; : > "$TMP/ui.log"
assert_eq "no hot install from recovery" "|" "$(BOOTMODE=false KSU_HAS_HOT_INSTALL=true hot_vars)"
assert_contains "reboot text from recovery" "After reboot" "$(cat "$TMP/ui.log")"

# A zip missing one binary for the device's ABI is refused.
stage
rm "$MODPATH/bin/arm64-v8a/curl"
ARCH=arm64 API=34
: > "$TMP/ui.log"
( . "$MODPATH/customize.sh" ) && fail "missing binary must abort" || pass
assert_contains "missing binary named" "no curl binary for arm64-v8a" "$(cat "$TMP/ui.log")"

# uninstall.sh removes the data directory. var/ (Unbound's user) and
# run/anchor (the download user) are emptied with those users' rights
# (dropexec clear) before root removes the rest, so a link left in them is
# removed, never followed.
stage
export STUB_STATE="$TMP/state"; mkdir -p "$STUB_STATE"; : > "$STUB_STATE/calls.log"
cp "$TESTS_DIR/stubs/bin/dropexec" "$MODPATH/bin/dropexec"; chmod 0755 "$MODPATH/bin/dropexec"
mkdir -p "$TMP/victim" "$UNBOUND_DATA/var/sub" "$UNBOUND_DATA/run/anchor"
echo keep > "$TMP/victim/file"
echo key > "$UNBOUND_DATA/var/root.key"
ln -s "$TMP/victim" "$UNBOUND_DATA/var/sub/link"; ln -s "$TMP/victim" "$UNBOUND_DATA/run/anchor/link"
echo "PRIVATE_DNS_SAVED=off" > "$UNBOUND_DATA/settings.conf"
sed -i "s|^DATA=.*|DATA=$UNBOUND_DATA|" "$MODPATH/uninstall.sh"
UNBOUND_MODDIR="$MODPATH" sh "$MODPATH/uninstall.sh"
[ -d "$UNBOUND_DATA" ] && fail "uninstall removes data dir" || pass
assert_eq "links in var/ and run/anchor not followed" "keep" "$(cat "$TMP/victim/file")"
assert_contains "var/ emptied as the Unbound user" "dropexec clear 3003 3003 $UNBOUND_DATA/var" "$(cat "$STUB_STATE/calls.log")"
assert_contains "run/anchor emptied as the download user" "dropexec clear 9999 9999 $UNBOUND_DATA/run/anchor" "$(cat "$STUB_STATE/calls.log")"

# Android's flag for sign-in pages (login.sh) goes back to Google's value, if
# ours is still there, once Android has started. On its own: the data
# directory, which knew, is gone by then.
flag=captive_portal_login/captive_portal_custom_tabs
gone_after() { _i=0; while grep -q "^$flag=" "$STUB_STATE/device_config/local"; do [ "$_i" -lt 40 ] || return 1; sleep 0.2; _i=$((_i + 1)); done; }
again() {
    stage; sed -i "s|^DATA=.*|DATA=$UNBOUND_DATA|" "$MODPATH/uninstall.sh"
    cp "$TESTS_DIR/stubs/bin/dropexec" "$MODPATH/bin/dropexec"; chmod 0755 "$MODPATH/bin/dropexec"
    mkdir -p "$UNBOUND_DATA/var" "$STUB_STATE/device_config"
    echo "$1" > "$UNBOUND_DATA/settings.conf"; echo "$flag=$2" > "$STUB_STATE/device_config/local"
    UNBOUND_MODDIR="$MODPATH" PATH="$TESTS_DIR/stubs:$PATH" sh "$MODPATH/uninstall.sh"
}
: > "$STUB_STATE/device_config.fail"       # at boot: Android is not there yet
( sleep 1; rm -f "$STUB_STATE/device_config.fail" ) &
again LOGIN_TAB_OFF=1 -1
[ -d "$UNBOUND_DATA" ] && fail "uninstall removes data dir (sign-in pages)" || pass
gone_after && pass || fail "uninstall: sign-in pages: Google's value counts again"
again LOGIN_TAB_OFF=1 1; sleep 1
assert_eq "uninstall: someone else's value stays" "$flag=1" "$(cat "$STUB_STATE/device_config/local")"
again REDIRECT=1 -1; sleep 1
assert_eq "uninstall: so does one that is not ours" "$flag=-1" "$(cat "$STUB_STATE/device_config/local")"

done_testing
