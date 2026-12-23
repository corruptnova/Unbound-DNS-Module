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
    case "$1" in unbound-dns-backup-?*.txt) ;; *) return 1 ;; esac
    _vb="${1#unbound-dns-backup-}"; _vb="${_vb%.txt}"
    case "$_vb" in *[!A-Za-z0-9\ ._\(\)-]*) return 1 ;; esac
    [ "${#_vb}" -le 64 ]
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
    true > "$1.skipped"
    {
        echo "# Backup of the Unbound DNS module. To restore it: the module's WebUI,"
        echo "# Settings, Backup, with this file in the phone's Download folder."
        echo "unbound-dns-backup 1"
        echo "saved=$(now)"
        echo "module=$(module_version)"
        echo "[settings]"
        for _k in $SETTING_KEYS; do echo "$_k=$(opt "$_k")"; done
        echo "REFRESH_HOURS=$(setting_get REFRESH_HOURS 24)"
        echo "[servers]"; grep -v '^[[:space:]]*$' "$FORWARDERS" 2>/dev/null
        echo "[lists]"; cut -f2- "$SOURCES" 2>/dev/null
        # Lists a person may have edited: each line ended, and none that
        # reads as a section.
        for _f in "allow $ALLOW" "block $OWN_BLOCK" "apps $APPS"; do
            echo "[${_f%% *}]"; awk '!/^\[/' "${_f#* }" 2>/dev/null
        done
        echo "[custom.conf]"; base64 < "$DATA/custom.conf"
        _bw=0; _bi=0
        for _f in "$LOCAL_LISTS"/*; do
            [ -f "$_f" ] || continue
            _bs="$(json_num "$(stat -c %s "$_f" 2>/dev/null)")"
            if ! valid_local "${_f##*/}" || [ $((_bw + _bs)) -gt "$BACKUP_LOCAL_MAX" ] || [ "$_bi" -ge "$BACKUP_LOCAL_N" ]; then
                printf '%s\n' "${_f##*/}" >> "$1.skipped"
                continue
            fi
            _bw=$((_bw + _bs)); _bi=$((_bi + 1))
            echo "[local-list ${_f##*/}]"; base64 < "$_f"
        done
        echo "[end]"
    } > "$1" && [ "$(tail -n 1 "$1")" = "[end]" ]
}

# cmd_backup_save: a new file in Download. Apps can write there, so it is
# made with noclobber (never through a link, never over a file) and written
# through that one open; what is there is then read back as a restore would.
cmd_backup_save() {
    { [ -d "$DOWNLOAD" ] && [ ! -L "$DOWNLOAD" ]; } \
        || die "the Download folder is not there; unlock the phone and try again"
    _bf="$RUN/backup-save.$$"
    trap 'rm -f "$_bf" "$_bf.skipped" "$_bf.made"' EXIT
    umask 077
    run_locked apply 60 backup_write "$_bf" || die "the backup could not be made; is the phone's storage full?"
    _bn="unbound-dns-backup-$(date +%Y%m%d-%H%M%S).txt"; _bt="$DOWNLOAD/$_bn"
    if [ -e "$_bt" ] || [ -L "$_bt" ]; then     # one saved this very second
        sleep 1
        _bn="unbound-dns-backup-$(date +%Y%m%d-%H%M%S).txt"; _bt="$DOWNLOAD/$_bn"
    fi
    ( set -C; umask 0117; exec 3> "$_bt"; true > "$_bf.made" && cat "$_bf" >&3 ) 2>/dev/null; _bc=$?
    [ -e "$_bf.made" ] || die "the file could not be made in the Download folder; try again"
    chown -h "$MEDIA_UID:$MEDIA_UID" "$_bt" 2>/dev/null
    if [ "$_bc" != 0 ] || ! download_read "$_bn" | cmp -s - "$_bf"; then
        rm -f "$_bt"
        die "the backup could not be written; is the phone's storage full?"
    fi
    # For the apps that ask Android what is there, a PC over USB included.
    ( timeout 20 content call --uri content://media --method scan_file \
        --arg "/storage/emulated/0/Download/$_bn" ) >/dev/null 2>&1 < /dev/null &
    log "backup: saved as Download/$_bn"
    printf '{"ok":true,"name":"%s","skipped":' "$_bn"
    json_lines "$_bf.skipped"
    printf '}\n'
}

