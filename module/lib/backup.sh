# Backup and restore: what was chosen in this module, as one text file in the
# phone's Download folder. Sourced; needs common.sh, lists.sh, settings.sh,
# daemon.sh and ctl.sh's apply functions.
# shellcheck shell=sh

DOWNLOAD="${UNBOUND_DOWNLOAD:-/data/media/0/Download}"
MEDIA_UID=1023             # Android's media_rw: the owner of shared storage
BACKUP_MAX=67108864        # the largest file read, 64 MB
BACKUP_LOCAL_MAX=33554432  # lists/local in one backup, 32 MB before base64
BACKUP_LOCAL_N=200         # and how many files of them

# valid_backup NAME: a backup's file name, as saved here or renamed a little
# by a file app ("... (1).txt").
valid_backup() {
    local middle
    case "$1" in unbound-dns-backup-?*.txt) ;; *) return 1 ;; esac
    middle="${1#unbound-dns-backup-}"; middle="${middle%.txt}"
    case "$middle" in *[!A-Za-z0-9\ ._\(\)-]*) return 1 ;; esac
    [ "${#middle}" -le 64 ]
}

# valid_local NAME: a file name for lists/local that a backup may carry.
valid_local() {
    case "$1" in ''|.*|*[!A-Za-z0-9\ ._\(\)+-]*) return 1 ;; esac
    [ "${#1}" -le 100 ]
}

# --- saving -------------------------------------------------------------------

# backup_write FILE (caller holds the apply lock): the backup. The names of
# local lists left out go to FILE.skipped, one per line.
backup_write() {
    local key file bytes files size
    true > "$1.skipped"
    {
        echo "# Backup of the Unbound DNS module. To restore it: the module's WebUI,"
        echo "# Settings, Backup, with this file in the phone's Download folder."
        echo "unbound-dns-backup 1"
        echo "saved=$(now)"
        echo "module=$(module_version)"
        echo "[settings]"
        for key in $SETTING_KEYS; do echo "$key=$(opt "$key")"; done
        echo "REFRESH_HOURS=$(setting_get REFRESH_HOURS 24)"
        echo "[servers]"; grep -v '^[[:space:]]*$' "$FORWARDERS" 2>/dev/null
        echo "[lists]"; cut -f2- "$SOURCES" 2>/dev/null
        echo "[mirrors]"; _backup_mirror_lines
        # Lists a person may have edited: each line ended, and none that
        # reads as a section.
        for file in "allow $ALLOW" "block $OWN_BLOCK" "apps $APPS"; do
            echo "[${file%% *}]"; awk '!/^\[/' "${file#* }" 2>/dev/null
        done
        echo "[custom.conf]"; base64 < "$DATA/custom.conf"
        bytes=0; files=0
        for file in "$LOCAL_LISTS"/*; do
            [ -f "$file" ] || continue
            size="$(json_num "$(stat -c %s "$file" 2>/dev/null)")"
            if ! valid_local "${file##*/}" || [ $((bytes + size)) -gt "$BACKUP_LOCAL_MAX" ] || [ "$files" -ge "$BACKUP_LOCAL_N" ]; then
                printf '%s\n' "${file##*/}" >> "$1.skipped"
                continue
            fi
            bytes=$((bytes + size)); files=$((files + 1))
            echo "[local-list ${file##*/}]"; base64 < "$file"
        done
        echo "[end]"
    } > "$1" && [ "$(tail -n 1 "$1")" = "[end]" ]
}

# _backup_mirror_lines: LIST-ADDRESS<TAB>MIRROR for each of the user's own mirrors.
_backup_mirror_lines() {
    local id enabled name url mirror
    [ -f "$SOURCES" ] || return 0
    # shellcheck disable=SC2034  # only skipped
    while IFS="$TAB" read -r id enabled name url; do
        list_mirrors "$id" | while IFS= read -r mirror; do printf '%s\t%s\n' "$url" "$mirror"; done
    done < "$SOURCES"
}

