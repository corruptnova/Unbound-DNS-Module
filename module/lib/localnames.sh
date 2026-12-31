# Local network names: lookups for names on the Wi-Fi or Ethernet network are
# forwarded to that network's router while it is the default network.
# Sourced by ctl.sh, after blocked.sh and settings.sh (LOCAL_FIXED, the
# names that cannot exist on the internet).
# shellcheck shell=sh

# On Wi-Fi or Ethernet, the supervisor has the running Unbound forward the
# local zones to the network's own DNS servers (normally the router), with
# DNSSEC off for them ("+i"), and stop answering home.arpa and the private
# reverse zones itself meanwhile. Anywhere else (mobile data, a VPN, no
# network) and with LOCAL_NAMES=0, Unbound is as it would be without this.
# All with unbound-control: never a reload or a restart for a network
# change. A reload or a start drops the forwards and brings Unbound's own
# zones back: the supervisor makes them again then (localnames_reloaded).
#
# run/localnames keeps what is applied, for the next look and for diag:
#   servers=  the network's servers the zones go to (none while off)
#   zones=    the zones Unbound forwards (or has lifted) now
#   domain=   the announced domains proven local (options.conf names them)
#   reason=   why nothing is forwarded
#   net=      the network these are for (Android's id); domains= what it
#             announces; checked= "DOMAIN:1" (proven not to exist on the
#             internet) or "DOMAIN:0", for each one asked about on it;
#             rebind= the network and domains Unbound was reloaded for
# run/localnames.want: LOCAL_NAMES as last applied.
# run/localnames.reload: Unbound was reloaded or started; apply in full.
#   Also set just before a reload: nothing is lifted while it is there.

# Reverse lookups of private addresses: 10.0.0.0/8, 172.16.0.0/12,
# 192.168.0.0/16 and fd00::/8.
LOCAL_REVERSE="10.in-addr.arpa. 16.172.in-addr.arpa. 17.172.in-addr.arpa. \
18.172.in-addr.arpa. 19.172.in-addr.arpa. 20.172.in-addr.arpa. 21.172.in-addr.arpa. \
22.172.in-addr.arpa. 23.172.in-addr.arpa. 24.172.in-addr.arpa. 25.172.in-addr.arpa. \
26.172.in-addr.arpa. 27.172.in-addr.arpa. 28.172.in-addr.arpa. 29.172.in-addr.arpa. \
30.172.in-addr.arpa. 31.172.in-addr.arpa. 168.192.in-addr.arpa. d.f.ip6.arpa."
# Unbound answers these itself ("does not exist"), which keeps the lookups
# off the internet: lifted only while they are forwarded.
LOCAL_BUILTIN="home.arpa. $LOCAL_REVERSE"
LOCALNAMES_STATE="$RUN/localnames"

# net_key: sets address_key to a fingerprint of the phone's addresses (IPv6 from
# if_inet6, IPv4 "host LOCAL" ones from fib_trie). It changes when the network
# does, and it is cheap: shell builtins only, no process, so the supervisor
# can call it every pass instead of "dumpsys connectivity".
net_key() {
    local address_line line
    address_key=""
    address_line=""
    if [ -r "${UNBOUND_IF_INET6:-/proc/net/if_inet6}" ]; then
        while IFS= read -r line; do address_key="$address_key$line;"; done < "${UNBOUND_IF_INET6:-/proc/net/if_inet6}"
    fi
    if [ -r "${UNBOUND_FIB_TRIE:-/proc/net/fib_trie}" ]; then
        while IFS= read -r line; do
            case "$line" in
                *"/32 host LOCAL"*) address_key="$address_key${address_line#*-- };" ;;
                *"|-- "*) address_line="$line" ;;
            esac
        done < "${UNBOUND_FIB_TRIE:-/proc/net/fib_trie}"
    fi
}

# --- the supervisor's side --------------------------------------------------------

