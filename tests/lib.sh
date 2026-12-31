# Minimal test helpers. Sourced by tests/test_*.sh.
# shellcheck shell=sh

TESTS_DIR="${TESTS_DIR:-$(cd "$(dirname "$0")" && pwd)}"
REPO_DIR="$(cd "$TESTS_DIR/.." && pwd)"
LIB_DIR="$REPO_DIR/module/lib"
FAILS=0
PASSES=0

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass() { PASSES=$((PASSES + 1)); }
# fail MESSAGE: counted and printed. For the first five, a test file's own
# fail_context (if it has one) prints what led to it, as CI keeps nothing
# else of the run.
fail() {
    FAILS=$((FAILS + 1)); printf 'FAIL: %s\n' "$*" >&2
    if [ "$FAILS" -le 5 ] && command -v fail_context >/dev/null 2>&1; then fail_context >&2; fi
    return 0
}

# assert_eq NAME EXPECTED ACTUAL
assert_eq() {
    if [ "$2" = "$3" ]; then pass; else
        fail "$1"
        printf -- '--- expected\n%s\n--- actual\n%s\n' "$2" "$3" >&2
    fi
}

# assert_contains NAME NEEDLE HAYSTACK
assert_contains() {
    case "$3" in *"$2"*) pass ;; *) fail "$1: missing '$2' in: $3" ;; esac
}

assert_not_contains() {
    case "$3" in *"$2"*) fail "$1: unexpected '$2' in: $3" ;; *) pass ;; esac
}

# for_host_unbound CONF: the build host's Unbound may be older than the module's
# (Ubuntu 24.04 has 1.19.2): CONF, a copy of unbound.conf, without what it does
# not know.
for_host_unbound() {
    printf 'server:\n    max-global-quota: 1000\n' > "$TMP/known.conf"
    if "$(command -v unbound-checkconf || echo /usr/sbin/unbound-checkconf)" "$TMP/known.conf" 2>&1 | grep -q "unknown keyword"; then
        sed -i '/^ *max-global-quota:/d' "$1"
    fi
}

# assert_ok NAME CMD...  /  assert_fails NAME CMD...
assert_ok() { _name="$1"; shift; if "$@" >/dev/null 2>&1; then pass; else fail "$_name (exit $?)"; fi; }
assert_fails() { _name="$1"; shift; if "$@" >/dev/null 2>&1; then fail "$_name (expected failure)"; else pass; fi; }

assert_json() {
    if printf '%s' "$2" | python3 -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null; then pass
    else fail "$1: invalid JSON: $2"; fi
}

done_testing() {
    printf '%s: %d passed, %d failed\n' "$(basename "$0")" "$PASSES" "$FAILS"
    [ "$FAILS" -eq 0 ]
}
