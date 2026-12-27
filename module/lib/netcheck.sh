# The Network card (WebUI): what the network lets through, and what Unbound
# asks, in plain words. See
# docs/superpowers/specs/2026-12-12-network-card-design.md.
# shellcheck shell=sh

NETCHECK="$RUN/netcheck"        # the last check: key=value lines, "server=" ones per server
NETCHECK_CLOCK_URL="${UNBOUND_CLOCK_URL:-https://1.1.1.1/}"

# _check_targets: up to two encrypted servers to try, "ADDR PORT NAME" a line:
# of each provider in the configured servers (in their order; the last two
# parts of the TLS name tell them apart), the first name, at its first IPv4
# address, else its first address. Two names of one provider would say
# nothing about the servers after them.
_check_targets() {
    configured_forwarders | awk '{
        a = $0; n = ""; p = 853
        i = index(a, "#"); if (i) { n = substr(a, i + 1); a = substr(a, 1, i - 1) }
        if (match(a, /@[0-9]+$/)) { p = substr(a, RSTART + 1); a = substr(a, 1, RSTART - 1) }
        c = split(tolower(n), l, "."); o = (c > 1) ? l[c - 1] "." l[c] : tolower(n)
        if (!(o in name)) { name[o] = n; order[++k] = o }
        if (n != name[o]) next
        if (!(n in first)) first[n] = a " " p
        if (a !~ /:/ && !(n in four)) four[n] = a " " p
    }
    END { for (i = 1; i <= k && i <= 2; i++) { n = name[order[i]]; print ((n in four) ? four[n] : first[n]) " " n } }'
}

# _check_curl ARG...: the module's curl as Unbound's user (whom the module's own
# port-853 block lets through), the CA bundle ($check_bundle, if any) on fd 3.
# Prints curl's output.
_check_curl() {
    local bundle
    bundle="${check_bundle:-/dev/null}"
    [ -r "$bundle" ] || bundle=/dev/null
    "$BIN/dropexec" run "$UB_UID" "$UB_UID" "$UB_UID" "$BIN/curl" -q -s \
        --connect-timeout 4 --max-time 5 "$@" 2>/dev/null 3< "$bundle"
}

# _check_tls ADDR PORT [NAME]: a TLS handshake with the server, offering no
# application protocol (ALPN), as a DNS-over-TLS client. With NAME, it is
# sent (SNI) and the certificate is checked against it, as Unbound does,
# when there is a bundle to check it with ($check_bundle); without NAME, neither
# (as with Hide server name, where Unbound still checks the certificate,
# which this cannot). Prints ok, cut (it connected, but the handshake did
# not finish), port (it did not connect) or cert (the certificate is not
# valid for NAME).
_check_tls() {
    local host times status connected_at secured_at
    host="$1"; case "$1" in *:*) host="[$1]" ;; esac
    if [ -z "${3:-}" ]; then
        times="$(_check_curl -o /dev/null -k -w '%{time_connect} %{time_appconnect}' --no-alpn "https://$host:$2/")"
    elif [ -n "$check_bundle" ]; then
        times="$(_check_curl -o /dev/null --cacert /proc/self/fd/3 --connect-to "$3:$2:$host:$2" \
            -w '%{time_connect} %{time_appconnect}' --no-alpn "https://$3:$2/")"
    else
        # No bundle: the name is sent all the same, and nothing is checked.
        times="$(_check_curl -o /dev/null -k --connect-to "$3:$2:$host:$2" \
            -w '%{time_connect} %{time_appconnect}' --no-alpn "https://$3:$2/")"
    fi
    status=$?
    case "$status" in 51|60) echo cert; return 0 ;; esac
    connected_at="${times%% *}"; secured_at="${times##* }"
    if awk -v t="$secured_at" 'BEGIN { exit !(t + 0 > 0) }'; then echo ok
    elif awk -v t="$connected_at" 'BEGIN { exit !(t + 0 > 0) }'; then echo cut
    else echo port
    fi
}

