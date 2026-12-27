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
LN_STATE="$RUN/localnames"

# net_key: sets _nk to a fingerprint of the phone's addresses (IPv6 from
# if_inet6, IPv4 "host LOCAL" ones from fib_trie). It changes when the network
# does, and it is cheap: shell builtins only, no process, so the supervisor
# can call it every pass instead of "dumpsys connectivity".
net_key() {
    _nk=""
    _nk_prev=""
    if [ -r "${UNBOUND_IF_INET6:-/proc/net/if_inet6}" ]; then
        while IFS= read -r _nk_l; do _nk="$_nk$_nk_l;"; done < "${UNBOUND_IF_INET6:-/proc/net/if_inet6}"
    fi
    if [ -r "${UNBOUND_FIB_TRIE:-/proc/net/fib_trie}" ]; then
        while IFS= read -r _nk_l; do
            case "$_nk_l" in
                *"/32 host LOCAL"*) _nk="$_nk${_nk_prev#*-- };" ;;
                *"|-- "*) _nk_prev="$_nk_l" ;;
            esac
        done < "${UNBOUND_FIB_TRIE:-/proc/net/fib_trie}"
    fi
}

# --- the supervisor's side --------------------------------------------------------

# localnames_tick: once per supervisor pass, while Unbound runs. Starts no
# process unless the network may have changed: the phone's addresses did
# (net_key), and on the pass after that too (Android makes a new Wi-Fi the
# default network only once it has checked it, often after its addresses
# came), at each maintenance pass (a switch between Wi-Fi and mobile data
# can keep every address), in or out of the network DNS fallback; or
# after a reload or a start, or when the switch changed.
localnames_tick() {
    stopping && return 0
    if [ -f "$RUN/localnames.reload" ]; then
        localnames_apply force
        return 0
    fi
    setting_var LOCAL_NAMES 1
    _lt_w=""
    read -r _lt_w 2>/dev/null < "$RUN/localnames.want"
    # shellcheck disable=SC2154  # setting_value is set by setting_var (common.sh)
    if [ "$setting_value" != "$_lt_w" ] || [ "${_maint:-0}" = 1 ]; then
        localnames_apply
        return 0
    fi
    [ "$setting_value" = 1 ] || return 0              # off, and put back when it was turned off
    if [ "${_ln_again:-0}" = 1 ]; then
        _ln_again=0
        localnames_apply
        return 0
    fi
    _lt_fb=0; [ -f "$RUN/netdns" ] && _lt_fb=1
    if [ "$_lt_fb" != "${_ln_fb:-0}" ]; then
        localnames_apply
        return 0
    fi
    net_key
    [ "$_nk" = "${_ln_key:-}" ] && return 0
    localnames_apply
    _ln_again=1
}

# localnames_apply [force]: make Unbound forward what it should now, for
# the default network as "dumpsys connectivity" has it (netdns_read).
# "force": Unbound was just reloaded or started, so every zone is made
# again (_ln_begin), and what it answered for these names meanwhile is
# flushed.
localnames_apply() {
    [ "${1:-}" = force ] && rm -f "$RUN/localnames.reload"
    _ln_begin "${1:-}"
    setting_var LOCAL_NAMES 1
    _la_want="$setting_value"
    _la_lw=""
    read -r _la_lw 2>/dev/null < "$RUN/localnames.want"
    [ "$_la_lw" = "$_la_want" ] || echo "$_la_want" > "$RUN/localnames.want"
    if [ "$_la_want" != 1 ]; then
        localnames_off "turned off in Settings"
        return 0
    fi
    netdns_read
    if [ -z "$_nd_net" ]; then
        localnames_off "no network"
        return 0
    fi
    # What is known of a network holds for that network only.
    # Its servers may have the same addresses as the last network's (two
    # routers at 192.168.1.1), so its names are flushed either way.
    if [ "$_nd_net" != "$_la_net" ]; then
        _la_net="$_nd_net"; _la_checked=""; _la_flush=force
    fi
    _la_ann=""
    [ -z "$_nd_domains" ] || _la_ann="$(printf '%s' "$_nd_domains" | tr 'A-Z' 'a-z')"
    # shellcheck disable=SC2154  # _nd_vpn is set by netdns_read (fallback.sh)
    if [ "$_nd_lan" != 1 ]; then
        # shellcheck disable=SC2154  # _nd_tr is set by netdns_read (fallback.sh)
        if [ "$_nd_vpn" = 1 ]; then localnames_off VPN
        else
            case " $_nd_tr " in
                *" CELLULAR "*) localnames_off "mobile data" ;;
                "  ") localnames_off "Android did not list this network's type" ;;
                *[!A-Z_\ ]*) localnames_off "not Wi-Fi or Ethernet" ;;
                *) localnames_off "not Wi-Fi or Ethernet: $_nd_tr" ;;
            esac
        fi
        return 0
    fi
    if [ -z "$_nd_dns" ]; then
        localnames_off "no DNS servers for this network"
        return 0
    fi
    _la_srv="$_nd_dns"; _la_why=""
    _ln_judge
    _la_zones="$LOCAL_FIXED $LOCAL_REVERSE"
    for _la_d in $_la_dom; do _la_zones="$_la_zones $_la_d."; done
    _ln_make
}

