#!/system/bin/sh
# Unbound DNS module control script. Boot (service.sh), the manager's Action
# button and the WebUI all go through here. Run "ctl.sh help" for commands.

# Run under the root manager's busybox, whatever started us, so every script
# sees the same shell and awk/sed/sort. The WebUI uses /system/bin/sh, and
# "sh" on PATH (as nohup runs it) is Android's own too: mksh, which reads
# some patterns otherwise (an unquoted | is an alternative there). So what
# runs us is looked at, not inherited: UNBOUND_IN_BB only holds the pid that
# switched, so a busybox not recognised as one is not switched to for ever.
# The busybox itself without its standalone mode (ASH_STANDALONE=1) would
# still run Android's awk, sed and the rest from PATH, so it switches too.
if [ -z "${UNBOUND_NO_BUSYBOX_REEXEC:-}" ]; then
    for _bb in ${UNBOUND_BUSYBOX:-/data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox}; do
        [ -x "$_bb" ] || continue
        if ! { [ "/proc/$$/exe" -ef "$_bb" ] && [ "${ASH_STANDALONE:-}" = 1 ]; } \
                && [ "${UNBOUND_IN_BB:-}" != "$$" ]; then
            UNBOUND_IN_BB=$$ ASH_STANDALONE=1 exec "$_bb" sh "$0" "$@"
        fi
        break
    done
    export UNBOUND_IN_BB=switched
fi

UNBOUND_MODDIR="${UNBOUND_MODDIR:-$(cd "${0%/*}" && pwd)}"
. "$UNBOUND_MODDIR/lib/common.sh"
. "$LIB_DIR/lists.sh"
. "$LIB_DIR/trust.sh"
. "$LIB_DIR/apps.sh"
. "$LIB_DIR/login.sh"
. "$LIB_DIR/redirect.sh"
. "$LIB_DIR/hotspot.sh"
. "$LIB_DIR/settings.sh"
. "$LIB_DIR/hidename.sh"
. "$LIB_DIR/localnet.sh"
. "$LIB_DIR/daemon.sh"
. "$LIB_DIR/fallback.sh"
. "$LIB_DIR/cachesave.sh"
. "$LIB_DIR/blocked.sh"
. "$LIB_DIR/localnames.sh"
. "$LIB_DIR/netcheck.sh"
. "$LIB_DIR/backup.sh"
umask 022

usage() {
    cat <<'EOF'
usage: ctl.sh <command> [args]

  status                     JSON status
  start | stop | restart     control the supervisor / Unbound
  takeover                   after a hot install: replace the running supervisor
  redirect on|off|toggle     send all DNS to Unbound, or not
  lists                      JSON of blocklists and allowlist
  list-add URL [NAME]        add an https blocklist URL
  list-remove ID             remove a blocklist
  list-enable ID 0|1         disable / enable a blocklist
  allow-add DOMAIN           never block DOMAIN (and its subdomains)
  allow-remove DOMAIN
  block-add DOMAIN           always block DOMAIN and its subdomains (*.DOMAIN works too)
  block-remove DOMAIN
  apps                       JSON of the apps and those left out of the blocking
  app-add PACKAGE            leave an app out of the blocking (com.example.app)
  app-remove PACKAGE
  update-lists [--force] [--bg]
                             download due (or all) lists and rebuild
  rebuild                    rebuild from cached lists and reload Unbound
  set refresh_hours N        list refresh interval, 1-168 hours
  settings                   JSON of Unbound settings and trust anchor state
  settings-apply KEY=VALUE...
                             change settings and reload Unbound, keeping its
                             cache; roll back if it fails
                             (FORWARDERS=addr[@port]#name,...;
                             REBIND_ALLOW=domain,...: may answer with local
                             addresses despite REBIND_PROTECT=1)
  settings-reset             all settings back to defaults
  custom-get | custom-set BASE64
                             read / replace custom.conf (rolled back on error)
  backup-save                save all of the above to a file in Download
  backups                    JSON of the backups in Download
  backup-show NAME           what is in one, and what of it would be left out
  backup-restore NAME [ID]   put it in place of what is there (rolled back on
                             error); ID: only the file backup-show showed
  anchor-update | anchor-reset
                             refresh the DNSSEC root trust anchor / restore
                             the built-in one
  log [module|unbound] [N]   last N log lines (default 200)
  diag                       troubleshooting report (paste it into a bug report)
  network                    JSON for the WebUI's Network card
  netcheck                   check what the network lets through (JSON)
  stats-reset                start the query statistics from zero
  cache-clear                empty Unbound's DNS cache
  blocked                    blocked lookups recorded (JSON)
  blocked-clear              empty that list

  setup | daemon | uninstall-cleanup   used by the module itself
EOF
}

# run_locked NAME TIMEOUT CMD...: wait for a lock, then run CMD.
run_locked() {
    _n="$1"; shift
    case "$_n" in
        update) _busy="a list update is running" ;;
        *) _busy="another change is being applied" ;;
    esac
    lock_wait "$_n" "$1" || die "busy: $_busy"
    shift
    "$@"; _rc=$?
    unlock "$_n"
    return $_rc
}

status_json() {
    _run=0; _pid=""; _mem=0; _err=""; _cm=0
    _uc_q=0; _uc_h=0; _uc_up=0; _uc_cb=0; _uc_ca=0
    if unbound_running; then
        _run=1; _pid="$(unbound_pid)"
        # The DNS cache as it is now ($_uc_cb, $_uc_ca), and the most it may
        # grow to, as Unbound runs it (custom.conf included).
        ub_counters
        _cm="$(cat "$RUN/cache.max" 2>/dev/null)"
        if [ -z "$_cm" ]; then
            _cm=$(( $(json_num "$(ubctl get_option msg-cache-size 2>/dev/null)") \
                  + $(json_num "$(ubctl get_option rrset-cache-size 2>/dev/null)") ))
            [ "$_cm" -gt 0 ] && echo "$_cm" > "$RUN/cache.max"
        fi
        _mem="$(sed -n 's/^VmRSS:[[:space:]]*\([0-9]*\).*/\1/p' "/proc/$_pid/status" 2>/dev/null)"
    fi
    # The last failed start, kept through retries until a start succeeds.
    _err="$(cat "$RUN/start_error" 2>/dev/null)"
    _act=0; redirect_active && _act=1
    _v6="$(cat "$RUN/redirect.v6" 2>/dev/null)"
    _pd="$(settings get global private_dns_mode 2>/dev/null)"
    printf '{"running":%s,"daemon":%s,"pid":%s,' "$(json_bool $_run)" \
        "$(daemon_running && echo true || echo false)" "$(json_num "$_pid")"
    # With falling back off, the redirect stays while Unbound is not
    # running: only then does running:false with the redirect on mean DNS
    # is blocked.
    # Starting: Unbound runs but does not answer yet (its start is under way).
    _sta=0; [ "$_run" = 1 ] && [ -e "$RUN/blocklist.starting" ] && _sta=1
    printf '"redirect_enabled":%s,"redirect_active":%s,"ipv6":"%s","network_fallback":%s,"starting":%s,' \
        "$(json_bool "$(setting_get REDIRECT 1)")" "$(json_bool $_act)" "$(json_esc "${_v6:-}")" \
        "$(json_bool "$(opt NETWORK_FALLBACK)")" "$(json_bool $_sta)"
    printf '"resolver":"%s","resolver_label":"%s",' "$(json_esc "$(opt RESOLVER)")" \
        "$(json_esc "$(resolver_label "$(opt RESOLVER)")")"
    printf '"nat64_bypass_v4":"%s","nat64_bypass_v6":"%s",' \
        "$(json_esc "$(cat "$RUN/nat64.iptables" 2>/dev/null)")" \
        "$(json_esc "$(cat "$RUN/nat64.ip6tables" 2>/dev/null)")"
    printf '"private_dns":"%s","version":"%s","module_version":"%s",' \
        "$(json_esc "$_pd")" "$(json_esc "$(unbound_version)")" "$(json_esc "$(module_version)")"
    # Saved totals plus what Unbound counted since the last snapshot.
    printf '"queries":%s,"cache_hits":%s,"stats_since":%s,"uptime":%s,"memory_kb":%s,' \
        "$(( $(stat_get QUERIES) + _uc_q ))" "$(( $(stat_get CACHE_HITS) + _uc_h ))" \
        "$(stat_get SINCE)" "$_uc_up" "$(json_num "$_mem")"
    printf '"cache_bytes":%s,"cache_max_bytes":%s,"cache_answers":%s,' "$_uc_cb" "$(json_num "$_cm")" "$_uc_ca"
    # Lookups blocked since recording started or was cleared (the Blocked
    # lookups page), from the record's first line, as last folded.
    setting_var LOG_BLOCKED 0
    # shellcheck disable=SC2154  # setting_value is set by setting_var (common.sh)
    _blr="$setting_value"; _bls=0; _blt=0
    [ -f "$BLOCKED_FILE" ] && IFS="$TAB" read -r _blh _bls _blt _blq < "$BLOCKED_FILE"
    printf '"blocked_recording":%s,"blocked_lookups":%s,"blocked_since":%s,' \
        "$(json_bool "$_blr")" "$(json_num "$_blt")" "$(json_num "$_bls")"
    printf '"blocked":%s,"updating":%s,"last_update":%s,"last_update_ok":%s,' \
        "$(json_num "$(cat "$BLOCK_COUNT" 2>/dev/null)")" "$(locked update && echo true || echo false)" \
        "$(json_num "$(setting_get LAST_UPDATE 0)")" "$(json_bool "$(setting_get LAST_UPDATE_OK 1)")"
    # Unbound runs but cannot resolve; "bypassed" while the redirect is
    # held off for it, "network_dns" while it forwards to the network's
    # DNS servers instead.
    _nd=""
    read -r _ndp _nd 2>/dev/null < "$RUN/netdns"
    printf '"bypassed":%s,"health_error":"%s","network_dns":"%s",' "$([ -f "$RUN/bypass" ] && echo true || echo false)" \
        "$(json_esc "$(cat "$RUN/health.error" 2>/dev/null)")" "$(json_esc "$_nd")"
    printf '"refresh_hours":%s,"custom_refused":"%s","blocklist_error":"%s","error":"%s"}\n' \
        "$(refresh_hours)" \
        "$(json_esc "$(cat "$RUN/custom.refused" 2>/dev/null)")" \
        "$(json_esc "$(cat "$RUN/blocklist.error" 2>/dev/null)")" "$(json_esc "$_err")"
}

