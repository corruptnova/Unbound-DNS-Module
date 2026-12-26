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
# Not covered: a page Android opens in the browser instead ("custom tab",
# Android 16, when Google or the Wi-Fi turns it on), as the lookups are the
# browser's then; "Use classic view" in its menu goes back to the login app.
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
    for _p in $CAPTIVE_PORTAL_PKGS; do
        for _d in "$USERDE"/*/"$_p" "$APPDATA/$_p" "$USERDATA"/*/"$_p"; do
            [ -d "$_d" ] && stat -c %u "$_d" 2>/dev/null
        done
    done
}

# _login_uids: those a rule may be for, once each: never Android's own.
_login_uids() { login_app_uids | awk '$1 % 100000 >= 10000 && !seen[$1]++'; }

# _login_chain TABLE HOOK [rebuild]: UNBOUND_LOGIN in TABLE, with its jump
# from HOOK, for the uids in $_lw. One in place stays as it is, unless its
# rules may be other ones (rebuild).
_login_chain() {
    if [ "${3:-}" != rebuild ]; then _in_place iptables "$1" "$LOGIN_CHAIN" "$2" && return 0; fi
    _chain_open iptables "$1" "$LOGIN_CHAIN" || return 1
    if [ "$1" = mangle ]; then
        # Sockets opened by Android's resolver (root), or by the app itself.
        for _u in 0 $_lw; do
            _ipt iptables -w -t mangle -A "$LOGIN_CHAIN" -s "$LOGIN_SRC" -m owner --uid-owner "$_u" \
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
    _lw="$(_login_uids | tr '\n' ' ')"; _lw="${_lw% }"
    if [ -z "$_lw" ] || ! apps_supported; then login_clear; return 0; fi
    true > "$RUN/login.rules"
    _l6=""; _installed ip6tables v6 && _l6="$_lw"
    # shellcheck disable=SC2086  # a uid per word
    if _login_chain nat POSTROUTING "${1:-}" && _login_chain mangle OUTPUT "${1:-}" \
            && _le="$("$BIN/approute" set login6 $_l6 2>&1 && "$BIN/approute" set login $_lw 2>&1)"; then
        rm -f "$RUN/login.failed"
        return 0
    fi
    login_clear
    [ -e "$RUN/login.failed" ] || log "redirect: the Wi-Fi login app's lookups cannot be told apart here and go to Unbound${_le:+ ($(printf '%s' "$_le" | head -n 1))}"
    true > "$RUN/login.failed"
}

# login_clear: none of it, the routing rules first; as apps_clear.
login_clear() {
    [ -e "$RUN/login.rules" ] || return 0
    approute_none login; _lcl=$?
    approute_none login6 || _lcl=1
    _login_del mangle OUTPUT
    _login_del nat POSTROUTING
    [ "$_lcl" != 0 ] || rm -f "$RUN/login.rules"
}

_login_del() {
    while _ipt iptables -w -t "$1" -C "$2" -j "$LOGIN_CHAIN"; do
        _ipt iptables -w -t "$1" -D "$2" -j "$LOGIN_CHAIN" || break
    done
    _ipt iptables -w -t "$1" -F "$LOGIN_CHAIN"; _ipt iptables -w -t "$1" -X "$LOGIN_CHAIN"
    return 0
}
