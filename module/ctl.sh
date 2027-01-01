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
# shellcheck source=lib/common.sh
. "$UNBOUND_MODDIR/lib/common.sh"
# shellcheck source=lib/lists.sh
. "$LIB_DIR/lists.sh"
# shellcheck source=lib/trust.sh
. "$LIB_DIR/trust.sh"
# shellcheck source=lib/apps.sh
. "$LIB_DIR/apps.sh"
# shellcheck source=lib/login.sh
. "$LIB_DIR/login.sh"
# shellcheck source=lib/redirect.sh
. "$LIB_DIR/redirect.sh"
# shellcheck source=lib/hotspot.sh
. "$LIB_DIR/hotspot.sh"
# shellcheck source=lib/settings.sh
. "$LIB_DIR/settings.sh"
# shellcheck source=lib/hidename.sh
. "$LIB_DIR/hidename.sh"
# shellcheck source=lib/localnet.sh
. "$LIB_DIR/localnet.sh"
# shellcheck source=lib/daemon.sh
. "$LIB_DIR/daemon.sh"
# shellcheck source=lib/fallback.sh
. "$LIB_DIR/fallback.sh"
# shellcheck source=lib/cachesave.sh
. "$LIB_DIR/cachesave.sh"
# shellcheck source=lib/blocked.sh
. "$LIB_DIR/blocked.sh"
# shellcheck source=lib/localnames.sh
. "$LIB_DIR/localnames.sh"
# shellcheck source=lib/netcheck.sh
. "$LIB_DIR/netcheck.sh"
# shellcheck source=lib/backup.sh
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
  list-mirror-add ID URL     another address of that list, for when its own fails
  list-mirror-remove ID URL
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
  localnet-allow             let Unbound reach servers on local networks again,
                             after a crash of Android turned that off
  stats-reset                start the query statistics from zero
  cache-clear                empty Unbound's DNS cache
  blocked                    blocked lookups recorded (JSON)
  blocked-clear              empty that list

  setup | daemon | uninstall-cleanup   used by the module itself
EOF
}

# run_locked NAME TIMEOUT CMD...: wait for a lock, then run CMD.
run_locked() {
    local lock_name busy status
    lock_name="$1"; shift
    case "$lock_name" in
        update) busy="a list update is running" ;;
        *) busy="another change is being applied" ;;
    esac
    lock_wait "$lock_name" "$1" || die "busy: $busy"
    shift
    "$@"; status=$?
    unlock "$lock_name"
    return $status
}

status_json() {
    local running pid memory start_error cache_max active ipv6 private_dns starting
    local recording recorded_since recorded _header _rest servers _for_pid
    running=0; pid=""; memory=0; start_error=""; cache_max=0
    counted_queries=0; counted_hits=0; unbound_uptime=0; cache_bytes=0; cache_answers=0
    if unbound_running; then
        running=1; pid="$(unbound_pid)"
        # The DNS cache as it is now ($cache_bytes, $cache_answers), and the
        # most it may grow to, as Unbound runs it (custom.conf included).
        ub_counters
        cache_max="$(cat "$RUN/cache.max" 2>/dev/null)"
        if [ -z "$cache_max" ]; then
            cache_max=$(( $(json_num "$(ubctl get_option msg-cache-size 2>/dev/null)") \
                  + $(json_num "$(ubctl get_option rrset-cache-size 2>/dev/null)") ))
            [ "$cache_max" -gt 0 ] && echo "$cache_max" > "$RUN/cache.max"
        fi
        memory="$(sed -n 's/^VmRSS:[[:space:]]*\([0-9]*\).*/\1/p' "/proc/$pid/status" 2>/dev/null)"
    fi
    # The last failed start, kept through retries until a start succeeds.
    start_error="$(cat "$RUN/start_error" 2>/dev/null)"
    active=0; redirect_active && active=1
    ipv6="$(cat "$RUN/redirect.v6" 2>/dev/null)"
    private_dns="$(settings get global private_dns_mode 2>/dev/null)"
    printf '{"running":%s,"daemon":%s,"pid":%s,' "$(json_bool $running)" \
        "$(daemon_running && echo true || echo false)" "$(json_num "$pid")"
    # With falling back off, the redirect stays while Unbound is not
    # running: only then does running:false with the redirect on mean DNS
    # is blocked.
    # Starting: Unbound runs but does not answer yet (its start is under way).
    starting=0; [ "$running" = 1 ] && [ -e "$RUN/blocklist.starting" ] && starting=1
    printf '"redirect_enabled":%s,"redirect_active":%s,"ipv6":"%s","network_fallback":%s,"starting":%s,' \
        "$(json_bool "$(setting_get REDIRECT 1)")" "$(json_bool $active)" "$(json_esc "${ipv6:-}")" \
        "$(json_bool "$(opt NETWORK_FALLBACK)")" "$(json_bool $starting)"
    printf '"resolver":"%s","resolver_label":"%s",' "$(json_esc "$(opt RESOLVER)")" \
        "$(json_esc "$(resolver_label "$(opt RESOLVER)")")"
    printf '"nat64_bypass_v4":"%s","nat64_bypass_v6":"%s",' \
        "$(json_esc "$(cat "$RUN/nat64.iptables" 2>/dev/null)")" \
        "$(json_esc "$(cat "$RUN/nat64.ip6tables" 2>/dev/null)")"
    printf '"private_dns":"%s","version":"%s","module_version":"%s",' \
        "$(json_esc "$private_dns")" "$(json_esc "$(unbound_version)")" "$(json_esc "$(module_version)")"
    # Saved totals plus what Unbound counted since the last snapshot.
    printf '"queries":%s,"cache_hits":%s,"stats_since":%s,"uptime":%s,"memory_kb":%s,' \
        "$(( $(stat_get QUERIES) + counted_queries ))" "$(( $(stat_get CACHE_HITS) + counted_hits ))" \
        "$(stat_get SINCE)" "$unbound_uptime" "$(json_num "$memory")"
    printf '"cache_bytes":%s,"cache_max_bytes":%s,"cache_answers":%s,' "$cache_bytes" "$(json_num "$cache_max")" "$cache_answers"
    # Lookups blocked since recording started or was cleared (the Blocked
    # lookups page), from the record's first line, as last folded.
    setting_var LOG_BLOCKED 0
    recording="$setting_value"; recorded_since=0; recorded=0
    [ -f "$BLOCKED_FILE" ] && IFS="$TAB" read -r _header recorded_since recorded _rest < "$BLOCKED_FILE"
    printf '"blocked_recording":%s,"blocked_lookups":%s,"blocked_since":%s,' \
        "$(json_bool "$recording")" "$(json_num "$recorded")" "$(json_num "$recorded_since")"
    printf '"blocked":%s,"updating":%s,"last_update":%s,"last_update_ok":%s,' \
        "$(json_num "$(cat "$BLOCK_COUNT" 2>/dev/null)")" "$(locked update && echo true || echo false)" \
        "$(json_num "$(setting_get LAST_UPDATE 0)")" "$(json_bool "$(setting_get LAST_UPDATE_OK 1)")"
    # Unbound runs but cannot resolve; "bypassed" while the redirect is
    # held off for it, "network_dns" while it forwards to the network's
    # DNS servers instead.
    servers=""
    read -r _for_pid servers 2>/dev/null < "$RUN/netdns"
    printf '"bypassed":%s,"health_error":"%s","network_dns":"%s",' "$([ -f "$RUN/bypass" ] && echo true || echo false)" \
        "$(json_esc "$(cat "$RUN/health.error" 2>/dev/null)")" "$(json_esc "$servers")"
    # Android crashed while Unbound had exceptions for local networks: off.
    printf '"localnet_off":%s,' "$([ -e "$LOCALNET_OFF" ] && echo true || echo false)"
    printf '"refresh_hours":%s,"custom_refused":"%s","blocklist_error":"%s","error":"%s"}\n' \
        "$(refresh_hours)" \
        "$(json_esc "$(cat "$RUN/custom.refused" 2>/dev/null)")" \
        "$(json_esc "$(cat "$RUN/blocklist.error" 2>/dev/null)")" "$(json_esc "$start_error")"
}

