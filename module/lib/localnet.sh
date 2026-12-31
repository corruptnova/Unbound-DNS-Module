# Unbound and local networks, on an Android that keeps programs off them.
# Sourced by ctl.sh, before daemon.sh.
# shellcheck shell=sh

# Since Android 17 only root, "system" and users that hold a permission may
# exchange packets with a local network, the Wi-Fi's or a hotspot's. Open to
# all are just the DNS servers that the network announces (ports 53 and 853).
# So Unbound's user cannot ask another DNS server at home, nor answer a
# hotspot's device over TCP; and a blocklist on a server at home does not
# download.
#
# Before 17 no user below 10000 was kept off, though Android 16 can have the same
# tables: all of them, once Google Play has updated that part of it. So its
# version tells, not they (keeps_users_off).
#
# Android has a table of exceptions, too: this user may reach this address.
# bin/localnet makes one for each server there that Unbound's configuration
# names, and one for a hotspot's interface while hotspot.sh has rules for it:
# for Unbound's user alone (a hotspot's for root, too, whom Android lets go
# there anyway; src/localnet.c says why). Downloads run as "nobody", who gets
# one for the list's server while that list downloads.
#
# Android takes away what is there for a network that ends, and everything
# when its system process starts. So the supervisor looks on each pass, and
# soon after a network came up (notify.sh). A server at home can be out of
# reach for the few seconds until then.
#
# Up to r7 the module wrote into Android's table of permissions instead, and
# Android's system process died of that whenever an app was removed. Exceptions
# are made for what we do with them, and the phone's own code was checked, but
# still: should that process crash while one of ours is there, all of them go,
# for good (LOCALNET_OFF), until the owner allows it again on the WebUI's Home.

LOCALNET_OFF="$DATA/localnet.off"       # when it crashed, and what Android logged
RT_TABLES="${UNBOUND_RT_TABLES:-/data/misc/net/rt_tables}"  # netd writes it as a network comes up

# keeps_users_off: whether this Android does.
keeps_users_off() { [ "$(getprop ro.build.version.sdk 2>/dev/null)" -ge 37 ] 2>/dev/null; }

# localnet_servers: the DNS servers that may be on a local network, by address,
# all on one line in run/localnet.servers: your own ones from the settings, and
# custom.conf's if it is in use. A provider's are on the internet. For
# write_main_conf, whenever Unbound's configuration is written.
localnet_servers() {
    {
        [ "$(opt RESOLVER)" != custom ] || configured_forwarders
        [ ! -f "$DATA/custom.conf" ] || [ -f "$RUN/custom.refused" ] \
            || LC_ALL=C awk -v ask=servers -f "$LIB_DIR/customconf.awk" "$DATA/custom.conf"
    } | awk '
        # IPv4 that Android can take for a local network, and all IPv6: a
        # home may have any prefix.
        function is_wanted(address) {
            if (address ~ /^[0-9A-Fa-f:.]*:[0-9A-Fa-f:.]*(%[A-Za-z0-9_.-]+)?$/) return 1
            return address ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ \
                && address ~ /^(10|192\.168|172\.(1[6-9]|2[0-9]|3[01])|169\.254|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7]))\./
        }
        { sub(/[@#].*/, "") }           # its port, and the name in its certificate
        is_wanted($0) && !seen[$0]++ { printf "%s%s", space, $0; space = " " }
        END { if (space != "") print "" }' > "$RUN/localnet.servers.tmp" \
        && mv -f "$RUN/localnet.servers.tmp" "$RUN/localnet.servers"
}

# localnet_start: at the supervisor's start: $localnet_limited, whether there is
# anything to do here at all. What an earlier run left goes: exceptions, and
# what r7 wrote (after an update without a reboot it can still be there).
localnet_start() {
    localnet_open=""; localnet_asked=""; localnet_said=""; localnet_ifaces=""
    android_pid=""
    localnet_ended=""           # the pid of one that ended, not judged yet
    localnet_looks_left=0       # so many passes more, soon after each other
    rm -f "$RUN/localnet" "$RUN/localnet.look" "$RUN/localnet.failed"
    localnet_limited=0
    keeps_users_off || return 0
    "$BIN/localnet" clear "$UB_UID" >/dev/null 2>&1
    [ $? != 2 ] || return 0             # it has no such tables
    localnet_limited=1
    true > "$RUN/localnet.download"; _localnet_download_left
}

# _localnet_download_left: a list update that was killed could not close what it
# had opened (home_server_open): that goes, unless another one runs. Builtins
# only if there is nothing.
_localnet_download_left() {
    [ -e "$RUN/localnet.download" ] && lock update || return 0
    "$BIN/localnet" clear "$DL_UID" >/dev/null 2>&1
    rm -f "$RUN/localnet.download"
    unlock update
}

# localnet_tick: Unbound may reach what the configuration, the hotspot and the
# network ask for now, and nothing else. On each pass of the supervisor, and
# before Unbound starts. $localnet_open: what it may reach (ADDRESS%INTERFACE,
# or %INTERFACE for all on it), and $localnet_ifaces the hotspot's interfaces.
# Builtins only while nothing is asked for, or nothing of it is off limits.
localnet_tick() {
    local servers ifaces iface output status line problem added
    if [ "$localnet_limited" = 0 ]; then
        [ ! -e "$RUN/localnet.look" ] || rm -f "$RUN/localnet.look"
        return 0
    fi
    if [ -e "$RUN/localnet.look" ]; then
        rm -f "$RUN/localnet.look"; localnet_looks_left=5
    elif [ "$localnet_looks_left" -gt 0 ]; then
        localnet_looks_left=$((localnet_looks_left - 1))
    fi
    [ "$maintenance" = 0 ] || _localnet_download_left
    if [ -n "$localnet_open" ] && ! proc_alive "$android_pid"; then
        "$BIN/localnet" open "$UB_UID" >/dev/null 2>&1
        localnet_open=""; localnet_ended="$android_pid"; localnet_looks_left=5
    fi
    if [ -n "$localnet_ended" ]; then
        _android_runs || return 0
        _localnet_judge "$localnet_ended"; localnet_ended=""
    fi
    _hotspot_ifaces; localnet_ifaces="$ifaces"
    servers=""; read -r servers 2>/dev/null < "$RUN/localnet.servers"
    if [ -e "$LOCALNET_OFF" ]; then servers=""; ifaces=""; fi
    if [ -n "$servers$ifaces" ]; then
        _android_runs || return 0           # Android is starting
        [ -e "$RUN/localnet" ] || true > "$RUN/localnet"        # for localnet_clear
    elif [ ! -e "$RUN/localnet" ]; then
        localnet_looks_left=0
        return 0
    fi

    # Nothing of it was off limits: so it stays until the network changes, and
    # inotifyd tells of that. At maintenance all the same.
    if [ -z "$localnet_open" ] && [ "$servers $ifaces" = "$localnet_asked" ] && [ "$localnet_looks_left" = 0 ] \
            && [ "$watch_count" = 3 ] && [ "$maintenance" = 0 ]; then
        return 0
    fi
    localnet_asked="$servers $ifaces"

    # shellcheck disable=SC2086  # one server per word
    set -- $servers
    for iface in $ifaces; do set -- "$@" "%$iface"; done
    output="$("$BIN/localnet" open "$UB_UID" "$@" 2>&1)"; status=$?
    localnet_open=""; added=0; problem=""
    while read -r line; do
        case "$line" in
            '') ;;
            localnet:*) problem="$line" ;;
            +*) localnet_open="$localnet_open ${line#+}"; added=1 ;;
            *) localnet_open="$localnet_open $line" ;;
        esac
    done <<OUTPUT