lists_json() {
    printf '{"sources":['
    _first=1
    if [ -f "$SOURCES" ]; then
        while IFS="$TAB" read -r _id _en _name _url; do
            [ -n "$_id" ] || continue
            [ $_first = 1 ] || printf ','
            _first=0
            printf '{"id":"%s","enabled":%s,"name":"%s","url":"%s",' \
                "$(json_esc "$_id")" "$(json_bool "$_en")" "$(json_esc "$_name")" "$(json_esc "$_url")"
            printf '"updated":%s,"status":"%s","message":"%s","count":%s}' \
                "$(json_num "$(meta_get "$_id" updated)")" "$(json_esc "$(meta_get "$_id" status)")" \
                "$(json_esc "$(meta_get "$_id" message)")" "$(json_num "$(meta_get "$_id" count)")"
        done < "$SOURCES"
    fi
    printf '],"local":['
    _first=1
    for _f in "$LOCAL_LISTS"/*; do
        [ -f "$_f" ] || continue
        lists_parse "$_f" "$RUN/local.count" 2>/dev/null
        [ $_first = 1 ] || printf ','
        _first=0
        printf '{"file":"%s","count":%s}' "$(json_esc "${_f##*/}")" \
            "$(json_num "$(grep -c '^B ' "$RUN/local.count" 2>/dev/null)")"
    done
    rm -f "$RUN/local.count"
    printf '],"allow":'
    json_lines "$ALLOW"
    printf ',"block":'
    json_lines "$OWN_BLOCK"
    printf ',"local_dir":"%s"}\n' "$(json_esc "$LOCAL_LISTS")"
}



# --- applying settings safely --------------------------------------------------

APPLY_FILES="$SETTINGS $FORWARDERS $DATA/custom.conf"   # plus root.key, see below

# backup_files: keep what a change may change, to put it back if Unbound
# does not come up with it. Fails, with nothing kept, when a file could not
# be copied whole: the change must not begin then (no_room says so).
backup_files() {
    _oldblock="$(opt BLOCK_ANSWER)"; _oldrebind="$(opt REBIND_PROTECT) $(opt REBIND_ALLOW)"
    rm -rf "$RUN/backup"; mkdir -p "$RUN/backup" || return 1
    _bk=0
    for _f in $APPLY_FILES; do
        if [ -f "$_f" ]; then cp -p "$_f" "$RUN/backup/${_f##*/}" || _bk=1
        else { true > "$RUN/backup/${_f##*/}.absent"; } || _bk=1; fi
    done 2>/dev/null
    ub_read root.key > "$RUN/backup/root.key" 2>/dev/null
    case $? in
        0) ;;
        126) _bk=1 ;;                       # it could not write
        *) rm -f "$RUN/backup/root.key" ;;  # there is none to keep
    esac
    [ "$_bk" = 0 ] && has_room "$RUN/backup" || { rm -rf "$RUN/backup"; return 1; }
}