lists_json() {
    local first id enabled name url file
    printf '{"sources":['
    first=1
    if [ -f "$SOURCES" ]; then
        while IFS="$TAB" read -r id enabled name url; do
            [ -n "$id" ] || continue
            [ $first = 1 ] || printf ','
            first=0
            printf '{"id":"%s","enabled":%s,"name":"%s","url":"%s",' \
                "$(json_esc "$id")" "$(json_bool "$enabled")" "$(json_esc "$name")" "$(json_esc "$url")"
            # "from": the host of the mirror the copy in use came from, if one did.
            printf '"updated":%s,"status":"%s","message":"%s","count":%s,"from":"%s",' \
                "$(json_num "$(meta_get "$id" updated)")" "$(json_esc "$(meta_get "$id" status)")" \
                "$(json_esc "$(meta_get "$id" message)")" "$(json_num "$(meta_get "$id" count)")" \
                "$(json_esc "$(meta_get "$id" from)")"
            printf '"mirrors":'; list_mirrors "$id" | json_items
            printf ',"built_in":'; builtin_mirrors "$url" | json_items
            printf '}'
        done < "$SOURCES"
    fi
    printf '],"local":['
    first=1
    for file in "$LOCAL_LISTS"/*; do
        [ -f "$file" ] || continue
        lists_parse "$file" "$RUN/local.count" 2>/dev/null
        [ $first = 1 ] || printf ','
        first=0
        printf '{"file":"%s","count":%s}' "$(json_esc "${file##*/}")" \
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
# be copied whole: the change must not begin then (no_room says so). What the
# settings were is in $old_block_answer and $old_rebind, for
# apply_with_rollback.
backup_files() {
    local failed file
    old_block_answer="$(opt BLOCK_ANSWER)"; old_rebind="$(opt REBIND_PROTECT) $(opt REBIND_ALLOW)"
    rm -rf "$RUN/backup"; mkdir -p "$RUN/backup" || return 1
    failed=0
    for file in $APPLY_FILES; do
        if [ -f "$file" ]; then cp -p "$file" "$RUN/backup/${file##*/}" || failed=1
        else { true > "$RUN/backup/${file##*/}.absent"; } || failed=1; fi
    done 2>/dev/null
    ub_read root.key > "$RUN/backup/root.key" 2>/dev/null
    case $? in
        0) ;;
        126) failed=1 ;;                       # it could not write
        *) rm -f "$RUN/backup/root.key" ;;  # there is none to keep
    esac
    [ "$failed" = 0 ] && has_room "$RUN/backup" || { rm -rf "$RUN/backup"; return 1; }
}

# no_room: a change that did not begin, as JSON.
no_room() {
    log "nothing changed: the phone's storage is full"
    printf '{"ok":false,"error":"Not applied: the phone'"'"'s storage is full. Nothing has changed."}\n'
    return 1
}

