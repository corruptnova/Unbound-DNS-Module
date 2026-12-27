# Wi-Fi login pages: Android's login app ("Sign in to network") asks the DNS
# server of the network it is signing in to, not Unbound, as often only that
# server knows the page. Every other app stays on Unbound. Sourced; needs
# common.sh, apps.sh and redirect.sh.
# shellcheck shell=sh
#
# The firewall cannot tell the login app's lookups by their uid (see apps.sh),
# so a routing rule (bin/approute) has them sent from an address of ours. By
# that address:
#   mangle UNBOUND_LOGIN (from OUTPUT) sets a mark bit, and the kernel, which
#     routes a packet again when its mark changes, takes it to the network
#     Android's resolver chose (our routing rule leaves out what has the bit);
#   nat UNBOUND_DNS lets it past the redirect (redirect.sh, _login_return);
#   nat UNBOUND_LOGIN (from POSTROUTING) gives it that network's own address.
# A page opened in the browser instead ("custom tab", Android 16, when Google
# or the Wi-Fi turns it on) would have the browser look it up, at Unbound: so
# Android is told to keep to the login app (logintab_*, below).
# IPv4 servers only. While IPv6 is redirected, the login app's lookups to the
# network's IPv6 servers fail at once (approute, "login6"): Android asks those
# first, and the IPv4 ones only then. On a network with IPv6 servers alone, the
# login app gets no answer.
# Any app can use the address, but none can set a mark: it ends at Unbound. So
# does the login app where one of the first two is missing.

LOGIN_CHAIN=UNBOUND_LOGIN
LOGIN_SRC=203.0.113.53          # from a range for examples, on no network (as in approute.c)
LOGIN_MARK=0x200000/0x200000    # bit 21, which Android's netd does not use (as in approute.c)
CAPTIVE_PORTAL_PKGS="com.android.captiveportallogin com.google.android.captiveportallogin"

# login_app_uids: the login app's uids. For each user on the phone: each runs
# its own copy, with its own uid. The device-encrypted folder first: at boot
# the supervisor starts before the first unlock, while the other two paths'
# names are encrypted.
login_app_uids() {
    local package folder
    for package in $CAPTIVE_PORTAL_PKGS; do
        for folder in "$USERDE"/*/"$package" "$APPDATA/$package" "$USERDATA"/*/"$package"; do
            [ -d "$folder" ] && stat -c %u "$folder" 2>/dev/null
        done
    done
}

# _login_uids: those a rule may be for, once each: never Android's own.
_login_uids() { login_app_uids | awk '$1 % 100000 >= 10000 && !seen[$1]++'; }

# _login_chain TABLE HOOK [rebuild]: UNBOUND_LOGIN in TABLE, with its jump
# from HOOK, for the uids in $login_uids. One in place stays as it is, unless its
# rules may be other ones (rebuild).
_login_chain() {
    local uid
    if [ "${3:-}" != rebuild ]; then _in_place iptables "$1" "$LOGIN_CHAIN" "$2" && return 0; fi
    _chain_open iptables "$1" "$LOGIN_CHAIN" || return 1
    if [ "$1" = mangle ]; then
        # Sockets opened by Android's resolver (root), or by the app itself.
        for uid in 0 $login_uids; do
            _ipt iptables -w -t mangle -A "$LOGIN_CHAIN" -s "$LOGIN_SRC" -m owner --uid-owner "$uid" \
                -j MARK --set-xmark "$LOGIN_MARK" || return 1
        done
        # A connection's last packets have no socket any more. Without them
        # the server would keep it open, and go on sending.
        _ipt iptables -w -t mangle -A "$LOGIN_CHAIN" -s "$LOGIN_SRC" -m owner ! --socket-exists \
            -j MARK --set-xmark "$LOGIN_MARK" || return 1
    else
        _ipt iptables -w -t nat -A "$LOGIN_CHAIN" -s "$LOGIN_SRC" -m mark --mark "$LOGIN_MARK" \
            -j MASQUERADE || return 1
    fi
    _chain_close iptables "$1" "$LOGIN_CHAIN"
    _ipt iptables -w -t "$1" -C "$2" -j "$LOGIN_CHAIN" || _ipt iptables -w -t "$1" -I "$2" -j "$LOGIN_CHAIN"
}

