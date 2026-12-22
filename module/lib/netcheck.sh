# The Network card (WebUI): what the network lets through, and what
# Unbound asks, in plain words. See docs/superpowers/specs/2026-12-12-network-card-design.md.
# shellcheck shell=sh

NETCHECK="$RUN/netcheck"        # the last check: key=value lines, "server=" ones per server
NETCHECK_CLOCK_URL="${UNBOUND_CLOCK_URL:-https://1.1.1.1/}"

# _nc_targets: up to two encrypted servers to try, "ADDR PORT NAME" a line:
# for each TLS name in the configured servers (in their order), its first
# IPv4 address, else its first address.
_nc_targets() {
    configured_forwarders | awk '{
        a = $0; n = ""; p = 853
        i = index(a, "#"); if (i) { n = substr(a, i + 1); a = substr(a, 1, i - 1) }
        if (match(a, /@[0-9]+$/)) { p = substr(a, RSTART + 1); a = substr(a, 1, RSTART - 1) }
        if (!(n in first)) { first[n] = a " " p; order[++k] = n }
        if (a !~ /:/ && !(n in four)) four[n] = a " " p
    }
    END { for (i = 1; i <= k && i <= 2; i++) { n = order[i]; print ((n in four) ? four[n] : first[n]) " " n } }'
}

# _nc_curl ARG...: the module's curl as Unbound's user (whom the module's own
# port-853 block lets through), the CA bundle ($_nc_ca, if any) on fd 3.
# Prints curl's output.
_nc_curl() {
    _ncc_ca="${_nc_ca:-/dev/null}"
    [ -r "$_ncc_ca" ] || _ncc_ca=/dev/null
    "$BIN/dropexec" run "$UB_UID" "$UB_UID" "$UB_UID" "$BIN/curl" -q -s \
        --connect-timeout 4 --max-time 5 "$@" 2>/dev/null 3< "$_ncc_ca"
}

# _nc_tls ADDR PORT [NAME]: a TLS handshake with the server, offering no
# application protocol (ALPN), as a DNS-over-TLS client. With NAME, it is
# sent (SNI) and the certificate is checked against it, as Unbound does,
# when there is a bundle to check it with ($_nc_ca); without NAME, neither
# (as with Hide server name, where Unbound still checks the certificate,
# which this cannot). Prints ok, cut (it connected, but the handshake did
# not finish), port (it did not connect) or cert (the certificate is not
# valid for NAME).
_nc_tls() {
    _nt_h="$1"; case "$1" in *:*) _nt_h="[$1]" ;; esac
    if [ -z "${3:-}" ]; then
        _nt_w="$(_nc_curl -o /dev/null -k -w '%{time_connect} %{time_appconnect}' --no-alpn "https://$_nt_h:$2/")"
    elif [ -n "$_nc_ca" ]; then
        _nt_w="$(_nc_curl -o /dev/null --cacert /proc/self/fd/3 --connect-to "$3:$2:$_nt_h:$2" \
            -w '%{time_connect} %{time_appconnect}' --no-alpn "https://$3:$2/")"
    else
        # No bundle: the name is sent all the same, and nothing is checked.
        _nt_w="$(_nc_curl -o /dev/null -k --connect-to "$3:$2:$_nt_h:$2" \
            -w '%{time_connect} %{time_appconnect}' --no-alpn "https://$3:$2/")"
    fi
    _nt_x=$?
    case "$_nt_x" in 51|60) echo cert; return 0 ;; esac
    _nt_c="${_nt_w%% *}"; _nt_a="${_nt_w##* }"
    if awk -v t="$_nt_a" 'BEGIN { exit !(t + 0 > 0) }'; then echo ok
    elif awk -v t="$_nt_c" 'BEGIN { exit !(t + 0 > 0) }'; then echo cut
    else echo port
    fi
}

# _nc_clock: how many seconds the phone's clock is ahead of a server's (the
# Date header, read without checking the certificate, which a wrong clock
# fails); nothing when it could not be read.
_nc_clock() {
    _ncl_d="$(_nc_curl -o /dev/null -k -D - "$NETCHECK_CLOCK_URL" | tr -d '\r' \
        | sed -n 's/^[Dd][Aa][Tt][Ee]:[[:space:]]*//p' | head -n 1)"
    [ -n "$_ncl_d" ] || return 0
    # busybox and toybox date read it with -D; GNU date (in tests) reads it as is.
    _ncl_e="$(date -u -D '%a, %d %b %Y %H:%M:%S GMT' -d "$_ncl_d" +%s 2>/dev/null)" \
        || _ncl_e="$(date -u -d "$_ncl_d" +%s 2>/dev/null)"
    case "$_ncl_e" in ''|*[!0-9]*) return 0 ;; esac
    echo $(( $(now) - _ncl_e ))
}

