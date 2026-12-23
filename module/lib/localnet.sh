# May Unbound reach a local network? Sourced by ctl.sh, before daemon.sh.
# shellcheck shell=sh

# Since Android 17 only root, "system" and users that hold a permission may
# exchange packets with a local network, the Wi-Fi's or a hotspot's; open to
# all are only the DNS servers the network announces (ports 53 and 853). Without
# it Unbound's user cannot ask another DNS server there (a custom one at home),
# nor answer a hotspot's device over TCP.
# bin/localnet gives it that permission, in the table Android's packet filter
# reads. Android fills the table as it starts, which is after the supervisor
# does, and again should its system process restart; a reboot forgets it all.

# localnet_tick: on each pass of the supervisor. Asks on every pass until
# Unbound's user has the permission or Android is up, then at maintenance
# only; never again where Android has no such table. $_lnet: "ask" from the
# supervisor's start, "later" (at maintenance), "none".
localnet_tick() {
    # shellcheck disable=SC2154  # _maint is the supervisor's (daemon.sh)
    case "$_lnet" in
        none) return 0 ;;
        later) [ "$_maint" = 1 ] || return 0 ;;
    esac
    _lne="$("$BIN/localnet" allow "$UB_UID" 2>&1)"; _lnc=$?
    case "$_lnc" in
        0)
            _lnet=later; rm -f "$RUN/localnet.failed"
            [ "$_lne" = given ] || return 0
            true > "$RUN/localnet"
            log "local networks: Unbound may reach them (this Android asks for a permission)"
            # A server there that did not answer meanwhile: not left out for long.
            ! child_alive || ubctl flush_infra all >/dev/null 2>&1
            return 0 ;;
        2) _lnet=none; return 0 ;;
    esac
    # Half filled looks like another form: not judged before Android is up.
    [ "$_lnet" = later ] || [ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ] || return 0
    _lnet=later
    [ "$_lnc" != 4 ] && [ ! -e "$RUN/localnet.failed" ] || return 0
    log "local networks: Unbound may not reach them (a DNS server of your own there, hotspot lookups over TCP): $(printf '%s' "$_lne" | head -n 1)"
    true > "$RUN/localnet.failed"
}

# localnet_clear: taken back, if it was given. Builtins only if not.
localnet_clear() {
    [ -e "$RUN/localnet" ] || return 0
    "$BIN/localnet" remove "$UB_UID" 2>/dev/null
    rm -f "$RUN/localnet"
}

# localnet_info: for the diagnostics.
localnet_info() {
    _lni="$("$BIN/localnet" check "$UB_UID" 2>&1)"
    case $? in
        0) _lnw="allowed" ;;
        1) _lnw="not allowed${_lni:+ ($_lni)}" ;;
        2) _lnw="no permission needed" ;;
        *) _lnw="unknown${_lni:+ ($_lni)}" ;;
    esac
    echo "Unbound on local networks: $_lnw"
}