# localnames_tick: once per supervisor pass, while Unbound runs. Starts no
# process unless the network may have changed: the phone's addresses did
# (net_key), and on each pass from then until $zones_look_until; at each
# maintenance pass (a switch between Wi-Fi and mobile data can keep every
# address), in or out of the network DNS fallback; or after a reload or a
# start, or when the switch changed.
localnames_tick() {
    local applied_setting in_fallback
    stopping && return 0
    if [ -f "$RUN/localnames.reload" ]; then
        localnames_apply force
        return 0
    fi
    setting_var LOCAL_NAMES 1
    applied_setting=""
    read -r applied_setting 2>/dev/null < "$RUN/localnames.want"
    if [ "$setting_value" != "$applied_setting" ] || [ "${maintenance:-0}" = 1 ]; then
        localnames_apply
        return 0
    fi
    [ "$setting_value" = 1 ] || return 0              # off, and put back when it was turned off
    in_fallback=0; [ -f "$RUN/netdns" ] && in_fallback=1
    net_key
    if [ "$address_key" = "${zones_address_key:-}" ] && [ "$in_fallback" = "${zones_in_fallback:-0}" ]; then
        [ "${zones_look_until:-0}" != 0 ] || return 0
        [ "$uptime" -lt "$zones_look_until" ] || zones_look_until=0       # the last one
    fi
    localnames_apply
}

# localnames_apply [force]: make Unbound forward what it should now, for
# the default network as "dumpsys connectivity" has it (netdns_read).
# "force": Unbound was just reloaded or started, so every zone is made
# again (_localnames_begin), and what it answered for these names meanwhile is
# flushed.
localnames_apply() {
    local setting applied_setting domain
    [ "${1:-}" = force ] && rm -f "$RUN/localnames.reload"
    _localnames_begin "${1:-}"
    setting_var LOCAL_NAMES 1
    setting="$setting_value"
    applied_setting=""
    read -r applied_setting 2>/dev/null < "$RUN/localnames.want"
    [ "$applied_setting" = "$setting" ] || echo "$setting" > "$RUN/localnames.want"
    if [ "$setting" != 1 ]; then
        localnames_off "turned off in Settings"
        return 0
    fi
    netdns_read
    if [ -z "$net_id" ]; then
        localnames_off "no network"
        return 0
    fi
    # What is known of a network holds for that network only.
    # Its servers may have the same addresses as the last network's (two
    # routers at 192.168.1.1), so its names are flushed either way.
    if [ "$net_id" != "$zones_net" ]; then
        zones_net="$net_id"; checked_domains=""; flush_mode=force
    fi
    announced_domains=""
    [ -z "$net_domains" ] || announced_domains="$(printf '%s' "$net_domains" | tr 'A-Z' 'a-z')"
    if [ "$net_is_lan" != 1 ]; then
        if [ "$net_is_vpn" = 1 ]; then localnames_off VPN
        else
            case " $net_transports " in
                *" CELLULAR "*) localnames_off "mobile data" ;;
                "  ") localnames_off "Android did not list this network's type" ;;
                *[!A-Z_\ ]*) localnames_off "not Wi-Fi or Ethernet" ;;
                *) localnames_off "not Wi-Fi or Ethernet: $net_transports" ;;
            esac
        fi
        return 0
    fi
    if [ -z "$net_dns" ]; then
        localnames_off "no DNS servers for this network"
        return 0
    fi
    wanted_servers="$net_dns"; off_reason=""
    _prove_domains_local
    wanted_zones="$LOCAL_FIXED $LOCAL_REVERSE"
    for domain in $proven_domains; do wanted_zones="$wanted_zones $domain."; done
    _localnames_make
}

# localnames_off REASON: Unbound forwards none of the local zones, and
# answers for home.arpa and the private reverse zones itself again, as
# without this feature.
localnames_off() {
    [ "${zones_loaded:-0}" = 1 ] || _localnames_begin
    wanted_servers=""; wanted_zones=""; proven_domains=""; off_reason="$1"
    _localnames_make
}

# localnames_reloaded: called wherever Unbound has reloaded, which drops its
# forwards and brings its own zones back: the supervisor makes them again
# at once.
localnames_reloaded() {
    true > "$RUN/localnames.reload"
    wake_daemon || :
}

# localnames_domains: the announced domains proven local, for options.conf.
localnames_domains() { _localnames_load; printf '%s\n' "$saved_proven"; }

# localnames_info: one line for ctl.sh diag.
localnames_info() {
    local text domain
    _localnames_load
    if ! unbound_running; then text="off (Unbound is not running)"
    elif [ -n "$saved_servers" ]; then text="asking $saved_servers for $saved_zones"
    else text="off (${saved_reason:-not looked at yet})"
    fi
    if [ -n "$saved_announced" ]; then
        text="$text; announced:"
        glob_off
        for domain in $saved_announced; do text="$text $domain ($(_domain_verdict "$domain"))"; done
        glob_back
    fi
    printf 'local names: %s\n' "$text"
}