# backups_json: the backups in Download, the newest name first.
backups_json() {
    printf '{"backups":['
    _first=1
    for _f in "$DOWNLOAD"/unbound-dns-backup-*.txt; do
        [ -f "$_f" ] && [ ! -L "$_f" ] && valid_backup "${_f##*/}" && printf '%s\n' "${_f##*/}"
    done | LC_ALL=C sort -r | head -n 50 \
        | while IFS= read -r _f; do
            [ $_first = 1 ] || printf ','
            _first=0
            printf '{"name":"%s","size":%s}' "$_f" "$(json_num "$(stat -c %s "$DOWNLOAD/$_f" 2>/dev/null)")"
        done
    printf ']}\n'
}

# --- reading ------------------------------------------------------------------

# download_read NAME: print Download/NAME, opened with the media user's
# rights: links, folders, pipes and files over BACKUP_MAX are refused.
download_read() { "$BIN/dropexec" read "$MEDIA_UID" "$MEDIA_UID" "$DOWNLOAD" "$1" "$BACKUP_MAX"; }

# _bnote WORDS: for the preview: something in the file that is left out.
_bnote() { printf '%s\n' "$*" >> "$_bd/notes"; }
# _bnote_n N ONE MANY: the same for N of them.
_bnote_n() { case "$1" in 0) ;; 1) _bnote "1 $2 left out: not valid" ;; *) _bnote "$1 $3 left out: not valid" ;; esac; }
_blines() { wc -l < "$1" | tr -d ' '; }

# _bdomains RAW OUT: the domains among RAW's lines, each as normalise_domain
# would have it. Prints how many are none.
_bdomains() {
    sed 's/^\*\.//' "$1" | LC_ALL=C grep -E '^[A-Za-z0-9._-]+$' \
        | LC_ALL=C awk -v bom= -f "$LIB_DIR/blocklist.awk" | sed -n 's/^B //p' > "$2.all"
    LC_ALL=C sort -u "$2.all" > "$2"
    echo $(( $(_blines "$1") - $(_blines "$2.all") ))
}

# _broom: end the command unless there is room left: whatever was written up
# to now is whole then (only files that grow the folder lie between two
# calls). Before anything is removed, which would make room again.
_broom() { has_room "$_bd" || die "the phone's storage is full; free some space and try again"; }

# _bdecode RAW OUT: base64, as it was saved.
_bdecode() { ! grep -Evq '^[A-Za-z0-9+/]*=?=?$' "$1" && base64 -d < "$1" > "$2" 2>/dev/null; }

