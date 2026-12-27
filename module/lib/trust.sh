# The certificates Unbound and the list downloads trust: Android's system
# store, less the ones turned off in Android's settings. Android keeps a copy
# of each such certificate (DER) in /data/misc/user/<n>/cacerts-removed/,
# named like the store's file <hash>.<n>; every user has their own folder.
# The bundle is rebuilt when the store or those copies change (ca.stamp),
# and the supervisor installs it for Unbound (ca_tick). Sourced by ctl.sh,
# after lists.sh.
# shellcheck shell=sh

CA_STORES="${UNBOUND_CA_STORES:-/apex/com.android.conscrypt/cacerts /system/etc/security/cacerts}"
MISC_USER="${UNBOUND_MISC_USER:-/data/misc/user}"

# _ca_der FILE: a certificate file, PEM or DER, as DER on stdout.
_ca_der() {
    if [ "$(head -c 10 "$1" 2>/dev/null)" = "-----BEGIN" ]; then
        _ca_pem_body "$1" | base64 -d 2>/dev/null
    else
        cat "$1" 2>/dev/null
    fi
}

# _ca_pem_body FILE: the base64 of the first PEM block (the files of the
# system store also hold a text dump after it).
_ca_pem_body() {
    sed -n '/-----BEGIN/,/-----END/{/-----END/q;/-----BEGIN/d;p;}' "$1" 2>/dev/null
}

# _ca_build STORE: the bundle for STORE in $RUN/ca.pem; "kept left-out" in
# ca.info. Returns 1, changing nothing, when the bundle could not be written
# whole or has no certificate (a full /data must not leave a short one).
# Called with the trust lock held.
_ca_build() {
    local work number failed file name kept left_out store_file hash turned_off
    local removed_copy path
    work="$RUN/ca.work.$$"
    rm -rf "$RUN"/ca.work.*; mkdir -p "$work" || return 1
    # Every removed copy as DER: $work/<hash>.<k>.der, its path in .src. Read
    # back: one cut short (a full /data) would match nothing in the store, and
    # its certificate be trusted again.
    number=0; failed=0
    for file in "$MISC_USER"/*/cacerts-removed/*; do
        [ -f "$file" ] || continue
        number=$((number + 1)); name="${file##*/}"
        _ca_der "$file" > "$work/${name%.*}.$number.der"
        _ca_der "$file" | cmp -s - "$work/${name%.*}.$number.der" || failed=1
        printf '%s\n' "$file" > "$work/${name%.*}.$number.src"
    done
    kept=0; left_out=0
    true > "$work/bundle" || failed=1
    for store_file in "$1"/*; do
        [ -f "$store_file" ] || continue
        name="${store_file##*/}"
        case "$name" in *.[0-9]*) ;; *) continue ;; esac
        hash="${name%.*}"
        turned_off=0
        for removed_copy in "$work/$hash".*.der; do
            [ -s "$removed_copy" ] && _ca_pem_body "$store_file" | base64 -d 2>/dev/null | cmp -s - "$removed_copy" || continue
            turned_off=1; true > "${removed_copy%.der}.hit"
        done
        if [ "$turned_off" = 1 ]; then
            left_out=$((left_out + 1))
        else
            cat "$store_file" >> "$work/bundle" || failed=1
            kept=$((kept + 1))
        fi
    done
    if [ "$failed" = 1 ] || [ ! -s "$work/bundle" ]; then
        rm -rf "$work"
        return 1
    fi
    # A removed copy that matches no store file: said once per file.
    true > "$work/unmatched"
    for file in "$work"/*.src; do
        [ -f "$file" ] || continue
        [ -e "${file%.src}.hit" ] && continue
        path="$(cat "$file")"
        printf '%s\n' "$path" >> "$work/unmatched"
        grep -qxF "$path" "$RUN/ca.unmatched" 2>/dev/null \
            || log "trust: a certificate turned off in Android settings was not found in the system store (${path##*/})"
    done
    mv -f "$work/unmatched" "$RUN/ca.unmatched"
    echo "$kept $left_out" > "$RUN/ca.info.tmp" && mv -f "$RUN/ca.info.tmp" "$RUN/ca.info"
    mv -f "$work/bundle" "$RUN/ca.pem" || { rm -rf "$work"; return 1; }
    rm -rf "$work"
}

