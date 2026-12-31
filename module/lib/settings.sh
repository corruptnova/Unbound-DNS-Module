# Unbound settings chosen in the WebUI or the installer: defaults,
# validation and rendering into options.conf. Sourced; needs common.sh.
# shellcheck shell=sh

FORWARDERS="$DATA/forwarders.list"     # custom DoT servers, "addr[@port]#tls-name"
OPTIONS_CONF="$DATA/options.conf"
CA_IN_CHROOT="$DATA/ca.pem"
# Names that cannot exist on the internet: options.conf lets them answer
# with local addresses, and the local names (localnames.sh) forward them.
LOCAL_FIXED="lan. home.arpa. internal. home. localdomain."
# DNS-over-HTTPS servers' names (BLOCK_DOH): see doh_zones.
DOH_LIST="$MODDIR/conf/doh.list"

SETTING_KEYS="RESOLVER CACHE_SIZE CACHE_MIN_TTL CACHE_MAX_TTL PREFETCH SERVE_EXPIRED CACHE_KEEP THREADS DNSSEC DNSSEC_PERMISSIVE QNAME_MIN REBIND_PROTECT REBIND_ALLOW UPSTREAM_IPV6 BLOCK_ANSWER LOG_LEVEL NETWORK_FALLBACK NOTIFY LOG_BLOCKED LOCAL_NAMES HIDE_SNI BLOCK_DOH HOTSPOT"

setting_default() {
    case "$1" in
        RESOLVER) echo recursive ;;
        CACHE_SIZE) echo medium ;;
        CACHE_MIN_TTL) echo 0 ;;
        CACHE_MAX_TTL) echo 86400 ;;
        PREFETCH|SERVE_EXPIRED|CACHE_KEEP|DNSSEC|QNAME_MIN|UPSTREAM_IPV6|NETWORK_FALLBACK|NOTIFY|LOCAL_NAMES|BLOCK_DOH|HOTSPOT) echo 1 ;;
        DNSSEC_PERMISSIVE|REBIND_PROTECT|LOG_BLOCKED|HIDE_SNI) echo 0 ;;
        THREADS) echo 1 ;;
        BLOCK_ANSWER) echo nxdomain ;;
        LOG_LEVEL) echo 1 ;;
    esac
}

# opt KEY: the stored value, or the default.
opt() { setting_get "$1" "$(setting_default "$1")"; }

# num_in VALUE MIN MAX. No leading zeros: the shell's arithmetic takes 010 for
# 8, and stops the script at 08.
num_in() {
    case "$1" in ''|*[!0-9]*|0?*) return 1 ;; esac
    [ "${#1}" -le 7 ] && [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]
}

# refresh_hours: the hours between list updates. One that is not valid (a
# version before this one took 08) counts as the default.
refresh_hours() {
    local hours
    hours="$(setting_get REFRESH_HOURS 24)"
    if num_in "$hours" 1 168; then echo "$hours"; else echo 24; fi
}

# setting_valid KEY VALUE
setting_valid() {
    local kept_form
    case "$1" in
        RESOLVER) case "$2" in recursive|cloudflare|quad9|controld|custom) return 0 ;; esac ;;
        CACHE_SIZE) case "$2" in small|medium|large) return 0 ;; esac ;;
        CACHE_MIN_TTL) num_in "$2" 0 3600 && return 0 ;;
        CACHE_MAX_TTL) num_in "$2" 60 604800 && return 0 ;;
        PREFETCH|SERVE_EXPIRED|CACHE_KEEP|DNSSEC|DNSSEC_PERMISSIVE|QNAME_MIN|REBIND_PROTECT|UPSTREAM_IPV6|NETWORK_FALLBACK|NOTIFY|LOG_BLOCKED|LOCAL_NAMES|HIDE_SNI|BLOCK_DOH|HOTSPOT)
            case "$2" in 0|1) return 0 ;; esac ;;
        THREADS) num_in "$2" 1 4 && return 0 ;;
        BLOCK_ANSWER) case "$2" in nxdomain|null) return 0 ;; esac ;;
        LOG_LEVEL) num_in "$2" 0 3 && return 0 ;;
        REBIND_ALLOW) kept_form="$(rebind_allow_norm "$2")" && [ "$kept_form" = "$2" ] && return 0 ;;
    esac
    return 1
}

