# Apps left out of the blocking (lists/apps.list): their lookups reach the
# same Unbound as everyone's, from an address of their own, for which
# runtime.conf has a view without the lists. Sourced; needs common.sh.
# shellcheck shell=sh
#
# Android's resolver opens the socket of each lookup as root and hands it to
# the app that asked (fchown). The firewall's uid match (-m owner) only knows
# who opened a socket, so it never sees the app; a routing rule goes by the
# socket's owner now. bin/approute (src/approute.c) keeps one rule per app,
# for port 53 alone, that has its lookups sent from an address of ours. The
# redirect in the firewall then takes them to Unbound like any other.

APP_SRC4=127.53.53.7       # loopback, and used by nothing else (as in approute.c)
APP_SRC6=::1               # the one loopback address IPv6 has

# app_uids [PACKAGE]: the uids of the apps left out of the blocking, or of
# PACKAGE, each user's copy, once each. Not those below 10000: an app that
# shares Android's own uid would take all of Android with it. One stat for
# them all.
app_uids() {
    (
        if [ -n "${1:-}" ]; then _al="$1"
        else _al="$(cat "$APPS" 2>/dev/null)"; fi
        set --
        while IFS= read -r _p; do
            valid_package "$_p" || continue
            for _d in "$USERDE"/*/"$_p" "$APPDATA/$_p" "$USERDATA"/*/"$_p"; do
                [ -d "$_d" ] && set -- "$@" "$_d"
            done
        done <<EOF
$_al
EOF
        [ $# = 0 ] || stat -c %u "$@" 2>/dev/null
    ) | awk '$1 % 100000 >= 10000 && !seen[$1]++'
}

# apps_supported: this phone's kernel can do it (Linux 4.17 or later). A yes
# is kept until the next start.
apps_supported() {
    [ -e "$RUN/apps.kernel" ] && return 0
    "$BIN/approute" check 2>/dev/null || return 1
    true > "$RUN/apps.kernel"
}

# approute_none 4|6|login|login6: no rule of that kind. Where approute fails, or is
# gone (an older version installed over this one), Android's own ip takes the
# rules away: it cannot write one with a port, but remove it by its number.
approute_none() {
    "$BIN/approute" set "$1" 2>/dev/null && return 0
    case "$1" in                                                # as in approute.c
        login) _an="-4 rule del pref 5336 table 533754" ;;
        login6) _an="-6 rule del pref 5336 unreachable" ;;
        6) _ip_rules_del "-6 rule del pref 5337 unreachable"; _an="-6 rule del pref 5337 table 533753" ;;
        *) _an="-4 rule del pref 5337 table 533753" ;;
    esac
    _ip_rules_del "$_an"
}

# _ip_rules_del "ARGS": Android's ip with ARGS for as long as there is such a
# rule; 0 when there was one.
_ip_rules_del() {
    _ac=0
    # shellcheck disable=SC2086  # words
    while [ "$_ac" -lt 20000 ] && "${UNBOUND_IP:-/system/bin/ip}" $1 2>/dev/null; do _ac=$((_ac + 1)); done
    [ "$_ac" -gt 0 ]
}

# apps_clear: no rule of ours. Before the redirect goes, or these lookups
# would end on the phone, with nothing there to answer them. The marker stays
# until that is done: the supervisor tries again on every pass without the
# redirect. Builtins only when there is nothing to do.
apps_clear() {
    [ -e "$RUN/apps.rules" ] || return 0
    approute_none 4; _acl=$?
    approute_none 6 && [ "$_acl" = 0 ] && rm -f "$RUN/apps.rules"
}

# _apps_v6: IPv6 lookups are redirected, to ::1.
_apps_v6() { _installed ip6tables v6 && loopback6; }

# apps_sync: the rules as the list says now. Only while the redirect is in
# place (for IPv6, its own). An app whose rule cannot be added is blocked
# like the rest. run/apps.rules: there may be rules of ours.
apps_sync() {
    _aw=""; [ -s "$APPS" ] && _aw="$(app_uids)"
    [ -n "$_aw" ] || { apps_clear; return 0; }
    if ! apps_supported; then
        apps_clear
        [ -e "$RUN/apps.old" ] || log "apps: this phone's kernel ($(uname -r)) cannot tell apps' lookups apart: all are blocked alike"
        true > "$RUN/apps.old"
        return 0
    fi
    true > "$RUN/apps.rules"
    _a6=""; _apps_v6 && _a6="$_aw"
    # shellcheck disable=SC2086  # a uid per word
    _ae="$("$BIN/approute" set 4 $_aw 2>&1; "$BIN/approute" set 6 $_a6 2>&1)"
    if [ -z "$_ae" ]; then rm -f "$RUN/apps.failed"; return 0; fi
    [ -e "$RUN/apps.failed" ] || log "apps: not every rule could be set: $(printf '%s' "$_ae" | head -n 1)"
    true > "$RUN/apps.failed"
}

# apps_in_place: the rules are what the list says.
apps_in_place() {
    _aw=""; [ -s "$APPS" ] && _aw="$(app_uids | sort)"
    [ -n "$_aw" ] || { [ ! -e "$RUN/apps.rules" ]; return; }
    [ "$("$BIN/approute" list 4 | sort)" = "$_aw" ] || return 1
    ! _apps_v6 || [ "$("$BIN/approute" list 6 | sort)" = "$_aw" ]
}