# shellcheck disable=SC2154  # _nd_net is set by netdns_read (fallback.sh)
# netcheck_run: check what the network lets through for the resolver in use,
# and write NETCHECK. Verdicts, the first that holds: clock (more than 5
# minutes off), ok (Unbound's way gets through to a server), sni (with the
# name it fails, without it connects), port (nothing connects), intercept
# (a certificate not valid for its name), fail. With Recursive there are no
# servers to try: "recursive", with the clock. Without a certificate bundle
# no certificate is checked (ca=0), so no "intercept" either.
netcheck_run() {
    netdns_read
    _nc_res="$(opt RESOLVER)"; _nc_hide="$(opt HIDE_SNI)"
    _nc_ca="$(ca_bundle 2>/dev/null)" || _nc_ca=""
    _nc_off="$(_nc_clock)"
    _nc_lines=""; _nc_ok=0; _nc_sni=0; _nc_port=1; _nc_cert=0; _nc_any=0
    if [ "$_nc_res" != recursive ]; then
        while read -r _nc_a _nc_p _nc_n; do
            [ -n "$_nc_a" ] || continue
            _nc_any=1
            _nc_named="$(_nc_tls "$_nc_a" "$_nc_p" "$_nc_n")"
            _nc_bare=-
            if [ "$_nc_hide" = 1 ] || [ "$_nc_named" != ok ]; then
                _nc_bare="$(_nc_tls "$_nc_a" "$_nc_p")"
            fi
            _nc_way="$_nc_named"; [ "$_nc_hide" = 1 ] && _nc_way="$_nc_bare"
            [ "$_nc_way" = ok ] && _nc_ok=1
            [ "$_nc_named" != ok ] && [ "$_nc_bare" = ok ] && _nc_sni=1
            [ "$_nc_named" = cert ] && _nc_cert=1
            { [ "$_nc_named" = port ] && { [ "$_nc_bare" = port ] || [ "$_nc_bare" = - ]; }; } || _nc_port=0
            _nc_lines="${_nc_lines}server=$_nc_a $_nc_p $_nc_n $_nc_named $_nc_bare
"
        done <<EOF
$(_nc_targets)
EOF
    fi
    _nc_abs="${_nc_off#-}"
    if [ -n "$_nc_off" ] && [ "$_nc_abs" -gt 300 ]; then _nc_v=clock
    elif [ "$_nc_res" = recursive ]; then _nc_v=recursive
    elif [ "$_nc_any" = 0 ]; then _nc_v=fail
    elif [ "$_nc_ok" = 1 ]; then _nc_v=ok
    elif [ "$_nc_sni" = 1 ]; then _nc_v=sni
    elif [ "$_nc_port" = 1 ]; then _nc_v=port
    elif [ "$_nc_cert" = 1 ]; then _nc_v=intercept
    else _nc_v=fail
    fi
    {
        echo "time=$(now)"
        echo "net=$_nd_net"
        echo "resolver=$_nc_res"
        echo "hide=$_nc_hide"
        echo "clock=$_nc_off"
        echo "ca=$([ -n "$_nc_ca" ] && echo 1 || echo 0)"
        echo "verdict=$_nc_v"
        printf '%s' "$_nc_lines"
    } > "$NETCHECK.tmp" && mv -f "$NETCHECK.tmp" "$NETCHECK"
    log "network check: $_nc_v"
}

# netcheck_start: the check, in the background (it takes up to half a
# minute), unless one runs. The supervisor starts it when Unbound cannot
# resolve with an encrypted resolver.
netcheck_start() {
    locked netcheck && return 0
    sh "$MODDIR/ctl.sh" netcheck >/dev/null 2>&1 &
}

# _nc_get KEY: KEY's value in NETCHECK.
_nc_get() { sed -n "s/^$1=//p" "$NETCHECK" 2>/dev/null | head -n 1; }

# netcheck_verdict_text VERDICT: what it means, in a sentence.
netcheck_verdict_text() {
    case "$1" in
        ok) echo "Encrypted DNS gets through on this network." ;;
        sni) if [ "$(opt HIDE_SNI)" = 1 ]; then
                 echo "This network blocks encrypted DNS by the server's name, and Hide server name is on."
             else
                 echo "This network blocks encrypted DNS by the server's name. Hide server name should get through."
             fi ;;
        port) echo "This network blocks encrypted DNS (port 853). Recursive may work here." ;;
        intercept) echo "Something on this network intercepts encrypted connections: the servers' certificates are not valid. Recursive may work here." ;;
        clock) echo "The phone's clock is wrong, so certificates and DNSSEC fail. Set the date and time to automatic." ;;
        recursive) echo "Recursive: there are no encrypted servers to check." ;;
        *) echo "Encrypted DNS fails on this network, for no reason the check could tell." ;;
    esac
}