# _check_clock: how many seconds the phone's clock is ahead of a server's (the
# Date header, read without checking the certificate, which a wrong clock
# fails); nothing when it could not be read.
_check_clock() {
    local date_header server_time
    date_header="$(_check_curl -o /dev/null -k -D - "$NETCHECK_CLOCK_URL" | tr -d '\r' \
        | sed -n 's/^[Dd][Aa][Tt][Ee]:[[:space:]]*//p' | head -n 1)"
    [ -n "$date_header" ] || return 0
    # busybox and toybox date read it with -D; GNU date (in tests) reads it as
    # is.
    server_time="$(date -u -D '%a, %d %b %Y %H:%M:%S GMT' -d "$date_header" +%s 2>/dev/null)" \
        || server_time="$(date -u -d "$date_header" +%s 2>/dev/null)"
    case "$server_time" in ''|*[!0-9]*) return 0 ;; esac
    echo $(( $(now) - server_time ))
}

# netcheck_run [auto]: check what the network lets through for the resolver
# in use, and write NETCHECK. Verdicts, the first that holds: clock (more
# than 5 minutes off), ok (Unbound's way gets through to a server), servers
# (none of the servers does, but 1.1.1.1 does: below), sni (with the name it
# fails, without it connects), port (nothing connects), intercept (a
# certificate not valid for its name), fail. With Recursive there are no
# servers to try: "recursive", with the clock. Without a certificate bundle
# no certificate is checked (ca=0), so no "intercept" either.
#
# Where the servers are all of one provider, it may be the provider that is
# down, or a server of the user's own, not the network that blocks. Then
# Cloudflare's 1.1.1.1 is tried too, unless it was the one: where that
# works, the network lets encrypted DNS through (control=). Not for a server
# that answers without its name only: that is the network's doing.
#
# It ends with run/netcheck.new, for the supervisor. "auto" (started by it):
# only another verdict, or another network, is logged.
netcheck_run() {
    local before resolver hide clock_off server_lines any_ok name_blocked port_blocked
    local bad_certificate servers first_address address port name named bare result
    local control clock_abs verdict
    netdns_read
    netcheck_load
    before="$(netcheck_get net) $(netcheck_get verdict)"
    resolver="$(opt RESOLVER)"; hide=0; hide_sni && hide=1
    check_bundle="$(ca_bundle 2>/dev/null)" || check_bundle=""
    clock_off="$(_check_clock)"
    server_lines=""; any_ok=0; name_blocked=0; port_blocked=1; bad_certificate=0; servers=0; first_address=""
    if [ "$resolver" != recursive ]; then
        while read -r address port name; do
            [ -n "$address" ] || continue
            servers=$((servers + 1))
            [ -n "$first_address" ] || first_address="$address"
            named="$(_check_tls "$address" "$port" "$name")"
            bare=-
            if [ "$hide" = 1 ] || [ "$named" != ok ]; then
                bare="$(_check_tls "$address" "$port")"
            fi
            result="$named"; [ "$hide" = 1 ] && result="$bare"
            [ "$result" = ok ] && any_ok=1
            [ "$named" != ok ] && [ "$bare" = ok ] && name_blocked=1
            [ "$named" = cert ] && bad_certificate=1
            { [ "$named" = port ] && { [ "$bare" = port ] || [ "$bare" = - ]; }; } || port_blocked=0
            server_lines="${server_lines}server=$address $port $name $named $bare
"
        done <<EOF
$(_check_targets)
EOF
    fi
    control=-
    if [ "$servers" = 1 ] && [ "$any_ok" = 0 ] && [ "$first_address" != 1.1.1.1 ] \
            && { [ "$name_blocked" = 0 ] || [ "$bad_certificate" = 1 ]; }; then
        if [ "$hide" = 1 ]; then control="$(_check_tls 1.1.1.1 853)"
        else control="$(_check_tls 1.1.1.1 853 cloudflare-dns.com)"; fi
    fi
    clock_abs="${clock_off#-}"
    if [ -n "$clock_off" ] && [ "$clock_abs" -gt 300 ]; then verdict=clock
    elif [ "$resolver" = recursive ]; then verdict=recursive
    elif [ "$servers" = 0 ]; then verdict=fail
    elif [ "$any_ok" = 1 ]; then verdict=ok
    elif [ "$control" = ok ]; then verdict=servers
    elif [ "$name_blocked" = 1 ]; then verdict=sni
    elif [ "$port_blocked" = 1 ]; then verdict=port
    elif [ "$bad_certificate" = 1 ]; then verdict=intercept
    else verdict=fail
    fi
    {
        echo "time=$(now)"
        echo "net=$net_id"
        echo "resolver=$resolver"
        echo "hide=$hide"
        echo "clock=$clock_off"
        echo "ca=$([ -n "$check_bundle" ] && echo 1 || echo 0)"
        echo "control=$control"
        echo "verdict=$verdict"
        printf '%s' "$server_lines"
    } > "$NETCHECK.tmp" && mv -f "$NETCHECK.tmp" "$NETCHECK"
    netcheck_load
    true > "$RUN/netcheck.new"
    [ "${1:-}" = auto ] && [ "$before" = "$net_id $verdict" ] || log "network check: $verdict"
}

