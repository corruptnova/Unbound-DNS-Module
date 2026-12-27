#!/bin/sh
# The build pins and links libevent: Unbound's builtin mini-event handles at
# most 1024 file descriptors, which 2 or more threads go past (Unbound then
# warns at every start and reload, and cuts its outgoing ports).
. "${TESTS_DIR:-$(dirname "$0")}/lib.sh"

V="$REPO_DIR/versions.env"
grep -Eq '^LIBEVENT_VERSION=[0-9]+\.[0-9]+\.[0-9]+-stable$' "$V" && pass || fail "versions.env pins a stable libevent"
grep -Eq '^LIBEVENT_SHA256=[0-9a-f]{64}$' "$V" && pass || fail "versions.env pins libevent's sha256"
grep -q -- '--with-libevent="$DEPS"' "$REPO_DIR/scripts/build.sh" && pass || fail "Unbound is configured with libevent"
grep -q 'LIBEVENT' "$REPO_DIR/scripts/update-versions.sh" && pass || fail "update-versions.sh keeps libevent current"

# The revision after an update (update-versions.sh): back to 1 with a new
# Unbound only; a new library alone raises it by one. The script itself, with
# the projects' tags and downloads made up.
_uv="$TMP/uv"; mkdir -p "$_uv/scripts" "$_uv/bin"
cp "$REPO_DIR/scripts/update-versions.sh" "$REPO_DIR/scripts/lib.sh" "$_uv/scripts/"
echo 'verify_signature() { :; }' >> "$_uv/scripts/lib.sh"
cat > "$_uv/bin/git" <<'EOF'
#!/bin/sh
[ "$1" = ls-remote ] || exit 1
for _u in "$@"; do :; done
sed -n "s|^${_u##*/} |x refs/tags/|p" "$UV_TAGS"
EOF
printf '#!/bin/sh\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && echo made-up > "$2"; shift; done\n' > "$_uv/bin/curl"
chmod +x "$_uv/bin/git" "$_uv/bin/curl"
# revision_after TAG...: 1.0.0 of everything and revision 7, and these new tags.
revision_after() {
    { printf 'UNBOUND_VERSION=1.0.0\nOPENSSL_SERIES=3.5\nOPENSSL_VERSION=3.5.0\nEXPAT_VERSION=1.0.0\n'
      printf 'LIBEVENT_VERSION=1.0.0-stable\nCURL_VERSION=1.0.0\nMODULE_REVISION=7\n'
      for _n in UNBOUND OPENSSL EXPAT LIBEVENT CURL; do echo "${_n}_SHA256=x"; done; } > "$_uv/versions.env"
    printf '%s\n' 'unbound release-1.0.0' 'openssl openssl-3.5.0' 'libexpat R_1_0_0' \
        'libevent release-1.0.0-stable' 'curl curl-1_0_0' "$@" > "$_uv/tags"
    GITHUB_OUTPUT="" UV_TAGS="$_uv/tags" PATH="$_uv/bin:$PATH" bash "$_uv/scripts/update-versions.sh" >/dev/null 2>&1 || echo failed
    sed -n 's/^MODULE_REVISION=//p' "$_uv/versions.env"
}
if command -v bash >/dev/null 2>&1; then
    assert_eq "revision: nothing new" 7 "$(revision_after)"
    assert_eq "revision: a new Unbound" 1 "$(revision_after 'unbound release-1.0.1')"
    for _t in 'openssl openssl-3.5.1' 'libexpat R_1_0_1' 'libevent release-1.0.1-stable' 'curl curl-1_0_1'; do
        assert_eq "revision: only a new ${_t%% *}" 8 "$(revision_after "$_t")"
    done
    assert_eq "revision: two libraries at once" 8 "$(revision_after 'libexpat R_1_0_1' 'curl curl-1_0_1')"
    assert_eq "revision: a new Unbound and curl on one day" 1 "$(revision_after 'unbound release-1.0.1' 'curl curl-1_0_1')"
fi
[ -f "$REPO_DIR/keys/libevent.asc" ] && pass || fail "libevent's release key is pinned"

# Releases attest both published files; each is verified before publishing.
for wf in release.yml check-updates.yml; do
    f="$REPO_DIR/.github/workflows/$wf"
    grep -q 'for f in dist/\*.zip dist/update.json; do' "$f" && grep -q 'gh attestation verify "\$f"' "$f" && pass \
        || fail "$wf verifies the attestation of the zip and of update.json"
done