# _domain_verdict DOMAIN: what became of an announced domain, in a few words.
_domain_verdict() {
    if ! _is_plain_name "$1"; then echo "not a plain name"; return 0; fi
    if _under_fixed_zone "$plain_name"; then echo "a local name already"; return 0; fi
    case " $saved_proven | $saved_checked " in
        *" $plain_name "*"|"*) echo forwarded ;;
        *" $plain_name:0 "*) echo "not proven local" ;;
        *" $plain_name:1 "*) echo "proven local" ;;
        *) echo "not checked" ;;
    esac
}

# --- inside ---------------------------------------------------------------------

# One look works on three states, each a list of zones and the servers they go
# to; the functions below hand them on in these variables:
#   $saved_...    what run/localnames says, from the last look
#   $current_...  what Unbound forwards now
#   $wanted_...   what it should forward on this network (none: nothing)
# and on what is known of the network ($zones_net, its id): the domains it
# announced ($announced_domains), those asked about and what came out
# ($checked_domains, "NAME:1" for a local one), the local ones among them
# ($proven_domains), and why nothing is forwarded ($off_reason).
# $zones_changed and $zones_failed say how the changes went.

# _localnames_load: run/localnames in $saved_*, and as written in $saved_text.
# Builtins only.
_localnames_load() {
    local line
    saved_servers=""; saved_zones=""; saved_proven=""; saved_reason=""
    saved_net=""; saved_announced=""; saved_checked=""; saved_rebind=""; saved_text=""
    [ -f "$LOCALNAMES_STATE" ] || return 0
    while IFS= read -r line; do
        case "$line" in
            servers=*) saved_servers="${line#*=}" ;;
            zones=*) saved_zones="${line#*=}" ;;
            domain=*) saved_proven="${line#*=}" ;;
            reason=*) saved_reason="${line#*=}" ;;
            net=*) saved_net="${line#*=}" ;;
            domains=*) saved_announced="${line#*=}" ;;
            checked=*) saved_checked="${line#*=}" ;;
            rebind=*) saved_rebind="${line#*=}" ;;
        esac
    done < "$LOCALNAMES_STATE"
    _localnames_text "$saved_servers" "$saved_zones" "$saved_proven" "$saved_reason" \
        "$saved_net" "$saved_announced" "$saved_checked" "$saved_rebind"
    saved_text="$state_text"
}

# _localnames_text SERVERS ZONES DOMAIN REASON NET DOMAINS CHECKED REBIND: the
# state file's text, in $state_text.
_localnames_text() {
    state_text="servers=$1${NL}zones=$2${NL}domain=$3${NL}reason=$4${NL}net=$5${NL}domains=$6${NL}checked=$7${NL}rebind=$8"
}

# _localnames_save SERVERS ZONES DOMAIN REASON: run/localnames, with what is
# known of the network ($zones_net ...), written only when it changes.
_localnames_save() {
    _localnames_text "$1" "$2" "$3" "$4" "$zones_net" "$announced_domains" "$checked_domains" "$rebind_done_for"
    [ "$state_text" = "$saved_text" ] && return 0
    printf '%s\n' "$state_text" > "$LOCALNAMES_STATE.tmp" && mv -f "$LOCALNAMES_STATE.tmp" "$LOCALNAMES_STATE"
    saved_text="$state_text"
}

# _localnames_begin [force]: what is applied now, from run/localnames: Unbound
# forwards $current_zones to $current_servers. One that did not take every
# change last time is given all of them again ($current_servers "?"). So is a
# reloaded or new Unbound ("force"), which forwards nothing, unless a pass has
# made the zones again since: Clear DNS cache marks its reload before it and
# again once Unbound answers, and a pass in between makes every zone on the
# reloaded Unbound. Every zone that goes is still put back and removed, which
# costs nothing where it is not there.
_localnames_begin() {
    zones_loaded=1
    _localnames_load
    current_zones="$saved_zones"; current_servers="$saved_servers"; flush_mode="${1:-}"
    [ "$flush_mode" = force ] && current_servers="?"
    [ "${zones_incomplete:-0}" = 1 ] && current_servers="?"
    zones_incomplete=0
    zones_net="$saved_net"; announced_domains="$saved_announced"; checked_domains="$saved_checked"; rebind_done_for="$saved_rebind"
    # Other addresses, whatever this look is for: Android makes a new Wi-Fi the
    # default network only once it has checked it, often some seconds after they
    # came. So localnames_tick looks on each pass until one would have come by
    # itself: while a network comes up, they can come 2 s apart.
    net_key
    if [ "$address_key" != "${zones_address_key:-}" ]; then
        zones_address_key="$address_key"; zones_look_until=$((uptime + poll_every))
    fi
    zones_in_fallback=0; [ -f "$RUN/netdns" ] && zones_in_fallback=1
}

