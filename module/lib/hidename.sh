# Hiding the server's name where a network needs it: some cut connections to
# encrypted DNS servers by the name in the TLS hello (SNI). The supervisor then
# stops sending it, on that network only, and says so where that does not help.
# See docs/superpowers/specs/2026-12-26-hide-name-automatically-design.md.
# shellcheck shell=sh

# "NET on": the name is hidden on the network with that id, so Unbound's
# options.conf says tls-use-sni: no. "NET blocked": the network blocks
# encrypted DNS, and hiding the name did not help. No file: neither.
HIDENAME="$RUN/hidename"

# hidename_read: that file, in $hidename_net and $hidename_state. Builtins only.
hidename_read() {
    hidename_net=""; hidename_state=""
    [ -f "$HIDENAME" ] || return 0
    read -r hidename_net hidename_state 2>/dev/null < "$HIDENAME" || :
}

# hidename_is STATE [NET]: that is the state now (of the network NET).
hidename_is() {
    hidename_read
    [ "$hidename_state" = "$1" ] && { [ $# -lt 2 ] || [ "$hidename_net" = "$2" ]; }
}

# hide_sni: Unbound is not to send the server's name: by the setting (Hide
# server name), or on this network.
hide_sni() { [ "$(opt HIDE_SNI)" = 1 ] || hidename_is on; }

# --- the supervisor's side --------------------------------------------------------
# Only while Unbound cannot resolve (health_tick) is anything hidden, and
# only once a check of the network (netcheck.sh) has ended: hidename_act.
# Each change of options.conf is a reload of Unbound, made under the locks a
# settings change and a list update hold: while one runs, it waits.

# hidename_start: a new supervisor (a reboot, an update) knows nothing about
# the network it is on: the name is sent, unless the setting hides it, or until the
# network turns out to be one remembered. These last from pass to pass:
#   $hidename_key         the addresses the phone had just before the last look
#                         (others: perhaps another network). Set there alone: it may
#                         move on at any moment
#   $hidename_look_until  until when it is looked at on each pass (0: not)
#   $hidename_looks_left  so many looks more, soon after each other
#   $hidename_near        1: a Wi-Fi remembered is connected, but not in use (it
#                         waits for a sign-in, say); $hidename_near_until: until
#                         when that is looked at more often than each pass
#   $hidename_recalled    the network (its id) on which the name was hidden from
#                         memory, or found out: once for each connection
#   $hidename_check       when the network is to be checked after that (0: not); the
#                         supervisor is up by then (_supervisor_sleep)
hidename_start() {
    rm -f "$HIDENAME" "$RUN/netcheck.new" "$RUN/hidename.look" "$RUN/hidename.forget"
    hidename_key=""; hidename_look_until=0; hidename_looks_left=0
    hidename_near=0; hidename_near_until=0; hidename_recalled=""; hidename_check=0
    [ "$(opt HIDE_SNI)" = 1 ] || ! grep -q '^[[:space:]]*tls-use-sni:' "$OPTIONS_CONF" 2>/dev/null || write_options_conf
}

# hidename_apply NET: hide the name on the network NET; NET empty: send it
# again. Unbound is reloaded, keeping its cache, but for the answers of the
# network's servers in the network DNS fallback, which ends with it. Returns
# 0 once Unbound has loaded it, 3 when a settings change or a list update is
# under way (nothing is changed then), else 1: it reads it when it starts.
hidename_apply() {
    local fresh result
    lock apply || return 3
    if ! lock update; then unlock apply; return 3; fi
    fresh=""
    if [ -n "$1" ]; then
        echo "$1 on" > "$HIDENAME.tmp" && mv -f "$HIDENAME.tmp" "$HIDENAME"
        [ ! -f "$RUN/netdns" ] || fresh=fresh
        rm -f "$RUN/netdns"
    else
        rm -f "$HIDENAME"
    fi
    write_options_conf
    stats_bank                          # a reload zeroes Unbound's counters
    reload_unbound ${fresh:+"$fresh"}; result=$?
    [ "$result" != 0 ] || blocklist_keep blocklist.good
    unlock update
    unlock apply
    [ "$result" = 0 ]
}

# hidename_try NET: does Unbound resolve on this network, NET, without the
# name? The test Unbound is asked first (fallback.sh), so that the main one,
# which may be getting its answers from the network's servers, is not
# interrupted for nothing; where that one does not start, the main one.
# Returns 0 when it does, and is hidden now; 1 when not; 2 when that could
# not be found out (stopping, Unbound gone, or busy: tried again).
# $hidename_asked_main is 1 once the main one was asked.
hidename_try() {
    local result
    test_unbound_check hide; result=$?
    stopping && return 2
    [ "$result" != 1 ] || return 1
    hidename_asked_main=1
    hidename_apply "$1"
    if [ $? = 3 ]; then true > "$RUN/netcheck.new"; return 2; fi
    if health_probe || { ! stopping && health_probe; }; then return 0; fi
    { stopping || ! child_alive; } && return 2
    hidename_apply ""
    return 1
}

# hidename_act: a check has ended while Unbound cannot resolve. Where it says
# the server's name may be why, Unbound is tried without it. Where that does
# not help, or nothing connects at all, the network blocks encrypted DNS,
# and that is said (health_report, and a notification: problem_tick). Not
# while the network waits for a sign-in, nor where the internet itself may be
# down: something else has to work (1.1.1.1 told the time over HTTPS, or the
# network's DNS servers answer). Returns 0 when Unbound resolves now.
hidename_act() {
    local net verdict result something_works
    rm -f "$RUN/netcheck.new"
    netcheck_load
    netdns_read
    [ -n "$net_id" ] && [ "$(netcheck_get net)" = "$net_id" ] || return 1
    ! netcheck_name_works || _hidename_blocks_no_more
    net="$net_id"; verdict="$(netcheck_get verdict)"; result=1; hidename_asked_main=0
    # Something else works here ("sni": a server answered without its name).
    something_works=0
    if [ "$verdict" = sni ] || [ -n "$(netcheck_get clock)" ] || [ -f "$RUN/netdns" ]; then something_works=1; fi
    [ "$(opt RESOLVER)" != recursive ] && [ -n "$(netcheck_get server)" ] || verdict=none
    case "&$net_capabilities&" in *"&CAPTIVE_PORTAL&"*) verdict=none ;; esac
    case "$verdict" in
        sni|fail|intercept)
            if [ "$(opt HIDE_SNI)" != 1 ]; then
                hidename_try "$net"; result=$?
            fi ;;
        port) ;;
        *) hidename_is blocked || return 1
           rm -f "$HIDENAME"
           health_report nocheck
           return 1 ;;
    esac
    if [ "$result" = 0 ]; then
        hidename_recalled="$net"; hidename_check=0
        hidename_note
        return 0
    fi
    [ "$result" = 1 ] || return 1
    if [ "$something_works" = 1 ] && ! hidename_is on && ! hidename_is blocked "$net"; then
        hidename_forget                 # hiding it is no help here, or not any more
        echo "$net blocked" > "$HIDENAME.tmp" && mv -f "$HIDENAME.tmp" "$HIDENAME"
        health_report nocheck
    elif [ "$hidename_asked_main" = 1 ]; then
        health_report nocheck           # trying Unbound itself ended the fallback
    fi
    return 1
}

