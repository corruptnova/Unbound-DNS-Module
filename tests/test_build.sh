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

done_testing