# restore_files: what backup_files kept, moved back: that needs no room.
restore_files() {
    local file copy
    for file in $APPLY_FILES; do
        copy="$RUN/backup/${file##*/}"
        if [ -f "$copy.absent" ]; then rm -f "$file"
        elif [ -f "$copy" ]; then mv -f "$copy" "$file"; fi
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
    [ "${rebuild_lists:-0}" = 1 ] || return 0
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
# it logged in $apply_error; 2 when a start is the way: Unbound is not answering
# (still starting, say), it would listen elsewhere (only a start opens
# addresses), a list update is under way (it reloads Unbound itself, and
# takes a restart for "stopped on purpose"), or Unbound was not up for it.
apply_reload() {
    local fresh mark result
    apply_error=""
    { unbound_running && ubctl status >/dev/null 2>&1; } || return 2
    listen_changed && return 2
    lock update || return 2                 # no list update starts meanwhile either
    write_main_conf                         # custom.conf in or out, as a start does
    fresh=""
    [ -n "${rebind_stricter:-}" ] && fresh=fresh
    stats_bank                              # a reload zeroes Unbound's counters
    mark="$(ublog_mark)"
    reload_unbound ${fresh:+"$fresh"}; result=$?
    case "$result" in
        0)
            blocklist_keep blocklist.good
            rm -f "$RUN/cache.max"          # its limit may have changed
            # Unbound could not resolve: ask again at once, with these.
            [ -f "$RUN/health.error" ] && touch "$RUN/recheck"
            true > "$RUN/settings.reloaded"    # the supervisor shows the resolver
            wake_daemon ;;
        1)
            apply_error="$(ublog_since "$mark" | tail -n 2 | tr '\n' ' ')"; apply_error="${apply_error% }" ;;
    esac
    unlock update
    return "$result"
}

# apply_with_rollback WHAT: the caller has backed up and changed files.
# Prints a JSON result; on failure the previous files are restored. The
# blocklist is rebuilt when the answer for blocked names changed, or the
# caller changed the lists ($lists_changed 1), and again when that is undone.
apply_with_rollback() {
    local result failfast
    rebuild_lists="${lists_changed:-0}"
    [ "$(opt BLOCK_ANSWER)" != "$old_block_answer" ] && rebuild_lists=1
    if ! regenerate; then
        apply_error="a blocklist update is running; try again once it is done"
        log "settings: $1 not applied: $apply_error"
        restore_files
        rebuild_lists=0; regenerate
        rm -rf "$RUN/backup"
        printf '{"ok":false,"error":"%s"}\n' "$(json_esc "Not applied: $apply_error. The previous settings are back.")"
        return 1
    fi
    # Rebind protection turned on, or its exceptions changed: private
    # addresses answered before must not come back, from memory (a plain
    # reload empties it) or from the saved cache; nor may a restart's stop
    # save them again.
    rebind_stricter=""
    if [ "$(opt REBIND_PROTECT)" = 1 ] && [ "$old_rebind" != "1 $(opt REBIND_ALLOW)" ]; then
        rebind_stricter=1; cache_forget; cache_nosave=1
    fi
    if ! daemon_running; then
        rm -rf "$RUN/backup"
        log "settings: saved ($1); used when Unbound next starts"
        printf '{"ok":true,"applied":false}\n'
        return 0
    fi
    apply_reload; result=$?
    if [ "$result" = 0 ] || { [ "$result" = 2 ] && restart_unbound_wait failfast; }; then
        # Nor a save the supervisor made meanwhile, before the old answers
        # were gone.
        [ -n "$rebind_stricter" ] && cache_forget
        rm -rf "$RUN/backup"
        log "settings: applied ($1)"
        printf '{"ok":true,"applied":true}\n'
        return 0
    fi
    [ "$result" = 1 ] || apply_error="$(cat "$RUN/start_error" 2>/dev/null)"
    log "settings: $1 failed: ${apply_error:-Unbound did not answer}; restoring the previous settings"
    restore_files
    regenerate || log "settings: the blocklist keeps the new block answer until the next list update"
    # After a reload Unbound did not survive, the supervisor may be starting
    # it with the files that failed: that start failing says nothing of these.
    failfast=failfast; [ "$result" = 1 ] && failfast=""
    restart_unbound_wait ${failfast:+"$failfast"} || log "settings: Unbound did not come back after restoring; see the log"
    rm -rf "$RUN/backup"
    printf '{"ok":false,"error":"%s"}\n' "$(json_esc "Not applied: ${apply_error:-Unbound did not answer with these settings}. The previous settings are back.")"
    return 1
}

# settings-apply KEY=VALUE...: validate everything first, write nothing on
# error.
cmd_settings_apply() {
    local servers servers_given new_resolver new_min new_max pair value key count
    local server_list server
    [ $# -gt 0 ] || die "usage: settings-apply KEY=VALUE..."
    servers=""; servers_given=0; new_resolver=""; new_min=""; new_max=""
    for pair in "$@"; do     # the same arguments, but the domains as they are kept
        shift
        case "$pair" in
            REBIND_ALLOW=*"$NL"*) ;;
            REBIND_ALLOW=*) value="$(rebind_allow_norm "${pair#*=}")" || die "$value"; pair="REBIND_ALLOW=$value" ;;
        esac
        set -- "$@" "$pair"
    done
    for pair in "$@"; do
        case "$pair" in *=*) ;; *) die "expected KEY=VALUE, got: $pair" ;; esac
        key="${pair%%=*}"; value="${pair#*=}"
        no_newline "$value" || die "invalid value for $key"
        if [ "$key" = FORWARDERS ]; then
            servers_given=1; count=0
            server_list="$(printf '%s' "$value" | tr ',' '\n')"
            while IFS= read -r server; do
                [ -n "$server" ] || continue
                valid_forwarder "$server" || die "invalid server: $server (use address#tls-name, e.g. 9.9.9.9#dns.quad9.net)"
                count=$((count + 1))
            done <<FWLIST