# That step itself, as the workflows have it, with a "gh" of ours: GitHub may
# not serve an attestation yet that was made a moment ago.
if command -v bash >/dev/null 2>&1; then
    export V="$TMP/verify"; mkdir -p "$V/bin" "$V/dist"; : > "$V/dist/a.zip"; : > "$V/dist/update.json"
    # gh: fails as often as "lag" says, for each file, or always for "bad".
    cat > "$V/bin/gh" <<'X'
#!/bin/sh
echo "$*" >> "$V/calls"
[ "$3" != "$(cat "$V/bad" 2>/dev/null)" ] || exit 1
[ "$(grep -c "verify $3 " "$V/calls")" -gt "$(cat "$V/lag")" ]
X
    printf '#!/bin/sh\necho "$1" >> "$V/slept"\n' > "$V/bin/sleep"
    chmod 0755 "$V/bin/gh" "$V/bin/sleep"
    # verify LAG [BAD]: the step's exit status.
    verify() {
        rm -f "$V/calls" "$V/slept" "$V/bad"; echo "$1" > "$V/lag"; [ -z "${2:-}" ] || echo "$2" > "$V/bad"
        (cd "$V" && PATH="$V/bin:$PATH" bash -e step.sh >/dev/null 2>&1); echo $?
    }
    for wf in release.yml check-updates.yml; do
        awk '/- name: Verify the attestations/ { s = 1; next } s && /- name:/ { exit }
             s == 2 { sub(/^          /, ""); print } s == 1 && /run: \|/ { s = 2 }' "$REPO_DIR/.github/workflows/$wf" \
            | sed 's/\${{ github.repository }}/o\/r/g' > "$V/step.sh"
        assert_eq "$wf: verified at once" 0 "$(verify 0)"
        assert_eq "$wf: each file once, by this workflow" "attestation verify dist/a.zip --repo o/r --signer-workflow o/r/.github/workflows/$wf
attestation verify dist/update.json --repo o/r --signer-workflow o/r/.github/workflows/$wf" "$(cat "$V/calls")"
        assert_fails "$wf: no waiting then" test -e "$V/slept"
        assert_eq "$wf: GitHub is late: asked again" 0 "$(verify 3)"
        assert_eq "$wf: a zip that does not verify" 1 "$(verify 0 dist/a.zip)"
        [ "$(cat "$V/slept" 2>/dev/null | awk '{ n += $1 } END { print n + 0 }')" -ge 60 ] && pass || fail "$wf: not given up within a minute"
        assert_eq "$wf: an update.json that does not verify" 1 "$(verify 0 dist/update.json)"
    done
fi

# CI reuses binaries built before from the same inputs (build.yml); the key
# is scripts/build-inputs.sh's hash. The module's revision is not one.
K="$REPO_DIR/scripts/build-inputs.sh"
B="$TMP/inputs"; mkdir -p "$B"
cp -R "$REPO_DIR/versions.env" "$REPO_DIR/scripts" "$REPO_DIR/src" "$REPO_DIR/keys" "$B/"
k0="$(bash "$K" "$B" 2>&1)"
assert_eq "build inputs: one sha256" 1 "$(printf '%s\n' "$k0" | grep -Ec '^[0-9a-f]{64}$')"
sed -i 's/^MODULE_REVISION=.*/MODULE_REVISION=99/' "$B/versions.env"
assert_eq "build inputs: the module's revision is not one" "$k0" "$(bash "$K" "$B" 2>&1)"
# changed FILE SED: the key differs once FILE (in the copy) is changed.
changed() {
    cp "$B/$1" "$TMP/keep"; sed -i "$2" "$B/$1"
    [ "$(bash "$K" "$B" 2>&1)" != "$k0" ] && pass || fail "build inputs: $1 is one"
    cp "$TMP/keep" "$B/$1"
}
changed versions.env 's/^CURL_VERSION=.*/CURL_VERSION=9.0.0/'
changed scripts/build.sh '$a # changed'
changed scripts/lib.sh '$a # changed'
changed src/dropexec.c '$a /* changed */'
changed src/approute.c '$a /* changed */'
changed keys/unbound.asc '$a changed'
assert_eq "build inputs: back as it was" "$k0" "$(bash "$K" "$B" 2>&1)"
# Releases build every binary from source, never from that cache.
grep -q 'if: \${{ !inputs.fresh }}' "$REPO_DIR/.github/workflows/build.yml" && pass \
    || fail "build.yml restores binaries only when not asked to build afresh"
for wf in release.yml check-updates.yml; do
    grep -q '^      fresh: true$' "$REPO_DIR/.github/workflows/$wf" && pass || fail "$wf builds afresh"
done

done_testing
