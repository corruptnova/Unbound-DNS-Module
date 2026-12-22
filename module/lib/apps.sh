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
    : > "$RUN/apps.kernel"
}

# apps_clear: no rule of ours. Before the redirect goes, or these lookups
# would end on the phone, with nothing there to answer them.
apps_clear() {
    [ -e "$RUN/apps.rules" ] || return 0
    "$BIN/approute" set 4 2>/dev/null; "$BIN/approute" set 6 2>/dev/null
    rm -f "$RUN/apps.rules"
}

# _apps_v6: IPv6 lookups are redirected, and this phone has IPv6 at all.
_apps_v6() { _installed ip6tables v6 && [ -e "${UNBOUND_IF_INET6:-/proc/net/if_inet6}" ]; }

# apps_sync: the rules as the list says now. Only while the redirect is in
# place (for IPv6, its own). An app whose rule cannot be added is blocked
# like the rest. run/apps.rules: there may be rules of ours.
apps_sync() {
    _aw=""; [ -s "$APPS" ] && _aw="$(app_uids)"
    [ -n "$_aw" ] || { apps_clear; return 0; }
    if ! apps_supported; then
        apps_clear
        [ -e "$RUN/apps.old" ] || log "apps: this phone's kernel ($(uname -r)) cannot tell apps' lookups apart: all are blocked alike"
        : > "$RUN/apps.old"
        return 0
    fi
    : > "$RUN/apps.rules"
    _a6=""; _apps_v6 && _a6="$_aw"
    # shellcheck disable=SC2086  # a uid per word
    _ae="$("$BIN/approute" set 4 $_aw 2>&1; "$BIN/approute" set 6 $_a6 2>&1)"
    [ -z "$_ae" ] || log "apps: not every rule could be set: $(printf '%s' "$_ae" | head -n 1)"
}

# apps_in_place: the rules are what the list says.
apps_in_place() {
    _aw=""; [ -s "$APPS" ] && _aw="$(app_uids | sort)"
    [ -n "$_aw" ] || { [ ! -e "$RUN/apps.rules" ]; return; }
    [ "$("$BIN/approute" list 4 | sort)" = "$_aw" ] || return 1
    ! _apps_v6 || [ "$("$BIN/approute" list 6 | sort)" = "$_aw" ]
}
