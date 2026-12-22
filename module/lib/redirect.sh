# Send every DNS query on the phone to the local Unbound.
# shellcheck shell=sh
#
# nat/OUTPUT -> UNBOUND_DNS: RETURN for exempt uids and NAT64 discovery,
# REDIRECT udp/tcp 53 to APP_PORT for the apps left out of the blocking and
# to UB_PORT for everything else. filter/OUTPUT -> UNBOUND_DOT: REJECT 853 (DNS-over-TLS/QUIC) so
# nothing quietly bypasses the resolver. IPv6 is best effort: kernels without
# IPv6 NAT keep their IPv6 DNS untouched rather than losing DNS altogether,
# unless falling back is off: then filter/OUTPUT -> UNBOUND_DNS6 rejects it
# (the same exemptions RETURN first).

NAT_CHAIN=UNBOUND_DNS
DOT_CHAIN=UNBOUND_DOT
V6_CHAIN=UNBOUND_DNS6
AID_NETWORK_STACK=1073
CAPTIVE_PORTAL_PKGS="com.android.captiveportallogin com.google.android.captiveportallogin"

# RFC 7050 NAT64 prefix discovery: Android asks the network's resolver for
# the AAAA of ipv4only.arpa and only starts 464XLAT (clat) once that DNS64
# resolver answers. On IPv6-only networks (most US carriers) Unbound cannot
# give that answer, so IPv4-only services (GitHub, ...) become unreachable.
# Letting just this one name through reveals nothing about what is browsed.
# Matched in wire format, and only as the question name itself: it must
# start right after the DNS header (IP header + 8 bytes UDP + 12 bytes DNS),
# so no other query can carry these bytes elsewhere to skip Unbound.
NAT64_QNAME='|08|ipv4only|04|arpa|00|'
NAT64_QNAME_LEN=15
NAT64_AT_V4=40          # 20-byte IPv4 header (locally sent packets carry no options)
NAT64_AT_V6=60          # 40-byte IPv6 header

# Unbound itself, Android's network-validation stack and the captive portal
# login app (so "Sign in to network" keeps working).
exempt_uids() {
    echo "$UB_UID"
    echo "$AID_NETWORK_STACK"
    # For each user on the phone: each runs its own copy, with its own uid.
    # The device-encrypted folder first: at boot the supervisor starts before
    # the first unlock, while the other two paths' names are encrypted.
    for _p in $CAPTIVE_PORTAL_PKGS; do
        for _d in "$USERDE"/*/"$_p" "$APPDATA/$_p" "$USERDATA"/*/"$_p"; do
            [ -d "$_d" ] && stat -c %u "$_d" 2>/dev/null
        done
    done
}

# app_uids [PACKAGE]: the uids of the apps left out of the blocking (in
# lists/apps.list), or of PACKAGE, each user's copy, once each. Not those
# below 10000: an app that shares Android's own uid would take all of
# Android with it. One stat for them all.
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

# exempt_list: the exempt uids, once each, on one line, in $_eu, then those
# of the apps left out of the blocking.
exempt_list() {
    _eu="$(exempt_uids | awk '!seen[$0]++' | tr '\n' ' ')"; _eu="${_eu% }"
    [ -s "$APPS" ] || return 0
    _ea="$(app_uids | tr '\n' ' ')"
    [ -z "$_ea" ] || _eu="$_eu; without blocking: ${_ea% }"
}

# exempt_changed: those uids are not the ones our rules were built with
# (another user added or removed, an app installed later or anew, one left
# out of the blocking or taken back). Run on maintenance passes and after
# such a change; leaves the new list in $_eu.
exempt_changed() {
    exempt_list
    _eo=""
    read -r _eo 2>/dev/null < "$RUN/exempt.uids"
    [ "$_eu" != "$_eo" ]
}

_ipt() { "$@" 2>/dev/null; }

# Only our own chains (UNBOUND_DNS, UNBOUND_DOT, UNBOUND_DNS6) and the jumps
# into them are ever created, changed or removed. They never ACCEPT anything:
# a packet is redirected (port 53), rejected (port 853, or 53 over IPv6
# without IPv6 NAT) or handed on to the next rule, so another firewall's
# rules keep working as before.