# no_room: a change that did not begin, as JSON.
no_room() {
    log "nothing changed: the phone's storage is full"
    printf '{"ok":false,"error":"Not applied: the phone'"'"'s storage is full. Nothing has changed."}\n'
    return 1
}

# restore_files: what backup_files kept, moved back: that needs no room.
restore_files() {
    for _f in $APPLY_FILES; do
        _b="$RUN/backup/${_f##*/}"
        if [ -f "$_b.absent" ]; then rm -f "$_f"
        elif [ -f "$_b" ]; then mv -f "$_b" "$_f"; fi
    done
    if [ -d "$RUN/backup/local" ]; then     # kept by a restore (backup.sh)
        rm -rf "$LOCAL_LISTS"; mv "$RUN/backup/local" "$LOCAL_LISTS"
    fi
    if [ -s "$RUN/backup/root.key" ]; then install_root_key "$RUN/backup/root.key"; fi
}

# regenerate: rebuild generated config from the stored settings. Returns 1
# when the blocklist is to be rebuilt and a list update held it longer than
# UNBOUND_UPDATE_WAIT seconds (5 minutes).
regenerate() {
    write_runtime_conf
    write_options_conf
    [ "${_rebuild:-0}" = 1 ] || return 0
    lock_wait update "${UNBOUND_UPDATE_WAIT:-300}" || return 1
    lists_rebuild noreload
    unlock update
    return 0
}

# apply_reload: have the running Unbound read the changed files again,
# keeping its cache, as a list update does; a restart would empty it.
# Unbound empties the cache itself where the change needs it (a new cache
# size or thread count). Turning rebind protection on, or changing its
# exceptions, empties it too: private addresses cached before must not be
# served, nor what was left of an answer that may now have them. Returns 0 once
# Unbound has loaded them; 1 when it did not survive the reload, with what
# it logged in $_err; 2 when a start is the way: Unbound is not answering
# (still starting, say), it would listen elsewhere (only a start opens
# addresses), a list update is under way (it reloads Unbound itself, and
# takes a restart for "stopped on purpose"), or Unbound was not up for it.
apply_reload() {
    _err=""
    { unbound_running && ubctl status >/dev/null 2>&1; } || return 2
    listen_changed && return 2
    lock update || return 2                 # no list update starts meanwhile either
    write_main_conf                         # custom.conf in or out, as a start does
    _rlf=""
    [ -n "${_rebind_on:-}" ] && _rlf=fresh
    stats_bank                              # a reload zeroes Unbound's counters
    _rlm="$(ublog_mark)"
    reload_unbound ${_rlf:+"$_rlf"}; _rlr=$?
    case "$_rlr" in
        0)
            blocklist_keep blocklist.good
            rm -f "$RUN/cache.max"          # its limit may have changed
            # Unbound could not resolve: ask again at once, with these.
            [ -f "$RUN/health.error" ] && touch "$RUN/recheck"
            true > "$RUN/settings.reloaded"    # the supervisor shows the resolver
            wake_daemon ;;
        1)
            _err="$(ublog_since "$_rlm" | tail -n 2 | tr '\n' ' ')"; _err="${_err% }" ;;
    esac
    unlock update
    return "$_rlr"
}

# apply_with_rollback WHAT: the caller has backed up and changed files.
# Prints a JSON result; on failure the previous files are restored. The
# blocklist is rebuilt when the answer for blocked names changed, or the
# caller changed the lists ($_rebuild_lists 1), and again when that is undone.
apply_with_rollback() {
    _rebuild="${_rebuild_lists:-0}"
    [ "$(opt BLOCK_ANSWER)" != "$_oldblock" ] && _rebuild=1
    if ! regenerate; then
        _err="a blocklist update is running; try again once it is done"
        log "settings: $1 not applied: $_err"
        restore_files
        _rebuild=0; regenerate
        rm -rf "$RUN/backup"
        printf '{"ok":false,"error":"%s"}\n' "$(json_esc "Not applied: $_err. The previous settings are back.")"
        return 1
    fi
    # Rebind protection turned on, or its exceptions changed: private
    # addresses answered before must not come back, from memory (a plain
    # reload empties it) or from the saved cache; nor may a restart's stop
    # save them again.
    _rebind_on=""
    if [ "$(opt REBIND_PROTECT)" = 1 ] && [ "$_oldrebind" != "1 $(opt REBIND_ALLOW)" ]; then
        _rebind_on=1; cache_forget; cache_nosave=1
    fi
    if ! daemon_running; then
        rm -rf "$RUN/backup"
        log "settings: saved ($1); used when Unbound next starts"
        printf '{"ok":true,"applied":false}\n'
        return 0
    fi
    apply_reload; _ar=$?
    if [ "$_ar" = 0 ] || { [ "$_ar" = 2 ] && restart_unbound_wait failfast; }; then
        # Nor a save the supervisor made meanwhile, before the old answers
        # were gone.
        [ -n "$_rebind_on" ] && cache_forget
        rm -rf "$RUN/backup"
        log "settings: applied ($1)"
        printf '{"ok":true,"applied":true}\n'
        return 0
    fi
    [ "$_ar" = 1 ] || _err="$(cat "$RUN/start_error" 2>/dev/null)"
    log "settings: $1 failed: ${_err:-Unbound did not answer}; restoring the previous settings"
    restore_files
    regenerate || log "settings: the blocklist keeps the new block answer until the next list update"
    # After a reload Unbound did not survive, the supervisor may be starting
    # it with the files that failed: that start failing says nothing of these.
    _rbf=failfast; [ "$_ar" = 1 ] && _rbf=""
    restart_unbound_wait ${_rbf:+"$_rbf"} || log "settings: Unbound did not come back after restoring; see the log"
    rm -rf "$RUN/backup"
    printf '{"ok":false,"error":"%s"}\n' "$(json_esc "Not applied: ${_err:-Unbound did not answer with these settings}. The previous settings are back.")"
    return 1
}