$output
OUTPUT
    if [ "$status" = 0 ]; then
        [ ! -e "$RUN/localnet.failed" ] || rm -f "$RUN/localnet.failed"
        [ $# != 0 ] || rm -f "$RUN/localnet"
    elif [ ! -e "$RUN/localnet.failed" ]; then
        log "local networks: Unbound cannot be let past Android's filter: ${problem:-status $status}"
        true > "$RUN/localnet.failed"
    fi
    [ "$added" = 1 ] || return 0
    # A server it could not reach until now: asked again at once, and not left
    # out for having been silent.
    ! child_alive || ubctl flush_infra all >/dev/null 2>&1
    [ "$cannot_resolve" != 1 ] || true > "$RUN/recheck"
    [ "$localnet_open" != "$localnet_said" ] || return 0
    localnet_said="$localnet_open"
    # shellcheck disable=SC2086  # one entry per word
    log "local networks: Unbound may reach $(_localnet_words $localnet_open) (Android keeps it off them otherwise)"
}

# _hotspot_ifaces: the interfaces that hotspot.sh has rules for, in $ifaces.
_hotspot_ifaces() {
    ifaces=""
    [ ! -e "$RUN/hotspot" ] || read -r ifaces < "$RUN/hotspot"
}

# localnet_hotspot: later in the pass, when hotspot.sh has had its turn: a
# hotspot that came or went is seen to at once. Builtins only if none did.
localnet_hotspot() {
    local ifaces
    _hotspot_ifaces
    [ "$ifaces" = "$localnet_ifaces" ] || localnet_tick
}

# _localnet_words ENTRY...: what localnet opened, as people say it.
_localnet_words() {
    local entry words
    words=""
    for entry in "$@"; do
        case "$entry" in
            %*) words="${words:+$words, }every device on ${entry#%}" ;;
            *) words="${words:+$words, }${entry%\%*} on ${entry##*%}" ;;
        esac
    done
    printf '%s' "$words"
}

# localnet_clear: Unbound may reach nothing there any more. Builtins only if it
# may not anyway.
localnet_clear() {
    [ -e "$RUN/localnet" ] || return 0
    "$BIN/localnet" clear "$UB_UID" >/dev/null 2>&1
    rm -f "$RUN/localnet"; localnet_open=""; localnet_asked=""
}

# --- Android's system process, while an exception of ours is there ----------------