# cmd_backup_save: a new file in Download. Apps can write there, so it is
# made with noclobber (never through a link, never over a file) and written
# through that one open; what is there is then read back as a restore would.
cmd_backup_save() {
    local name target status
    { [ -d "$DOWNLOAD" ] && [ ! -L "$DOWNLOAD" ]; } \
        || die "the Download folder is not there; unlock the phone and try again"
    backup_file="$RUN/backup-save.$$"
    trap 'rm -f "$backup_file" "$backup_file.skipped" "$backup_file.made"' EXIT
    umask 077
    run_locked apply 60 backup_write "$backup_file" || die "the backup could not be made; is the phone's storage full?"
    name="unbound-dns-backup-$(date +%Y%m%d-%H%M%S).txt"; target="$DOWNLOAD/$name"
    if [ -e "$target" ] || [ -L "$target" ]; then     # one saved this very second
        sleep 1
        name="unbound-dns-backup-$(date +%Y%m%d-%H%M%S).txt"; target="$DOWNLOAD/$name"
    fi
    ( set -C; umask 0117; exec 3> "$target"; true > "$backup_file.made" && cat "$backup_file" >&3 ) 2>/dev/null; status=$?
    [ -e "$backup_file.made" ] || die "the file could not be made in the Download folder; try again"
    chown -h "$MEDIA_UID:$MEDIA_UID" "$target" 2>/dev/null
    if [ "$status" != 0 ] || ! download_read "$name" | cmp -s - "$backup_file"; then
        rm -f "$target"
        die "the backup could not be written; is the phone's storage full?"
    fi
    # For the apps that ask Android what is there, a PC over USB included.
    ( timeout 20 content call --uri content://media --method scan_file \
        --arg "/storage/emulated/0/Download/$name" ) >/dev/null 2>&1 < /dev/null &
    log "backup: saved as Download/$name"
    printf '{"ok":true,"name":"%s","skipped":' "$name"
    json_lines "$backup_file.skipped"
    printf '}\n'
}

# backups_json: the backups in Download, the newest name first.
backups_json() {
    local first file
    printf '{"backups":['
    first=1
    for file in "$DOWNLOAD"/unbound-dns-backup-*.txt; do
        [ -f "$file" ] && [ ! -L "$file" ] && valid_backup "${file##*/}" && printf '%s\n' "${file##*/}"
    done | LC_ALL=C sort -r | head -n 50 \
        | while IFS= read -r file; do
            [ $first = 1 ] || printf ','
            first=0
            printf '{"name":"%s","size":%s}' "$file" "$(json_num "$(stat -c %s "$DOWNLOAD/$file" 2>/dev/null)")"
        done
    printf ']}\n'
}

# --- reading ------------------------------------------------------------------

# download_read NAME: print Download/NAME, opened with the media user's
# rights: links, folders, pipes and files over BACKUP_MAX are refused.
download_read() { "$BIN/dropexec" read "$MEDIA_UID" "$MEDIA_UID" "$DOWNLOAD" "$1" "$BACKUP_MAX"; }

# _backup_note WORDS: for the preview: something in the file that is left out.
_backup_note() { printf '%s\n' "$*" >> "$restore_dir/notes"; }
# _backup_note_count N ONE MANY: the same for N of them.
_backup_note_count() { case "$1" in 0) ;; 1) _backup_note "1 $2 left out: not valid" ;; *) _backup_note "$1 $3 left out: not valid" ;; esac; }
count_lines() { wc -l < "$1" | tr -d ' '; }

# _backup_domains RAW OUT: the domains among RAW's lines, each as
# normalise_domain would have it. Prints how many are none.
_backup_domains() {
    sed 's/^\*\.//' "$1" | LC_ALL=C grep -E '^[A-Za-z0-9._-]+$' \
        | LC_ALL=C awk -v bom= -f "$LIB_DIR/blocklist.awk" | sed -n 's/^B //p' > "$2.all"
    LC_ALL=C sort -u "$2.all" > "$2"
    echo $(( $(count_lines "$1") - $(count_lines "$2.all") ))
}

# _backup_need_room: end the command unless there is room left: whatever was
# written up to now is whole then (only files that grow the folder lie between
# two calls). Before anything is removed, which would make room again.
_backup_need_room() { has_room "$restore_dir" || die "the phone's storage is full; free some space and try again"; }