# localnames_off REASON: Unbound forwards none of the local zones, and
# answers for home.arpa and the private reverse zones itself again, as
# without this feature.
localnames_off() {
    [ "${_la_ctx:-0}" = 1 ] || _ln_begin
    _la_srv=""; _la_zones=""; _la_dom=""; _la_why="$1"
    _ln_make
}

# localnames_reloaded: called wherever Unbound has reloaded, which drops its
# forwards and brings its own zones back: the supervisor makes them again
# at once.
localnames_reloaded() {
    true > "$RUN/localnames.reload"
    wake_daemon || :
}

# localnames_domains: the announced domains proven local, for options.conf.
localnames_domains() { _ln_load; printf '%s\n' "$_ls_domain"; }

# localnames_info: one line for ctl.sh diag.
localnames_info() {
    _ln_load
    if ! unbound_running; then _li="off (Unbound is not running)"
    elif [ -n "$_ls_servers" ]; then _li="asking $_ls_servers for $_ls_zones"
    else _li="off (${_ls_reason:-not looked at yet})"
    fi
    if [ -n "$_ls_domains" ]; then
        _li="$_li; announced:"
        # Split without expanding: an announced "*" is text, not file names.
        case "$-" in *f*) _li_nog=1 ;; *) _li_nog=0; set -f ;; esac
        for _li_d in $_ls_domains; do
            if ! _ln_plain "$_li_d"; then _li_v="not a plain name"
            elif _ln_covered "$_lp"; then _li_v="a local name already"
            else
                case " $_ls_domain | $_ls_checked " in
                    *" $_lp "*"|"*) _li_v=forwarded ;;
                    *" $_lp:0 "*) _li_v="not proven local" ;;
                    *" $_lp:1 "*) _li_v="proven local" ;;
                    *) _li_v="not checked" ;;
                esac
            fi
            _li="$_li $_li_d ($_li_v)"
        done
        [ "$_li_nog" = 1 ] || set +f
    fi
    printf 'local names: %s\n' "$_li"
}

# --- inside ---------------------------------------------------------------------

# _ln_load: run/localnames in _ls_*, and as written in _ls_text (builtins
# only).
_ln_load() {
    _ls_servers=""; _ls_zones=""; _ls_domain=""; _ls_reason=""
    _ls_net=""; _ls_domains=""; _ls_checked=""; _ls_rebind=""; _ls_text=""
    [ -f "$LN_STATE" ] || return 0
    while IFS= read -r _ls_l; do
        case "$_ls_l" in
            servers=*) _ls_servers="${_ls_l#*=}" ;;
            zones=*) _ls_zones="${_ls_l#*=}" ;;
            domain=*) _ls_domain="${_ls_l#*=}" ;;
            reason=*) _ls_reason="${_ls_l#*=}" ;;
            net=*) _ls_net="${_ls_l#*=}" ;;
            domains=*) _ls_domains="${_ls_l#*=}" ;;
            checked=*) _ls_checked="${_ls_l#*=}" ;;
            rebind=*) _ls_rebind="${_ls_l#*=}" ;;
        esac
    done < "$LN_STATE"
    _ln_text "$_ls_servers" "$_ls_zones" "$_ls_domain" "$_ls_reason" \
        "$_ls_net" "$_ls_domains" "$_ls_checked" "$_ls_rebind"
    _ls_text="$_lt"
}

# _ln_text SERVERS ZONES DOMAIN REASON NET DOMAINS CHECKED REBIND: the
# state file's text, in $_lt.
_ln_text() {
    _lt="servers=$1${NL}zones=$2${NL}domain=$3${NL}reason=$4${NL}net=$5${NL}domains=$6${NL}checked=$7${NL}rebind=$8"
}

