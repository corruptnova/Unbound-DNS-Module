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
        address = $0; name = ""; port = 853
        hash = index(address, "#")
        if (hash) { name = substr(address, hash + 1); address = substr(address, 1, hash - 1) }
        if (match(address, /@[0-9]+$/)) { port = substr(address, RSTART + 1); address = substr(address, 1, RSTART - 1) }
        # The provider: the last two labels of its name.
        count = split(tolower(name), label, ".")
        provider = (count > 1) ? label[count - 1] "." label[count] : tolower(name)
        if (!(provider in name_of)) { name_of[provider] = name; order[++providers] = provider }
        if (name != name_of[provider]) next
        if (!(name in first)) first[name] = address " " port
        if (address !~ /:/ && !(name in ipv4)) ipv4[name] = address " " port
    }
    END {
        for (i = 1; i <= providers && i <= 2; i++) {
            name = name_of[order[i]]
            print ((name in ipv4) ? ipv4[name] : first[name]) " " name
        }
    }'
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
    if awk -v seconds="$secured_at" 'BEGIN { exit !(seconds + 0 > 0) }'; then echo ok
    elif awk -v seconds="$connected_at" 'BEGIN { exit !(seconds + 0 > 0) }'; then echo cut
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
# in use, and write NETCHECK. Verdicts, the first that holds:
#   clock      the phone's clock is more than 5 minutes off
#   recursive  there are no servers to try
#   ok         Unbound's way gets through to a server
#   servers    none of the servers answers, but 1.1.1.1 does (_check_control)
#   sni        with the server's name it fails, without it connects
#   port       nothing connects
#   intercept  a certificate is not valid for its name
#   fail       none of these
# Without a certificate bundle no certificate is checked (ca=0), so there is
# no "intercept" either.
#
# It ends with run/netcheck.new, for the supervisor. "auto" (started by it):
# only another verdict, or another network, is logged.
netcheck_run() {
    local before resolver clock_off control verdict
    netdns_read
    netcheck_load
    before="$(netcheck_get net) $(netcheck_get verdict)"
    resolver="$(opt RESOLVER)"
    check_hide=0; hide_sni && check_hide=1
    check_bundle="$(ca_bundle 2>/dev/null)" || check_bundle=""
    clock_off="$(_check_clock)"
    _check_servers "$resolver"
    control="$(_check_control)"
    verdict="$(_check_verdict "$resolver" "$clock_off" "$control")"
    {
        echo "time=$(now)"
        echo "net=$net_id"
        echo "resolver=$resolver"
        echo "hide=$check_hide"
        echo "clock=$clock_off"
        echo "ca=$([ -n "$check_bundle" ] && echo 1 || echo 0)"
        echo "control=$control"
        echo "verdict=$verdict"
        printf '%s' "$check_lines"
    } > "$NETCHECK.tmp" && mv -f "$NETCHECK.tmp" "$NETCHECK"
    netcheck_load
    true > "$RUN/netcheck.new"
    [ "${1:-}" = auto ] && [ "$before" = "$net_id $verdict" ] || log "network check: $verdict"
}

# _check_servers RESOLVER: try up to two of the resolver's servers, with the
# server's name and, where that fails or the name is hidden, without. Sets:
#   $check_lines         a "server=" line of the file for each
#   $check_count         how many there were, $check_first the first's address
#   $check_ok            1 when one can be reached the way Unbound does it
#   $check_name_blocked  1 when one answers only without its name
#   $check_port_blocked  1 when none connects at all
#   $check_bad_cert      1 when a certificate is not valid for its name
_check_servers() {
    local address port name named bare result
    check_lines=""; check_count=0; check_first=""
    check_ok=0; check_name_blocked=0; check_port_blocked=1; check_bad_cert=0
    [ "$1" != recursive ] || return 0
    while read -r address port name; do
        [ -n "$address" ] || continue
        check_count=$((check_count + 1))
        [ -n "$check_first" ] || check_first="$address"
        named="$(_check_tls "$address" "$port" "$name")"
        bare=-                              # not tried
        if [ "$check_hide" = 1 ] || [ "$named" != ok ]; then
            bare="$(_check_tls "$address" "$port")"
        fi
        result="$named"; [ "$check_hide" = 1 ] && result="$bare"
        [ "$result" = ok ] && check_ok=1
        [ "$named" != ok ] && [ "$bare" = ok ] && check_name_blocked=1
        [ "$named" = cert ] && check_bad_cert=1
        case "$named $bare" in "port port"|"port -") ;; *) check_port_blocked=0 ;; esac
        check_lines="${check_lines}server=$address $port $name $named $bare$NL"
    done <<EOF
$(_check_targets)
EOF
}