# backup_read NAME: read and check a backup. What can be used is then in the
# folder $_bd (settings: only what is not a default; forwarders, sources,
# allow, block, apps, custom.conf, local/), what is left out in $_bd/notes,
# and $_bid, $_bsaved, $_bmod and $_bres say what it is. Ends the command
# when it is no backup, or not a whole one.
backup_read() {
    valid_backup "$1" || die "not the name of a backup"
    for _f in "$RUN"/restore.*; do          # left by one that was killed
        [ -d "$_f" ] && ! alive "${_f##*.}" ctl.sh && rm -rf "$_f"
    done
    _bd="$RUN/restore.$$"
    trap 'rm -rf "$_bd"' EXIT
    rm -rf "$_bd"
    mkdir -m 0700 "$_bd" && mkdir "$_bd/raw" "$_bd/local" || die "no room for the backup"
    download_read "$1" > "$_bd/file" 2>/dev/null || die "$1 could not be read from the Download folder"
    _bid="$(sha256sum < "$_bd/file" | cut -d' ' -f1)"
    # awk takes a line whole into memory, and no backup has one this long.
    [ "$(fold -b -w 8192 < "$_bd/file" | wc -l)" = "$(wc -l < "$_bd/file")" ] || die "$1 is not a backup of this module"
    # Each section's lines go to raw/NAME (a local list's to raw/local.N, its
    # name to raw/names, line N). The most lines a section of choices may
    # have keeps the checks below quick, whatever the file.
    for _f in settings servers lists allow block apps custom.conf names head other; do true > "$_bd/raw/$_f"; done
    LC_ALL=C awk -v d="$_bd/raw/" -v locals="$BACKUP_LOCAL_N" -v bom="$(printf '\357\273\277')" '
        BEGIN {
            max["settings"] = 200; max["servers"] = 100; max["lists"] = 2000; max["apps"] = 5000
            max["custom.conf"] = 100000; max["head"] = 100
            max["allow"] = max["block"] = max["local"] = 0
            out = "head"; code = 5
        }
        NR == 1 && substr($0, 1, 3) == bom { $0 = substr($0, 4) }
        { sub(/\r$/, "") }
        $0 == "" || /^#/ { next }
        !begun {
            if ($0 !~ /^unbound-dns-backup [0-9]+$/) { code = 3; exit }
            if ($2 != 1) { code = 4; exit }
            begun = 1; next
        }
        $0 == "[end]" { code = 0; exit }
        /^\[.*\]$/ {
            s = substr($0, 2, length($0) - 2)
            if (index(s, "local-list ") == 1) {
                if (out ~ /^local/) close(d out)
                print substr(s, 12) > (d "names"); out = "local." (++n); printf "" > (d out); kind = "local"
                if (n > locals) { code = 3; exit }
            } else if (s != "head" && s != "local" && (s in max)) { out = s; kind = s }
            else { print substr(s, 1, 60) > (d "other"); out = "" }
            next
        }
        out == "" { next }
        { if (kind == "") kind = "head"; if (max[kind] && ++lines[kind] > max[kind]) { code = 3; exit } }
        { print > (d out) }
        END { exit (begun || code == 4 ? code : 3) }' "$_bd/file"
    case $? in
        0) ;;
        3) die "$1 is not a backup of this module" ;;
        4) die "$1 was made by a newer version of this module; update the module first" ;;
        *) die "$1 is cut short: its end is missing" ;;
    esac
    _broom
    rm -f "$_bd/file"
    true > "$_bd/notes"; true > "$_bd/settings"; true > "$_bd/forwarders"; true > "$_bd/sources"; true > "$_bd/apps"
    _bsaved="$(json_num "$(sed -n 's/^saved=//p' "$_bd/raw/head" | head -n 1 | cut -c1-12)")"
    _bmod="$(sed -n 's/^module=//p' "$_bd/raw/head" | head -n 1)"
    case "$_bmod" in *[!A-Za-z0-9._-]*) _bmod="" ;; esac
    while IFS= read -r _l; do
        case "$_l" in *[!A-Za-z0-9\ ._-]*) _l="?" ;; esac
        _bnote "[$_l] left out: not something this version knows"
    done < "$_bd/raw/other"

    # The settings; the last of two lines for one counts.
    _bres="$(setting_default RESOLVER)"
    _bmin="$(setting_default CACHE_MIN_TTL)"; _bmax="$(setting_default CACHE_MAX_TTL)"
    awk '{ k = $0; sub(/=.*/, "", k); v[k] = $0; if (!(k in s)) { s[k] = 1; o[++n] = k } }
         END { for (i = 1; i <= n; i++) print v[o[i]] }' "$_bd/raw/settings" > "$_bd/raw/set"
    _n=0
    while IFS= read -r _l; do
        _k="${_l%%=*}"; _v="${_l#*=}"
        case "$_k" in "$_l"|''|*[!A-Z0-9_]*) _n=$((_n + 1)); continue ;; esac
        _ok=0; _def=24
        if [ "$_k" = REFRESH_HOURS ]; then num_in "$_v" 1 168 && _ok=1
        elif is_setting_key "$_k"; then
            setting_valid "$_k" "$_v" && _ok=1
            _def="$(setting_default "$_k")"
        else _bnote "$(printf '%s' "$_k" | cut -c1-40) left out: not a setting of this version"; continue; fi
        [ "$_ok" = 1 ] || { _bnote "$_k: its value is not valid here, so it goes to its default"; continue; }
        case "$_k" in RESOLVER) _bres="$_v" ;; CACHE_MIN_TTL) _bmin="$_v" ;; CACHE_MAX_TTL) _bmax="$_v" ;; esac
        [ "$_v" = "$_def" ] || printf '%s\n' "$_l" >> "$_bd/settings"
    done < "$_bd/raw/set"
    _bnote_n "$_n" "setting" "settings"
    if [ "$_bmin" -gt "$_bmax" ]; then
        _bnote "CACHE_MIN_TTL and CACHE_MAX_TTL: the minimum is above the maximum, so both go to their defaults"
        sed -i '/^CACHE_M[AI][XN]_TTL=/d' "$_bd/settings"
    fi

    _n=0; _m=0
    while IFS= read -r _l; do
        if ! valid_forwarder "$_l"; then _n=$((_n + 1))
        elif [ "$_m" -lt 8 ]; then _m=$((_m + 1)); printf '%s\n' "$_l" >> "$_bd/forwarders"
        else _m=9; fi
    done < "$_bd/raw/servers"
    _bnote_n "$_n" "server" "servers"
    [ "$_m" -le 8 ] || _bnote "only the first 8 servers are used"
    [ "$_bres" != custom ] || [ "$_m" -gt 0 ] || die "$1 chooses servers of your own but has no valid server"

    _n=0
    while IFS="$TAB" read -r _en _name _url; do
        case "$_en" in 0|1) ;; *) _n=$((_n + 1)); continue ;; esac
        { valid_name "$_name" && valid_url "$_url"; } || { _n=$((_n + 1)); continue; }
        _id="$(url_id "$_url")"
        grep -q "^$_id$TAB" "$_bd/sources" || printf '%s\t%s\t%s\t%s\n' "$_id" "$_en" "$_name" "$_url" >> "$_bd/sources"
    done < "$_bd/raw/lists"
    _bnote_n "$_n" "list" "lists"

    _bnote_n "$(_bdomains "$_bd/raw/allow" "$_bd/allow")" "entry of the allowlist" "entries of the allowlist"
    _bnote_n "$(_bdomains "$_bd/raw/block" "$_bd/block")" "entry of your blocklist" "entries of your blocklist"

    _n=0
    while IFS= read -r _l; do
        if valid_package "$_l"; then printf '%s\n' "$_l"; else _n=$((_n + 1)); fi
    done < "$_bd/raw/apps" > "$_bd/apps.all"
    LC_ALL=C sort -u "$_bd/apps.all" > "$_bd/apps"
    _bnote_n "$_n" "app" "apps"

    # custom.conf: the module's own, all comments, when there is none to use.
    _cc=""
    if ! _bdecode "$_bd/raw/custom.conf" "$_bd/custom.conf"; then _cc="it is damaged"
    else custom_check "$_bd/custom.conf"; fi
    [ -z "$_cc" ] || { _broom; _bnote "custom.conf left out: $_cc"; }
    { [ -z "$_cc" ] && [ -s "$_bd/custom.conf" ]; } || cp -f "$MODDIR/conf/custom.conf" "$_bd/custom.conf"

    _n=0; _m=0
    while IFS= read -r _l; do
        _m=$((_m + 1))
        valid_local "$_l" || { _n=$((_n + 1)); continue; }
        _bdecode "$_bd/raw/local.$_m" "$_bd/local/$_l" && continue
        _broom; rm -f "$_bd/local/$_l"; _bnote "The local list $_l left out: it is damaged"
    done < "$_bd/raw/names"
    _bnote_n "$_n" "local list" "local lists"
    _broom
    rm -rf "$_bd/raw"
}