$server_list
FWLIST
            [ "$count" -le 8 ] || die "at most 8 servers"
            servers="$value"
            continue
        fi
        is_setting_key "$key" || die "unknown setting: $key"
        setting_valid "$key" "$value" || die "invalid value for $key: $value"
        case "$key" in
            RESOLVER) new_resolver="$value" ;;
            CACHE_MIN_TTL) new_min="$value" ;;
            CACHE_MAX_TTL) new_max="$value" ;;
        esac
    done
    [ "${new_min:-$(opt CACHE_MIN_TTL)}" -le "${new_max:-$(opt CACHE_MAX_TTL)}" ] \
        || die "the minimum cache time must not be above the maximum"
    if [ "${new_resolver:-$(opt RESOLVER)}" = custom ]; then
        if [ "$servers_given" = 1 ]; then [ -n "$servers" ] || die "add at least one server"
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
    local no_reload recording_set wake fallback_set pair applied key value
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
    no_reload=1; recording_set=0; wake=0; fallback_set=0
    for pair in "$@"; do
        case "${pair%%=*}" in
            NOTIFY|CACHE_KEEP) ;;
            LOG_BLOCKED) recording_set=1 ;;
            LOCAL_NAMES|HOTSPOT) wake=1 ;;
            NETWORK_FALLBACK) wake=1; fallback_set=1 ;;
            *) no_reload=0 ;;
        esac
    done
    if [ "$no_reload" = 1 ]; then
        for pair in "$@"; do _setting_save "${pair%%=*}" "${pair#*=}"; done
        [ "$(opt CACHE_KEEP)" = 1 ] || cache_forget
        # Unbound cannot resolve: asked again at once, so that falling back
        # (or failing) follows the new setting, as after a reload.
        [ "$fallback_set" = 1 ] && [ -f "$RUN/health.error" ] && touch "$RUN/recheck"
        [ "$wake" = 1 ] && wake_daemon
        applied=true
        if [ "$recording_set" = 1 ]; then
            write_options_conf
            _blocked_set_option || applied=false
        fi
        if [ "$applied" = true ]; then log "settings: applied ($*)"
        else log "settings: saved ($*); used when Unbound next starts"; fi
        printf '{"ok":true,"applied":%s}\n' "$applied"
        return 0
    fi
    backup_files || { no_room; return 1; }
    for pair in "$@"; do
        key="${pair%%=*}"; value="${pair#*=}"
        if [ "$key" = FORWARDERS ]; then
            printf '%s\n' "$value" | tr ',' '\n' | grep -v '^$' > "$FORWARDERS.tmp"
            mv -f "$FORWARDERS.tmp" "$FORWARDERS"
            continue
        fi
        _setting_save "$key" "$value"
    done
    [ "$(opt CACHE_KEEP)" = 1 ] || cache_forget
    apply_with_rollback "$*"
}

# _blocked_set_option: LOG_BLOCKED's value to the running Unbound, which is
# waited for while it is still starting (it answers once it has read its
# lists), as a reload does. Fails when there is none or it does not answer.
_blocked_set_option() {
    local pid waited
    unbound_running || return 1
    pid="$(unbound_pid)"; waited=0
    until ubctl status >/dev/null 2>&1; do
        alive "$pid" unbound && [ "$waited" -lt "${UNBOUND_START_TIMEOUT:-90}" ] || return 1
        sleep 1; waited=$((waited + 1))
    done
    ubctl set_option "log-local-actions: $(yes_or_no "$(opt LOG_BLOCKED)")" >/dev/null 2>&1
}

_do_settings_reset() {
    local key
    # LOG_BLOCKED goes back to off: count what was logged since the last pass.
    [ "$(opt LOG_BLOCKED)" = 1 ] && blocked_fold
    backup_files || { no_room; return 1; }
    for key in $SETTING_KEYS; do setting_set "$key" ""; done
    rm -f "$FORWARDERS"
    apply_with_rollback "reset to defaults"
}

# custom_check FILE: why FILE cannot be custom.conf, in $custom_problem; empty
# if it can.
custom_check() {
    local locked_options
    custom_problem=""
    if [ "$(wc -c < "$1")" -gt 65536 ]; then
        custom_problem="custom.conf is too large (64 KB at most)"
    elif [ "$(tr -d '\000' < "$1" | wc -c)" != "$(wc -c < "$1")" ]; then
        custom_problem="custom.conf must be text"
    else
        locked_options="$(custom_locked "$1")"
        [ -z "$locked_options" ] || custom_problem="custom.conf may not set $(printf '%s' "$locked_options" | sed 's/ /, /g'): the module sets these to keep Unbound chrooted, unprivileged and on this phone only"
    fi
}

cmd_custom_set() {
    [ -n "${1:-}" ] || die "usage: custom-set BASE64"
    [ "${#1}" -le 90000 ] || die "custom.conf is too large (64 KB at most)"
    printf '%s' "$1" | grep -Eq '^[A-Za-z0-9+/=]+$' || die "invalid encoding"
    # This call's own copy: another custom-set may run meanwhile.
    custom_new="$RUN/custom.new.$$"
    trap 'rm -f "$custom_new"' EXIT
    printf '%s' "$1" | base64 -d > "$custom_new" 2>/dev/null || die "invalid encoding"
    custom_check "$custom_new"
    [ -z "$custom_problem" ] || die "$custom_problem"
    run_locked apply 120 _do_custom_set
}

_do_custom_set() {
    backup_files || { no_room; return 1; }
    chown 0:"$UB_UID" "$custom_new" 2>/dev/null
    chmod 0640 "$custom_new"
    mv -f "$custom_new" "$DATA/custom.conf"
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
    local result
    unbound_running || die "Unbound is not running"
    lock anchor || die "busy: a trust anchor update is running"
    _anchor_update; result=$?
    unlock anchor
    return "$result"
}

_anchor_fail() {
    remove_owned "$RUN/anchor" "$DL_UID"
    rm -f "$RUN/anchor.key"
    log "trust anchor: update failed: $1"
    printf '{"ok":false,"error":"%s"}\n' "$(json_esc "Update failed: $1")"
    return 1
}