# netcheck_short VERDICT: the verdict in a few words, for the card's line.
netcheck_short() {
    case "$1" in
        sni) echo "encrypted DNS blocked by name" ;;
        port) echo "encrypted DNS blocked" ;;
        intercept) echo "encrypted connections intercepted" ;;
        clock) echo "the phone's clock is wrong" ;;
        *) echo "" ;;
    esac
}

# netcheck_json: the last check, as JSON (null when there is none). "certs":
# whether certificates were checked (a check from before "ca=" says yes).
netcheck_json() {
    if [ ! -s "$NETCHECK" ]; then printf 'null'; return 0; fi
    _ncj_v="$(_nc_get verdict)"; _ncj_t="$(netcheck_verdict_text "$_ncj_v")"
    _ncj_c=1; [ "$(_nc_get ca)" = 0 ] && _ncj_c=0
    if [ "$_ncj_c" = 0 ] && [ "$(_nc_get resolver)" != recursive ]; then
        _ncj_t="$_ncj_t The certificates could not be checked: there is no certificate bundle."
    fi
    printf '{"time":%s,"net":"%s","resolver":"%s","clock":%s,"certs":%s,"verdict":"%s","text":"%s","servers":[' \
        "$(json_num "$(_nc_get time)")" "$(json_esc "$(_nc_get net)")" "$(json_esc "$(_nc_get resolver)")" \
        "$(json_num_or_null "$(_nc_get clock)")" "$(json_bool "$_ncj_c")" "$(json_esc "$_ncj_v")" \
        "$(json_esc "$_ncj_t")"
    _ncj_s=""
    while read -r _ncj_a _ncj_p _ncj_n _ncj_named _ncj_bare; do
        [ -n "$_ncj_a" ] || continue
        printf '%s{"addr":"%s","port":%s,"name":"%s","named":"%s","bare":"%s"}' "$_ncj_s" \
            "$(json_esc "$_ncj_a")" "$(json_num "$_ncj_p")" "$(json_esc "$_ncj_n")" \
            "$(json_esc "$_ncj_named")" "$(json_esc "$_ncj_bare")"
        _ncj_s=,
    done <<EOF
$(sed -n 's/^server=//p' "$NETCHECK" 2>/dev/null)
EOF
    printf ']}'
}

# json_num_or_null VALUE: a whole number (negative too), or null.
json_num_or_null() {
    case "$1" in ''|-|*[!0-9-]*|?*-*) printf 'null' ;; *) printf '%s' "$1" ;; esac
}

# _nw_events: the last network, health, redirect, resolver and check events
# from module.log, newest first, as JSON items.
_nw_events() {
    tail -n 400 "$MODLOG" 2>/dev/null \
        | grep -E '^[0-9-]+ [0-9:]+ (health|redirect|local names|network check|private dns|unbound: emptied|settings: applied \(.*(RESOLVER|HIDE_SNI))' \
        | tail -n 8 | awk '{ l[NR] = $0 } END { for (i = NR; i >= 1; i--) print l[i] }' \
        | while IFS= read -r _ne_l; do
            printf '%s{"time":"%s","text":"%s"}' "${_ne_s:-}" \
                "$(json_esc "${_ne_l%% *} $(echo "$_ne_l" | cut -d' ' -f2)")" \
                "$(json_esc "$(echo "$_ne_l" | cut -d' ' -f3-)")"
            _ne_s=,
        done
}

