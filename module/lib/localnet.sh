# May Unbound reach a local network? Sourced by ctl.sh, before daemon.sh.
# shellcheck shell=sh

# Since Android 17 only root, "system" and users that hold a permission may
# exchange packets with a local network, the Wi-Fi's or a hotspot's; open to
# all are only the DNS servers the network announces (ports 53 and 853). Without
# it Unbound's user cannot ask another DNS server there (a custom one at home),
# nor answer a hotspot's device over TCP.
# bin/localnet gives it that permission, in the table Android's packet filter
# reads, but only where Android has an entry for Unbound's user itself: its
# system process dies of one that is not its own (src/localnet.c). The phones
# seen so far have none, so there Unbound goes without.
# Android fills the table as it starts, which is after the supervisor does, and
# again should its system process restart; a reboot forgets it all.

# localnet_tick: on each pass of the supervisor. Asks on every pass until
# Unbound's user has the permission or Android is up, then at maintenance only;
# never again where Android has no such table. $localnet_state: "ask" from the
# supervisor's start, "later" (at maintenance), "none".
localnet_tick() {
    local output status
    case "$localnet_state" in
        none) return 0 ;;
        later) [ "$maintenance" = 1 ] || return 0 ;;
    esac
    output="$("$BIN/localnet" allow "$UB_UID" 2>&1)"; status=$?
    case "$status" in
        0)
            localnet_state=later; rm -f "$RUN/localnet.failed"
            [ "$output" = given ] || return 0
            true > "$RUN/localnet"
            log "local networks: Unbound may reach them (this Android asks for a permission)"
            # A server there that did not answer meanwhile: not left out for
            # long.
            ! child_alive || ubctl flush_infra all >/dev/null 2>&1
            return 0 ;;
        2) localnet_state=none; return 0 ;;
    esac
    # Half filled looks like another form: not judged before Android is up.
    [ "$localnet_state" = later ] || [ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ] || return 0
    localnet_state=later
    [ "$status" != 4 ] && [ ! -e "$RUN/localnet.failed" ] || return 0
    log "local networks: Unbound may not reach them (a DNS server of your own there, hotspot lookups over TCP, a blocklist from a server there): $(printf '%s' "$output" | head -n 1)"
    true > "$RUN/localnet.failed"
}

# localnet_leftover: at the supervisor's start. Up to r7 the module made an
# entry of its own, and Android crashed over it whenever an app was removed.
# After an update without a reboot it can still be there: taken back, whatever
# run/localnet says.
localnet_leftover() {
    "$BIN/localnet" remove "$UB_UID" >/dev/null 2>&1
    rm -f "$RUN/localnet"
}

# localnet_clear: taken back, if it was given. Builtins only if not.
localnet_clear() {
    [ -e "$RUN/localnet" ] || return 0
    "$BIN/localnet" remove "$UB_UID" 2>/dev/null
    rm -f "$RUN/localnet"
}

# home_server_address URL: a blocklist's server is on a local network, and
# this Android lets Unbound's user there but not the one downloads run as
# (DL_UID, "nobody"). Prints the server's address as curl wants it. Fails for
# any other server, and where Android has no such limit.
home_server_address() {
    local home_host home_address
    "$BIN/localnet" check "$UB_UID" >/dev/null 2>&1 || return 1
    home_host="${1#https://}"; home_host="${home_host%%/*}"; home_host="${home_host%%:*}"
    home_address="$("$BIN/dropexec" local "$DL_UID" "$DL_UID" "$UB_UID" "$home_host" 2>/dev/null)" || return 1
    case "$home_address" in
        '') return 1 ;;
        *:*) printf '[%s]\n' "$home_address" ;;
        *) printf '%s\n' "$home_address" ;;
    esac
}

# localnet_info: for the diagnostics.
localnet_info() {
    local output words
    output="$("$BIN/localnet" check "$UB_UID" 2>&1)"
    case $? in
        0) words="allowed" ;;
        1) words="not allowed${output:+ ($output)}" ;;
        2) words="no permission needed" ;;
        *) words="unknown${output:+ ($output)}" ;;
    esac
    echo "Unbound on local networks: $words"
}