# settings-apply KEY=VALUE...: validate everything first, write nothing on error.
cmd_settings_apply() {
    [ $# -gt 0 ] || die "usage: settings-apply KEY=VALUE..."
    _fw=""; _fwset=0; _newres=""; _newmin=""; _newmax=""
    for _kv in "$@"; do     # the same arguments, but the domains as they are kept
        shift
        case "$_kv" in
            REBIND_ALLOW=*"$NL"*) ;;
            REBIND_ALLOW=*) _v="$(rebind_allow_norm "${_kv#*=}")" || die "$_v"; _kv="REBIND_ALLOW=$_v" ;;
        esac
        set -- "$@" "$_kv"
    done
    for _kv in "$@"; do
        case "$_kv" in *=*) ;; *) die "expected KEY=VALUE, got: $_kv" ;; esac
        _k="${_kv%%=*}"; _v="${_kv#*=}"
        no_newline "$_v" || die "invalid value for $_k"
        if [ "$_k" = FORWARDERS ]; then
            _fwset=1; _n=0
            _list="$(printf '%s' "$_v" | tr ',' '\n')"
            while IFS= read -r _f; do
                [ -n "$_f" ] || continue
                valid_forwarder "$_f" || die "invalid server: $_f (use address#tls-name, e.g. 9.9.9.9#dns.quad9.net)"
                _n=$((_n + 1))
            done <<FWLIST
$_list
FWLIST
            [ "$_n" -le 8 ] || die "at most 8 servers"
            _fw="$_v"
            continue
        fi
        is_setting_key "$_k" || die "unknown setting: $_k"
        setting_valid "$_k" "$_v" || die "invalid value for $_k: $_v"
        case "$_k" in
            RESOLVER) _newres="$_v" ;;
            CACHE_MIN_TTL) _newmin="$_v" ;;
            CACHE_MAX_TTL) _newmax="$_v" ;;
        esac
    done
    [ "${_newmin:-$(opt CACHE_MIN_TTL)}" -le "${_newmax:-$(opt CACHE_MAX_TTL)}" ] \
        || die "the minimum cache time must not be above the maximum"
    if [ "${_newres:-$(opt RESOLVER)}" = custom ]; then
        if [ "$_fwset" = 1 ]; then [ -n "$_fw" ] || die "add at least one server"
        else [ -s "$FORWARDERS" ] || die "add at least one server"; fi
    fi
    run_locked apply 120 _do_settings_apply "$@"
}

# _setting_save KEY VALUE: a default value is not stored.
_setting_save() {
    if [ "$2" = "$(setting_default "$1")" ]; then setting_set "$1" ""
    else setting_set "$1" "$2"; fi
}

_do_settings_apply() {
    # Turning the recording on starts from the log's end: what was logged
    # while it was off is not counted.
    case " $* " in *" LOG_BLOCKED=1 "*)
        [ "$(opt LOG_BLOCKED)" = 1 ] || blocked_mark_end ;;
    # Turning it off: what was logged since the last pass is counted first.
    *" LOG_BLOCKED=0 "*)
        [ "$(opt LOG_BLOCKED)" = 1 ] && blocked_fold ;;
    esac
    # Only read by the supervisor and this script, or set on the running
    # Unbound with unbound-control (LOG_BLOCKED; LOCAL_NAMES, by the
    # supervisor, woken for it): saved without a reload. HOTSPOT is firewall
    # rules, the supervisor's too. NETWORK_FALLBACK
    # too, which Unbound's configuration does not use: the supervisor,
    # woken, makes the redirect follow it at once, also while Unbound is down.
    _sup_only=1; _lb=0; _wake=0; _nf=0
    for _kv in "$@"; do
        case "${_kv%%=*}" in
            NOTIFY|CACHE_KEEP) ;;
            LOG_BLOCKED) _lb=1 ;;
            LOCAL_NAMES|HOTSPOT) _wake=1 ;;
            NETWORK_FALLBACK) _wake=1; _nf=1 ;;
            *) _sup_only=0 ;;
        esac
    done
    if [ "$_sup_only" = 1 ]; then
        for _kv in "$@"; do _setting_save "${_kv%%=*}" "${_kv#*=}"; done
        [ "$(opt CACHE_KEEP)" = 1 ] || cache_forget
        # Unbound cannot resolve: asked again at once, so that falling back
        # (or failing) follows the new setting, as after a reload.
        [ "$_nf" = 1 ] && [ -f "$RUN/health.error" ] && touch "$RUN/recheck"
        [ "$_wake" = 1 ] && wake_daemon
        _lbok=true
        if [ "$_lb" = 1 ]; then
            write_options_conf
            _blocked_set_option || _lbok=false
        fi
        if [ "$_lbok" = true ]; then log "settings: applied ($*)"
        else log "settings: saved ($*); used when Unbound next starts"; fi
        printf '{"ok":true,"applied":%s}\n' "$_lbok"
        return 0
    fi
    backup_files || { no_room; return 1; }
    for _kv in "$@"; do
        _k="${_kv%%=*}"; _v="${_kv#*=}"
        if [ "$_k" = FORWARDERS ]; then
            printf '%s\n' "$_v" | tr ',' '\n' | grep -v '^$' > "$FORWARDERS.tmp"
            mv -f "$FORWARDERS.tmp" "$FORWARDERS"
            continue
        fi
        _setting_save "$_k" "$_v"
    done
    [ "$(opt CACHE_KEEP)" = 1 ] || cache_forget
    apply_with_rollback "$*"
}

# _blocked_set_option: LOG_BLOCKED's value to the running Unbound, which is
# waited for while it is still starting (it answers once it has read its
# lists), as a reload does. Fails when there is none or it does not answer.
_blocked_set_option() {
    unbound_running || return 1
    _lbp="$(unbound_pid)"; _lbt=0
    until ubctl status >/dev/null 2>&1; do
        alive "$_lbp" unbound && [ "$_lbt" -lt "${UNBOUND_START_TIMEOUT:-90}" ] || return 1
        sleep 1; _lbt=$((_lbt + 1))
    done
    ubctl set_option "log-local-actions: $(_yn "$(opt LOG_BLOCKED)")" >/dev/null 2>&1
}

_do_settings_reset() {
    # LOG_BLOCKED goes back to off: count what was logged since the last pass.
    [ "$(opt LOG_BLOCKED)" = 1 ] && blocked_fold
    backup_files || { no_room; return 1; }
    for _k in $SETTING_KEYS; do setting_set "$_k" ""; done
    rm -f "$FORWARDERS"
    apply_with_rollback "reset to defaults"
}

# custom_check FILE: why FILE cannot be custom.conf, in $_cc; empty if it can.
custom_check() {
    _cc=""
    if [ "$(wc -c < "$1")" -gt 65536 ]; then
        _cc="custom.conf is too large (64 KB at most)"
    elif [ "$(tr -d '\000' < "$1" | wc -c)" != "$(wc -c < "$1")" ]; then
        _cc="custom.conf must be text"
    else
        _cl="$(custom_locked "$1")"
        [ -z "$_cl" ] || _cc="custom.conf may not set $(printf '%s' "$_cl" | sed 's/ /, /g'): the module sets these to keep Unbound chrooted, unprivileged and on this phone only"
    fi
}