# shellcheck disable=SC2154  # the _nd_ values are set by netdns_read (fallback.sh)
# network_json: everything the Network card shows. "summary" is its one line
# when collapsed: a level (ok, warn, bad) and the text.
network_json() {
    netdns_read
    _nw_type=""
    case " $_nd_tr " in
        *" WIFI "*) _nw_type="Wi-Fi" ;;
        *" ETHERNET "*) _nw_type="Ethernet" ;;
        *" CELLULAR "*) _nw_type="Mobile data" ;;
    esac
    if [ "$_nd_none" = 1 ] || [ -z "$_nd_net" ]; then _nw_type="No network"
    elif [ -z "$_nw_type" ]; then _nw_type="Network"
    fi
    [ "$_nd_vpn" = 1 ] && _nw_type="$_nw_type (VPN)"
    _nw_captive=0; _nw_valid=0
    case "&$_nd_caps&" in *"&CAPTIVE_PORTAL&"*) _nw_captive=1 ;; esac
    case "&$_nd_caps&" in *"&VALIDATED&"*) _nw_valid=1 ;; esac
    _nw_nat64=0
    dumpsys connectivity 2>/dev/null | grep -q 'Nat64Prefix: [0-9a-fA-F]' && _nw_nat64=1
    # What Unbound asks now.
    _nw_want="$(resolver_label "$(opt RESOLVER)")"; [ "$(opt RESOLVER)" = recursive ] && _nw_want=Recursive
    _nw_since=0
    if ! unbound_running; then _nw_now=down
    elif [ "$(setting_get REDIRECT 1)" != 1 ]; then _nw_now=off
    elif [ -f "$RUN/bypass" ]; then _nw_now=held; _nw_since="$(stat -c %Y "$RUN/bypass" 2>/dev/null)"
    elif [ -f "$RUN/netdns" ]; then _nw_now=network; _nw_since="$(stat -c %Y "$RUN/netdns" 2>/dev/null)"
    else _nw_now=own
    fi
    _nw_pd="$(settings get global private_dns_mode 2>/dev/null)"
    # Unbound emptied its cache after a flood of forged replies (cachesave.sh):
    # in the line for a day.
    _nw_spoof="$(cat "$UNWANTED_LAST" 2>/dev/null)"; case "$_nw_spoof" in ''|*[!0-9]*) _nw_spoof=0 ;; esac
    _nw_check_net="$(_nc_get net)"
    _nw_check_v=""; [ -s "$NETCHECK" ] && [ "$_nw_check_net" = "$_nd_net" ] && _nw_check_v="$(_nc_get verdict)"
    # The one line: the first that applies.
    _nw_lv=ok
    # Falling back off (fail_closed overwrites $_sv): the redirect stays while
    # Unbound is down or starting, and lookups fail.
    if [ "$_nw_now" = down ]; then _nw_lv=bad; _nw_msg="Unbound is not running"
        fail_closed && redirect_active && _nw_msg="DNS blocked: Unbound is not running"
    elif [ -e "$RUN/blocklist.starting" ] && fail_closed && redirect_active; then
        _nw_lv=warn; _nw_msg="DNS blocked: Unbound is starting"
    elif [ "$_nw_type" = "No network" ]; then _nw_lv=warn; _nw_msg="no network"
    elif [ "$_nw_captive" = 1 ]; then _nw_lv=warn; _nw_msg="sign in to this network"
    elif [ "$_nw_now" = held ]; then _nw_lv=bad; _nw_msg="not blocking: Unbound cannot resolve here"
    elif [ "$_nw_now" = network ]; then _nw_lv=warn; _nw_msg="network's DNS"
         _nw_why="$(netcheck_short "$_nw_check_v")"; [ -n "$_nw_why" ] && _nw_msg="$_nw_msg: $_nw_why"
    elif [ "$_nw_now" = off ]; then _nw_lv=warn; _nw_msg="redirect off: apps use the network's DNS"
    else
        case "$_nw_pd" in
            ''|off|null) _nw_msg="all good" ;;
            *) _nw_lv=warn; _nw_msg="Private DNS is on and bypasses Unbound" ;;
        esac
        if [ "$_nw_msg" = "all good" ] && [ "$_nw_spoof" -gt $(( $(now) - 86400 )) ]; then
            _nw_lv=warn; _nw_msg="possible cache poisoning attempt: cache emptied"
        fi
    fi
    if [ "$_nw_type" = "No network" ]; then _nw_line="No network"; [ "$_nw_msg" = "no network" ] || _nw_line="$_nw_line · $_nw_msg"
    else _nw_line="$_nw_type · $_nw_msg"
    fi
    printf '{"summary":{"level":"%s","text":"%s"},' "$_nw_lv" "$(json_esc "$_nw_line")"
    printf '"network":{"id":"%s","type":"%s","dns":"%s","vpn":%s,"captive":%s,"validated":%s,"nat64":%s},' \
        "$(json_esc "$_nd_net")" "$(json_esc "$_nw_type")" "$(json_esc "$_nd_dns")" "$(json_bool "$_nd_vpn")" \
        "$(json_bool "$_nw_captive")" "$(json_bool "$_nw_valid")" "$(json_bool "$_nw_nat64")"
    printf '"upstream":{"now":"%s","since":%s,"want":"%s","network_dns":"%s"},' "$_nw_now" \
        "$(json_num "$_nw_since")" "$(json_esc "$_nw_want")" "$(json_esc "$(cat "$RUN/netdns" 2>/dev/null | cut -d' ' -f2-)")"
    printf '"spoof_last":%s,' "$_nw_spoof"
    printf '"hide_sni":%s,"private_dns":"%s","local_names":"%s",' "$(json_bool "$(opt HIDE_SNI)")" \
        "$(json_esc "$_nw_pd")" "$(json_esc "$(localnames_info | sed 's/^local names: //')")"
    printf '"check_running":%s,"check":' "$(locked netcheck && echo true || echo false)"
    netcheck_json
    printf ',"check_current":%s,"events":[' "$(json_bool "$([ -n "$_nw_check_v" ] && echo 1 || echo 0)")"
    _nw_events
    printf ']}\n'
}