_anchor_update() {
    local work output status error
    work="$RUN/anchor"
    rm -f "$RUN/anchor.conf"
    if ! remove_owned "$work" "$DL_UID"; then
        log "trust anchor: update failed: the folder of an earlier check could not be removed"
        printf '{"ok":false,"error":"%s"}\n' "Update failed: the folder of an earlier check could not be removed. Restart the phone and try again."
        return 1
    fi
    mkdir -m 0700 "$work" || _anchor_fail "cannot create $work" || return 1
    ub_read root.key > "$work/anchor.key" 2>/dev/null && [ -s "$work/anchor.key" ] \
        || cp -f "$MODDIR/conf/root.key" "$work/anchor.key"
    printf 'server:\n    do-not-query-localhost: no\nforward-zone:\n    name: "."\n    forward-addr: 127.0.0.1@%s\n' \
        "$UB_PORT" > "$work/anchor.conf"
    # Both files are written before the folder is handed over (last).
    chown "$DL_UID:$DL_UID" "$work/anchor.key" "$work/anchor.conf" "$work" 2>/dev/null
    output="$("$BIN/dropexec" run "$DL_UID" "$DL_UID" "$UB_UID" "$BIN/unbound-anchor" -v \
        -a /proc/self/fd/3/anchor.key -C /proc/self/fd/3/anchor.conf 3< "$work" 2>&1)"; status=$?
    case "$output" in
        *"success: the anchor is ok"*)
            remove_owned "$work" "$DL_UID"
            log "trust anchor: up to date"
            printf '{"ok":true,"changed":false}\n'
            return 0 ;;
        *"success:"*) ;;
        *)
            error="$(limit_words "$status")"
            [ -n "$error" ] || error="$(printf '%s\n' "$output" | grep -v '^[[:space:]]*$' | tail -n 1)"
            _anchor_fail "${error:-no answer from unbound-anchor}"
            return 1 ;;
    esac
    "$BIN/dropexec" read "$DL_UID" "$DL_UID" "$work" anchor.key 1048576 > "$RUN/anchor.key" 2>/dev/null \
        && [ -s "$RUN/anchor.key" ] || { _anchor_fail "the new anchor could not be read"; return 1; }
    remove_owned "$work" "$DL_UID"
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
    line_edit "$1" "$3" "$4" || { storage_full; return 1; }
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
    local waited
    daemon_running || return 1
    true > "$RUN/redirect.asked"
    wake_daemon
    waited=0
    while [ -e "$RUN/redirect.asked" ] || [ -e "$RUN/redirect.seen" ]; do
        { daemon_running && unbound_running && [ ! -e "$RUN/blocklist.starting" ]; } || return 1
        [ "$waited" -lt $(( $1 * 5 )) ] || return 1
        sleep 0.2; waited=$((waited + 1))
    done
}

# app_edit add|remove PACKAGE (caller holds the apps lock): the list, then
# the rules, which only the supervisor changes. "applied": they are in place.
app_edit() {
    local applied
    line_edit "$APPS" "$1" "$2" || { no_room; return 1; }
    if [ "$1" = add ]; then log "apps: $2 added to the apps without blocking"
    else log "apps: $2 removed from the apps without blocking"; fi
    true > "$RUN/apps.changed"
    applied=false
    pass_wait 20 && redirect_active && apps_in_place && applied=true
    printf '{"ok":true,"applied":%s}\n' "$applied"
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
        function app(name, is_system, chosen, installed) {
            printf "%s{\"package\":\"%s\",\"system\":%s,\"on\":%s,\"installed\":%s}", \
                (count++ ? "," : ""), name, is_system, chosen, installed
        }
        $2 !~ /^[A-Za-z][A-Za-z0-9._]*$/ || $2 !~ /\./ { next }
        $1 == "L" { chosen[$2] = 1; next }
        $1 == "U" { user[$2] = 1; next }
        {
            if ($2 in seen) next
            seen[$2] = 1
            uid = $3; sub(/^uid:/, "", uid); sub(/,.*/, "", uid)
            if (uid % 100000 >= 10000) app($2, ($2 in user) ? "false" : "true", ($2 in chosen) ? "true" : "false", "true")
        }
        END { for (name in chosen) if (!(name in seen)) app(name, "false", "true", "false") }'
    printf ']}\n'
}

# cmd_diag: everything a bug report needs, as text.
cmd_diag() {
    local manager
    echo "Unbound DNS module diagnostics, $(date '+%Y-%m-%d %H:%M:%S %z')"
    _diag_section "device"
    echo "module $(module_version), unbound $(unbound_version)"
    echo "android $(getprop ro.build.version.release 2>/dev/null) (sdk $(getprop ro.build.version.sdk 2>/dev/null)), $(getprop ro.product.model 2>/dev/null), abi $(getprop ro.product.cpu.abi 2>/dev/null)"
    echo "kernel $(uname -r)"
    for manager in ksu ap magisk; do [ -d "/data/adb/$manager" ] && echo "root manager dir: /data/adb/$manager"; done
    _diag_section "status"
    status_json
    _diag_section "config in use"
    _diag_config
    _diag_apps
    _diag_section "listening sockets (ports $UB_PORT and $HOT_PORT)"
    _diag_sockets
    _diag_section "redirect rules (packet counters)"
    _diag_rules
    _diag_section "hotspot"
    _diag_hotspot
    _diag_section "networks and their DNS servers"
    dumpsys connectivity 2>/dev/null | grep -oE 'ni\{[A-Z_]+[^}]*\}|InterfaceName: [^ ]+|DnsAddresses: \[[^]]*\]|PrivateDnsServerName: [^ ]+|UsePrivateDns: [a-z]+' | head -n 40
    echo "private_dns_mode: $(settings get global private_dns_mode 2>/dev/null)"
    localnames_info
    localnet_info
    hidename_info
    _diag_section "NAT64 / 464XLAT (IPv6-only networks)"
    dumpsys connectivity 2>/dev/null | grep -oE 'Nat64Prefix: [^ ]+|v4-[a-z0-9_]+' | sort -u
    ip -4 addr 2>/dev/null | grep -E '^[0-9]+: v4-|inet 192\.0\.0\.' 
    _diag_section "unbound counters (since the last 5-minute snapshot; totals are in status)"
    if unbound_running; then
        ubctl stats_noreset 2>/dev/null | grep -E '^total\.(num\.queries|num\.cachehits|num\.cachemiss|requestlist\.(avg|max|exceeded))=|^unwanted\.|^num\.answer\.rcode\.|^num\.query\.(ipv6|tcp|udpout)'
    else
        echo "unbound not running"
    fi
    _diag_section "module log (last 40)"
    tail -n 40 "$MODLOG" 2>/dev/null
    _diag_section "saved cache"
    cache_saved_info
    unwanted_info
    _diag_section "trust store"
    ca_info
    _diag_section "unbound log (last 40)"
    cat "$UBLOG" 2>/dev/null | ublog_filter | tail -n 40
    if [ -f "$RUN/test-unbound.log" ]; then
        _diag_section "test Unbound log (the network DNS fallback's last check)"
        tail -n 20 "$RUN/test-unbound.log" 2>/dev/null
    fi
}