# backup_json NAME: what backup_read found, for the preview.
backup_json() {
    printf '{"ok":true,"name":"%s","id":"%s","saved":%s,"module":"%s",' "$1" "$_bid" "$_bsaved" "$_bmod"
    printf '"resolver_label":"%s","servers":' "$(json_esc "$(resolver_label "$_bres")")"
    json_lines "$_bd/forwarders"
    cut -f3 "$_bd/sources" > "$_bd/names"
    printf ',"lists":'; json_lines "$_bd/names"
    printf ',"allow":%s,"block":%s,"apps":%s' "$(_blines "$_bd/allow")" "$(_blines "$_bd/block")" "$(_blines "$_bd/apps")"
    # Whoever could change the file could change this most of all: its lines
    # are shown, comments aside.
    grep -vE '^[[:space:]]*(#|$)' "$_bd/custom.conf" > "$_bd/lines"
    _n="$(_blines "$_bd/lines")"
    printf ',"custom":%s,"custom_more":%s' "$([ "$_n" -gt 0 ] && echo true || echo false)" "$((_n > 100 ? _n - 100 : 0))"
    head -n 100 "$_bd/lines" > "$_bd/names"
    printf ',"custom_lines":'; json_lines "$_bd/names"
    # shellcheck disable=SC2012  # valid_local's names only
    ls -1 "$_bd/local" > "$_bd/names"
    printf ',"local":'; json_lines "$_bd/names"
    printf ',"notes":'; json_lines "$_bd/notes"
    printf '}\n'
}