# rebind_allow_norm LIST: the domains of a comma-separated list
# (REBIND_ALLOW: let through rebind protection, with all under them) as they
# are kept: each as normalise_domain has it, once. Or what is wrong with
# them, and fails.
rebind_allow_norm() {
    local domains count entry domain
    domains=""; count=0
    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        domain="$(normalise_domain "$entry")" || { echo "not a domain: $entry"; return 1; }
        case ",$domains," in *",$domain,"*) continue ;; esac
        count=$((count + 1)); domains="${domains:+$domains,}$domain"
    done <<RNLIST
$(printf '%s' "$1" | tr ', ' '\n\n')
RNLIST
    [ "$count" -le 20 ] || { echo "at most 20 domains may be let through rebind protection"; return 1; }
    printf '%s' "$domains"
}

is_setting_key() { case " $SETTING_KEYS " in *" $1 "*) return 0 ;; esac; return 1; }

# valid_forwarder "addr[@port]#tls-name": IPv4 (each part 0-255, no
# leading zeros, as Unbound reads it) or IPv6 address, optional port
# (1-65535), and the TLS name the server's certificate must carry.
valid_forwarder() {
    local port
    no_newline "$1" || return 1
    printf '%s\n' "$1" | grep -Eq \
        '^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])(\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])){3}|[0-9A-Fa-f]{0,4}(:[0-9A-Fa-f]{0,4}){2,7})(@[0-9]{1,5})?#[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$' \
        || return 1
    case "$1" in
        *@*#*) port="${1#*@}"; port="${port%%#*}"; [ "$port" -ge 1 ] && [ "$port" -le 65535 ] ;;
    esac
}

# Encrypted (DNS-over-TLS) resolvers offered in the installer and WebUI.
# Mullvad's public DNS shut down on 2026-11-02, so it is not offered.
preset_forwarders() {
    local address
    case "$1" in
        cloudflare)
            for address in 1.1.1.1 1.0.0.1 2606:4700:4700::1111 2606:4700:4700::1001; do
                echo "$address@853#cloudflare-dns.com"; done ;;
        quad9)
            for address in 9.9.9.9 149.112.112.112 2620:fe::fe 2620:fe::9; do
                echo "$address@853#dns.quad9.net"; done ;;
        controld)
            for address in 76.76.2.0 76.76.10.0 2606:1a40::0 2606:1a40:1::0; do
                echo "$address@853#p0.freedns.controld.com"; done ;;
        custom)
            [ -f "$FORWARDERS" ] && grep -v '^[[:space:]]*$' "$FORWARDERS" ;;
    esac
}

# configured_forwarders: the DNS-over-TLS servers options.conf forwards to
# for the current RESOLVER, one per line (nothing for recursive).
configured_forwarders() {
    local resolver server
    resolver="$(opt RESOLVER)"
    [ "$resolver" != recursive ] || return 0
    preset_forwarders "$resolver" | while read -r server; do
        valid_forwarder "$server" && echo "$server"
    done
}

resolver_label() {
    case "$1" in
        recursive) echo "Recursive (on this phone)" ;;
        cloudflare) echo "Cloudflare (encrypted)" ;;
        quad9) echo "Quad9 (encrypted)" ;;
        controld) echo "ControlD free (encrypted)" ;;
        custom) echo "Custom servers (encrypted)" ;;
    esac
}

yes_or_no() { if [ "$1" = 1 ]; then echo yes; else echo no; fi; }

# Android's system CA store, copied inside the chroot for DNS-over-TLS.
# Non-zero when the copy could not be put in place.
install_ca_bundle() {
    local bundle
    bundle="$(ca_bundle)" || return 0
    cp -f "$bundle" "$CA_IN_CHROOT.tmp" 2>/dev/null && mv -f "$CA_IN_CHROOT.tmp" "$CA_IN_CHROOT" || return 1
    chmod 0644 "$CA_IN_CHROOT" 2>/dev/null
    return 0
}

