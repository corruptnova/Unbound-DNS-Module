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
# the network it is on: the name is sent, unless the setting hides it. Two
# variables last from pass to pass: $hidename_key, the addresses the network
# gave the phone when the name was hidden (others: perhaps another network), and
# $hidename_look_until, until when that is looked at on each pass (0: not).
hidename_start() {
    rm -f "$HIDENAME" "$RUN/netcheck.new"
    hidename_key=""; hidename_look_until=0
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
        net_key; hidename_key="$address_key"; hidename_look_until=0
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
    [ "$result" != 0 ] || return 0
    [ "$result" = 1 ] || return 1
    if [ "$something_works" = 1 ] && ! hidename_is on && ! hidename_is blocked "$net"; then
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

# hidename_tick: on each pass while Unbound runs. Hidden, and on another
# network now: sent again. Read as localnames_tick does: when the phone's
# addresses changed, on each pass until one would have come by itself, and on
# maintenance passes.
# Hidden by the setting now, or Recursive: options.conf is written already.
hidename_tick() {
    local hidden_by_setting
    hidename_read
    [ "$hidename_state" = on ] || return 0
    setting_var HIDE_SNI 0; hidden_by_setting="$setting_value"
    setting_var RESOLVER recursive
    if [ "$hidden_by_setting" = 1 ] || [ "$setting_value" = recursive ]; then rm -f "$HIDENAME"; return 0; fi
    net_key
    if [ "$address_key" != "${hidename_key:-}" ]; then
        hidename_key="$address_key"; hidename_look_until=$((uptime + poll_every))
    elif [ "$hidename_look_until" != 0 ]; then
        [ "$uptime" -lt "$hidename_look_until" ] || hidename_look_until=0
    elif [ "${maintenance:-0}" != 1 ]; then return 0
    fi
    netdns_read
    [ -n "$net_id" ] && [ "$net_id" != "$hidename_net" ] || return 0
    hidename_apply ""
    if [ $? = 3 ]; then hidename_look_until=$((uptime + poll_every)); return 0; fi
    log "health: another network; the server's name is sent again"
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
    [ ! -s "$NETCHECK" ] || echo "last check: $(tr '\n' ' ' < "$NETCHECK")"
}
