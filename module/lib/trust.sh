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
    _cb_w="$RUN/ca.work.$$"
    rm -rf "$RUN"/ca.work.*; mkdir -p "$_cb_w" || return 1
    # Every removed copy as DER: $_cb_w/<hash>.<k>.der, its path in .src. Read
    # back: one cut short (a full /data) would match nothing in the store, and
    # its certificate be trusted again.
    _cb_k=0; _cb_bad=0
    for _cb_f in "$MISC_USER"/*/cacerts-removed/*; do
        [ -f "$_cb_f" ] || continue
        _cb_k=$((_cb_k + 1)); _cb_n="${_cb_f##*/}"
        _ca_der "$_cb_f" > "$_cb_w/${_cb_n%.*}.$_cb_k.der"
        _ca_der "$_cb_f" | cmp -s - "$_cb_w/${_cb_n%.*}.$_cb_k.der" || _cb_bad=1
        printf '%s\n' "$_cb_f" > "$_cb_w/${_cb_n%.*}.$_cb_k.src"
    done
    _cb_kept=0; _cb_out=0
    true > "$_cb_w/bundle" || _cb_bad=1
    for _cb_s in "$1"/*; do
        [ -f "$_cb_s" ] || continue
        _cb_n="${_cb_s##*/}"
        case "$_cb_n" in *.[0-9]*) ;; *) continue ;; esac
        _cb_h="${_cb_n%.*}"
        _cb_drop=0
        for _cb_d in "$_cb_w/$_cb_h".*.der; do
            [ -s "$_cb_d" ] && _ca_pem_body "$_cb_s" | base64 -d 2>/dev/null | cmp -s - "$_cb_d" || continue
            _cb_drop=1; true > "${_cb_d%.der}.hit"
        done
        if [ "$_cb_drop" = 1 ]; then
            _cb_out=$((_cb_out + 1))
        else
            cat "$_cb_s" >> "$_cb_w/bundle" || _cb_bad=1
            _cb_kept=$((_cb_kept + 1))
        fi
    done
    if [ "$_cb_bad" = 1 ] || [ ! -s "$_cb_w/bundle" ]; then
        rm -rf "$_cb_w"
        return 1
    fi
    # A removed copy that matches no store file: said once per file.
    true > "$_cb_w/unmatched"
    for _cb_f in "$_cb_w"/*.src; do
        [ -f "$_cb_f" ] || continue
        [ -e "${_cb_f%.src}.hit" ] && continue
        _cb_p="$(cat "$_cb_f")"
        printf '%s\n' "$_cb_p" >> "$_cb_w/unmatched"
        grep -qxF "$_cb_p" "$RUN/ca.unmatched" 2>/dev/null \
            || log "trust: a certificate turned off in Android settings was not found in the system store (${_cb_p##*/})"
    done
    mv -f "$_cb_w/unmatched" "$RUN/ca.unmatched"
    echo "$_cb_kept $_cb_out" > "$RUN/ca.info.tmp" && mv -f "$RUN/ca.info.tmp" "$RUN/ca.info"
    mv -f "$_cb_w/bundle" "$RUN/ca.pem" || { rm -rf "$_cb_w"; return 1; }
    rm -rf "$_cb_w"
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
    [ -s "$_ca" ] || return 1
    [ "$(cat "$RUN/ca.stamp" 2>/dev/null)" = "$(_ca_fingerprint "$1")
$(cksum < "$_ca")" ]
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
    _ca="$RUN/ca.pem"
    _ca_store=""
    for _ca_d in $CA_STORES; do
        if ls "$_ca_d"/*.0 >/dev/null 2>&1; then _ca_store="$_ca_d"; break; fi
    done
    if [ -n "$_ca_store" ] && ! _ca_current "$_ca_store"; then
        if lock_wait trust 30; then
            if ! _ca_current "$_ca_store"; then
                _ca_fp="$(_ca_fingerprint "$_ca_store")"
                _ca_build "$_ca_store" && { printf '%s\n%s\n' "$_ca_fp" "$(cksum < "$_ca")" > "$RUN/ca.stamp.tmp" && mv -f "$RUN/ca.stamp.tmp" "$RUN/ca.stamp"; }
            fi
            unlock trust
        fi
    fi
    [ -n "${UNBOUND_CA_BUNDLE:-}" ] && _ca="$UNBOUND_CA_BUNDLE"
    [ -s "$_ca" ] && printf '%s' "$_ca"
}

# _ca_counts: "N certificates, M turned off in Android settings left out".
_ca_counts() {
    read -r _cc_n _cc_m 2>/dev/null < "$RUN/ca.info" || return 1
    [ -n "$_cc_m" ] || return 1
    printf '%s certificates, %s turned off in Android settings left out' "$_cc_n" "$_cc_m"
}

ca_info() {
    _ci="$(_ca_counts)" && echo "trust store: $_ci" || echo "trust store: no bundle"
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
    _ct="$(ca_bundle)" || return 0
    _ct_new=0; cmp -s "$_ct" "$CA_IN_CHROOT" || _ct_new=1
    _ct_stale=0
    if [ -s "$RUN/ca.started" ] && [ "$(cksum 2>/dev/null < "$CA_IN_CHROOT")" != "$(cat "$RUN/ca.started")" ]; then
        _ct_stale=1
    fi
    # An Unbound that started with no copy (start_unbound then leaves no
    # ca.started) has read no bundle at all.
    if [ -s "$CA_IN_CHROOT" ] && [ ! -e "$RUN/ca.started" ] && unbound_running; then
        _ct_stale=1
    fi
    [ "$_ct_new" = 1 ] || [ "$_ct_stale" = 1 ] || return 0
    _ct_note="trust: certificate bundle updated"
    _ct_c="$(_ca_counts)" && _ct_note="$_ct_note: $_ct_c"
    # Without the locks only when no Unbound runs: one that runs but does not
    # answer unbound-control for a moment (a reload) is restarted all the same.
    if [ "$(opt RESOLVER)" = recursive ] || ! unbound_running; then
        if [ "$_ct_new" = 1 ] && install_ca_bundle; then
            log "$_ct_note"
        fi
        return 0
    fi
    lock apply || return 0
    lock update || { unlock apply; return 0; }
    if [ "$_ct_new" = 1 ] && ! install_ca_bundle; then
        unlock update; unlock apply
        return 0
    fi
    [ "$_ct_new" = 1 ] && log "$_ct_note"
    # options.conf written while there was no copy does not name it.
    grep -q '^[[:space:]]*tls-cert-bundle:' "$OPTIONS_CONF" 2>/dev/null || write_options_conf
    log "trust: restarting Unbound so DNS-over-TLS uses the new bundle"
    touch "$RUN/restart"
    stop_unbound
    unlock update; unlock apply
    return 0
}