# _ln_save SERVERS ZONES DOMAIN REASON: run/localnames, with what is known
# of the network ($_la_net ...), written only when it changes.
_ln_save() {
    _ln_text "$1" "$2" "$3" "$4" "$_la_net" "$_la_ann" "$_la_checked" "$_la_rebind"
    [ "$_lt" = "$_ls_text" ] && return 0
    printf '%s\n' "$_lt" > "$LN_STATE.tmp" && mv -f "$LN_STATE.tmp" "$LN_STATE"
    _ls_text="$_lt"
}

# _ln_begin [force]: what is applied now, from run/localnames: Unbound
# forwards $_la_have to $_la_hsrv. One that did not take every change last
# time is given all of them again ($_la_hsrv "?"). So is a reloaded or new
# Unbound ("force"), which forwards nothing, unless a pass has made the
# zones again since: Clear DNS cache marks its reload before it and again
# once Unbound answers, and a pass in between makes every zone on the
# reloaded Unbound. Every zone that goes is still put back and removed,
# which costs nothing where it is not there.
_ln_begin() {
    _la_ctx=1
    _ln_load
    _la_have="$_ls_zones"; _la_hsrv="$_ls_servers"; _la_flush="${1:-}"
    [ "$_la_flush" = force ] && _la_hsrv="?"
    [ "${_ln_dirty:-0}" = 1 ] && _la_hsrv="?"
    _ln_dirty=0
    _la_net="$_ls_net"; _la_ann="$_ls_domains"; _la_checked="$_ls_checked"; _la_rebind="$_ls_rebind"
    net_key; _ln_key="$_nk"
    _ln_fb=0; [ -f "$RUN/netdns" ] && _ln_fb=1
}

# _ln_gone: the supervisor's Unbound has exited. Nothing more is asked of
# it, so its restart is not held up; that start applies everything again.
_ln_gone() { ! child_alive; }

# _ln_builtin ZONE: one of Unbound's own zones.
_ln_builtin() { case " $LOCAL_BUILTIN " in *" $1 "*) return 0 ;; esac; return 1; }

# _ln_back ZONE: Unbound answers ZONE itself again, if it is one of its own.
_ln_back() { ! _ln_builtin "$1" || [ "$(ubctl local_zone "$1" static 2>/dev/null)" = ok ]; }

# _ln_user: $_la_zones and $_la_have without the zones custom.conf sets up
# itself, and those in $_lm_user.
_ln_user() {
    _lm_user="$(custom_zones)"
    [ -n "$_lm_user" ] || return 0
    _lu_z=""; _lu_h=""
    for _lu_w in $_la_zones; do case "$_lm_user " in *" $_lu_w "*) ;; *) _lu_z="${_lu_z:+$_lu_z }$_lu_w" ;; esac; done
    for _lu_w in $_la_have; do case "$_lm_user " in *" $_lu_w "*) ;; *) _lu_h="${_lu_h:+$_lu_h }$_lu_w" ;; esac; done
    _la_zones="$_lu_z"; _la_have="$_lu_h"
}

# _ln_plain NAME: NAME (lowercase) is a plain name, one to four labels of
# letters, digits and "-" (not first or last in a label), not under arpa.
# In $_lp without a final dot.
_ln_plain() {
    _lp="${1%.}"
    case "$_lp" in ""|*[!a-z0-9.-]*|.*|*.|*..*|-*|*-|*.-*|*-.*|arpa|*.arpa) return 1 ;; esac
    _lpr="$_lp"; _lpn=1
    while :; do
        _lpl="${_lpr%%.*}"
        [ "${#_lpl}" -le 63 ] || return 1
        case "$_lpr" in *.*) _lpr="${_lpr#*.}"; _lpn=$((_lpn + 1)) ;; *) break ;; esac
    done
    [ "$_lpn" -le 4 ]
}

# _ln_covered NAME: NAME is one of the fixed zones, or under one.
_ln_covered() {
    for _lc in $LOCAL_FIXED; do
        case ".$1." in *".$_lc") return 0 ;; esac
    done
    return 1
}

# _ln_without LIST WORD: LIST without WORD, in $_lw.
_ln_without() {
    _lw=""
    for _lw_z in $1; do [ "$_lw_z" = "$2" ] || _lw="${_lw:+$_lw }$_lw_z"; done
}