# _unbound_gone: the supervisor's Unbound has exited. Nothing more is asked of
# it, so its restart is not held up; that start applies everything again.
_unbound_gone() { ! child_alive; }

# _is_builtin_zone ZONE: one of Unbound's own zones.
_is_builtin_zone() { case " $LOCAL_BUILTIN " in *" $1 "*) return 0 ;; esac; return 1; }

# _builtin_zone_back ZONE: Unbound answers ZONE itself again, if it is one of
# its own.
_builtin_zone_back() { ! _is_builtin_zone "$1" || [ "$(ubctl local_zone "$1" static 2>/dev/null)" = ok ]; }

# _leave_custom_conf_zones: $wanted_zones and $current_zones without the zones
# custom.conf sets up itself, and those in $custom_conf_zones.
_leave_custom_conf_zones() {
    custom_conf_zones="$(custom_zones)"
    [ -n "$custom_conf_zones" ] || return 0
    _without_custom_conf_zones "$wanted_zones"; wanted_zones="$zones_left"
    _without_custom_conf_zones "$current_zones"; current_zones="$zones_left"
}

# _without_custom_conf_zones ZONES: those that custom.conf does not set up
# itself, in $zones_left.
_without_custom_conf_zones() {
    local zone
    zones_left=""
    for zone in $1; do
        case "$custom_conf_zones " in *" $zone "*) ;; *) _list_add zones_left "$zone" ;; esac
    done
}

# _is_plain_name NAME: NAME (lowercase) is a plain name, one to four labels of
# letters, digits and "-" (not first or last in a label), not under arpa.
# In $plain_name without a final dot.
_is_plain_name() {
    local rest labels label
    plain_name="${1%.}"
    case "$plain_name" in
        ''|*[!a-z0-9.-]*|.*|*.|*..*|-*|*-|*.-*|*-.*|arpa|*.arpa) return 1 ;;
    esac
    rest="$plain_name"; labels=1
    while :; do
        label="${rest%%.*}"
        [ "${#label}" -le 63 ] || return 1
        case "$rest" in *.*) rest="${rest#*.}"; labels=$((labels + 1)) ;; *) break ;; esac
    done
    [ "$labels" -le 4 ]
}

# _under_fixed_zone NAME: NAME is one of the fixed zones, or under one.
_under_fixed_zone() {
    local zone
    for zone in $LOCAL_FIXED; do
        case ".$1." in *".$zone") return 0 ;; esac
    done
    return 1
}

# _list_without LIST WORD: LIST without WORD, in $list_without.
_list_without() {
    local word
    list_without=""
    for word in $1; do [ "$word" = "$2" ] || _list_add list_without "$word"; done
}

# _list_add NAME WORD: WORD at the end of the space-separated list in $NAME.
_list_add() { eval "$1=\"\${$1:+\$$1 }\$2\""; }

# _prove_domains_local: the announced domains ($announced_domains) to forward,
# in $proven_domains: plain names not under a fixed zone, the first four, each
# only once the running Unbound proves with DNSSEC that it does not exist on the
# internet. Never with DNSSEC off in Settings, nor in the network DNS fallback,
# where Unbound asks the network's servers instead. The answer is kept for the
# network ($checked_domains); without one (no answer, SERVFAIL), it is asked
# again at the next look.
_prove_domains_local() {
    local seen count domain
    proven_domains=""
    [ -n "$announced_domains" ] && [ "$zones_in_fallback" = 0 ] || return 0
    setting_var DNSSEC 1
    [ "$setting_value" = 1 ] || return 0
    seen=""; count=0
    glob_off
    for domain in $announced_domains; do
        _is_plain_name "$domain" || continue
        domain="$plain_name"
        case " $seen " in *" $domain "*) continue ;; esac
        seen="$seen $domain"
        _under_fixed_zone "$domain" && continue
        count=$((count + 1))
        [ "$count" -le 4 ] || break
        case " $checked_domains " in
            *" $domain:1 "*) _list_add proven_domains "$domain"; continue ;;
            *" $domain:0 "*) continue ;;
        esac
        # Stopping, or Unbound gone: its restart is not held up.
        { stopping || _unbound_gone; } && break
        # Not asked while Unbound cannot resolve (health_tick): it would only
        # wait for its timeout. The next look once it resolves asks.
        [ "${cannot_resolve:-0}" = 1 ] || _prove_domain "$domain"
    done
    glob_back
}