# _backup_decode RAW OUT: base64, as it was saved.
_backup_decode() { ! grep -Evq '^[A-Za-z0-9+/]*=?=?$' "$1" && base64 -d < "$1" > "$2" 2>/dev/null; }

# backup_read NAME: read and check a backup. What can be used is then in the
# folder $restore_dir (settings: only what is not a default; forwarders,
# sources, allow, block, apps, custom.conf, local/), what is left out in
# $restore_dir/notes, and $backup_id, $backup_saved_at, $backup_module and
# $backup_resolver say what it is. Ends the command when it is no backup, or not
# a whole one.
backup_read() {
    local file
    valid_backup "$1" || die "not the name of a backup"
    _backup_split "$1"
    for file in notes settings forwarders sources mirrors apps; do true > "$restore_dir/$file"; done
    _backup_head
    _backup_settings
    _backup_servers "$1"
    _backup_lists
    _backup_mirrors
    _backup_note_count "$(_backup_domains "$restore_dir/raw/allow" "$restore_dir/allow")" "entry of the allowlist" "entries of the allowlist"
    _backup_note_count "$(_backup_domains "$restore_dir/raw/block" "$restore_dir/block")" "entry of your blocklist" "entries of your blocklist"
    _backup_apps
    _backup_custom_conf
    _backup_local_lists
    _backup_need_room
    rm -rf "$restore_dir/raw"
}

# _backup_split NAME: make $restore_dir, and put each section's lines in a file
# of their own there, raw/SECTION (see backup.awk). Sets $backup_id.
_backup_split() {
    local folder file section
    for folder in "$RUN"/restore.*; do          # left by one that was killed
        [ -d "$folder" ] && ! alive "${folder##*.}" ctl.sh && rm -rf "$folder"
    done
    restore_dir="$RUN/restore.$$"
    trap 'rm -rf "$restore_dir"' EXIT
    rm -rf "$restore_dir"
    mkdir -m 0700 "$restore_dir" && mkdir "$restore_dir/raw" "$restore_dir/local" || die "no room for the backup"
    file="$restore_dir/file"
    download_read "$1" > "$file" 2>/dev/null || die "$1 could not be read from the Download folder"
    backup_id="$(sha256sum < "$file" | cut -d' ' -f1)"
    # awk takes a line whole into memory, and no backup has one this long.
    [ "$(fold -b -w 8192 < "$file" | wc -l)" = "$(wc -l < "$file")" ] || die "$1 is not a backup of this module"
    for section in settings servers lists mirrors allow block apps custom.conf names head other; do
        true > "$restore_dir/raw/$section"
    done
    LC_ALL=C awk -v folder="$restore_dir/raw/" -v locals="$BACKUP_LOCAL_N" -v bom="$(printf '\357\273\277')" \
        -f "$LIB_DIR/backup.awk" "$file"
    case $? in
        0) ;;
        3) die "$1 is not a backup of this module" ;;
        4) die "$1 was made by a newer version of this module; update the module first" ;;
        *) die "$1 is cut short: its end is missing" ;;
    esac
    _backup_need_room
    rm -f "$file"
}

# Each of the next reads one section of raw/, keeps what is valid here, and
# notes what is not.

# _backup_head: when it was saved and by which version ($backup_saved_at,
# $backup_module); and the sections this version does not know.
_backup_head() {
    local title
    backup_saved_at="$(json_num "$(sed -n 's/^saved=//p' "$restore_dir/raw/head" | head -n 1 | cut -c1-12)")"
    backup_module="$(sed -n 's/^module=//p' "$restore_dir/raw/head" | head -n 1)"
    case "$backup_module" in *[!A-Za-z0-9._-]*) backup_module="" ;; esac
    while IFS= read -r title; do
        case "$title" in *[!A-Za-z0-9\ ._-]*) title="?" ;; esac
        _backup_note "[$title] left out: not something this version knows"
    done < "$restore_dir/raw/other"
}