_diag_section() { printf '\n== %s\n' "$1"; }

_diag_config() {
    local doh_names
    grep -E '^[[:space:]]*(interface|interface-action|interface-view|port|access-control|access-control-view|do-ip[46]|username|chroot):' "$CONF" "$DATA/runtime.conf" 2>/dev/null
    # The DNS-over-HTTPS servers' zones as one count, not a line each.
    grep -vE '^[[:space:]]*(#|$|local-zone:)' "$OPTIONS_CONF" 2>/dev/null | sed 's/^/options.conf: /'
    doh_names="$(grep -c ' always_nxdomain$' "$OPTIONS_CONF" 2>/dev/null)"
    [ "${doh_names:-0}" = 0 ] || echo "options.conf: blocks $doh_names names of DNS-over-HTTPS servers"
    grep -vE '^[[:space:]]*(#|$)' "$DATA/custom.conf" 2>/dev/null | sed 's/^/custom.conf: /'
}

# _diag_apps: the apps treated apart: those without blocking, and the Wi-Fi
# login app.
_diag_apps() {
    local ip_version
    if [ -s "$APPS" ]; then
        echo "apps without blocking: $(grep -c . "$APPS") (uids: $(app_uids | tr '\n' ' '))"
        for ip_version in 4 6; do
            echo "their rules, IPv$ip_version: $("$BIN/approute" list "$ip_version" 2>&1 | tr '\n' ' ')"
        done
    fi
    echo "Wi-Fi login app (uids): $(login_app_uids | tr '\n' ' ')"
    echo "its rules: $("$BIN/approute" list login 2>&1 | tr '\n' ' ')"
    # Not null, 0 or -1: Android may open the page in the browser (login.sh).
    echo "sign-in pages in the browser: $(device_config get captive_portal_login captive_portal_custom_tabs 2>/dev/null)$([ -n "$(setting_get LOGIN_TAB_OFF)" ] && echo ' (kept in the login app by the module)')"
}

_diag_sockets() {
    local ports file
    ports="$(printf '(%04X|%04X)' "$UB_PORT" "$HOT_PORT")"
    for file in /proc/net/udp /proc/net/udp6 /proc/net/tcp /proc/net/tcp6; do
        grep -iE ":$ports " "$file" 2>/dev/null | awk -v protocol="${file##*/}" '{print protocol, $2, "uid", $8}'
    done
}

# _diag_rules: our chains, by table. "command table" where both differ.
_diag_rules() {
    local ipt table
    for ipt in iptables ip6tables; do
        echo "-- $ipt nat"
        "$ipt" -w -t nat -L OUTPUT -v -n 2>&1 | head -n 6
        "$ipt" -w -t nat -L "$NAT_CHAIN" -v -n 2>&1
        echo "-- $ipt filter $DOT_CHAIN"
        "$ipt" -w -L "$DOT_CHAIN" -v -n 2>&1
    done
    for table in mangle nat; do
        echo "-- iptables $table $LOGIN_CHAIN"
        iptables -w -t "$table" -L "$LOGIN_CHAIN" -v -n 2>&1
    done
    for table in "iptables mangle" "iptables nat" "ip6tables nat" "ip6tables filter"; do
        echo "-- $table $HOT_CHAIN"
        "${table% *}" -w -t "${table#* }" -L "$HOT_CHAIN" -v -n 2>&1
    done
    echo "-- ip6tables filter $V6_CHAIN"
    ip6tables -w -L "$V6_CHAIN" -v -n 2>&1
    echo "::1 answers on (for link-local DNS servers): $(awk '$1 ~ /^0+1$/ && $2 == "80" { printf "%s ", $10 }' /proc/net/ipv6_route 2>/dev/null)"
}