# _prove_domain DOMAIN: ask ("dropexec prove": NXDOMAIN with the AD bit, "3 1");
# what came out goes into $checked_domains, and $proven_domains if it is local.
_prove_domain() {
    # Proven by Unbound's own resolving, not through a forward to the servers of
    # a network before. One that cannot be removed stays as it is, not proven
    # this time: _localnames_make tries again, as for any zone that goes.
    case " $current_zones " in
        *" $1. "*)
            [ "$(ubctl forward_remove +i "$1." 2>/dev/null)" = ok ] || return 0
            ubctl flush_zone "$1." >/dev/null 2>&1
            _list_without "$current_zones" "$1."; current_zones="$list_without" ;;
    esac
    case "$("$BIN/dropexec" prove "$DL_UID" "$DL_UID" "$UB_UID" "$UB_PORT" "$1" \
            "${UNBOUND_PROBE_TIMEOUT:-10}" 2>/dev/null)" in
        "3 1") _list_add checked_domains "$1:1"; _list_add proven_domains "$1" ;;
        [03]" "[01]) _list_add checked_domains "$1:0" ;;
    esac
}

# _options_name_domains: options.conf names every domain in $proven_domains
# (private-domain).
_options_name_domains() {
    local named line domain
    [ -f "$OPTIONS_CONF" ] || return 1
    named=" "
    while IFS= read -r line; do
        case "$line" in
            *"private-domain: \""*\"*) line="${line#*\"}"; named="$named${line%%\"*} " ;;
        esac
    done < "$OPTIONS_CONF"
    for domain in $proven_domains; do
        case "$named" in *" $domain "*) ;; *) return 1 ;; esac
    done
}

# _let_domains_answer_locally: with rebind protection on, Unbound drops local
# addresses from answers, except for the domains options.conf names, which it
# reads only at a start or a reload ("set_option private-domain" is taken but
# not used). An announced domain proven local that it does not name yet is
# written there, and Unbound reloaded: once for that network and its domains,
# and only while no settings change or list update runs (they reload Unbound
# themselves; else the next look tries again). Unbound then forwards nothing, as
# after any reload. Returns 1 when Unbound did not come back from it (the
# supervisor starts it again).
_let_domains_answer_locally() {
    local result
    [ -n "$proven_domains" ] || return 0
    setting_var REBIND_PROTECT 0
    [ "$setting_value" = 1 ] || return 0
    _options_name_domains && return 0
    [ "$rebind_done_for" != "$zones_net $proven_domains" ] || return 0
    lock apply || return 0
    if ! lock update; then unlock apply; return 0; fi
    rebind_done_for="$zones_net $proven_domains"
    # Kept first: options.conf takes the domains from there.
    _localnames_save "$saved_servers" "$current_zones" "$proven_domains" ""
    write_options_conf
    stats_bank                          # a reload zeroes Unbound's counters
    reload_unbound; result=$?
    if [ "$result" = 0 ]; then
        blocklist_keep blocklist.good
        rm -f "$RUN/cache.max" "$RUN/localnames.reload"
        current_zones=""; current_servers=""; flush_mode=force
        log "local names: Unbound reloaded, so that $proven_domains may answer with local addresses (rebind protection)"
    fi
    unlock update
    unlock apply
    [ "$result" = 0 ]
}

# _localnames_make: Unbound to forward $wanted_zones to $wanted_servers (none:
# nothing), from $current_zones to $current_servers. A static zone beats a
# forward, so a call that fails never leaves a zone open to the internet: the
# forward is made before Unbound's own zone is lifted, and the zone is put back
# before the forward goes. A zone custom.conf sets up itself is left alone. Each
# change is logged once, and kept in run/localnames.
_localnames_make() {
    zones_loaded=0
    if ! _let_domains_answer_locally; then
        _localnames_save "$saved_servers" "$current_zones" "$proven_domains" "$off_reason"
        return 0
    fi
    _leave_custom_conf_zones
    # What the next three do: $zones_now, the zones Unbound forwards then;
    # $zones_changed, 1 when there was anything to do; $zones_failed, 1 when it
    # did not take every change. They fail once that Unbound is gone: the next
    # one is told everything again.
    zones_now=""; zones_changed=0; zones_failed=0
    _forward_wanted_zones && _drop_other_zones && _flush_zones || return 0
    # Kept first ($saved_* stay as they were): a change logged is all done.
    _localnames_save "$wanted_servers" "$zones_now" "$proven_domains" "$off_reason"
    _log_zones
    [ "$zones_failed" = 1 ] || return 0
    # Tried again at the next maintenance pass, with every forward.
    zones_incomplete=1
    ! unbound_running || log "local names: Unbound did not take every change; trying again at the next check"
}