cmd_custom_set() {
    [ -n "${1:-}" ] || die "usage: custom-set BASE64"
    [ "${#1}" -le 90000 ] || die "custom.conf is too large (64 KB at most)"
    printf '%s' "$1" | grep -Eq '^[A-Za-z0-9+/=]+$' || die "invalid encoding"
    # This call's own copy: another custom-set may run meanwhile.
    _cn="$RUN/custom.new.$$"
    trap 'rm -f "$_cn"' EXIT
    printf '%s' "$1" | base64 -d > "$_cn" 2>/dev/null || die "invalid encoding"
    custom_check "$_cn"
    [ -z "$_cc" ] || die "$_cc"
    run_locked apply 120 _do_custom_set
}

_do_custom_set() {
    backup_files || { no_room; return 1; }
    chown 0:"$UB_UID" "$_cn" 2>/dev/null
    chmod 0640 "$_cn"
    mv -f "$_cn" "$DATA/custom.conf"
    apply_with_rollback "custom.conf"
}

# anchor-update: ask IANA for the current root trust anchor. unbound-anchor
# looks it up through the running Unbound (port 5335, so it works whether or
# not the redirect is on) and, if that fails, fetches it over HTTPS from
# data.iana.org. Like list downloads, it runs as the unprivileged DL_UID with
# only the "inet" group. It cannot open anything under /data/adb, so it works
# in a folder of its own in run/, handed to it as fd 3 (/proc/self/fd/3/...),
# where it may also replace the anchor file; root reads the result back with
# that user's rights (a regular file, no links) before installing it. Root
# never walks that folder by path: something of that user's may still be in
# it, so it is removed with remove_owned.
cmd_anchor_update() {
    unbound_running || die "Unbound is not running"
    lock anchor || die "busy: a trust anchor update is running"
    _anchor_update; _arc=$?
    unlock anchor
    return "$_arc"
}

_anchor_fail() {
    remove_owned "$RUN/anchor" "$DL_UID"
    rm -f "$RUN/anchor.key"
    log "trust anchor: update failed: $1"
    printf '{"ok":false,"error":"%s"}\n' "$(json_esc "Update failed: $1")"
    return 1
}

_anchor_update() {
    _aw="$RUN/anchor"
    rm -f "$RUN/anchor.conf"
    if ! remove_owned "$_aw" "$DL_UID"; then
        log "trust anchor: update failed: the folder of an earlier check could not be removed"
        printf '{"ok":false,"error":"%s"}\n' "Update failed: the folder of an earlier check could not be removed. Restart the phone and try again."
        return 1
    fi
    mkdir -m 0700 "$_aw" || _anchor_fail "cannot create $_aw" || return 1
    ub_read root.key > "$_aw/anchor.key" 2>/dev/null && [ -s "$_aw/anchor.key" ] \
        || cp -f "$MODDIR/conf/root.key" "$_aw/anchor.key"
    printf 'server:\n    do-not-query-localhost: no\nforward-zone:\n    name: "."\n    forward-addr: 127.0.0.1@%s\n' \
        "$UB_PORT" > "$_aw/anchor.conf"
    # Both files are written before the folder is handed over (last).
    chown "$DL_UID:$DL_UID" "$_aw/anchor.key" "$_aw/anchor.conf" "$_aw" 2>/dev/null
    _out="$("$BIN/dropexec" run "$DL_UID" "$DL_UID" "$UB_UID" "$BIN/unbound-anchor" -v \
        -a /proc/self/fd/3/anchor.key -C /proc/self/fd/3/anchor.conf 3< "$_aw" 2>&1)"; _ax=$?
    case "$_out" in
        *"success: the anchor is ok"*)
            remove_owned "$_aw" "$DL_UID"
            log "trust anchor: up to date"
            printf '{"ok":true,"changed":false}\n'
            return 0 ;;
        *"success:"*) ;;
        *)
            _e="$(limit_words "$_ax")"
            [ -n "$_e" ] || _e="$(printf '%s\n' "$_out" | grep -v '^[[:space:]]*$' | tail -n 1)"
            _anchor_fail "${_e:-no answer from unbound-anchor}"
            return 1 ;;
    esac
    "$BIN/dropexec" read "$DL_UID" "$DL_UID" "$_aw" anchor.key 1048576 > "$RUN/anchor.key" 2>/dev/null \
        && [ -s "$RUN/anchor.key" ] || { _anchor_fail "the new anchor could not be read"; return 1; }
    remove_owned "$_aw" "$DL_UID"
    run_locked apply 120 _do_anchor_install "$RUN/anchor.key" "trust anchor updated"
}

_do_anchor_install() {
    backup_files || { no_room; return 1; }
    install_root_key "$1"
    apply_with_rollback "$2"
}

remove_and_rebuild() { source_remove "$1" && lists_rebuild; }

# list_edit FILE LABEL add|remove DOMAIN, then rebuild (caller holds the
# update lock). Used for the allowlist and the own blocklist.
list_edit() {
    line_edit "$1" "$3" "$4" || { echo "error: the phone's storage is full; nothing has changed" >&2; return 1; }
    log "$2: $3 $4"
    # The DNS-over-HTTPS zones in options.conf follow both lists too
    # (doh_zones): written before the rebuild reloads Unbound.
    write_options_conf
    lists_rebuild
}

# pass_wait SECONDS: until a supervisor pass that began after this call is
# through (the handshake cmd_redirect describes). Fails when there is none
# to wait for: no supervisor, or Unbound down or starting.
pass_wait() {
    daemon_running || return 1
    true > "$RUN/redirect.asked"
    wake_daemon
    _pw=0
    while [ -e "$RUN/redirect.asked" ] || [ -e "$RUN/redirect.seen" ]; do
        { daemon_running && unbound_running && [ ! -e "$RUN/blocklist.starting" ]; } || return 1
        [ "$_pw" -lt $(( $1 * 5 )) ] || return 1
        sleep 0.2; _pw=$((_pw + 1))
    done
}

# app_edit add|remove PACKAGE (caller holds the apps lock): the list, then
# the rules, which only the supervisor changes. "applied": they are in place.
app_edit() {
    line_edit "$APPS" "$1" "$2" || { no_room; return 1; }
    if [ "$1" = add ]; then log "apps: $2 added to the apps without blocking"
    else log "apps: $2 removed from the apps without blocking"; fi
    true > "$RUN/apps.changed"
    _ap=false
    pass_wait 20 && redirect_active && apps_in_place && _ap=true
    printf '{"ok":true,"applied":%s}\n' "$_ap"
}