# _diag_hotspot: its state, the routing rules around ours, and what each of its
# interfaces ($interfaces) has set.
_diag_hotspot() {
    local interfaces ip_version interface value
    hotspot_info
    interfaces="$(head -n 1 "$RUN/hotspot" 2>/dev/null)"
    for ip_version in -4 -6; do
        _hot_ip "$ip_version" rule show \
            | grep -E "^($HOT_PREF|21000|18000):|iif lo oif ($(echo "$interfaces" | tr ' ' '|')) lookup" \
            | sed "s/^/$ip_version /"
    done
    for interface in $interfaces; do
        read -r value 2>/dev/null < "$SYSNET/ipv4/conf/$interface/route_localnet"
        echo "$interface: route_localnet $value"
        _hot_tc filter show dev "$interface" ingress | head -n 12
    done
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
    local wanted limit waited is_on
    case "$1" in
        on) wanted=1 ;;
        off) wanted=0 ;;
        toggle) if [ "$(setting_get REDIRECT 1)" = 1 ]; then wanted=0; else wanted=1; fi ;;
        *) die "usage: redirect on|off|toggle" ;;
    esac
    setting_set REDIRECT "$wanted"
    # Unbound could not resolve (the redirect may be held off): ask it again
    # now.
    [ "$wanted" = 1 ] && [ -f "$RUN/health.error" ] && touch "$RUN/recheck"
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
        limit=$(( $(look_timeout) + 10 ))
        waited=0
        while [ "$waited" -lt "$limit" ]; do
            if { [ -e "$RUN/redirect.asked" ] || [ -e "$RUN/redirect.seen" ]; } && daemon_running && unbound_running \
                && [ ! -e "$RUN/blocklist.starting" ]; then
                sleep 1; waited=$((waited + 1)); continue
            fi
            if redirect_active; then is_on=1; else is_on=0; fi
            # Asked to look again (above): wait for that look too.
            [ "$is_on" = "$wanted" ] && { [ "$wanted" = 0 ] || [ ! -f "$RUN/recheck" ]; } && break
            # Without Unbound nothing is looked at, and the redirect comes
            # on only with falling back off; switching it off never depends
            # on Unbound, so keep waiting for that.
            [ "$wanted" = 1 ] && ! unbound_running && { [ "$is_on" = 1 ] || ! fail_closed; } && break
            [ "$wanted" = 1 ] && [ -f "$RUN/bypass" ] && [ ! -f "$RUN/recheck" ] && break
            sleep 1; waited=$((waited + 1))
        done
    fi
    # Held off: the supervisor takes the redirect away in the same pass.
    if [ "$wanted" = 1 ] && [ -f "$RUN/bypass" ]; then echo "redirect: held off"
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
    local waited
    touch "$RUN/stop"
    wake_daemon || return 0
    waited=0
    while daemon_running && [ "$waited" -lt "$1" ]; do
        [ "$waited" = 3 ] && kill "$(cat "$RUN/daemon.pid")" 2>/dev/null
        sleep 1; waited=$((waited + 1))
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
    local keeps_redirect waited
    leave_app_cgroups                   # started by the installer, in the manager's cgroups
    # With falling back off, the redirect stays through the switch-over: the
    # marker tells both supervisors (the old one's exit, the new one's start).
    # With it on, nothing is kept and there is no marker.
    keeps_redirect=0
    if fail_closed; then true > "$RUN/takeover"; keeps_redirect=1; fi
    if ! stop_daemon "${UNBOUND_TAKEOVER_WAIT:-60}"; then
        kill -9 "$(cat "$RUN/daemon.pid")" 2>/dev/null
        log "install: the old supervisor did not stop; killed it"
    fi
    down_for_takeover
    rm -f "$RUN/daemon.pid"
    cmd_start >/dev/null
    if [ "$keeps_redirect" = 1 ]; then
        # The new supervisor removes the marker once its start is done; wait
        # for that, then remove it here too in case it never got that far.
        waited=0
        while [ -f "$RUN/takeover" ] && [ "$waited" -lt 10 ]; do
            sleep 1; waited=$((waited + 1))
        done
        rm -f "$RUN/takeover"
    fi
    log "install: the new version took over without a reboot"
}

# --- the smaller commands -------------------------------------------------------

cmd_restart() {
    touch "$RUN/restart"
    stop_unbound
    wake_daemon || cmd_start
    echo restarting
}

# cmd_list_add URL [NAME]: a new blocklist; without NAME, its host is the name.
cmd_list_add() {
    local name
    valid_url "$1" || die "invalid URL (https only, no spaces or quotes)"
    name="$2"
    [ -n "$name" ] || name="$(printf '%s' "$1" | sed 's|^https://||; s|[/:].*||' | cut -c1-48)"
    valid_name "$name" || die "invalid name (letters, digits, spaces and ._()+- only)"
    source_exists "$(url_id "$1")" && die "that list is already added"
    run_locked update 300 source_add "$1" "$name" && echo
}

cmd_list_remove() {
    valid_id "$1" || die "invalid list id"
    source_exists "$1" || die "no such list"
    run_locked update 300 remove_and_rebuild "$1"
}

# cmd_list_enable ID 0|1: one switched on that was never downloaded is fetched
# in the background.
cmd_list_enable() {
    valid_id "$1" || die "invalid list id"
    case "$2" in 0|1) ;; *) die "usage: list-enable ID 0|1" ;; esac
    run_locked update 300 source_enable "$1" "$2" || return 1
    if [ "$2" = 1 ] && [ ! -f "$CACHE/$1.parsed" ]; then
        nohup sh "$MODDIR/ctl.sh" update-lists >/dev/null 2>&1 &
    else
        run_locked update 300 lists_rebuild
    fi
}

# cmd_list_mirror_add ID URL: another address of a list, asked when those before it
# fail. A list that does fail now is fetched at once.
cmd_list_mirror_add() {
    valid_id "$1" || die "invalid list id"
    source_exists "$1" || die "no such list"
    valid_url "$2" || die "invalid URL (https only, no spaces or quotes)"
    [ "$(url_id "$2")" != "$1" ] || die "that is the list's own address"
    ! list_mirrors "$1" | grep -qxF -- "$2" || die "that mirror is already added"
    [ "$(list_mirrors "$1" | grep -c .)" -lt "$MIRRORS_MAX" ] || die "that list has $MIRRORS_MAX mirrors already; remove one first"
    run_locked update 300 mirror_add "$1" "$2" || return 1
    [ "$(meta_get "$1" status)" != error ] || nohup sh "$MODDIR/ctl.sh" update-lists --force >/dev/null 2>&1 &
}