# _chain_open IPT TABLE CHAIN: CHAIN ready for its rules to be appended. One
# already in place is not emptied: its jump may be live (a hot install's new
# supervisor finds the old one's), and an empty chain sends DNS to the
# network's servers. Its rules, counted in $_old, keep working until
# _chain_close deletes them, once the new ones follow them. Flushed only
# when they cannot be listed. Fails when the chain cannot be had at all.
_chain_open() {
    _old=0
    _ipt "$1" -w -t "$2" -N "$3" && return 0
    if _co_s="$(_ipt "$1" -w -t "$2" -S "$3")"; then
        _co_n=0
        while IFS= read -r _co_l; do
            case "$_co_l" in "-N $3") _co_n=1 ;; "-A $3 "*) _old=$((_old + 1)) ;; esac
        done <<EOF
$_co_s
EOF
        [ "$_co_n" = 1 ] && return 0
        _old=0
    fi
    _ipt "$1" -w -t "$2" -F "$3"
}

# _chain_close IPT TABLE CHAIN: delete the $_old rules _chain_open left in
# front of the new ones, from the last of them up: at each moment a packet
# first meets whole old rules in their order, then all the new ones, so it
# gets what the old chain or the new one would give it, never a mix (an
# exempt uid never reaches an old redirect after losing its old RETURN). A
# rule that cannot be deleted stays, the new ones behind it.
_chain_close() {
    while [ "$_old" -gt 0 ]; do
        _ipt "$1" -w -t "$2" -D "$3" "$_old" || break
        _old=$((_old - 1))
    done
    _old=0
}

# _nat64_return IPT TABLE CHAIN: append the RETURN that lets NAT64 discovery
# through CHAIN. Needs the kernel's string match. Kernels before 6.5 read
# --to as the last offset the pattern may start at, newer ones as where it
# must end; so the name must be found in the question slot and, in a second
# match, nowhere after its first byte.
_nat64_return() {
    if [ "$1" = ip6tables ]; then _at="$NAT64_AT_V6"; else _at="$NAT64_AT_V4"; fi
    _ipt "$1" -w -t "$2" -A "$3" -p udp --dport 53 \
        -m string --algo bm --icase --from "$_at" --to "$((_at + NAT64_QNAME_LEN))" \
            --hex-string "$NAT64_QNAME" \
        -m string --algo bm --icase --from "$((_at + 1))" --to 65535 \
            ! --hex-string "$NAT64_QNAME" \
        -j RETURN
}

# _nat_chain IPT: (re)build our nat chain. Fails if the kernel has no NAT.
_nat_chain() {
    _i="$1"
    _chain_open "$_i" nat "$NAT_CHAIN" || return 1
    for _u in $(exempt_uids | awk '!seen[$0]++'); do
        _ipt "$_i" -w -t nat -A "$NAT_CHAIN" -m owner --uid-owner "$_u" -j RETURN || return 1
    done
    # Without the string match, keep redirecting anyway.
    if _nat64_return "$_i" nat "$NAT_CHAIN"; then
        echo ok > "$RUN/nat64.$_i"
    else
        echo unsupported > "$RUN/nat64.$_i"
        log "redirect: $_i has no string match; NAT64 discovery (IPv6-only networks) goes to Unbound"
    fi
    # One of these that cannot be added is blocked like the rest: it never
    # fails the redirect.
    for _u in $(app_uids); do
        for _pr in udp tcp; do
            _ipt "$_i" -w -t nat -A "$NAT_CHAIN" -p "$_pr" --dport 53 -m owner --uid-owner "$_u" \
                -j REDIRECT --to-ports "$APP_PORT"
        done
    done
    _ipt "$_i" -w -t nat -A "$NAT_CHAIN" -p udp --dport 53 -j REDIRECT --to-ports "$UB_PORT" || return 1
    _ipt "$_i" -w -t nat -A "$NAT_CHAIN" -p tcp --dport 53 -j REDIRECT --to-ports "$UB_PORT" || return 1
    _chain_close "$_i" nat "$NAT_CHAIN"
}

# _nat_jump IPT: the jump from nat OUTPUT into our chain.
_nat_jump() {
    _ipt "$1" -w -t nat -C OUTPUT -j "$NAT_CHAIN" || _ipt "$1" -w -t nat -I OUTPUT -j "$NAT_CHAIN"
}