# _ln_judge: the announced domains ($_la_ann) to forward, in $_la_dom: plain
# names not under a fixed zone, the first four, each only once the running
# Unbound proves with DNSSEC that it does not exist on the internet
# ("dropexec prove": NXDOMAIN with the AD bit). Never with DNSSEC off in
# Settings, nor in the network DNS fallback, where Unbound asks the
# network's servers instead. The answer is kept for the network; without
# one (no answer, SERVFAIL), it is asked again at the next look.
_ln_judge() {
    _la_dom=""
    [ -n "$_la_ann" ] && [ "$_ln_fb" = 0 ] || return 0
    setting_var DNSSEC 1
    [ "$setting_value" = 1 ] || return 0
    _lj_seen=""; _lj_n=0
    case "$-" in *f*) _lj_nog=1 ;; *) _lj_nog=0; set -f ;; esac
    for _lj_d in $_la_ann; do
        _ln_plain "$_lj_d" || continue
        case " $_lj_seen " in *" $_lp "*) continue ;; esac
        _lj_seen="$_lj_seen $_lp"
        _ln_covered "$_lp" && continue
        _lj_n=$((_lj_n + 1))
        [ "$_lj_n" -le 4 ] || break
        case " $_la_checked " in
            *" $_lp:1 "*) _la_dom="${_la_dom:+$_la_dom }$_lp"; continue ;;
            *" $_lp:0 "*) continue ;;
        esac
        # Stopping, or Unbound gone: its restart is not held up.
        { stopping || _ln_gone; } && break
        # Not asked while Unbound cannot resolve (health_tick): it would
        # only wait for its timeout. The next look once it resolves asks.
        [ "${_h_down:-0}" = 1 ] && continue
        # Proven by Unbound's own resolving, not through a forward to the
        # servers of a network before. One that cannot be removed stays as
        # it is, not proven this time: _ln_make tries again, as for any
        # zone that goes.
        case " $_la_have " in
            *" $_lp. "*)
                [ "$(ubctl forward_remove +i "$_lp." 2>/dev/null)" = ok ] || continue
                ubctl flush_zone "$_lp." >/dev/null 2>&1
                _ln_without "$_la_have" "$_lp."; _la_have="$_lw" ;;
        esac
        _lj_r="$("$BIN/dropexec" prove "$DL_UID" "$DL_UID" "$UB_UID" "$UB_PORT" "$_lp" \
            "${UNBOUND_PROBE_TIMEOUT:-10}" 2>/dev/null)"
        case "$_lj_r" in
            "3 1") _la_checked="${_la_checked:+$_la_checked }$_lp:1"; _la_dom="${_la_dom:+$_la_dom }$_lp" ;;
            [03]" "[01]) _la_checked="${_la_checked:+$_la_checked }$_lp:0" ;;
        esac
    done
    [ "$_lj_nog" = 1 ] || set +f
}

# _ln_named: options.conf names every domain in $_la_dom (private-domain).
_ln_named() {
    [ -f "$OPTIONS_CONF" ] || return 1
    _ln_n=" "
    while IFS= read -r _ln_l; do
        case "$_ln_l" in
            *"private-domain: \""*\"*) _ln_l="${_ln_l#*\"}"; _ln_n="$_ln_n${_ln_l%%\"*} " ;;
        esac
    done < "$OPTIONS_CONF"
    for _ln_d in $_la_dom; do
        case "$_ln_n" in *" $_ln_d "*) ;; *) return 1 ;; esac
    done
}

# _ln_rebind: with rebind protection on, Unbound drops local addresses from
# answers, except for the domains options.conf names, which it reads only
# at a start or a reload ("set_option private-domain" is taken but not
# used). An announced domain proven local that it does not name yet is
# written there, and Unbound reloaded: once for that network and its
# domains, and only while no settings change or list update runs (they
# reload Unbound themselves; else the next look tries again). Unbound then
# forwards nothing, as after any reload. Returns 1 when Unbound did not
# come back from it (the supervisor starts it again).
_ln_rebind() {
    [ -n "$_la_dom" ] || return 0
    setting_var REBIND_PROTECT 0
    [ "$setting_value" = 1 ] || return 0
    _ln_named && return 0
    [ "$_la_rebind" != "$_la_net $_la_dom" ] || return 0
    lock apply || return 0
    if ! lock update; then unlock apply; return 0; fi
    _la_rebind="$_la_net $_la_dom"
    # Kept first: options.conf takes the domains from there.
    _ln_save "$_ls_servers" "$_la_have" "$_la_dom" ""
    write_options_conf
    stats_bank                          # a reload zeroes Unbound's counters
    reload_unbound; _ln_r=$?
    if [ "$_ln_r" = 0 ]; then
        blocklist_keep blocklist.good
        rm -f "$RUN/cache.max" "$RUN/localnames.reload"
        _la_have=""; _la_hsrv=""; _la_flush=force
        log "local names: Unbound reloaded, so that $_la_dom may answer with local addresses (rebind protection)"
    fi
    unlock update
    unlock apply
    [ "$_ln_r" = 0 ]
}