# apps_json: the apps Android lists, those that can be chosen (see
# app_uids), and the chosen ones no longer installed. Every name printed is
# a package name, so nothing needs escaping.
apps_json() {
    printf '{"sdk":%s,"supported":%s,"apps":[' "$(json_num "$(getprop ro.build.version.sdk 2>/dev/null)")" \
        "$(apps_supported && echo true || echo false)"
    {
        sed 's/^/L /' "$APPS" 2>/dev/null
        cmd package list packages -3 2>/dev/null | sed 's/^package:/U /'
        cmd package list packages -U 2>/dev/null | sed 's/^package:/P /'
    } | awk '
        function out(p, s, o, i) {
            printf "%s{\"package\":\"%s\",\"system\":%s,\"on\":%s,\"installed\":%s}", (n++ ? "," : ""), p, s, o, i
        }
        $2 !~ /^[A-Za-z][A-Za-z0-9._]*$/ || $2 !~ /\./ { next }
        $1 == "L" { on[$2] = 1; next }
        $1 == "U" { user[$2] = 1; next }
        {
            if ($2 in seen) next
            seen[$2] = 1
            u = $3; sub(/^uid:/, "", u); sub(/,.*/, "", u)
            if (u % 100000 >= 10000) out($2, ($2 in user) ? "false" : "true", ($2 in on) ? "true" : "false", "true")
        }
        END { for (p in on) if (!(p in seen)) out(p, "false", "true", "false") }'
    printf ']}\n'
}

# diag: everything needed to see where DNS stops, as plain text.
cmd_diag() {
    _sec() { printf '\n== %s\n' "$1"; }
    echo "Unbound DNS module diagnostics, $(date '+%Y-%m-%d %H:%M:%S %z')"
    _sec "device"
    echo "module $(module_version), unbound $(unbound_version)"
    echo "android $(getprop ro.build.version.release 2>/dev/null) (sdk $(getprop ro.build.version.sdk 2>/dev/null)), $(getprop ro.product.model 2>/dev/null), abi $(getprop ro.product.cpu.abi 2>/dev/null)"
    echo "kernel $(uname -r)"
    for _m in ksu ap magisk; do [ -d "/data/adb/$_m" ] && echo "root manager dir: /data/adb/$_m"; done
    _sec "status"
    status_json
    _sec "config in use"
    grep -E '^[[:space:]]*(interface|interface-action|interface-view|port|access-control|access-control-view|do-ip[46]|username|chroot):' "$CONF" "$DATA/runtime.conf" 2>/dev/null
    # The DNS-over-HTTPS servers' zones as one count, not a line each.
    grep -vE '^[[:space:]]*(#|$|local-zone:)' "$OPTIONS_CONF" 2>/dev/null | sed 's/^/options.conf: /'
    _dg_doh="$(grep -c ' always_nxdomain$' "$OPTIONS_CONF" 2>/dev/null)"
    [ "${_dg_doh:-0}" = 0 ] || echo "options.conf: blocks $_dg_doh names of DNS-over-HTTPS servers"
    grep -vE '^[[:space:]]*(#|$)' "$DATA/custom.conf" 2>/dev/null | sed 's/^/custom.conf: /'
    if [ -s "$APPS" ]; then
        echo "apps without blocking: $(grep -c . "$APPS") (uids: $(app_uids | tr '\n' ' '))"
        for _f in 4 6; do echo "their rules, IPv$_f: $("$BIN/approute" list "$_f" 2>&1 | tr '\n' ' ')"; done
    fi
    echo "Wi-Fi login app (uids): $(login_app_uids | tr '\n' ' ')"
    echo "its rules: $("$BIN/approute" list login 2>&1 | tr '\n' ' ')"
    # Not null, 0 or -1: Android may open the page in the browser (login.sh).
    echo "sign-in pages in the browser: $(device_config get captive_portal_login captive_portal_custom_tabs 2>/dev/null)$([ -n "$(setting_get LOGIN_TAB_OFF)" ] && echo ' (kept in the login app by the module)')"
    _sec "listening sockets (ports $UB_PORT and $HOT_PORT)"
    _hex="$(printf '(%04X|%04X)' "$UB_PORT" "$HOT_PORT")"
    for _f in /proc/net/udp /proc/net/udp6 /proc/net/tcp /proc/net/tcp6; do
        grep -iE ":$_hex " "$_f" 2>/dev/null | awk -v f="${_f##*/}" '{print f, $2, "uid", $8}'
    done
    _sec "redirect rules (packet counters)"
    for _i in iptables ip6tables; do
        echo "-- $_i nat"
        "$_i" -w -t nat -L OUTPUT -v -n 2>&1 | head -n 6
        "$_i" -w -t nat -L "$NAT_CHAIN" -v -n 2>&1
        echo "-- $_i filter $DOT_CHAIN"
        "$_i" -w -L "$DOT_CHAIN" -v -n 2>&1
    done
    for _t in mangle nat; do
        echo "-- iptables $_t $LOGIN_CHAIN"
        iptables -w -t "$_t" -L "$LOGIN_CHAIN" -v -n 2>&1
    done
    for _t in "iptables mangle" "iptables nat" "ip6tables nat" "ip6tables filter"; do
        echo "-- $_t $HOT_CHAIN"
        "${_t% *}" -w -t "${_t#* }" -L "$HOT_CHAIN" -v -n 2>&1
    done
    echo "-- ip6tables filter $V6_CHAIN"
    ip6tables -w -L "$V6_CHAIN" -v -n 2>&1
    echo "::1 answers on (for link-local DNS servers): $(awk '$1 ~ /^0+1$/ && $2 == "80" { printf "%s ", $10 }' /proc/net/ipv6_route 2>/dev/null)"
    _sec "hotspot"
    hotspot_info
    for _f in -4 -6; do _hot_ip "$_f" rule show | grep -E "^($HOT_PREF|21000|18000):|iif lo oif ($(head -n 1 "$RUN/hotspot" 2>/dev/null | tr ' ' '|')) lookup" | sed "s/^/$_f /"; done
    for _i in $(head -n 1 "$RUN/hotspot" 2>/dev/null); do
        read -r _hl 2>/dev/null < "$SYSNET/ipv4/conf/$_i/route_localnet"; echo "$_i: route_localnet $_hl"
        _hot_tc filter show dev "$_i" ingress | head -n 12
    done
    _sec "networks and their DNS servers"
    dumpsys connectivity 2>/dev/null | grep -oE 'ni\{[A-Z_]+[^}]*\}|InterfaceName: [^ ]+|DnsAddresses: \[[^]]*\]|PrivateDnsServerName: [^ ]+|UsePrivateDns: [a-z]+' | head -n 40
    echo "private_dns_mode: $(settings get global private_dns_mode 2>/dev/null)"
    localnames_info
    localnet_info
    hidename_info
    _sec "NAT64 / 464XLAT (IPv6-only networks)"
    dumpsys connectivity 2>/dev/null | grep -oE 'Nat64Prefix: [^ ]+|v4-[a-z0-9_]+' | sort -u
    ip -4 addr 2>/dev/null | grep -E '^[0-9]+: v4-|inet 192\.0\.0\.' 
    _sec "unbound counters (since the last 5-minute snapshot; totals are in status)"
    if unbound_running; then
        ubctl stats_noreset 2>/dev/null | grep -E '^total\.(num\.queries|num\.cachehits|num\.cachemiss|requestlist\.(avg|max|exceeded))=|^unwanted\.|^num\.answer\.rcode\.|^num\.query\.(ipv6|tcp|udpout)'
    else
        echo "unbound not running"
    fi
    _sec "module log (last 40)"
    tail -n 40 "$MODLOG" 2>/dev/null
    _sec "saved cache"
    cache_saved_info
    unwanted_info
    _sec "trust store"
    ca_info
    _sec "unbound log (last 40)"
    cat "$UBLOG" 2>/dev/null | ublog_filter | tail -n 40
    if [ -f "$RUN/test-unbound.log" ]; then
        _sec "test Unbound log (the network DNS fallback's last check)"
        tail -n 20 "$RUN/test-unbound.log" 2>/dev/null
    fi
}