cmd_list_mirror_remove() {
    valid_id "$1" || die "invalid list id"
    list_mirrors "$1" | grep -qxF -- "$2" || die "no such mirror"
    run_locked update 300 mirror_remove "$1" "$2"
}

# cmd_allow_edit add|remove DOMAIN, cmd_block_edit add|remove DOMAIN: the user's
# own lists.
cmd_allow_edit() {
    local domain
    domain="$(normalise_domain "$2")" || die "invalid domain name"
    run_locked update 300 list_edit "$ALLOW" allowlist "$1" "$domain"
}
cmd_block_edit() {
    local domain
    domain="$(normalise_domain "$2")" \
        || die "invalid domain name (use example.com or *.example.com; partial patterns are not possible)"
    run_locked update 300 list_edit "$OWN_BLOCK" "own blocklist" "$1" "$domain"
}

# cmd_app_add PACKAGE: an app whose lookups are not blocked.
cmd_app_add() {
    local app_data
    valid_package "$1" || die "invalid app: give its package name, like com.example.app"
    if [ -z "$(app_uids "$1")" ]; then
        for app_data in "$USERDE"/*/"$1" "$APPDATA/$1" "$USERDATA"/*/"$1"; do
            [ -d "$app_data" ] && die "$1 runs as part of Android, under an ID many of its parts share: it can't be left out of the blocking"
        done
        die "$1 is not installed"
    fi
    apps_supported || die "this phone's kernel ($(uname -r)) can't tell which app a lookup comes from; version 4.17 or later can"
    run_locked apps 30 app_edit add "$1"
}

cmd_app_remove() {
    valid_package "$1" || die "invalid app: give its package name, like com.example.app"
    run_locked apps 30 app_edit remove "$1"
}

# cmd_update_lists [--force] [--bg]: download the enabled lists that are due
# (--force: all of them) and make the blocklist again; --bg: in the background.
cmd_update_lists() {
    local force background option
    force=0; background=0
    for option in "$@"; do
        case "$option" in
            --force) force=1 ;;
            --bg) background=1 ;;
            *) die "unknown option $option" ;;
        esac
    done
    if [ "$background" = 0 ]; then
        leave_app_cgroups
        lists_update "$force"
        return
    fi
    locked update && { echo "already updating"; exit 0; }
    if [ "$force" = 1 ]; then
        nohup sh "$MODDIR/ctl.sh" update-lists --force >/dev/null 2>&1 &
    else
        nohup sh "$MODDIR/ctl.sh" update-lists >/dev/null 2>&1 &
    fi
    echo "update started"
}

cmd_set() {
    case "$1" in
        refresh_hours)
            num_in "$2" 1 168 || die "hours must be a number from 1 to 168"
            setting_set REFRESH_HOURS "$2" ;;
        *) die "unknown setting" ;;
    esac
}

# cmd_log [module|unbound] [N]: the last N lines (200) of a log.
cmd_log() {
    local which lines argument
    which=module; lines=200
    for argument in "$@"; do
        case "$argument" in
            module|unbound) which="$argument" ;;
            *[!0-9]*|'') die "usage: log [module|unbound] [N]" ;;
            *) lines="$argument" ;;
        esac
    done
    if [ "$which" = unbound ]; then
        cat "$UBLOG.1" "$UBLOG" 2>/dev/null | ublog_filter | tail -n "$lines"
    else
        cat "$MODLOG.1" "$MODLOG" 2>/dev/null | tail -n "$lines"
    fi
}

# cmd_netcheck [auto]: see netcheck_run.
cmd_netcheck() {
    lock_wait netcheck 60 || die "a network check is still running"
    netcheck_run "$1"; unlock netcheck
    # Where Unbound cannot resolve, or the server's name is hidden, the supervisor
    # acts on it (hidename.sh).
    if [ -f "$RUN/health.error" ] || hidename_is on; then wake_daemon; fi
    netcheck_json; echo
}

# cmd_network_forget: the network the phone is on is not remembered any more, and
# the server's name sent on it again. The supervisor does it (hidename.sh).
cmd_network_forget() {
    daemon_running || die "the module is not running"
    true > "$RUN/hidename.forget"
    pass_wait 30 || true
    [ ! -e "$RUN/hidename.forget" ] || echo "it will be forgotten in a moment"
}

# --- the commands ---------------------------------------------------------------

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
    restart) cmd_restart ;;
    redirect) cmd_redirect "${1:-}" ;;
    list-add) cmd_list_add "${1:-}" "${2:-}" ;;
    list-remove) cmd_list_remove "${1:-}" ;;
    list-enable) cmd_list_enable "${1:-}" "${2:-}" ;;
    list-mirror-add) cmd_list_mirror_add "${1:-}" "${2:-}" ;;
    list-mirror-remove) cmd_list_mirror_remove "${1:-}" "${2:-}" ;;
    allow-add|allow-remove) cmd_allow_edit "${cmd#allow-}" "${1:-}" ;;
    block-add|block-remove) cmd_block_edit "${cmd#block-}" "${1:-}" ;;
    apps) apps_json ;;
    app-add) cmd_app_add "${1:-}" ;;
    app-remove) cmd_app_remove "${1:-}" ;;
    update-lists) cmd_update_lists "$@" ;;
    rebuild) run_locked update 300 lists_rebuild ;;
    set) cmd_set "${1:-}" "${2:-}" ;;
    log) cmd_log "$@" ;;
    uninstall-cleanup)
        cmd_stop >/dev/null
        private_dns_restore ;;
    diag) cmd_diag ;;
    network) network_json ;;
    network-forget) cmd_network_forget ;;
    netcheck) cmd_netcheck "${1:-}" ;;
    localnet-allow) localnet_allow ;;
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