# _socketless_return IPT CHAIN: append the RETURN for packets without a
# socket: the kernel's last ACK or reset of a connection already closed has
# no uid for the exempt rules to match, and rejected, never reaches the
# server, which sends again for minutes, each time waking the phone. An
# app's own connection always has its socket, so nothing else gets by.
_socketless_return() {
    _ipt "$1" -w -A "$2" -m owner ! --socket-exists -j RETURN
}

# _dot_add IPT: (re)build the DoT block and its jump; records dot.IPT when
# it is in place. Blocking 853 is a hardening extra: it never fails the
# redirect.
_dot_add() {
    _i="$1"
    rm -f "$RUN/dot.$_i"
    if _chain_open "$_i" filter "$DOT_CHAIN"; then
        for _u in $(exempt_uids | awk '!seen[$0]++'); do
            _ipt "$_i" -w -A "$DOT_CHAIN" -m owner --uid-owner "$_u" -j RETURN
        done
        _socketless_return "$_i" "$DOT_CHAIN"
        _ipt "$_i" -w -A "$DOT_CHAIN" -p tcp --dport 853 -j REJECT --reject-with tcp-reset
        _ipt "$_i" -w -A "$DOT_CHAIN" -p udp --dport 853 -j REJECT
        _chain_close "$_i" filter "$DOT_CHAIN"
        if _ipt "$_i" -w -C OUTPUT -j "$DOT_CHAIN" || _ipt "$_i" -w -I OUTPUT -j "$DOT_CHAIN"; then
            echo ok > "$RUN/dot.$_i"
        fi
    fi
    return 0
}

# _v6_block_add: (re)build the IPv6 DNS reject (kernels without IPv6 NAT,
# falling back off) and its jump; 0 when it is in place. NAT64 discovery
# stays exempt where the kernel has the string match, as in our nat chain.
_v6_block_add() {
    _chain_open ip6tables filter "$V6_CHAIN" || return 1
    for _u in $(exempt_uids | awk '!seen[$0]++'); do
        _ipt ip6tables -w -A "$V6_CHAIN" -m owner --uid-owner "$_u" -j RETURN || return 1
    done
    _socketless_return ip6tables "$V6_CHAIN"
    _nat64_return ip6tables filter "$V6_CHAIN"
    _ipt ip6tables -w -A "$V6_CHAIN" -p udp --dport 53 -j REJECT || return 1
    _ipt ip6tables -w -A "$V6_CHAIN" -p tcp --dport 53 -j REJECT --reject-with tcp-reset || return 1
    _chain_close ip6tables filter "$V6_CHAIN"
    _ipt ip6tables -w -C OUTPUT -j "$V6_CHAIN" || _ipt ip6tables -w -I OUTPUT -j "$V6_CHAIN"
}

_v6_block_del() {
    while _ipt ip6tables -w -C OUTPUT -j "$V6_CHAIN"; do
        _ipt ip6tables -w -D OUTPUT -j "$V6_CHAIN" || break
    done
    _ipt ip6tables -w -F "$V6_CHAIN"; _ipt ip6tables -w -X "$V6_CHAIN"
    return 0
}

# _v6_none: no IPv6 NAT here. Falling back off: reject IPv6 DNS and record
# "blocked"; otherwise (or if even that fails) it stays "unsupported". The
# DNS-over-TLS block is a filter-table rule, which needs no NAT: it is built
# all the same, or apps could reach port 853 over IPv6 past Unbound.
_v6_none() {
    _nat_del ip6tables
    _installed ip6tables dot || _dot_add ip6tables
    if [ "$(opt NETWORK_FALLBACK)" != 0 ]; then
        _v6_block_del
        rm -f "$RUN/v6.failed"
        echo unsupported > "$RUN/redirect.v6"
        log "redirect: IPv6 DNS not redirected (no IPv6 NAT)"
    elif _v6_block_add; then
        rm -f "$RUN/v6.failed"
        echo blocked > "$RUN/redirect.v6"
        log "redirect: IPv6 DNS rejected (no IPv6 NAT, falling back is off)"
    else
        # Logged once; redirect_v6_sync tries again on maintenance passes.
        _v6_block_del
        [ -f "$RUN/v6.failed" ] || log "redirect: could not reject IPv6 DNS (no IPv6 NAT); it is not redirected"
        : > "$RUN/v6.failed"
        echo unsupported > "$RUN/redirect.v6"
    fi
}