# cache-clear: empty Unbound's DNS cache. A reload drops every cached
# answer; flush_zone would only mark them expired, and with serve-expired
# Unbound would keep them (and their memory). The reload also re-reads the
# configuration and zeroes the counters, which are saved first. Queries wait
# for it, a moment with big blocklists.
_do_cache_clear() {
    cache_forget                        # the saved one goes, whatever happens next
    unbound_running || die "Unbound is not running"
    stats_bank
    true > "$RUN/localnames.reload"        # before it too, as in reload_unbound
    ubctl reload >/dev/null 2>&1 || die "Unbound did not reload"
    netdns_reloaded
    localnames_reloaded
    cache_forget                        # nor does the saved one come back
    rm -f "$RUN/cache.max"
    log "cache: cleared"
    printf '{"ok":true}\n'
}

cmd_redirect() {
    case "$1" in
        on) _want=1 ;;
        off) _want=0 ;;
        toggle) if [ "$(setting_get REDIRECT 1)" = 1 ]; then _want=0; else _want=1; fi ;;
        *) die "usage: redirect on|off|toggle" ;;
    esac
    setting_set REDIRECT "$_want"
    # Unbound could not resolve (the redirect may be held off): ask it again now.
    [ "$_want" = 1 ] && [ -f "$RUN/health.error" ] && touch "$RUN/recheck"
    if daemon_running; then
        # A pass under way may have read the setting before it changed and
        # still be putting the redirect back: what it shows proves nothing
        # until a pass that began after the change is through (it moves
        # redirect.asked to redirect.seen as it begins, removes that once
        # the redirect is done). Not while Unbound is down or starting
        # (run/blocklist.starting is there for the whole start): a start can
        # take minutes, its wait removes the redirect when it is turned off,
        # and the pass reads the setting after it.
        true > "$RUN/redirect.asked"
        wake_daemon
        # Through a health look under way or asked for, then a pass.
        _lim=$(( $(look_timeout) + 10 ))
        _t=0
        while [ "$_t" -lt "$_lim" ]; do
            if { [ -e "$RUN/redirect.asked" ] || [ -e "$RUN/redirect.seen" ]; } && daemon_running && unbound_running \
                && [ ! -e "$RUN/blocklist.starting" ]; then
                sleep 1; _t=$((_t + 1)); continue
            fi
            if redirect_active; then _is=1; else _is=0; fi
            # Asked to look again (above): wait for that look too.
            [ "$_is" = "$_want" ] && { [ "$_want" = 0 ] || [ ! -f "$RUN/recheck" ]; } && break
            # Without Unbound nothing is looked at, and the redirect comes
            # on only with falling back off; switching it off never depends
            # on Unbound, so keep waiting for that.
            [ "$_want" = 1 ] && ! unbound_running && { [ "$_is" = 1 ] || ! fail_closed; } && break
            [ "$_want" = 1 ] && [ -f "$RUN/bypass" ] && [ ! -f "$RUN/recheck" ] && break
            sleep 1; _t=$((_t + 1))
        done
    fi
    # Held off: the supervisor takes the redirect away in the same pass.
    if [ "$_want" = 1 ] && [ -f "$RUN/bypass" ]; then echo "redirect: held off"
    elif redirect_active; then
        if [ -f "$RUN/netdns" ]; then echo "redirect: on, network DNS fallback (Unbound cannot resolve here)"
        else echo "redirect: on"; fi
    else echo "redirect: off"; fi
}

# stop_daemon SECONDS: ask the supervisor to stop and wait for it at most
# SECONDS. Returns 1 if it is still running then. Woken, it ends after its
# pass, which cuts any long look short. One still there after 3 s (in a
# long step, or a version from before the wake file) gets SIGTERM.
stop_daemon() {
    touch "$RUN/stop"
    wake_daemon || return 0
    _t=0
    while daemon_running && [ "$_t" -lt "$1" ]; do
        [ "$_t" = 3 ] && kill "$(cat "$RUN/daemon.pid")" 2>/dev/null
        sleep 1; _t=$((_t + 1))
    done
    ! daemon_running
}

cmd_stop() {
    stop_daemon 20
    # Whatever happened above, leave the phone with working DNS.
    all_down
    logintab_restore
    rm -f "$RUN/daemon.pid"
    echo stopped
}

cmd_start() {
    setup_data
    rm -f "$RUN/stop"
    if daemon_running; then echo "already running"; return 0; fi
    nohup sh "$MODDIR/ctl.sh" daemon >/dev/null 2>&1 &
    echo started
}

# cmd_takeover: after a hot install (hotinstall.sh), replace the supervisor
# of the old version, still running, with this version's. The old one saves
# the cache as it stops Unbound, so it gets longer than a stop; one that
# still runs then is killed. The new one starts from a clean slate either way.
cmd_takeover() {
    leave_app_cgroups                   # started by the installer, in the manager's cgroups
    # With falling back off, the redirect stays through the switch-over: the
    # marker tells both supervisors (the old one's exit, the new one's start).
    # With it on, nothing is kept and there is no marker.
    _tk=0
    if fail_closed; then true > "$RUN/takeover"; _tk=1; fi
    if ! stop_daemon "${UNBOUND_TAKEOVER_WAIT:-60}"; then
        kill -9 "$(cat "$RUN/daemon.pid")" 2>/dev/null
        log "install: the old supervisor did not stop; killed it"
    fi
    down_for_takeover
    rm -f "$RUN/daemon.pid"
    cmd_start >/dev/null
    if [ "$_tk" = 1 ]; then
        # The new supervisor removes the marker once its start is done; wait
        # for that, then remove it here too in case it never got that far.
        _t=0
        while [ -f "$RUN/takeover" ] && [ "$_t" -lt 10 ]; do
            sleep 1; _t=$((_t + 1))
        done
        rm -f "$RUN/takeover"
    fi
    log "install: the new version took over without a reboot"
}