# _ca_fingerprint STORE: what the last build saw of the inputs.
_ca_fingerprint() {
    { echo "$1"; stat -c '%n %s %Y' "$1"/* "$MISC_USER"/*/cacerts-removed/* 2>/dev/null; } | cksum
}

# _ca_current STORE: run/ca.pem is the bundle the stamp describes: the
# stamp's first line is the inputs' fingerprint, its second the bundle's
# checksum. A bundle rewritten by something else (an older release's
# supervisor) or an old one-line stamp counts as not current.
_ca_current() {
    [ -s "$bundle_file" ] || return 1
    [ "$(cat "$RUN/ca.stamp" 2>/dev/null)" = "$(_ca_fingerprint "$1")
$(cksum < "$bundle_file")" ]
}

# ca_bundle: prints the path of the bundle (UNBOUND_CA_BUNDLE replaces it),
# non-zero when there is none. Rebuilt when it is missing or empty, when
# the store's or the removed copies' names, sizes and times are not what the
# last build saw, or when it is not the file the last build wrote (its
# checksum is the stamp's second line). One build at a time (the trust
# lock, a leaf: nothing else is locked meanwhile); busy for long, the bundle
# there is is used. No store folder found, or a build that fails: the old
# bundle stays, and the next call tries again.
ca_bundle() {
    local store folder fingerprint
    bundle_file="$RUN/ca.pem"
    store=""
    for folder in $CA_STORES; do
        if ls "$folder"/*.0 >/dev/null 2>&1; then store="$folder"; break; fi
    done
    if [ -n "$store" ] && ! _ca_current "$store"; then
        if lock_wait trust 30; then
            if ! _ca_current "$store"; then
                fingerprint="$(_ca_fingerprint "$store")"
                _ca_build "$store" && { printf '%s\n%s\n' "$fingerprint" "$(cksum < "$bundle_file")" > "$RUN/ca.stamp.tmp" && mv -f "$RUN/ca.stamp.tmp" "$RUN/ca.stamp"; }
            fi
            unlock trust
        fi
    fi
    [ -n "${UNBOUND_CA_BUNDLE:-}" ] && bundle_file="$UNBOUND_CA_BUNDLE"
    [ -s "$bundle_file" ] && printf '%s' "$bundle_file"
}

# _ca_counts: "N certificates, M turned off in Android settings left out".
_ca_counts() {
    local kept left_out
    read -r kept left_out 2>/dev/null < "$RUN/ca.info" || return 1
    [ -n "$left_out" ] || return 1
    printf '%s certificates, %s turned off in Android settings left out' "$kept" "$left_out"
}

ca_info() {
    local counts
    counts="$(_ca_counts)" && echo "trust store: $counts" || echo "trust store: no bundle"
}

# ca_tick: the supervisor's pass. The bundle Unbound reads is replaced when
# the built one differs. Only DNS-over-TLS (not the recursive resolver) uses
# it, and Unbound reads it only when it starts (a reload does not rebuild
# its TLS context), so a running Unbound is stopped and the supervisor's
# next pass starts it again (the saved cache comes back with it) when the
# copy is new, or when it is not the one this Unbound started with
# (run/ca.started: a copy installed under the recursive resolver, and a
# switch to DNS-over-TLS by a reload since). Never while a settings change
# or a list update runs (the apply and update locks, taken without waiting
# as for every restart the supervisor starts on its own; busy means the next
# pass tries again). A copy that cannot be installed is not logged as done
# and does not restart anything; the next pass tries again. An Unbound that
# started with no copy counts as stale once there is one, and options.conf is
# written again before the restart when it does not name the copy. Returns 0.
ca_tick() {
    local built changed stale note counts
    built="$(ca_bundle)" || return 0
    changed=0; cmp -s "$built" "$CA_IN_CHROOT" || changed=1
    stale=0
    if [ -s "$RUN/ca.started" ] && [ "$(cksum 2>/dev/null < "$CA_IN_CHROOT")" != "$(cat "$RUN/ca.started")" ]; then
        stale=1
    fi
    # An Unbound that started with no copy (start_unbound then leaves no
    # ca.started) has read no bundle at all.
    if [ -s "$CA_IN_CHROOT" ] && [ ! -e "$RUN/ca.started" ] && unbound_running; then
        stale=1
    fi
    [ "$changed" = 1 ] || [ "$stale" = 1 ] || return 0
    note="trust: certificate bundle updated"
    counts="$(_ca_counts)" && note="$note: $counts"
    # Without the locks only when no Unbound runs: one that runs but does not
    # answer unbound-control for a moment (a reload) is restarted all the same.
    if [ "$(opt RESOLVER)" = recursive ] || ! unbound_running; then
        if [ "$changed" = 1 ] && install_ca_bundle; then
            log "$note"
        fi
        return 0
    fi
    lock apply || return 0
    lock update || { unlock apply; return 0; }
    if [ "$changed" = 1 ] && ! install_ca_bundle; then
        unlock update; unlock apply
        return 0
    fi
    [ "$changed" = 1 ] && log "$note"
    # options.conf written while there was no copy does not name it.
    grep -q '^[[:space:]]*tls-cert-bundle:' "$OPTIONS_CONF" 2>/dev/null || write_options_conf
    log "trust: restarting Unbound so DNS-over-TLS uses the new bundle"
    touch "$RUN/restart"
    stop_unbound
    unlock update; unlock apply
    return 0
}