# _chains_add IPT: everything for one family. The jump into the redirect
# goes in last: once it exists (what redirect_active checks), every other
# rule is already in place.
_chains_add() {
    _nat_chain "$1" || return 1
    _dot_add "$1"
    _nat_jump "$1"
}

_chains_del() { _nat_del "$1"; _dot_del "$1"; }

_nat_del() {
    while _ipt "$1" -w -t nat -C OUTPUT -j "$NAT_CHAIN"; do
        _ipt "$1" -w -t nat -D OUTPUT -j "$NAT_CHAIN" || break
    done
    _ipt "$1" -w -t nat -F "$NAT_CHAIN"; _ipt "$1" -w -t nat -X "$NAT_CHAIN"
    return 0
}

_dot_del() {
    while _ipt "$1" -w -C OUTPUT -j "$DOT_CHAIN"; do
        _ipt "$1" -w -D OUTPUT -j "$DOT_CHAIN" || break
    done
    _ipt "$1" -w -F "$DOT_CHAIN"; _ipt "$1" -w -X "$DOT_CHAIN"
    return 0
}

# redirect_apply [LINE]: IPv4 must succeed; IPv6 is recorded as
# ok/unsupported/blocked. IPv6 goes first so its status is known by the time
# the IPv4 jump (which redirect_active looks for) appears. Over rules already
# in place it rebuilds them all, with no empty moment; LINE is logged then
# instead of "redirect: on".
redirect_apply() {
    # Read before the rules are built: a change meanwhile is then seen as one.
    exempt_list; _ra_eu="$_eu"
    rm -f "$RUN/dot.ip6tables"              # rebuilt below, with or without IPv6 NAT
    if _chains_add ip6tables; then
        echo ok > "$RUN/redirect.v6"
    else
        _v6_none
    fi
    if ! _chains_add iptables; then
        _chains_del iptables
        _chains_del ip6tables
        _v6_block_del
        rm -f "$RUN/redirect.v6" "$RUN/dot.iptables" "$RUN/dot.ip6tables"
        log "redirect: failed to install IPv4 rules"
        return 1
    fi
    echo "$_ra_eu" > "$RUN/exempt.uids"
    log "${1:-redirect: on}"
}

redirect_remove() {
    _chains_del iptables
    _chains_del ip6tables
    _v6_block_del
    rm -f "$RUN/redirect.v6" "$RUN/v6.failed" "$RUN/nat64.iptables" "$RUN/nat64.ip6tables" \
        "$RUN/dot.iptables" "$RUN/dot.ip6tables" "$RUN/exempt.uids"
}

# _has_jump IPT TABLE CHAIN: OUTPUT in TABLE still jumps to CHAIN. Reads
# the rules with IPT-save, which (unlike "iptables -C") does not take the
# xtables lock, so looking never makes another app's iptables command wait
# or fail. Returns 0 yes, 1 no, 2 could not tell.
_has_jump() {
    _hj="$("$1-save" -t "$2" 2>/dev/null)"
    _hs=$?
    if [ "$_hs" = 127 ]; then                 # no IPT-save on this system
        _ipt "$1" -w -t "$2" -C OUTPUT -j "$3"
        return
    fi
    { [ "$_hs" = 0 ] && [ -n "$_hj" ]; } || return 2
    case "$NL$_hj$NL" in *"$NL-A OUTPUT -j $3$NL"*) return 0 ;; esac
    return 1
}

# _in_place IPT TABLE CHAIN: OUTPUT in TABLE jumps to CHAIN, and CHAIN still
# holds rules. A chain another app emptied, its jump left, lets everything
# through as a removed jump does. Reads as _has_jump does (the same single
# IPT-save, no lock). Returns 0 yes, 1 no, 2 could not tell.
_in_place() {
    _has_jump "$@"; _ip=$?
    [ "$_ip" = 0 ] || return "$_ip"
    if [ -n "$_hj" ]; then
        case "$NL$_hj" in *"$NL-A $3 "*) return 0 ;; esac
        return 1
    fi
    # No IPT-save: list the chain (takes the lock, as -C did).
    _hj="$(_ipt "$1" -w -t "$2" -S "$3")" || return 2
    case "$NL$_hj" in *"$NL-A $3 "*) return 0 ;; esac
    return 1
}