[ -d "$RUN" ] || setup_data >/dev/null 2>&1

cmd="${1:-help}"
[ $# -gt 0 ] && shift
case "$cmd" in
    status) status_json ;;
    lists) lists_json ;;
    setup) setup_data ;;
    daemon) leave_app_cgroups; daemon_main ;;
    daemon-exit) daemon_exit_cmd ;;     # the supervisor's own, on SIGTERM
    start) cmd_start ;;
    stop) cmd_stop ;;
    takeover) cmd_takeover ;;
    restart)
        touch "$RUN/restart"
        stop_unbound
        wake_daemon || cmd_start
        echo restarting ;;
    redirect) cmd_redirect "${1:-}" ;;
    list-add)
        valid_url "${1:-}" || die "invalid URL (https only, no spaces or quotes)"
        _name="${2:-}"
        if [ -z "$_name" ]; then
            _name="$(printf '%s' "$1" | sed 's|^https://||; s|[/:].*||' | cut -c1-48)"
        fi
        valid_name "$_name" || die "invalid name (letters, digits, spaces and ._()+- only)"
        source_exists "$(url_id "$1")" && die "that list is already added"
        run_locked update 300 source_add "$1" "$_name"; echo ;;
    list-remove)
        valid_id "${1:-}" || die "invalid list id"
        source_exists "$1" || die "no such list"
        run_locked update 300 remove_and_rebuild "$1" ;;
    list-enable)
        valid_id "${1:-}" || die "invalid list id"
        case "${2:-}" in 0|1) ;; *) die "usage: list-enable ID 0|1" ;; esac
        run_locked update 300 source_enable "$1" "$2"
        if [ "$2" = 1 ] && [ ! -f "$CACHE/$1.parsed" ]; then
            nohup sh "$MODDIR/ctl.sh" update-lists >/dev/null 2>&1 &
        else
            run_locked update 300 lists_rebuild
        fi ;;
    allow-add|allow-remove)
        _d="$(normalise_domain "${1:-}")" || die "invalid domain name"
        run_locked update 300 list_edit "$ALLOW" allowlist "${cmd#allow-}" "$_d" ;;
    block-add|block-remove)
        _d="$(normalise_domain "${1:-}")" \
            || die "invalid domain name (use example.com or *.example.com; partial patterns are not possible)"
        run_locked update 300 list_edit "$OWN_BLOCK" "own blocklist" "${cmd#block-}" "$_d" ;;
    apps) apps_json ;;
    app-add)
        valid_package "${1:-}" || die "invalid app: give its package name, like com.example.app"
        if [ -z "$(app_uids "$1")" ]; then
            for _d in "$USERDE"/*/"$1" "$APPDATA/$1" "$USERDATA"/*/"$1"; do
                [ -d "$_d" ] && die "$1 runs as part of Android, under an ID many of its parts share: it can't be left out of the blocking"
            done
            die "$1 is not installed"
        fi
        apps_supported || die "this phone's kernel ($(uname -r)) can't tell which app a lookup comes from; version 4.17 or later can"
        run_locked apps 30 app_edit add "$1" ;;
    app-remove)
        valid_package "${1:-}" || die "invalid app: give its package name, like com.example.app"
        run_locked apps 30 app_edit remove "$1" ;;
    update-lists)
        _force=0; _bg=0
        for _a in "$@"; do
            case "$_a" in --force) _force=1 ;; --bg) _bg=1 ;; *) die "unknown option $_a" ;; esac
        done
        if [ "$_bg" = 1 ]; then
            locked update && { echo "already updating"; exit 0; }
            if [ "$_force" = 1 ]; then
                nohup sh "$MODDIR/ctl.sh" update-lists --force >/dev/null 2>&1 &
            else
                nohup sh "$MODDIR/ctl.sh" update-lists >/dev/null 2>&1 &
            fi
            echo "update started"
        else
            leave_app_cgroups
            lists_update "$_force"
        fi ;;
    rebuild) run_locked update 300 lists_rebuild ;;
    set)
        case "${1:-}" in
            refresh_hours)
                num_in "${2:-}" 1 168 || die "hours must be a number from 1 to 168"
                setting_set REFRESH_HOURS "$2" ;;
            *) die "unknown setting" ;;
        esac ;;
    log)
        _which=module; _n=200
        for _a in "$@"; do
            case "$_a" in
                module|unbound) _which="$_a" ;;
                *[!0-9]*|'') die "usage: log [module|unbound] [N]" ;;
                *) _n="$_a" ;;
            esac
        done
        if [ "$_which" = unbound ]; then
            cat "$UBLOG.1" "$UBLOG" 2>/dev/null | ublog_filter | tail -n "$_n"
        else
            cat "$MODLOG.1" "$MODLOG" 2>/dev/null | tail -n "$_n"
        fi ;;
    uninstall-cleanup)
        cmd_stop >/dev/null
        private_dns_restore ;;
    diag) cmd_diag ;;
    network) network_json ;;
    netcheck)
        lock_wait netcheck 60 || die "a network check is still running"
        netcheck_run "${1:-}"; unlock netcheck
        # Unbound cannot resolve: the supervisor acts on it (hidename.sh).
        [ -f "$RUN/health.error" ] && wake_daemon
        netcheck_json; echo ;;
    stats-reset) stats_reset && printf '{"ok":true}\n' ;;
    cache-clear) run_locked apply 60 _do_cache_clear ;;
    blocked) blocked_fold; blocked_json ;;
    blocked-clear) blocked_clear && printf '{"ok":true}\n' ;;
    settings) settings_json ;;
    settings-apply) cmd_settings_apply "$@" ;;
    settings-reset) run_locked apply 120 _do_settings_reset ;;
    custom-get) cat "$DATA/custom.conf" 2>/dev/null ;;
    custom-set) cmd_custom_set "${1:-}" ;;
    backup-save) cmd_backup_save ;;
    backups) backups_json ;;
    backup-show) backup_read "${1:-}"; backup_json "$1" ;;
    backup-restore) leave_app_cgroups; cmd_backup_restore "${1:-}" "${2:-}" ;;
    anchor-update) cmd_anchor_update ;;
    anchor-reset) run_locked apply 120 _do_anchor_install "$MODDIR/conf/root.key" "trust anchor reset to built-in" ;;
    help|-h|--help) usage ;;
    *) usage >&2; exit 2 ;;
esac