# _backup_settings: the settings a backup holds, those that are valid; and which
# DNS servers it uses, in $backup_resolver.
_backup_settings() {
    local line invalid key value valid default min_ttl max_ttl
    backup_resolver="$(setting_default RESOLVER)"
    min_ttl="$(setting_default CACHE_MIN_TTL)"; max_ttl="$(setting_default CACHE_MAX_TTL)"
    # The last of two lines for one setting counts.
    awk '{ key = $0; sub(/=.*/, "", key); if (!(key in line)) order[++n] = key; line[key] = $0 }
         END { for (i = 1; i <= n; i++) print line[order[i]] }' "$restore_dir/raw/settings" > "$restore_dir/raw/set"
    invalid=0
    while IFS= read -r line; do
        key="${line%%=*}"; value="${line#*=}"
        case "$key" in "$line"|''|*[!A-Z0-9_]*) invalid=$((invalid + 1)); continue ;; esac
        valid=0
        if [ "$key" = REFRESH_HOURS ]; then
            default=24
            num_in "$value" 1 168 && valid=1
        elif is_setting_key "$key"; then
            default="$(setting_default "$key")"
            setting_valid "$key" "$value" && valid=1
        else
            _backup_note "$(printf '%s' "$key" | cut -c1-40) left out: not a setting of this version"
            continue
        fi
        if [ "$valid" = 0 ]; then
            _backup_note "$key: its value is not valid here, so it goes to its default"
            continue
        fi
        case "$key" in
            RESOLVER) backup_resolver="$value" ;;
            CACHE_MIN_TTL) min_ttl="$value" ;;
            CACHE_MAX_TTL) max_ttl="$value" ;;
        esac
        [ "$value" = "$default" ] || printf '%s\n' "$line" >> "$restore_dir/settings"
    done < "$restore_dir/raw/set"
    _backup_note_count "$invalid" "setting" "settings"
    if [ "$min_ttl" -gt "$max_ttl" ]; then
        _backup_note "CACHE_MIN_TTL and CACHE_MAX_TTL: the minimum is above the maximum, so both go to their defaults"
        sed -i '/^CACHE_M[AI][XN]_TTL=/d' "$restore_dir/settings"
    fi
}

# _backup_servers NAME: the user's own servers, at most 8.
_backup_servers() {
    local server invalid count
    invalid=0; count=0
    while IFS= read -r server; do
        if ! valid_forwarder "$server"; then invalid=$((invalid + 1)); continue; fi
        count=$((count + 1))
        [ "$count" -gt 8 ] || printf '%s\n' "$server" >> "$restore_dir/forwarders"
    done < "$restore_dir/raw/servers"
    _backup_note_count "$invalid" "server" "servers"
    [ "$count" -le 8 ] || _backup_note "only the first 8 servers are used"
    [ "$backup_resolver" != custom ] || [ "$count" -gt 0 ] || die "$1 chooses servers of your own but has no valid server"
}

_backup_lists() {
    local enabled name url id invalid
    invalid=0
    while IFS="$TAB" read -r enabled name url; do
        case "$enabled" in 0|1) ;; *) invalid=$((invalid + 1)); continue ;; esac
        { valid_name "$name" && valid_url "$url"; } || { invalid=$((invalid + 1)); continue; }
        id="$(url_id "$url")"
        grep -q "^$id$TAB" "$restore_dir/sources" \
            || printf '%s\t%s\t%s\t%s\n' "$id" "$enabled" "$name" "$url" >> "$restore_dir/sources"
    done < "$restore_dir/raw/lists"
    _backup_note_count "$invalid" "list" "lists"
}

# _backup_mirrors: the user's own mirrors of the lists the backup holds.
_backup_mirrors() {
    local url mirror id invalid
    invalid=0
    while IFS="$TAB" read -r url mirror; do
        id="$(url_id "$url")"
        if ! valid_url "$mirror" || ! grep -q "^$id$TAB" "$restore_dir/sources" \
            || [ "$(grep -c "^$id$TAB" "$restore_dir/mirrors")" -ge "$MIRRORS_MAX" ]; then
            invalid=$((invalid + 1)); continue
        fi
        grep -qxF -- "$id$TAB$mirror" "$restore_dir/mirrors" \
            || printf '%s\t%s\n' "$id" "$mirror" >> "$restore_dir/mirrors"
    done < "$restore_dir/raw/mirrors"
    _backup_note_count "$invalid" "mirror of a list" "mirrors of lists"
}

