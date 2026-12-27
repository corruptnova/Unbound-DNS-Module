# Sourced by the KernelSU / APatch / Magisk installer.
# shellcheck shell=sh disable=SC2034
SKIPUNZIP=0

if [ "${API:-0}" -lt 26 ]; then
    abort "! Android 8.0 (API 26) or newer is required"
fi

case "$ARCH" in
    arm64) ABI=arm64-v8a ;;
    arm)   ABI=armeabi-v7a ;;
    x64)   ABI=x86_64 ;;
    *)     abort "! Unsupported CPU architecture: $ARCH" ;;
esac
# Only test that the files exist: whether unzip kept the execute bit depends
# on the manager, and permissions are set just below anyway.
for b in unbound unbound-control unbound-anchor curl dropexec approute localnet; do
    [ -f "$MODPATH/bin/$ABI/$b" ] || abort "! This zip has no $b binary for $ABI"
done

ui_print "- Installing Unbound for $ABI"
mv "$MODPATH/bin/$ABI"/* "$MODPATH/bin/"
rm -rf "$MODPATH/bin/arm64-v8a" "$MODPATH/bin/armeabi-v7a" "$MODPATH/bin/x86_64"

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm_recursive "$MODPATH/bin" 0 0 0755 0755
for f in ctl.sh service.sh action.sh uninstall.sh hotinstall.sh lib/notify.sh; do
    set_perm "$MODPATH/$f" 0 0 0755
done

UNBOUND_MODDIR="$MODPATH" UNBOUND_NO_BUSYBOX_REEXEC=1 sh "$MODPATH/ctl.sh" setup \
    || abort "! Could not prepare /data/adb/unbound"

# --- How Unbound resolves names ---------------------------------------------------
# Vol+ shows the next option, Vol- chooses it. Nothing pressed for 10 s keeps
# the default: recursive on a new install, the current choice on an update.

_ctl() { UNBOUND_MODDIR="$MODPATH" UNBOUND_NO_BUSYBOX_REEXEC=1 sh "$MODPATH/ctl.sh" "$@"; }

resolver_name() {
    case "$1" in
        recursive) echo "Recursive (on this phone only)" ;;
        cloudflare) echo "Cloudflare (encrypted)" ;;
        quad9) echo "Quad9 (encrypted, blocks malware)" ;;
        controld) echo "ControlD free (encrypted)" ;;
        custom) echo "Custom servers (encrypted)" ;;
        *) echo "$1" ;;
    esac
}

# vol_key SECONDS: prints "up" or "down" for a volume key press, or nothing
# when no key was pressed in time.
vol_key() {
    local deadline event
    deadline=$(( $(date +%s) + $1 ))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        event="$(timeout 1 getevent -lqc 1 2>/dev/null)"
        case "$event" in
            *KEY_VOLUMEUP*DOWN*) echo up; return 0 ;;
            *KEY_VOLUMEDOWN*DOWN*) echo down; return 0 ;;
        esac
    done
}

# nth N WORDS...: the Nth word.
nth() {
    local left word
    left="$1"; shift
    for word in "$@"; do
        left=$((left - 1))
        [ "$left" = 0 ] && { echo "$word"; return 0; }
    done
}

choose_resolver() {
    local seconds current default options count position option shown choice
    seconds="${UNBOUND_INSTALL_TIMEOUT:-10}"
    # The first RESOLVER in the JSON is the current value (defaults follow).
    current="$(_ctl settings 2>/dev/null | grep -o '"RESOLVER":"[a-z0-9]*"' | head -n 1 | cut -d'"' -f4)"
    default="${current:-recursive}"
    if ! command -v getevent >/dev/null 2>&1; then
        ui_print "- Resolver: $(resolver_name "$default") (change it in the WebUI)"
        return 0
    fi
    options="recursive cloudflare quad9 controld"
    case " $options " in *" $default "*) ;; *) options="$default $options" ;; esac
    ui_print "- How should Unbound resolve names?"
    ui_print "    Vol+ = next option, Vol- = choose"
    ui_print "    No key for ${seconds}s keeps: $(resolver_name "$default")"
    count=0
    for option in $options; do count=$((count + 1)); done
    # Start the list at the default so Vol- right away keeps it.
    position=1
    for option in $options; do [ "$option" = "$default" ] && break; position=$((position + 1)); done
    while :; do
        shown="$(nth "$position" $options)"
        ui_print "    > $(resolver_name "$shown")"
        case "$(vol_key "$seconds")" in
            up) position=$(( position % count + 1 )) ;;
            down) choice="$shown"; break ;;
            *) choice=""; break ;;
        esac
    done
    if [ -z "$choice" ]; then
        ui_print "- Keeping $(resolver_name "$default")"
        return 0
    fi
    if [ "$choice" != "$default" ]; then
        _ctl settings-apply "RESOLVER=$choice" >/dev/null 2>&1 \
            || ui_print "! Could not save the choice; change it in the WebUI"
    fi
    ui_print "- Resolver: $(resolver_name "$choice")"
}

choose_resolver

ui_print "- Settings and blocklists live in /data/adb/unbound"
# KernelSU, KernelSU-Next and FinaSU can apply the module at once (hot
# install): they put this version in place of the old one and run
# hotinstall.sh, which replaces the running supervisor with this version's.
# Nothing here needs a boot: no system files, sepolicy or post-fs-data.
if [ "${BOOTMODE:-false}" = true ] && [ "${KSU_HAS_HOT_INSTALL:-}" = true ]; then
    export MODULE_HOT_INSTALL_REQUEST=true MODULE_HOT_RUN_SCRIPT=hotinstall.sh
    ui_print "- Unbound starts now: no reboot needed."
    ui_print "  (If KernelSU asks for a reboot, reboot.)"
    ui_print "- All DNS then goes to Unbound on this phone."
else
    ui_print "- After reboot all DNS goes to Unbound on this phone."
fi
ui_print "  Private DNS is switched off while the module runs"
ui_print "  (it would bypass Unbound) and restored on removal."
ui_print "- Add blocklists and change settings in the module's WebUI."