# _forward_wanted_zones: forward each of $wanted_zones that is not forwarded to
# these servers yet.
_forward_wanted_zones() {
    local zone is_new
    for zone in $wanted_zones; do
        is_new=1
        case " $current_zones " in *" $zone "*) is_new=0 ;; esac
        if [ "$is_new" = 0 ] && [ "$wanted_servers" = "$current_servers" ]; then
            _list_add zones_now "$zone"
            continue
        fi
        zones_changed=1
        # shellcheck disable=SC2086  # one server per word
        if [ "$(ubctl forward_add +i "$zone" $wanted_servers 2>/dev/null)" = ok ]; then
            _list_add zones_now "$zone"
            # After a failed change ("?"), the lift is made again.
            if [ "$is_new" = 1 ] || [ "$current_servers" = "?" ]; then
                _lift_builtin_zone "$zone" || return 1
            fi
        else
            ! _unbound_gone || return 1
            zones_failed=1
            # As it was (tried again); a new one stays Unbound's own.
            [ "$is_new" = 1 ] || _list_add zones_now "$zone"
        fi
    done
}

# _lift_builtin_zone ZONE: Unbound stops answering ZONE itself, if it is one of
# its own, which shadows the forward made just before. Not while a reload from
# elsewhere may have dropped that forward: the next pass makes every zone again
# after it. Fails when Unbound is gone.
_lift_builtin_zone() {
    _is_builtin_zone "$1" && [ ! -f "$RUN/localnames.reload" ] || return 0
    if [ "$(ubctl local_zone_remove "$1" 2>/dev/null)" = ok ]; then
        [ -f "$RUN/localnames.reload" ] || return 0
        # Marked just before the lift: the reload may have landed first, and the
        # lift taken the reloaded Unbound's own zone, which nothing forwards.
        # Put back until the next pass makes every zone again.
        _builtin_zone_back "$1" && return 0
    fi
    zones_failed=1
    ! _unbound_gone
}

# _drop_other_zones: stop forwarding what is not among $wanted_zones.
_drop_other_zones() {
    local zone
    for zone in $current_zones; do
        case " $wanted_zones " in *" $zone "*) continue ;; esac
        zones_changed=1
        # Unbound's own zone first: it shadows the forward, which goes next.
        if ! _builtin_zone_back "$zone" || [ "$(ubctl forward_remove +i "$zone" 2>/dev/null)" != ok ]; then
            ! _unbound_gone || return 1
            zones_failed=1; _list_add zones_now "$zone"
        fi
    done
}

# _flush_zones: after any change, and on a new network, every local zone is
# flushed, so no answer from another network's servers (or, from the internet,
# while not forwarded) is served.
_flush_zones() {
    local zone
    [ "$zones_changed" = 1 ] || [ "$flush_mode" = force ] || return 0
    for zone in $wanted_zones; do
        ubctl flush_zone "$zone" >/dev/null 2>&1 || ! _unbound_gone || return 1
    done
    for zone in $saved_zones; do
        case " $wanted_zones " in *" $zone "*) continue ;; esac
        ubctl flush_zone "$zone" >/dev/null 2>&1 || ! _unbound_gone || return 1
    done
}

# _log_zones: say it, if whom Unbound asks, for what or why not is new.
_log_zones() {
    local zone names
    if [ -n "$wanted_zones" ]; then
        [ "$wanted_servers $wanted_zones" != "$saved_servers $saved_zones" ] || return 0
        names=""
        for zone in $LOCAL_FIXED $proven_domains; do
            zone="${zone%.}."
            case "$custom_conf_zones " in *" $zone "*) ;; *) names="$names $zone" ;; esac
        done
        log "local names: asking $wanted_servers for$names and the private reverse zones"
    elif [ -n "$saved_zones" ] || [ "$off_reason" != "$saved_reason" ]; then
        log "local names: off ($off_reason)"
    fi
}