_backup_apps() {
    local package invalid
    invalid=0
    while IFS= read -r package; do
        if valid_package "$package"; then printf '%s\n' "$package"; else invalid=$((invalid + 1)); fi
    done < "$restore_dir/raw/apps" > "$restore_dir/apps.all"
    LC_ALL=C sort -u "$restore_dir/apps.all" > "$restore_dir/apps"
    _backup_note_count "$invalid" "app" "apps"
}

# _backup_custom_conf: the module's own, all comments, when there is none to
# use; $custom_problem says what is wrong with the backup's.
_backup_custom_conf() {
    custom_problem=""
    if _backup_decode "$restore_dir/raw/custom.conf" "$restore_dir/custom.conf"; then
        custom_check "$restore_dir/custom.conf"
    else
        custom_problem="it is damaged"
    fi
    if [ -n "$custom_problem" ]; then
        _backup_need_room
        _backup_note "custom.conf left out: $custom_problem"
    elif [ -s "$restore_dir/custom.conf" ]; then
        return 0
    fi
    cp -f "$MODDIR/conf/custom.conf" "$restore_dir/custom.conf"
}

_backup_local_lists() {
    local name number invalid
    invalid=0; number=0
    while IFS= read -r name; do
        number=$((number + 1))
        valid_local "$name" || { invalid=$((invalid + 1)); continue; }
        _backup_decode "$restore_dir/raw/local.$number" "$restore_dir/local/$name" && continue
        _backup_need_room
        rm -f "$restore_dir/local/$name"
        _backup_note "The local list $name left out: it is damaged"
    done < "$restore_dir/raw/names"
    _backup_note_count "$invalid" "local list" "local lists"
}

# backup_json NAME: what backup_read found, for the preview.
backup_json() {
    local lines
    printf '{"ok":true,"name":"%s","id":"%s","saved":%s,"module":"%s",' "$1" "$backup_id" "$backup_saved_at" "$backup_module"
    printf '"resolver_label":"%s","servers":' "$(json_esc "$(resolver_label "$backup_resolver")")"
    json_lines "$restore_dir/forwarders"
    cut -f3 "$restore_dir/sources" > "$restore_dir/names"
    printf ',"lists":'; json_lines "$restore_dir/names"
    printf ',"allow":%s,"block":%s,"apps":%s' "$(count_lines "$restore_dir/allow")" "$(count_lines "$restore_dir/block")" "$(count_lines "$restore_dir/apps")"
    # Whoever could change the file could change this most of all: its lines
    # are shown, comments aside.
    grep -vE '^[[:space:]]*(#|$)' "$restore_dir/custom.conf" > "$restore_dir/lines"
    lines="$(count_lines "$restore_dir/lines")"
    printf ',"custom":%s,"custom_more":%s' "$([ "$lines" -gt 0 ] && echo true || echo false)" "$((lines > 100 ? lines - 100 : 0))"
    head -n 100 "$restore_dir/lines" > "$restore_dir/names"
    printf ',"custom_lines":'; json_lines "$restore_dir/names"
    # shellcheck disable=SC2012  # valid_local's names only
    ls -1 "$restore_dir/local" > "$restore_dir/names"
    printf ',"local":'; json_lines "$restore_dir/names"
    printf ',"notes":'; json_lines "$restore_dir/notes"
    printf '}\n'
}

# --- restoring ----------------------------------------------------------------

