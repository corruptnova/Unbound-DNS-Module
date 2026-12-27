# Send every DNS query on the phone to the local Unbound.
# shellcheck shell=sh
#
# nat/OUTPUT -> UNBOUND_DNS: RETURN for exempt uids and NAT64 discovery,
# REDIRECT udp/tcp 53 to UB_PORT. filter/OUTPUT -> UNBOUND_DOT: REJECT 853 (DNS-over-TLS/QUIC) so
# nothing quietly bypasses the resolver. IPv6 is best effort: kernels without
# IPv6 NAT keep their IPv6 DNS untouched rather than losing DNS altogether,
# unless falling back is off: then filter/OUTPUT -> UNBOUND_DNS6 rejects it
# (the same exemptions RETURN first).
# Apps left out of the blocking and Android's Wi-Fi login app are not told
# apart here but by where their lookups come from: see apps.sh and login.sh.
# Devices on the phone's hotspot come in by nat/PREROUTING: see hotspot.sh.

NAT_CHAIN=UNBOUND_DNS
DOT_CHAIN=UNBOUND_DOT
V6_CHAIN=UNBOUND_DNS6
AID_NETWORK_STACK=1073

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

# Unbound itself, Android's network stack and its Wi-Fi login app. The
# firewall goes by who opened a socket: for the last two these are only the
# sockets they open themselves. Their ordinary lookups are sent by Android's
# resolver, as every app's: the network stack's (its check whether a network
# works) go to Unbound, the login app's past it by login.sh. With hotspot
# devices not to be filtered, Android's own DNS server for them (dnsmasq) too.
exempt_uids() {
    echo "$UB_UID"
    echo "$AID_NETWORK_STACK"
    hotspot_on || echo "$HOT_UID"
    login_app_uids
}

# exempt_list: the exempt uids, once each, on one line, in $_eu.
exempt_list() { _eu="$(exempt_uids | awk '!seen[$0]++' | tr '\n' ' ')"; _eu="${_eu% }"; }

# exempt_changed: the exempt uids are not those our rules were built with
# (another user added or removed, the login app installed later). Run on
# maintenance passes; leaves the new list in $_eu.
exempt_changed() {
    exempt_list
    _eo=""
    read -r _eo 2>/dev/null < "$RUN/exempt.uids"
    [ "$_eu" != "$_eo" ]
}

_ipt() { "$@" 2>/dev/null; }

# Only our own chains (UNBOUND_DNS, UNBOUND_DOT, UNBOUND_DNS6, UNBOUND_LOGIN,
# UNBOUND_HOTSPOT)
# and the jumps into them are ever created, changed or removed. They never
# ACCEPT anything: a packet is redirected (port 53), rejected (port 853, or 53
# over IPv6 without IPv6 NAT) or handed on to the next rule, so another
# firewall's rules keep working as before.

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
# match, nowhere after its first byte. Not for apps left out of the blocking:
# the way their lookups are sent (apps.sh), only Unbound is there to answer.
_nat64_return() {
    if [ "$1" = ip6tables ]; then _at="$NAT64_AT_V6"; _as="$APP_SRC6"
    else _at="$NAT64_AT_V4"; _as="$APP_SRC4"; fi
    _ipt "$1" -w -t "$2" -A "$3" ! -s "$_as" -p udp --dport 53 \
        -m string --algo bm --icase --from "$_at" --to "$((_at + NAT64_QNAME_LEN))" \
            --hex-string "$NAT64_QNAME" \
        -m string --algo bm --icase --from "$((_at + 1))" --to 65535 \
            ! --hex-string "$NAT64_QNAME" \
        -j RETURN
}

# _login_return: append the RETURN for what login.sh marked. Without it, that
# goes to Unbound as before.
_login_return() {
    _ipt iptables -w -t nat -A "$NAT_CHAIN" -s "$LOGIN_SRC" -m mark --mark "$LOGIN_MARK" -j RETURN
}