# hidename_failed: Unbound cannot resolve on the network just read
# (netdns_read). Hidden or not, the name was not it: it is sent again, and the
# check that follows tells. What was found out about another network goes.
hidename_failed() {
    hidename_check=0
    hidename_read
    case "$hidename_state" in
        on) hidename_apply "" || :
            hidename_is on || log "health: Unbound cannot resolve with the server's name hidden either; sending it again" ;;
        blocked)
            [ "$hidename_net" = "$net_id" ] && [ "$(opt RESOLVER)" != recursive ] || rm -f "$HIDENAME" ;;
    esac
}

# hidename_clear: Unbound resolves: no network is said to block.
hidename_clear() {
    ! hidename_is blocked || rm -f "$HIDENAME"
}

# hidename_tick: on each pass while Unbound runs. On a network that is
# remembered: hidden. Hidden, and on another one now: sent again.
# Hidden by the setting now, or Recursive: options.conf is written already.
hidename_tick() {
    hidename_read
    if [ "$hidename_state" != on ] && [ ! -s "$HIDENAME_KNOWN" ]; then _hidename_idle; return 0; fi
    if ! _hidename_by_itself; then
        [ "$hidename_state" != on ] || rm -f "$HIDENAME"
        _hidename_idle; hidename_recalled=""
        return 0
    fi
    if [ -e "$RUN/hidename.forget" ]; then _hidename_forget_this; return 0; fi
    _hidename_check_again
    _hidename_look_due || return 0
    netdns_read
    [ -n "$net_id" ] || return 0        # between two networks nothing is known
    _hidename_look_near
    if hidename_known "$net_name" && [ "$net_id" != "$hidename_recalled" ]; then _hidename_recall; return 0; fi
    [ "$hidename_state" = on ] && [ "$net_id" != "$hidename_net" ] || return 0
    hidename_apply ""
    if [ $? = 3 ]; then hidename_look_until=$((uptime + poll_every)); return 0; fi
    log "health: another network; the server's name is sent again"
}