# _restore_install: what backup_read left in $restore_dir, in place of what is
# there. Fails when a file could not be put in place.
_restore_install() {
    local keys status file
    keys="$(echo "REFRESH_HOURS $SETTING_KEYS" | tr ' ' '|')"
    lock_wait settings 10 || return 1
    { grep -vE "^($keys)=" "$SETTINGS" 2>/dev/null; cat "$restore_dir/settings"; } > "$restore_dir/settings.new" \
        && mv -f "$restore_dir/settings.new" "$SETTINGS"; status=$?
    unlock settings
    [ "$status" = 0 ] || return 1
    lock_wait apps 30 || return 1
    mv -f "$restore_dir/apps" "$APPS"; status=$?
    unlock apps
    [ "$status" = 0 ] || return 1
    if [ -s "$restore_dir/forwarders" ]; then mv -f "$restore_dir/forwarders" "$FORWARDERS" || return 1
    else rm -f "$FORWARDERS"; fi
    chown 0:"$UB_UID" "$restore_dir/custom.conf" 2>/dev/null
    chmod 0640 "$restore_dir/custom.conf"
    mv -f "$restore_dir/custom.conf" "$DATA/custom.conf" && mv -f "$restore_dir/sources" "$SOURCES" \
        && mv -f "$restore_dir/mirrors" "$MIRRORS" \
        && mv -f "$restore_dir/allow" "$ALLOW" && mv -f "$restore_dir/block" "$OWN_BLOCK" || return 1
    rm -f "$LOCAL_LISTS"/* 2>/dev/null
    for file in "$restore_dir/local"/*; do
        [ -f "$file" ] || continue
        mv -f "$file" "$LOCAL_LISTS/${file##*/}" || return 1
    done
}

# _restore_failed WHY: nothing has changed; say so.
_restore_failed() {
    log "backup: not restored: $1"
    printf '{"ok":false,"error":"%s"}\n' "$(json_esc "Not restored: $1. Everything is as it was.")"
    return 1
}

# _do_restore NAME (caller holds the apply lock): as any change of settings,
# rolled back when Unbound does not come up with it, but the lists too.
_do_restore() {
    local was_recording result file id missing enabled name url
    # The files change under the update lock, so that neither a list update
    # nor an edit of a list is at work on them.
    lock_wait update "${UNBOUND_UPDATE_WAIT:-300}" \
        || { _restore_failed "a blocklist update is running; try again once it is done"; return 1; }
    # What was logged of blocked lookups so far is counted first.
    was_recording="$(opt LOG_BLOCKED)"; [ "$was_recording" = 1 ] && blocked_fold
    APPLY_FILES="$APPLY_FILES $SOURCES $MIRRORS $ALLOW $OWN_BLOCK $APPS"
    if ! backup_files || ! cp -a "$LOCAL_LISTS" "$RUN/backup/local" 2>/dev/null; then
        rm -rf "$RUN/backup"; unlock update
        _restore_failed "the phone's storage is full"; return 1
    fi
    if ! _restore_install; then
        restore_files; rm -rf "$RUN/backup"; unlock update
        _restore_failed "the files could not be put in place"; return 1
    fi
    unlock update
    [ "$was_recording" = 0 ] && [ "$(opt LOG_BLOCKED)" = 1 ] && blocked_mark_end
    [ "$(opt CACHE_KEEP)" = 1 ] || cache_forget
    lists_changed=1
    apply_with_rollback "restored from $1"; result=$?
    true > "$RUN/apps.changed"                 # the firewall follows, either way
    wake_daemon
    [ "$result" = 0 ] || return 1
    # Copies of lists that are gone; then the lists there is no copy of.
    for file in "$CACHE"/*.parsed "$CACHE"/*.meta; do
        [ -f "$file" ] || continue
        id="${file##*/}"; source_exists "${id%.*}" || rm -f "$file"
    done
    missing=0
    while IFS="$TAB" read -r id enabled name url; do
        [ "$enabled" = 1 ] && [ ! -f "$CACHE/$id.parsed" ] && missing=1
    done < "$SOURCES"
    if [ "$missing" = 1 ]; then
        nohup sh "$MODDIR/ctl.sh" update-lists >/dev/null 2>&1 &
    fi
    return 0
}

# cmd_backup_restore NAME [ID]: ID is the checksum backup-show gave: the
# file restored is then the one that was shown.
cmd_backup_restore() {
    backup_read "$1"
    [ -z "${2:-}" ] || [ "$2" = "$backup_id" ] || die "$1 has changed since it was shown; look at it again"
    run_locked apply 120 _do_restore "$1"
}