# login_sync [rebuild]: the rules as the login app's uids are now. Only while
# the redirect is in place. The routing rules, which send lookups this way,
# go in last. What cannot be set up leaves the login app on Unbound.
login_sync() {
    local uids6 error
    login_uids="$(_login_uids | tr '\n' ' ')"; login_uids="${login_uids% }"
    if [ -z "$login_uids" ] || ! apps_supported; then login_clear; return 0; fi
    true > "$RUN/login.rules"
    uids6=""; _installed ip6tables v6 && uids6="$login_uids"
    # shellcheck disable=SC2086  # a uid per word
    if _login_chain nat POSTROUTING "${1:-}" && _login_chain mangle OUTPUT "${1:-}" \
            && error="$("$BIN/approute" set login6 $uids6 2>&1 && "$BIN/approute" set login $login_uids 2>&1)"; then
        rm -f "$RUN/login.failed"
        return 0
    fi
    login_clear
    [ -e "$RUN/login.failed" ] || log "redirect: the Wi-Fi login app's lookups cannot be told apart here and go to Unbound${error:+ ($(printf '%s' "$error" | head -n 1))}"
    true > "$RUN/login.failed"
}

# login_clear: none of it, the routing rules first; as apps_clear.
login_clear() {
    local status
    [ -e "$RUN/login.rules" ] || return 0
    approute_none login; status=$?
    approute_none login6 || status=1
    _login_del mangle OUTPUT
    _login_del nat POSTROUTING
    [ "$status" != 0 ] || rm -f "$RUN/login.rules"
}

_login_del() {
    while _ipt iptables -w -t "$1" -C "$2" -j "$LOGIN_CHAIN"; do
        _ipt iptables -w -t "$1" -D "$2" -j "$LOGIN_CHAIN" || break
    done
    _ipt iptables -w -t "$1" -F "$LOGIN_CHAIN"; _ipt iptables -w -t "$1" -X "$LOGIN_CHAIN"
    return 0
}

# --- sign-in pages stay in the login app -------------------------------------
# Android's flag for opening them in the browser, at -1: off in any case, also
# where the Wi-Fi asks for it or Google turned it on for everyone. As the
# phone's own value (an "override", Android 15 and later), which Google's
# values do not replace; without it theirs counts again. Set while DNS is
# redirected. LOGIN_TAB_OFF in the settings: the one there is ours.
# uninstall.sh sources this file too, for logintab_drop.

LOGIN_TAB="captive_portal_login captive_portal_custom_tabs"

# logintab_now: the phone's own value for the flag, in $tab_override; empty: none.
# Fails if Android does not answer.
logintab_now() {
    tab_override="$(device_config list_local_overrides 2>/dev/null)" || return 1
    tab_override="$(printf '%s\n' "$tab_override" | sed -n "s|^${LOGIN_TAB% *}/${LOGIN_TAB#* }=||p")"
}

# logintab_drop: Google's value counts again; one other than ours stays.
# Fails if ours may still be there.
logintab_drop() {
    logintab_now || return 1
    [ "$tab_override" = -1 ] || return 0
    # shellcheck disable=SC2086  # two words
    device_config clear_override $LOGIN_TAB >/dev/null 2>&1
    logintab_now && [ "$tab_override" != -1 ]
}

# logintab_restore: the same, if ours is there; else builtins only.
logintab_restore() {
    setting_var LOGIN_TAB_OFF
    [ -n "$setting_value" ] || return 0
    logintab_drop || return 1
    setting_set LOGIN_TAB_OFF ""
    log "wifi login: sign-in pages open as Android chooses again"
}

# logintab_set: ours, unless there is one already. Android can answer that all
# is well and not have done it, so it is read back. Android's rescue mode can
# empty such values: hence on every maintenance pass.
logintab_set() {
    local ours
    [ "$(getprop ro.build.version.sdk 2>/dev/null)" -ge 35 ] 2>/dev/null || return 0
    logintab_now || return 0
    setting_var LOGIN_TAB_OFF; ours="$setting_value"
    case "$tab_override" in
        -1) return 0 ;;
        ?*) [ -z "$ours" ] || setting_set LOGIN_TAB_OFF ""; return 0 ;;     # someone else's by now
    esac
    [ -n "$ours" ] || setting_set LOGIN_TAB_OFF 1       # first, so it is never left there unknown
    # shellcheck disable=SC2086  # two words
    device_config override $LOGIN_TAB -1 >/dev/null 2>&1
    logintab_now || return 0
    if [ "$tab_override" = -1 ]; then
        log "wifi login: sign-in pages open in Android's login app, not in the browser"
    else
        setting_set LOGIN_TAB_OFF ""
        [ "$tab_failure_said" = 1 ] || log "wifi login: sign-in pages cannot be kept out of the browser here"
        tab_failure_said=1
    fi
}

# logintab_tick: on each pass of the supervisor. Once Android has started, and
# then on maintenance passes.
# shellcheck disable=SC2154  # _applied and _maint are the supervisor's (daemon.sh)
logintab_tick() {
    setting_var REDIRECT 1
    if [ "$setting_value" != 1 ]; then logintab_restore; tab_checked=0; return 0; fi
    [ "$_applied" = 1 ] || return 0
    [ "$tab_checked" = 0 ] || [ "$_maint" = 1 ] || return 0
    [ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ] || return 0
    tab_checked=1
    logintab_set
}