# _android_runs: it is there, with the pid in $android_pid. Builtins only while
# it is the one from before.
_android_runs() {
    proc_alive "$android_pid" && return 0
    android_pid="$("${UNBOUND_PIDOF:-pidof}" system_server 2>/dev/null)"
    android_pid="${android_pid%% *}"
    localnet_asked=""           # another one: it fills its tables anew
    [ -n "$android_pid" ]
}

# _localnet_judge PID: Android runs again. The process with this PID ended while
# an exception was there, which was closed then. Did it crash? Then perhaps over
# that: no more of them. (If Android's log cannot be read, it is taken for a
# crash. A restart on purpose, from the root manager's menu say, logs none.)
# Never before Android is back: a phone that shuts down ends that process, too,
# and then its log.
_localnet_judge() {
    local lines crash
    [ ! -e "$LOCALNET_OFF" ] || return 0
    if lines="$(timeout 10 logcat -b crash -b system -d -v threadtime \
            -s AndroidRuntime:E libc:F Watchdog:W 2>/dev/null)"; then
        # The last crash of that process, and where in Android it was.
        crash="$(printf '%s\n' "$lines" | awk -v pid="$1" '
            $3 != pid { next }
            /FATAL EXCEPTION IN SYSTEM PROCESS|Fatal signal|WATCHDOG KILLING SYSTEM PROCESS/ { crash = ""; left = 12 }
            left-- > 0 { crash = crash $0 "\n" }
            END { printf "%s", crash }')"
    else
        crash="(its log cannot be read)"
    fi
    if [ -z "$crash" ]; then
        log "local networks: Android's system process was restarted"
        return 0
    fi
    printf '%s: %s\n' "$(date '+%Y-%m-%d %H:%M')" "$crash" > "$LOCALNET_OFF"
    log "local networks: Android's system process crashed while Unbound had an exception for them. In case that was why, there are none until you allow it again (WebUI, Home): ${crash%%"$NL"*}"
}

# localnet_allow: "ctl.sh localnet-allow", the button on the WebUI's Home.
localnet_allow() {
    if [ -e "$LOCALNET_OFF" ]; then
        rm -f "$LOCALNET_OFF"
        log "local networks: allowed again"
        wake_daemon
    fi
    printf '{"ok":true}\n'
}

# --- a blocklist on a server at home ------------------------------------------------

# home_server_open URL: its server is on a local network that Android keeps
# "nobody" (DL_UID), who downloads it, off: that user may reach this one server
# until home_server_close. $home_server: what curl's --connect-to wants, so that
# it uses the address that is open. Fails for any other server, and on an
# Android that keeps nobody off.
home_server_open() {
    local host address
    [ ! -e "$LOCALNET_OFF" ] && keeps_users_off && "$BIN/localnet" list "$DL_UID" >/dev/null 2>&1 || return 1
    host="${1#https://}"; host="${host%%/*}"; host="${host%%:*}"
    address="$("$BIN/dropexec" local "$DL_UID" "$DL_UID" "$UB_UID" "$host" 2>/dev/null)"
    [ -n "$address" ] && _android_runs || return 1
    true > "$RUN/localnet.download"         # for _localnet_download_left
    if [ -z "$("$BIN/localnet" open "$DL_UID" "$address" 2>/dev/null)" ]; then
        rm -f "$RUN/localnet.download"
        return 1
    fi
    case "$address" in *:*) address="[$address]" ;; esac
    home_server="$host::$address:"
}

home_server_close() {
    local ended waited
    "$BIN/localnet" open "$DL_UID" >/dev/null 2>&1
    rm -f "$RUN/localnet.download"
    ! proc_alive "$android_pid" || return 0
    # Android's system process ended meanwhile. (Not back after a minute, and
    # this still runs: the phone is not shutting down.)
    ended="$android_pid"; waited=0
    until _android_runs || [ "$waited" -ge 60 ]; do sleep 1; waited=$((waited + 1)); done
    _localnet_judge "$ended"
}

# --- diagnostics ----------------------------------------------------------------------

localnet_info() {
    local output status servers words
    output=""; status=2
    if keeps_users_off; then output="$("$BIN/localnet" list "$UB_UID" 2>&1)"; status=$?; fi
    servers=""; read -r servers 2>/dev/null < "$RUN/localnet.servers"
    if [ "$status" = 2 ]; then words="this Android keeps nobody off them"
    elif [ -e "$LOCALNET_OFF" ]; then words="off since $(head -n 1 "$LOCALNET_OFF")"
    elif [ "$status" != 0 ]; then words="unknown ($output)"
    elif [ -n "$output" ]; then
        # shellcheck disable=SC2086  # one entry per word
        words="may reach $(_localnet_words $output)"
    elif [ -n "$servers" ]; then words="none of its servers there is on this network ($servers)"
    else words="no server there in the settings"; fi
    echo "Unbound on local networks: $words"
    [ ! -e "$LOCALNET_OFF" ] || sed -n '2,$s/^/  /p' "$LOCALNET_OFF"
}