# netcheck_start: the check, in the background (it takes up to half a
# minute), unless one runs. The supervisor starts it at each look that finds
# Unbound cannot resolve with an encrypted resolver.
netcheck_start() {
    locked netcheck && return 0
    sh "$MODDIR/ctl.sh" netcheck auto >/dev/null 2>&1 &
}

# netcheck_load: the last check, in $last_check ("" when there was none). Read
# once for whatever is made of it: a check may end at any moment, and its result
# replaces the file.
netcheck_load() { last_check="$(cat "$NETCHECK" 2>/dev/null)"; }

# netcheck_get KEY: KEY's value in the check netcheck_load read.
netcheck_get() { printf '%s\n' "$last_check" | sed -n "s/^$1=//p" | head -n 1; }

# netcheck_verdict_text VERDICT [NET]: what it means, in a sentence, with
# what the supervisor found and did on that network since (hidename.sh).
netcheck_verdict_text() {
    if [ -n "${2:-}" ]; then
        hidename_read
        [ "$hidename_net" = "$2" ] || hidename_state=""
        case "$hidename_state-$1" in
            on-ok|on-sni|on-fail)
                echo "This network blocks encrypted DNS by the server's name, so the module hides the name here. Encrypted DNS gets through."
                return 0 ;;
            blocked-sni|blocked-fail)
                echo "This network blocks encrypted DNS, and hiding the server's name did not help. Recursive may work here."
                return 0 ;;
        esac
    fi
    case "$1" in
        ok) echo "Encrypted DNS gets through on this network." ;;
        sni) if [ "$(opt HIDE_SNI)" = 1 ]; then
                 echo "This network blocks encrypted DNS by the server's name, and Hide server name is on."
             else
                 echo "This network blocks encrypted DNS by the server's name. Hide server name should get through."
             fi ;;
        servers) echo "Encrypted DNS gets through on this network, but the servers you chose do not answer, or their certificate is not valid for their name." ;;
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
        servers) echo "the servers you chose do not answer" ;;
        intercept) echo "encrypted connections intercepted" ;;
        clock) echo "the phone's clock is wrong" ;;
        *) echo "" ;;
    esac
}

# netcheck_json: the last check, as JSON (null when there is none). "certs":
# whether certificates were checked (a check from before "ca=" says yes).
netcheck_json() {
    local verdict text certs separator address port name named bare
    if [ -z "$last_check" ]; then printf 'null'; return 0; fi
    verdict="$(netcheck_get verdict)"; text="$(netcheck_verdict_text "$verdict" "$(netcheck_get net)")"
    certs=1; [ "$(netcheck_get ca)" = 0 ] && certs=0
    if [ "$certs" = 0 ] && [ "$(netcheck_get resolver)" != recursive ]; then
        text="$text The certificates could not be checked: there is no certificate bundle."
    fi
    printf '{"time":%s,"net":"%s","resolver":"%s","clock":%s,"certs":%s,"verdict":"%s","text":"%s","servers":[' \
        "$(json_num "$(netcheck_get time)")" "$(json_esc "$(netcheck_get net)")" "$(json_esc "$(netcheck_get resolver)")" \
        "$(json_num_or_null "$(netcheck_get clock)")" "$(json_bool "$certs")" "$(json_esc "$verdict")" \
        "$(json_esc "$text")"
    separator=""
    while read -r address port name named bare; do
        [ -n "$address" ] || continue
        printf '%s{"addr":"%s","port":%s,"name":"%s","named":"%s","bare":"%s"}' "$separator" \
            "$(json_esc "$address")" "$(json_num "$port")" "$(json_esc "$name")" \
            "$(json_esc "$named")" "$(json_esc "$bare")"
        separator=,
    done <<EOF
$(printf '%s\n' "$last_check" | sed -n 's/^server=//p')
EOF
    printf ']}'
}