# _check_control: where the servers are all of one provider, it may be the
# provider that is down, or a server of the user's own, not the network that
# blocks. Then Cloudflare's 1.1.1.1 is tried too, unless it was the one: where
# that works, the network lets encrypted DNS through. Not for a server that
# answers without its name only: that is the network's doing. Prints what
# _check_tls does, or "-" when it was not tried.
_check_control() {
    if [ "$check_count" != 1 ] || [ "$check_ok" = 1 ] || [ "$check_first" = 1.1.1.1 ]; then
        echo -
    elif [ "$check_name_blocked" = 1 ] && [ "$check_bad_cert" = 0 ]; then
        echo -
    elif [ "$check_hide" = 1 ]; then
        _check_tls 1.1.1.1 853
    else
        _check_tls 1.1.1.1 853 cloudflare-dns.com
    fi
}

# _check_verdict RESOLVER CLOCK_OFF CONTROL: see netcheck_run.
_check_verdict() {
    if [ -n "$2" ] && [ "${2#-}" -gt 300 ]; then echo clock
    elif [ "$1" = recursive ]; then echo recursive
    elif [ "$check_count" = 0 ]; then echo fail
    elif [ "$check_ok" = 1 ]; then echo ok
    elif [ "$3" = ok ]; then echo servers
    elif [ "$check_name_blocked" = 1 ]; then echo sni
    elif [ "$check_port_blocked" = 1 ]; then echo port
    elif [ "$check_bad_cert" = 1 ]; then echo intercept
    else echo fail
    fi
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

# netcheck_name_works: in the check netcheck_load read, a server was reached with
# its name.
netcheck_name_works() {
    printf '%s\n' "$last_check" | awk '/^server=/ && $4 == "ok" { works = 1 } END { exit !works }'
}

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
        | tail -n 8 | awk '{ line[NR] = $0 } END { for (i = NR; i >= 1; i--) print line[i] }' \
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
    local validated nat64 wanted
    netdns_read
    _network_kind
    network_captive=0; validated=0; nat64=0
    case "&$net_capabilities&" in *"&CAPTIVE_PORTAL&"*) network_captive=1 ;; esac
    case "&$net_capabilities&" in *"&VALIDATED&"*) validated=1 ;; esac
    dumpsys connectivity 2>/dev/null | grep -q 'Nat64Prefix: [0-9a-fA-F]' && nat64=1
    _network_upstream
    wanted="$(resolver_label "$(opt RESOLVER)")"; [ "$(opt RESOLVER)" = recursive ] && wanted=Recursive
    network_private_dns="$(settings get global private_dns_mode 2>/dev/null)"
    # When Unbound emptied its cache after a flood of forged replies
    # (cachesave.sh): in the line for a day.
    network_spoofed_at="$(cat "$UNWANTED_LAST" 2>/dev/null)"
    case "$network_spoofed_at" in ''|*[!0-9]*) network_spoofed_at=0 ;; esac
    # What the last check says, if it was on this network.
    netcheck_load
    network_verdict=""
    if [ -n "$last_check" ] && [ "$(netcheck_get net)" = "$net_id" ]; then
        network_verdict="$(netcheck_get verdict)"
    fi
    # What the supervisor did about the server's name here (hidename.sh): "on"
    # (hidden), "blocked" (hiding it did not help), or nothing.
    hidename_read
    network_name_state=""
    if [ -n "$net_id" ] && [ "$hidename_net" = "$net_id" ] && [ "$(opt RESOLVER)" != recursive ]; then
        network_name_state="$hidename_state"
    fi
    _network_summary

    printf '{"summary":{"level":"%s","text":"%s"},' "$network_level" "$(json_esc "$network_line")"
    printf '"network":{"id":"%s","type":"%s","dns":"%s","vpn":%s,"captive":%s,"validated":%s,"nat64":%s},' \
        "$(json_esc "$net_id")" "$(json_esc "$network_kind")" "$(json_esc "$net_dns")" "$(json_bool "$net_is_vpn")" \
        "$(json_bool "$network_captive")" "$(json_bool "$validated")" "$(json_bool "$nat64")"
    printf '"upstream":{"now":"%s","since":%s,"want":"%s","network_dns":"%s"},' "$network_upstream" \
        "$(json_num "$network_since")" "$(json_esc "$wanted")" "$(json_esc "$(cat "$RUN/netdns" 2>/dev/null | cut -d' ' -f2-)")"
    printf '"spoof_last":%s,' "$network_spoofed_at"
    printf '"name_hidden":%s,"dot_blocked":%s,' "$([ "$network_name_state" = on ] && echo true || echo false)" \
        "$([ "$network_name_state" = blocked ] && echo true || echo false)"
    printf '"hide_sni":%s,"remembered":%s,"private_dns":"%s","local_names":"%s",' "$(json_bool "$(opt HIDE_SNI)")" \
        "$([ "$network_name_state" = on ] && hidename_known "$net_name" && echo true || echo false)" \
        "$(json_esc "$network_private_dns")" "$(json_esc "$(localnames_info | sed 's/^local names: //')")"
    printf '"check_running":%s,"check":' "$(locked netcheck && echo true || echo false)"
    netcheck_json
    printf ',"check_current":%s,"events":[' "$([ -n "$network_verdict" ] && echo true || echo false)"
    _network_events
    printf ']}\n'
}