# doh_zones: with BLOCK_DOH on, Unbound's zones for the DNS-over-HTTPS
# servers in DOH_LIST: "no such domain" for each name and all under it, so
# browsers and apps fall back to Unbound (Firefox needs that answer, not
# 0.0.0.0, for its signal name). The allowlist wins: a listed name it covers
# (the name or a parent) is left out, and a name it allows under a listed
# one is let through. For the phone alone, not hotspot devices: they go into
# the view "phone". There the lists only answer for names no zone of the view
# covers: so a name you block under one let through is among these too.
doh_zones() {
    local allowlist own_blocklist block_type
    [ "$(opt BLOCK_DOH)" = 1 ] && [ -f "$DOH_LIST" ] || return 0
    allowlist="$ALLOW"; [ -f "$allowlist" ] || allowlist=/dev/null
    own_blocklist="$OWN_BLOCK"; [ -f "$own_blocklist" ] || own_blocklist=/dev/null
    block_type=always_nxdomain; [ "$(opt BLOCK_ANSWER)" = null ] && block_type=always_null
    LC_ALL=C awk -v own_type="$block_type" '
        # parent("a.b.c"): "b.c"; of a name with one label: "".
        function parent(name) { return index(name, ".") ? substr(name, index(name, ".") + 1) : "" }
        # The name, or one above it, is allowed.
        function covered(name) {
            for (; name != ""; name = parent(name)) if (name in allow) return 1
            return 0
        }
        { sub(/#.*/, ""); gsub(/[ \t\r]/, ""); $0 = tolower($0); sub(/\.$/, "") }
        $0 == "" { next }
        FILENAME == ARGV[1] { allow[$0] = 1; next }
        FILENAME == ARGV[2] { own[$0] = 1; next }
        !covered($0) { print "local-zone: \"" $0 ".\" always_nxdomain"; blocked[$0] = 1 }
        END {
            # An allowed name under a blocked one gets through.
            for (allowed in allow)
                for (above = parent(allowed); above != ""; above = parent(above))
                    if (above in blocked) {
                        print "local-zone: \"" allowed ".\" transparent"; through[allowed] = 1
                        break
                    }
            # And a name of the own blocklist under that is blocked again.
            for (name in own)
                for (above = name; above != ""; above = parent(above))
                    if (above in through) {
                        if (!(name in through)) print "local-zone: \"" name ".\" " own_type
                        break
                    }
        }' "$allowlist" "$own_blocklist" "$DOH_LIST"
}

# write_options_conf: options.conf, what the settings say in Unbound's terms.
write_options_conf() {
    local threads slabs message_cache record_cache key_cache cache
    threads="$(opt THREADS)"
    slabs=1
    [ "$threads" -ge 2 ] && slabs=2
    [ "$threads" -ge 3 ] && slabs=4
    case "$(opt CACHE_SIZE)" in
        small) message_cache=4m; record_cache=8m; key_cache=2m ;;
        large) message_cache=32m; record_cache=64m; key_cache=8m ;;
        *) message_cache=8m; record_cache=16m; key_cache=4m ;;
    esac
    {
        echo "# Generated from the WebUI settings by ctl.sh; do not edit."
        echo "# Your own settings belong in custom.conf, which is read after this."
        echo "server:"
        echo "    num-threads: $threads"
        for cache in msg rrset infra key; do echo "    $cache-cache-slabs: $slabs"; done
        echo "    msg-cache-size: $message_cache"
        echo "    rrset-cache-size: $record_cache"
        echo "    key-cache-size: $key_cache"
        echo "    cache-min-ttl: $(opt CACHE_MIN_TTL)"
        echo "    cache-max-ttl: $(opt CACHE_MAX_TTL)"
        echo "    prefetch: $(yes_or_no "$(opt PREFETCH)")"
        echo "    prefetch-key: $(yes_or_no "$(opt PREFETCH)")"
        echo "    serve-expired: $(yes_or_no "$(opt SERVE_EXPIRED)")"
        echo "    qname-minimisation: $(yes_or_no "$(opt QNAME_MIN)")"
        echo "    verbosity: $(opt LOG_LEVEL)"
        if [ "$(opt LOG_BLOCKED)" = 1 ]; then echo "    log-local-actions: yes"; fi
        if [ "$(opt DNSSEC)" = 1 ]; then
            echo '    module-config: "validator iterator"'
            echo "    val-permissive-mode: $(yes_or_no "$(opt DNSSEC_PERMISSIVE)")"
        else
            echo '    module-config: "iterator"'
        fi
        _options_rebind
        if [ -s "$CA_IN_CHROOT" ]; then
            echo "    tls-cert-bundle: \"$CA_IN_CHROOT\""
        fi
        _options_upstream
        # What the phone's own port has more than hotspot devices' (runtime.conf).
        echo "view:"
        echo '    name: "phone"'
        echo "    view-first: yes"
        doh_zones | sed 's/^/    /'
    } > "$OPTIONS_CONF.tmp.$$" && mv -f "$OPTIONS_CONF.tmp.$$" "$OPTIONS_CONF"
    chown 0:"$UB_UID" "$OPTIONS_CONF" 2>/dev/null
    chmod 0640 "$OPTIONS_CONF"
}