# _ln_make: Unbound to forward $_la_zones to $_la_srv (none: nothing), from
# $_la_have to $_la_hsrv. A static zone beats a forward, so a call that
# fails never leaves a zone open to the internet: the forward is made before
# Unbound's own zone is lifted, and the zone is put back before the forward
# goes. A zone custom.conf sets up itself is left alone. After any change
# (and on a new network) every local zone is flushed, so no answer from
# another network's servers (or, from the internet, while not forwarded) is
# served. Each change is logged once, and kept in run/localnames.
_ln_make() {
    _la_ctx=0
    if ! _ln_rebind; then
        _ln_save "$_ls_servers" "$_la_have" "$_la_dom" "$_la_why"
        return 0
    fi
    _la_now=""; _la_err=0; _la_chg=0
    _ln_user
    for _lm_z in $_la_zones; do
        _lm_lift=0
        case " $_la_have " in
            *" $_lm_z "*)
                if [ "$_la_srv" = "$_la_hsrv" ]; then
                    _la_now="${_la_now:+$_la_now }$_lm_z"
                    continue
                fi
                # After a failed change, the lift is made again.
                [ "$_la_hsrv" = "?" ] && _lm_lift=1
                _lm_new=0 ;;
            *) _lm_new=1; _lm_lift=1 ;;
        esac
        _la_chg=1
        # shellcheck disable=SC2086  # one server per word
        if [ "$(ubctl forward_add +i "$_lm_z" $_la_srv 2>/dev/null)" = ok ]; then
            _la_now="${_la_now:+$_la_now }$_lm_z"
            # Forwarded first: Unbound's own zone shadows it until it is
            # lifted. Not while a reload from elsewhere may have dropped the
            # forward: the next pass makes every zone again after it.
            if [ "$_lm_lift" = 1 ] && _ln_builtin "$_lm_z" && [ ! -f "$RUN/localnames.reload" ]; then
                if [ "$(ubctl local_zone_remove "$_lm_z" 2>/dev/null)" != ok ]; then
                    _ln_gone && return 0
                    _la_err=1
                elif [ -f "$RUN/localnames.reload" ] && ! _ln_back "$_lm_z"; then
                    # Marked just before the lift: the reload may have
                    # landed first, and the lift taken the reloaded
                    # Unbound's own zone, which nothing forwards. Put back
                    # until the next pass makes every zone again.
                    _ln_gone && return 0
                    _la_err=1
                fi
            fi
        else
            _ln_gone && return 0
            _la_err=1
            # As it was (tried again); a new one stays Unbound's own.
            [ "$_lm_new" = 1 ] || _la_now="${_la_now:+$_la_now }$_lm_z"
        fi
    done
    for _lm_z in $_la_have; do
        case " $_la_zones " in *" $_lm_z "*) continue ;; esac
        _la_chg=1
        # Unbound's own zone first: it shadows the forward, which goes next.
        if ! _ln_back "$_lm_z" || [ "$(ubctl forward_remove +i "$_lm_z" 2>/dev/null)" != ok ]; then
            _ln_gone && return 0
            _la_err=1; _la_now="${_la_now:+$_la_now }$_lm_z"
        fi
    done
    if [ "$_la_chg" = 1 ] || [ "$_la_flush" = force ]; then
        for _lm_z in $_la_zones; do ubctl flush_zone "$_lm_z" >/dev/null 2>&1 || ! _ln_gone || return 0; done
        for _lm_z in $_ls_zones; do
            case " $_la_zones " in *" $_lm_z "*) continue ;; esac
            ubctl flush_zone "$_lm_z" >/dev/null 2>&1 || ! _ln_gone || return 0
        done
    fi
    # Kept first ($_ls_* stay as they were): a change logged is all done.
    _ln_save "$_la_srv" "$_la_now" "$_la_dom" "$_la_why"
    if [ -n "$_la_zones" ]; then
        if [ "$_la_srv $_la_zones" != "$_ls_servers $_ls_zones" ]; then
            _lm_s=""
            for _lm_z in $LOCAL_FIXED $_la_dom; do
                case "$_lm_user " in *" ${_lm_z%.}. "*) ;; *) _lm_s="$_lm_s ${_lm_z%.}." ;; esac
            done
            log "local names: asking $_la_srv for$_lm_s and the private reverse zones"
        fi
    elif [ -n "$_ls_zones" ] || [ "$_la_why" != "$_ls_reason" ]; then
        log "local names: off ($_la_why)"
    fi
    if [ "$_la_err" = 1 ]; then
        # Tried again at the next maintenance pass, with every forward.
        _ln_dirty=1
        unbound_running && log "local names: Unbound did not take every change; trying again at the next check"
    fi
}