# _nat_chain IPT: (re)build our nat chain. Fails if the kernel has no NAT.
_nat_chain() {
    _i="$1"
    _chain_open "$_i" nat "$NAT_CHAIN" || return 1
    for _u in $(exempt_uids | awk '!seen[$0]++'); do
        _ipt "$_i" -w -t nat -A "$NAT_CHAIN" -m owner --uid-owner "$_u" -j RETURN || return 1
    done
    [ "$_i" = ip6tables ] || _login_return
    # Without the string match, keep redirecting anyway.
    if _nat64_return "$_i" nat "$NAT_CHAIN"; then
        echo ok > "$RUN/nat64.$_i"
    else
        echo unsupported > "$RUN/nat64.$_i"
        log "redirect: $_i has no string match; NAT64 discovery (IPv6-only networks) goes to Unbound"
    fi
    # What dnsmasq asks for hotspot devices: to their port. If this cannot be
    # added, it goes to the phone's own like any lookup.
    if hotspot_on; then
        for _p in udp tcp; do
            _ipt "$_i" -w -t nat -A "$NAT_CHAIN" -m owner --uid-owner "$HOT_UID" -p "$_p" --dport 53 -j REDIRECT --to-ports "$HOT_PORT"
        done
    fi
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
        true > "$RUN/v6.failed"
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

# redirect_linklocal: some routers name themselves as the DNS server by a
# link-local IPv6 address (fe80::1). Lookups sent to one reach Unbound only
# with a route on the interface they go out by (src/approute.c says why), and
# that goes whenever the interface does: so on every pass.
redirect_linklocal() {
    _installed ip6tables v6 || { linklocal_clear; return 0; }
    true > "$RUN/linklocal"
    if _le="$("$BIN/approute" linklocal on 2>&1)"; then rm -f "$RUN/linklocal.failed"; return 0; fi
    [ -e "$RUN/linklocal.failed" ] || log "redirect: lookups to link-local DNS servers may fail: $(printf '%s' "$_le" | head -n 1)"
    true > "$RUN/linklocal.failed"
}

# linklocal_clear: the same undone; without approute (approute_none in apps.sh
# says when), the rule alone. Its routes do no harm, and go with their
# interfaces. Builtins only when there is nothing to do.
linklocal_clear() {
    [ -e "$RUN/linklocal" ] || return 0
    "$BIN/approute" linklocal off 2>/dev/null || _ip_rules_del "-6 rule del pref 5338 unreachable" || return 0
    rm -f "$RUN/linklocal"
}

# redirect_apply [LINE]: IPv4 must succeed; IPv6 is recorded as
# ok/unsupported/blocked. IPv6 goes first so its status is known by the time
# the IPv4 jump (which redirect_active looks for) appears. Over rules already
# in place it rebuilds them all, with no empty moment; LINE is logged then
# instead of "redirect: on".
redirect_apply() {
    rm -f "$RUN/dot.ip6tables"              # rebuilt below, with or without IPv6 NAT
    if _chains_add ip6tables; then
        echo ok > "$RUN/redirect.v6"
    else
        _v6_none
    fi
    if ! _chains_add iptables; then
        hotspot_clear; apps_clear; login_clear; linklocal_clear
        _chains_del iptables
        _chains_del ip6tables
        _v6_block_del
        rm -f "$RUN/redirect.v6" "$RUN/dot.iptables" "$RUN/dot.ip6tables"
        log "redirect: failed to install IPv4 rules"
        return 1
    fi
    exempt_list; echo "$_eu" > "$RUN/exempt.uids"
    log "${1:-redirect: on}"
    redirect_linklocal
    apps_sync
    login_sync rebuild
}

redirect_remove() {
    hotspot_clear; apps_clear; login_clear; linklocal_clear
    _chains_del iptables
    _chains_del ip6tables
    _v6_block_del
    rm -f "$RUN/redirect.v6" "$RUN/v6.failed" "$RUN/nat64.iptables" "$RUN/nat64.ip6tables" \
        "$RUN/dot.iptables" "$RUN/dot.ip6tables" "$RUN/exempt.uids" "$RUN/apps.failed" "$RUN/login.failed" "$RUN/linklocal.failed"
}

# _has_jump IPT TABLE CHAIN [HOOK]: HOOK (OUTPUT) in TABLE still jumps to CHAIN. Reads
# the rules with IPT-save, which (unlike "iptables -C") does not take the
# xtables lock, so looking never makes another app's iptables command wait
# or fail. Returns 0 yes, 1 no, 2 could not tell.
_has_jump() {
    _hj="$("$1-save" -t "$2" 2>/dev/null)"
    _hs=$?
    if [ "$_hs" = 127 ]; then                 # no IPT-save on this system
        _ipt "$1" -w -t "$2" -C "${4:-OUTPUT}" -j "$3"
        return
    fi
    { [ "$_hs" = 0 ] && [ -n "$_hj" ]; } || return 2
    case "$NL$_hj$NL" in *"$NL-A ${4:-OUTPUT} -j $3$NL"*) return 0 ;; esac
    return 1
}

# _in_place IPT TABLE CHAIN [HOOK]: HOOK in TABLE jumps to CHAIN, and CHAIN still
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
# behind it emptied. Plain: only the IPv4 DNS redirect (small nat table), and
# the IPv6 one while there are apps without blocking: they have no IPv6 DNS
# at all without it. "all": also IPv6 and the DoT blocks (the filter table is
# large). A read that fails counts as "not gone".
redirect_missing() {
    _in_place iptables nat "$NAT_CHAIN"; [ $? = 1 ] && return 0
    if [ "${1:-}" != all ]; then
        [ -e "$RUN/apps.rules" ] && _installed ip6tables v6 || return 1
        _in_place ip6tables nat "$NAT_CHAIN"; [ $? = 1 ]
        return
    fi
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
# passes). Builtins only when there is nothing to change (it overwrites $setting_value).
# shellcheck disable=SC2154  # setting_value is set by setting_var (common.sh)
redirect_v6_sync() {
    if _v6_is unsupported; then
        setting_var NETWORK_FALLBACK 1
        [ "$setting_value" = 0 ] || return 0
        [ ! -f "$RUN/v6.failed" ] || [ "${1:-}" = retry ] || return 0
        _v6_none
    elif _v6_is blocked; then
        setting_var NETWORK_FALLBACK 1
        [ "$setting_value" = 0 ] || _v6_none
    fi
    return 0
}