# --- restoring ----------------------------------------------------------------

# _restore_install: what backup_read left in $_bd, in place of what is there.
# Fails when a file could not be put in place.
_restore_install() {
    _rk="$(echo "REFRESH_HOURS $SETTING_KEYS" | tr ' ' '|')"
    lock_wait settings 10 || return 1
    { grep -vE "^($_rk)=" "$SETTINGS" 2>/dev/null; cat "$_bd/settings"; } > "$_bd/settings.new" \
        && mv -f "$_bd/settings.new" "$SETTINGS"; _ri=$?
    unlock settings
    [ "$_ri" = 0 ] || return 1
    lock_wait apps 30 || return 1
    mv -f "$_bd/apps" "$APPS"; _ri=$?
    unlock apps
    [ "$_ri" = 0 ] || return 1
    if [ -s "$_bd/forwarders" ]; then mv -f "$_bd/forwarders" "$FORWARDERS" || return 1
    else rm -f "$FORWARDERS"; fi
    chown 0:"$UB_UID" "$_bd/custom.conf" 2>/dev/null
    chmod 0640 "$_bd/custom.conf"
    mv -f "$_bd/custom.conf" "$DATA/custom.conf" && mv -f "$_bd/sources" "$SOURCES" \
        && mv -f "$_bd/allow" "$ALLOW" && mv -f "$_bd/block" "$OWN_BLOCK" || return 1
    rm -f "$LOCAL_LISTS"/* 2>/dev/null
    for _f in "$_bd/local"/*; do
        [ -f "$_f" ] || continue
        mv -f "$_f" "$LOCAL_LISTS/${_f##*/}" || return 1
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
    # The files change under the update lock, so that neither a list update
    # nor an edit of a list is at work on them.
    lock_wait update "${UNBOUND_UPDATE_WAIT:-300}" \
        || { _restore_failed "a blocklist update is running; try again once it is done"; return 1; }
    # What was logged of blocked lookups so far is counted first.
    _olb="$(opt LOG_BLOCKED)"; [ "$_olb" = 1 ] && blocked_fold
    APPLY_FILES="$APPLY_FILES $SOURCES $ALLOW $OWN_BLOCK $APPS"
    if ! backup_files || ! cp -a "$LOCAL_LISTS" "$RUN/backup/local" 2>/dev/null; then
        rm -rf "$RUN/backup"; unlock update
        _restore_failed "the phone's storage is full"; return 1
    fi
    if ! _restore_install; then
        restore_files; rm -rf "$RUN/backup"; unlock update
        _restore_failed "the files could not be put in place"; return 1
    fi
    unlock update
    [ "$_olb" = 0 ] && [ "$(opt LOG_BLOCKED)" = 1 ] && blocked_mark_end
    [ "$(opt CACHE_KEEP)" = 1 ] || cache_forget
    _rebuild_lists=1
    apply_with_rollback "restored from $1"; _rr=$?
    true > "$RUN/apps.changed"                 # the firewall follows, either way
    wake_daemon
    [ "$_rr" = 0 ] || return 1
    # Copies of lists that are gone; then the lists there is no copy of.
    for _f in "$CACHE"/*.parsed "$CACHE"/*.meta; do
        [ -f "$_f" ] || continue
        _id="${_f##*/}"; source_exists "${_id%.*}" || rm -f "$_f"
    done
    _need=0
    while IFS="$TAB" read -r _id _en _name _url; do
        [ "$_en" = 1 ] && [ ! -f "$CACHE/$_id.parsed" ] && _need=1
    done < "$SOURCES"
    if [ "$_need" = 1 ]; then
        nohup sh "$MODDIR/ctl.sh" update-lists >/dev/null 2>&1 &
    fi
    return 0
}

# cmd_backup_restore NAME [ID]: ID is the checksum backup-show gave: the
# file restored is then the one that was shown.
cmd_backup_restore() {
    backup_read "$1"
    [ -z "${2:-}" ] || [ "$2" = "$_bid" ] || die "$1 has changed since it was shown; look at it again"
    run_locked apply 120 _do_restore "$1"
}
