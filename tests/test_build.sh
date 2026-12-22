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
[ -f "$REPO_DIR/keys/libevent.asc" ] && pass || fail "libevent's release key is pinned"

# Releases attest both published files; each is verified before publishing.
for wf in release.yml check-updates.yml; do
    f="$REPO_DIR/.github/workflows/$wf"
    grep -q 'for f in dist/\*.zip dist/update.json; do' "$f" && grep -q 'gh attestation verify "\$f"' "$f" && pass \
        || fail "$wf verifies the attestation of the zip and of update.json"
done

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