# _hidename_idle: there is no network to look for, so nothing keeps the supervisor
# from sleeping as long as it can (_supervisor_sleep). Builtins only, but for what
# was asked for meanwhile.
_hidename_idle() {
    hidename_looks_left=0; hidename_near=0; hidename_check=0
    [ ! -e "$RUN/hidename.look" ] || rm -f "$RUN/hidename.look"
    [ ! -e "$RUN/hidename.forget" ] || rm -f "$RUN/hidename.forget"
}

# _hidename_by_itself: whether the name is hidden is for the module to find out:
# encrypted servers, and not hidden by the setting.
_hidename_by_itself() {
    setting_var HIDE_SNI 0; [ "$setting_value" != 1 ] || return 1
    setting_var RESOLVER recursive; [ "$setting_value" != recursive ]
}

# _hidename_look_due: is it time to look which network this is? When the phone's
# addresses changed, on each pass until one would have come by itself (Android
# makes a network the default one once it has checked it); a few times soon after
# each other when a network has just come up; while a Wi-Fi that is remembered is
# connected but not in use; and on maintenance passes.
_hidename_look_due() {
    if [ -e "$RUN/hidename.look" ]; then rm -f "$RUN/hidename.look"; hidename_looks_left=5; fi
    net_key
    if [ "$address_key" != "$hidename_key" ]; then
        hidename_key="$address_key"; hidename_look_until=$((uptime + poll_every))
    elif [ "$hidename_looks_left" -gt 0 ]; then hidename_looks_left=$((hidename_looks_left - 1))
    elif [ "$hidename_look_until" != 0 ]; then
        [ "$uptime" -lt "$hidename_look_until" ] || hidename_look_until=0
    else [ "$hidename_near" = 1 ] || [ "${maintenance:-0}" = 1 ]
    fi
}

# --- networks remembered -----------------------------------------------------------
# A network where hiding the name helped is noted by its name ($net_name). The next
# time the phone is on it the name is hidden at once, not after lookups have
# failed for a minute. Names of networks tell where someone has been: they are in
# this file, which only root reads, and in no log, no diagnostics and no backup.
# A line each, the one met last first: TIME<TAB>NAME.
# See docs/superpowers/specs/2026-12-31-remember-networks-design.md.
HIDENAME_KNOWN="$DATA/hidename.known"

# hidename_known NAME: the network of that name is remembered. One without a name
# is not.
hidename_known() {
    local _time name
    [ -n "$1" ] && [ -s "$HIDENAME_KNOWN" ] || return 1
    while IFS="$TAB" read -r _time name; do
        [ "$name" != "$1" ] || return 0
    done < "$HIDENAME_KNOWN"
    return 1
}

# hidename_note, hidename_forget: the network just read is remembered from now on,
# or no longer. Twenty at most, and none that was not met for a year.
hidename_note() { _hidename_keep "$(now)$TAB$net_name$NL"; }
hidename_forget() { _hidename_keep ""; }
_hidename_keep() {
    local others count oldest time name
    [ -n "$net_name" ] || return 0
    others=""; count=0; oldest=$(( $(now) - 31536000 ))
    [ ! -f "$HIDENAME_KNOWN" ] || while IFS="$TAB" read -r time name; do
        [ "$name" != "$net_name" ] && [ "$(json_num "$time")" -ge "$oldest" ] && [ "$count" -lt 19 ] || continue
        others="$others$time$TAB$name$NL"; count=$((count + 1))
    done < "$HIDENAME_KNOWN"
    ( umask 077; printf '%s%s' "$1" "$others" > "$HIDENAME_KNOWN.tmp" ) 2>/dev/null \
        && mv -f "$HIDENAME_KNOWN.tmp" "$HIDENAME_KNOWN"
}

# _hidename_recall: the network just read is remembered: the name is hidden on it.
_hidename_recall() {
    if [ "$hidename_state" = on ]; then
        # From one such network to another: Unbound sends no name as it is.
        echo "$net_id on" > "$HIDENAME.tmp" && mv -f "$HIDENAME.tmp" "$HIDENAME"
    else
        hidename_apply "$net_id"
        if [ $? = 3 ]; then hidename_look_until=$((uptime + poll_every)); return 0; fi
        health_drop                     # what Unbound tried here with the name
        # It could not resolve on the network before: asked again at once.
        [ "$cannot_resolve" != 1 ] || health_next=0
    fi
    hidename_recalled="$net_id"; hidename_check=$((uptime + ${UNBOUND_HIDENAME_CHECK:-10}))
    hidename_note
    log "health: this network blocked encrypted DNS by the server's name before, so the name is hidden from the start"
}