# _installed IPT PART: we put PART (v6, dot) in place for IPT.
_installed() {
    _inst=""
    case "$2" in
        v6) read -r _inst 2>/dev/null < "$RUN/redirect.v6" ;;
        dot) read -r _inst 2>/dev/null < "$RUN/dot.$1" ;;
    esac
    [ "$_inst" = ok ]
}

# _v6_is WORD: run/redirect.v6 says WORD.
_v6_is() {
    _v6w=""
    read -r _v6w 2>/dev/null < "$RUN/redirect.v6"
    [ "$_v6w" = "$1" ]
}

# redirect_active: the IPv4 jump into the redirect is there.
redirect_active() {
    _has_jump iptables nat "$NAT_CHAIN"
    case $? in 0) return 0 ;; 1) return 1 ;; esac
    _ipt iptables -w -t nat -C OUTPUT -j "$NAT_CHAIN"
}

# redirect_missing [all]: one of our jumps is certainly gone, or the chain
# behind it emptied. Plain: only the IPv4 DNS redirect (small nat table).
# "all": also IPv6 and the DoT blocks (the filter table is large). A read
# that fails counts as "not gone".
redirect_missing() {
    _in_place iptables nat "$NAT_CHAIN"; [ $? = 1 ] && return 0
    [ "${1:-}" = all ] || return 1
    for _i in iptables ip6tables; do
        _installed "$_i" dot || continue
        _in_place "$_i" filter "$DOT_CHAIN"; [ $? = 1 ] && return 0
    done
    if _v6_is blocked; then
        _in_place ip6tables filter "$V6_CHAIN"; [ $? = 1 ] && return 0
    fi
    _installed ip6tables v6 || return 1
    _in_place ip6tables nat "$NAT_CHAIN"; [ $? = 1 ] && return 0
    return 1
}

# redirect_repair: put back whichever of our jumps are gone, or refill the
# chain behind one that was emptied, rebuilding only our own chain behind
# each; the parts still in place are left alone. The DoT block is there
# for IPv6 also without IPv6 NAT.
redirect_repair() {
    _fixed=""
    for _i in iptables ip6tables; do
        if _installed "$_i" dot; then
            _in_place "$_i" filter "$DOT_CHAIN"
            if [ $? = 1 ]; then
                _dot_add "$_i"
                _fixed="$_fixed $_i/$DOT_CHAIN"
            fi
        fi
        if [ "$_i" = ip6tables ]; then
            if _v6_is blocked; then
                _in_place ip6tables filter "$V6_CHAIN"; [ $? = 1 ] || continue
                if _v6_block_add; then
                    _fixed="$_fixed ip6tables/$V6_CHAIN"
                else
                    _v6_none
                fi
                continue
            fi
            _installed ip6tables v6 || continue
        fi
        _in_place "$_i" nat "$NAT_CHAIN"; [ $? = 1 ] || continue
        if _nat_chain "$_i" && _nat_jump "$_i"; then
            _fixed="$_fixed $_i/$NAT_CHAIN"
        elif [ "$_i" = iptables ]; then
            log "redirect: could not put the IPv4 rules back"
            return 1
        else
            _v6_none
        fi
    done
    [ -z "$_fixed" ] || log "redirect: put back our rules that were removed:$_fixed"
    return 0
}

# redirect_v6_sync [retry]: without IPv6 NAT, make the IPv6 DNS handling
# match NETWORK_FALLBACK now: rejected when off, left alone when on. A reject
# that could not be built is tried again only with "retry" (maintenance
# passes). Builtins only when there is nothing to change (it overwrites $_sv).
# shellcheck disable=SC2154  # _sv is set by setting_var (common.sh)
redirect_v6_sync() {
    if _v6_is unsupported; then
        setting_var NETWORK_FALLBACK 1
        [ "$_sv" = 0 ] || return 0
        [ ! -f "$RUN/v6.failed" ] || [ "${1:-}" = retry ] || return 0
        _v6_none
    elif _v6_is blocked; then
        setting_var NETWORK_FALLBACK 1
        [ "$_sv" = 0 ] || _v6_none
    fi
    return 0
}