# _network_kind: in $network_kind, the network's kind as the card names it.
_network_kind() {
    case " $net_transports " in
        *" WIFI "*) network_kind="Wi-Fi" ;;
        *" ETHERNET "*) network_kind="Ethernet" ;;
        *" CELLULAR "*) network_kind="Mobile data" ;;
        *) network_kind="Network" ;;
    esac
    if [ "$net_none" = 1 ] || [ -z "$net_id" ]; then network_kind="No network"; fi
    [ "$net_is_vpn" = 0 ] || network_kind="$network_kind (VPN)"
}

# _network_upstream: whom Unbound asks now, in $network_upstream, and since when
# ($network_since; 0: not known). "down": Unbound does not run; "off": the
# redirect is off; "held": the redirect is held off, as Unbound cannot resolve;
# "network": the network's DNS servers; "own": its own upstream.
_network_upstream() {
    network_since=0
    if ! unbound_running; then network_upstream=down
    elif [ "$(setting_get REDIRECT 1)" != 1 ]; then network_upstream=off
    elif [ -f "$RUN/bypass" ]; then
        network_upstream=held; network_since="$(stat -c %Y "$RUN/bypass" 2>/dev/null)"
    elif [ -f "$RUN/netdns" ]; then
        network_upstream=network; network_since="$(stat -c %Y "$RUN/netdns" 2>/dev/null)"
    else network_upstream=own
    fi
}

# _network_summary: the card's one line, in $network_level and $network_line:
# the kind of network, and the first of these that applies.
_network_summary() {
    local message
    _network_problem || _network_all_good
    # $network_message may only repeat the kind.
    message=" · $network_message"
    [ "$network_message" != "no network" ] || message=""
    network_line="$network_kind$message"
}

# _network_problem: something keeps DNS from working as set: $network_level and
# $network_message say what. Fails when nothing does.
_network_problem() {
    local why
    if [ "$network_upstream" = down ]; then
        network_level=bad; network_message="Unbound is not running"
        # Falling back off: the redirect stays, and lookups fail.
        fail_closed && redirect_active && network_message="DNS blocked: Unbound is not running"
    elif [ -e "$RUN/blocklist.starting" ] && fail_closed && redirect_active; then
        network_level=warn; network_message="DNS blocked: Unbound is starting"
    elif [ "$network_kind" = "No network" ]; then
        network_level=warn; network_message="no network"
    elif [ "$network_captive" = 1 ]; then
        network_level=warn; network_message="sign in to this network"
    elif [ "$network_upstream" = held ]; then
        network_level=bad; network_message="not blocking: Unbound cannot resolve here"
        [ "$network_name_state" = blocked ] && network_message="not blocking: encrypted DNS blocked"
    elif [ "$network_upstream" = network ]; then
        network_level=warn; network_message="network's DNS"
        why="$(netcheck_short "$network_verdict")"
        [ "$network_name_state" = blocked ] && why="encrypted DNS blocked"
        [ -n "$why" ] && network_message="$network_message: $why"
    elif [ "$network_upstream" = off ]; then
        network_level=warn; network_message="redirect off: apps use the network's DNS"
    elif [ -f "$RUN/health.error" ]; then
        network_level=bad; network_message="lookups fail: Unbound cannot resolve here"
        [ "$network_name_state" = blocked ] && network_message="lookups fail: encrypted DNS blocked"
    else return 1
    fi
    return 0
}

# _network_all_good: the same where DNS works, with what is still worth saying.
_network_all_good() {
    # Private DNS, turned on by hand (the module sets it to Off after each boot). With
    # a server's name Android asks no other, and the redirect refuses port 853 to all
    # but Unbound: lookups fail. On Automatic ("opportunistic") they fall back to
    # Unbound. But Android reaches some servers over HTTP/3 (Google's and Cloudflare's,
    # by their name or if the network hands out their address): then they go around it.
    case "$network_private_dns" in
        ''|off|null) ;;
        *)  network_level=warn; [ "$network_private_dns" != hostname ] || network_level=bad
            network_message="Private DNS is on: set it to Off"
            return 0 ;;
    esac
    if [ "$network_spoofed_at" -gt $(( $(now) - 86400 )) ]; then
        network_level=warn; network_message="possible cache poisoning attempt: cache emptied"
    elif [ "$network_name_state" = on ]; then
        network_level=ok; network_message="server name hidden on this network"
    else
        network_level=ok; network_message="all good"
    fi
}