# json_num_or_null VALUE: a whole number (negative too), or null.
json_num_or_null() {
    case "$1" in ''|-|*[!0-9-]*|?*-*) printf 'null' ;; *) printf '%s' "$1" ;; esac
}

# _network_events: the last network, health, redirect, resolver and check events
# from module.log, newest first, as JSON items.
_network_events() {
    local line separator
    separator=""
    tail -n 400 "$MODLOG" 2>/dev/null \
        | grep -E '^[0-9-]+ [0-9:]+ (health|redirect|local names|network check|private dns|unbound: emptied|settings: applied \(.*(RESOLVER|HIDE_SNI))' \
        | tail -n 8 | awk '{ l[NR] = $0 } END { for (i = NR; i >= 1; i--) print l[i] }' \
        | while IFS= read -r line; do
            printf '%s{"time":"%s","text":"%s"}' "$separator" \
                "$(json_esc "${line%% *} $(echo "$line" | cut -d' ' -f2)")" \
                "$(json_esc "$(echo "$line" | cut -d' ' -f3-)")"
            separator=,
        done
}

# network_json: everything the Network card shows. "summary" is its one line
# when collapsed: a level (ok, warn, bad) and the text.
network_json() {
    local kind captive validated nat64 wanted since upstream private_dns spoofed_at
    local check_net check_verdict name_state level message why line
    netdns_read
    kind=""
    case " $net_transports " in
        *" WIFI "*) kind="Wi-Fi" ;;
        *" ETHERNET "*) kind="Ethernet" ;;
        *" CELLULAR "*) kind="Mobile data" ;;
    esac
    if [ "$net_none" = 1 ] || [ -z "$net_id" ]; then kind="No network"
    elif [ -z "$kind" ]; then kind="Network"
    fi
    [ "$net_is_vpn" = 1 ] && kind="$kind (VPN)"
    captive=0; validated=0
    case "&$net_capabilities&" in *"&CAPTIVE_PORTAL&"*) captive=1 ;; esac
    case "&$net_capabilities&" in *"&VALIDATED&"*) validated=1 ;; esac
    nat64=0
    dumpsys connectivity 2>/dev/null | grep -q 'Nat64Prefix: [0-9a-fA-F]' && nat64=1
    # What Unbound asks now.
    wanted="$(resolver_label "$(opt RESOLVER)")"; [ "$(opt RESOLVER)" = recursive ] && wanted=Recursive
    since=0
    if ! unbound_running; then upstream=down
    elif [ "$(setting_get REDIRECT 1)" != 1 ]; then upstream=off
    elif [ -f "$RUN/bypass" ]; then upstream=held; since="$(stat -c %Y "$RUN/bypass" 2>/dev/null)"
    elif [ -f "$RUN/netdns" ]; then upstream=network; since="$(stat -c %Y "$RUN/netdns" 2>/dev/null)"
    else upstream=own
    fi
    private_dns="$(settings get global private_dns_mode 2>/dev/null)"
    # Unbound emptied its cache after a flood of forged replies (cachesave.sh):
    # in the line for a day.
    spoofed_at="$(cat "$UNWANTED_LAST" 2>/dev/null)"; case "$spoofed_at" in ''|*[!0-9]*) spoofed_at=0 ;; esac
    netcheck_load
    check_net="$(netcheck_get net)"
    check_verdict=""; [ -n "$last_check" ] && [ "$check_net" = "$net_id" ] && check_verdict="$(netcheck_get verdict)"
    # What the supervisor did about the server's name here (hidename.sh).
    hidename_read
    name_state=""; [ -n "$net_id" ] && [ "$hidename_net" = "$net_id" ] && [ "$(opt RESOLVER)" != recursive ] && name_state="$hidename_state"
    # The one line: the first that applies.
    level=ok
    # Falling back off (fail_closed overwrites $setting_value): the redirect
    # stays while Unbound is down or starting, and lookups fail.
    if [ "$upstream" = down ]; then level=bad; message="Unbound is not running"
        fail_closed && redirect_active && message="DNS blocked: Unbound is not running"
    elif [ -e "$RUN/blocklist.starting" ] && fail_closed && redirect_active; then
        level=warn; message="DNS blocked: Unbound is starting"
    elif [ "$kind" = "No network" ]; then level=warn; message="no network"
    elif [ "$captive" = 1 ]; then level=warn; message="sign in to this network"
    elif [ "$upstream" = held ]; then level=bad; message="not blocking: Unbound cannot resolve here"
         [ "$name_state" = blocked ] && message="not blocking: encrypted DNS blocked"
    elif [ "$upstream" = network ]; then level=warn; message="network's DNS"
         why="$(netcheck_short "$check_verdict")"; [ "$name_state" = blocked ] && why="encrypted DNS blocked"
         [ -n "$why" ] && message="$message: $why"
    elif [ "$upstream" = off ]; then level=warn; message="redirect off: apps use the network's DNS"
    elif [ -f "$RUN/health.error" ]; then level=bad; message="lookups fail: Unbound cannot resolve here"
         [ "$name_state" = blocked ] && message="lookups fail: encrypted DNS blocked"
    else
        case "$private_dns" in
            ''|off|null) message="all good" ;;
            *) level=warn; message="Private DNS is on and bypasses Unbound" ;;
        esac
        if [ "$message" = "all good" ] && [ "$spoofed_at" -gt $(( $(now) - 86400 )) ]; then
            level=warn; message="possible cache poisoning attempt: cache emptied"
        fi
        [ "$message" = "all good" ] && [ "$name_state" = on ] && message="server name hidden on this network"
    fi
    if [ "$kind" = "No network" ]; then line="No network"; [ "$message" = "no network" ] || line="$line · $message"
    else line="$kind · $message"
    fi
    printf '{"summary":{"level":"%s","text":"%s"},' "$level" "$(json_esc "$line")"
    printf '"network":{"id":"%s","type":"%s","dns":"%s","vpn":%s,"captive":%s,"validated":%s,"nat64":%s},' \
        "$(json_esc "$net_id")" "$(json_esc "$kind")" "$(json_esc "$net_dns")" "$(json_bool "$net_is_vpn")" \
        "$(json_bool "$captive")" "$(json_bool "$validated")" "$(json_bool "$nat64")"
    printf '"upstream":{"now":"%s","since":%s,"want":"%s","network_dns":"%s"},' "$upstream" \
        "$(json_num "$since")" "$(json_esc "$wanted")" "$(json_esc "$(cat "$RUN/netdns" 2>/dev/null | cut -d' ' -f2-)")"
    printf '"spoof_last":%s,' "$spoofed_at"
    printf '"name_hidden":%s,"dot_blocked":%s,' "$(json_bool "$([ "$name_state" = on ] && echo 1 || echo 0)")" \
        "$(json_bool "$([ "$name_state" = blocked ] && echo 1 || echo 0)")"
    printf '"hide_sni":%s,"private_dns":"%s","local_names":"%s",' "$(json_bool "$(opt HIDE_SNI)")" \
        "$(json_esc "$private_dns")" "$(json_esc "$(localnames_info | sed 's/^local names: //')")"
    printf '"check_running":%s,"check":' "$(locked netcheck && echo true || echo false)"
    netcheck_json
    printf ',"check_current":%s,"events":[' "$(json_bool "$([ -n "$check_verdict" ] && echo 1 || echo 0)")"
    _network_events
    printf ']}\n'
}