# _options_rebind: rebind protection: the local addresses that a name on the
# internet may not have, and the names that may.
_options_rebind() {
    local range domain
    if [ "$(opt REBIND_PROTECT)" = 1 ]; then
        # Localhost and unspecified addresses too: a public name pointing
        # at them reaches what listens on the phone itself.
        for range in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16 \
                127.0.0.0/8 0.0.0.0/8 fd00::/8 fe80::/10 ::ffff:0:0/96 ::1/128 ::/128; do
            echo "    private-address: $range"
        done
        # A domain the network announces may answer with local addresses
        # once the local names (localnames.sh) forward it.
        for domain in $(localnames_domains); do
            echo "    private-domain: \"${domain%.}\""
        done
    fi
    # The fixed names always may, so the switch needs no reload (not
    # forwarded, they get no answer anyway), also when custom.conf sets
    # private-address itself (without any, these lines do nothing). So
    # may the exceptions chosen in Settings.
    for domain in $LOCAL_FIXED; do echo "    private-domain: \"${domain%.}\""; done
    opt REBIND_ALLOW | tr ',' '\n' | LC_ALL=C sed -n 's/^[A-Za-z0-9._-]\{1,\}$/    private-domain: "&"/p'
}

# _options_upstream: the encrypted DNS servers to ask, unless Unbound resolves
# by itself. Then it asks a server's IPv4 address first: nearly every server on
# the internet has one, and on networks where IPv6 is there but gets nowhere,
# lookups waited for the other. That one is still tried when IPv4 fails.
_options_upstream() {
    local server
    if [ "$(opt RESOLVER)" = recursive ]; then echo "    prefer-ip4: yes"; return 0; fi
    # Some networks cut TLS connections whose hello names a known DNS server
    # (SNI). Without it the certificate is still checked against the name after
    # "#"; servers that pick their certificate by the name (ControlD, NextDNS)
    # then fail. By the setting, or on this network only (hidename.sh).
    if hide_sni; then echo "    tls-use-sni: no"; fi
    echo "forward-zone:"
    echo '    name: "."'
    echo "    forward-tls-upstream: yes"
    configured_forwarders | while read -r server; do echo "    forward-addr: $server"; done
}

# anchor_json: what root.key says about the DNSSEC root keys.
anchor_json() {
    local root_key last_success modified
    root_key="$(ub_read root.key 2>/dev/null)"
    printf '{"keys":['
    # Matches both the shipped file (". IN DNSKEY 257 ...", spaces) and the
    # file Unbound rewrites while tracking keys (tab-separated fields plus
    # ";;state=" comments).
    printf '%s\n' "$root_key" | LC_ALL=C awk '
        /^;/ { next }
        /DNSKEY[ \t]+257[ \t]/ || /[ \t]DS[ \t]/ {
            id = ""; state = ""
            if (match($0, /id = [0-9]+/)) id = substr($0, RSTART + 5, RLENGTH - 5)
            else if (match($0, /keytag [0-9]+/)) id = substr($0, RSTART + 7, RLENGTH - 7)
            if (match($0, /\[ *[A-Z]+ *\]/)) { state = substr($0, RSTART + 1, RLENGTH - 2); gsub(/ /, "", state) }
            if (id == "") next
            printf "%s{\"id\":%s,\"state\":\"%s\"}", (n++ ? "," : ""), id, state
        }'
    last_success="$(printf '%s\n' "$root_key" | sed -n 's/^;;last_success: \([0-9]*\).*/\1/p' | head -n 1)"
    modified="$(stat -c %Y "$VAR/root.key" 2>/dev/null)"
    printf '],"last_success":%s,"modified":%s}' "$(json_num "$last_success")" "$(json_num "$modified")"
}

settings_json() {
    local first key
    printf '{"settings":{'
    first=1
    for key in $SETTING_KEYS; do
        [ $first = 1 ] || printf ','
        first=0
        printf '"%s":"%s"' "$key" "$(json_esc "$(opt "$key")")"
    done
    printf '},"defaults":{'
    first=1
    for key in $SETTING_KEYS; do
        [ $first = 1 ] || printf ','
        first=0
        printf '"%s":"%s"' "$key" "$(json_esc "$(setting_default "$key")")"
    done
    printf '},"forwarders":'
    json_lines "$FORWARDERS"
    printf ',"apps":%s' "$(json_num "$(grep -c . "$APPS" 2>/dev/null)")"
    printf ',"resolver_label":"%s","anchor":' "$(json_esc "$(resolver_label "$(opt RESOLVER)")")"
    anchor_json
    printf '}\n'
}