# hidename_suspect: lookups look like trouble: the phone may be on a network that is
# remembered, and it was not seen yet. Returns 0 when the name is hidden now.
hidename_suspect() {
    [ -s "$HIDENAME_KNOWN" ] && _hidename_by_itself || return 1
    hidename_read
    [ "$hidename_state" != on ] || return 1
    netdns_read
    hidename_known "$net_name" && [ "$net_id" != "$hidename_recalled" ] || return 1
    _hidename_recall
    hidename_is on
}

# _hidename_look_near: a Wi-Fi that is remembered is connected, but not the network
# in use: Android waits until it was signed in to, or checked. Which one it uses can
# then change with nothing else, so it is looked at on every pass, and for the
# first minutes more often (_supervisor_sleep). Not for mobile data, which Android
# may keep in the background all the time: when that is used, the Wi-Fi's addresses
# are gone.
_hidename_look_near() {
    local name near
    near=0
    while IFS= read -r name; do
        case "$name" in "wifi "*) ! hidename_known "$name" || near=1 ;; esac
    done <<EOF
$net_others
EOF
    [ "$near" = "$hidename_near" ] || hidename_near_until=$((uptime + 300))
    hidename_near="$near"
}

# _hidename_check_again: does the network still block by the name? It is checked once
# after the name was hidden from memory, though not while it waits for a sign-in.
# Where a check, the user's own too, reached a server with its name, the name is
# sent again. Its end wakes the supervisor (cmd_netcheck). While Unbound cannot
# resolve, hidename_act acts on checks.
_hidename_check_again() {
    if [ "$hidename_state" != on ]; then hidename_check=0; return 0; fi
    [ "$cannot_resolve" != 1 ] || return 0
    if [ -e "$RUN/netcheck.new" ]; then
        rm -f "$RUN/netcheck.new"
        netcheck_load; netdns_read
        [ -n "$net_id" ] && [ "$net_id" = "$hidename_net" ] && [ "$(netcheck_get net)" = "$net_id" ] \
            && netcheck_name_works || return 0
        hidename_apply ""
        # A settings change or a list update is under way: on the next pass, then.
        if [ $? = 3 ]; then true > "$RUN/netcheck.new"; return 0; fi
        _hidename_blocks_no_more
        hidename_read
        log "health: this network no longer blocks encrypted DNS by the server's name; it is sent again"
        return 0
    fi
    [ "$hidename_check" != 0 ] && [ "$uptime" -ge "$hidename_check" ] || return 0
    netdns_read
    case "&$net_capabilities&" in *"&CAPTIVE_PORTAL&"*) hidename_check=$((uptime + poll_every)); return 0 ;; esac
    hidename_check=0
    netcheck_start
}

# _hidename_blocks_no_more: a server was reached with its name, so the network just
# read is forgotten. Not while a VPN is on: the check may have gone through that.
_hidename_blocks_no_more() {
    [ "$net_has_vpn" = 1 ] || ! hidename_known "$net_name" || hidename_forget
}

# _hidename_forget_this: asked for on the "This network" page (cmd_network_forget).
# If it does block by the name, that is found out again as at the first visit.
_hidename_forget_this() {
    netdns_read
    if [ "$hidename_state" = on ]; then
        hidename_apply ""
        [ $? != 3 ] || return 0         # a settings change or list update is under way
    fi
    hidename_forget; rm -f "$RUN/hidename.forget"
    hidename_check=0; hidename_recalled=""
    log "health: this network is forgotten; the server's name is sent again"
}

# hidename_info: for the diagnostics.
hidename_info() {
    hidename_read
    if [ "$(opt RESOLVER)" = recursive ]; then echo "server name: none (Recursive)"
    elif [ "$(opt HIDE_SNI)" = 1 ]; then echo "server name: hidden (Hide server name is on)"
    elif [ "$hidename_state" = on ]; then echo "server name: hidden on network $hidename_net"
    else echo "server name: sent"
    fi
    [ "$hidename_state" != blocked ] || echo "network $hidename_net blocks encrypted DNS, and hiding the server's name did not help"
    [ ! -s "$HIDENAME_KNOWN" ] || echo "networks remembered for blocking by name: $(grep -c . "$HIDENAME_KNOWN")"
    [ ! -s "$NETCHECK" ] || echo "last check: $(tr '\n' ' ' < "$NETCHECK")"
}
