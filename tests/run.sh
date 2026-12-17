#!/bin/sh
# Run tests/test_*.sh: every one, the ones named, or with --except all but the
# ones named (CI runs them in two parts). Prefers busybox ash in standalone
# mode, which is how the root managers run module scripts on the phone.
cd "$(dirname "$0")" || exit 1
except=0
[ "${1:-}" = --except ] && { except=1; shift; }
for n in "$@"; do
    [ -f "$n" ] || { echo "no test $n" >&2; exit 1; }
done
if command -v busybox >/dev/null 2>&1; then
    SHELL_CMD="busybox sh"
    export ASH_STANDALONE=1
else
    SHELL_CMD="sh"
    echo "busybox not found; running tests with sh" >&2
fi

status=0
for t in test_*.sh; do
    named=0
    for n in "$@"; do [ "$t" = "$n" ] && named=1; done
    [ $# -eq 0 ] || [ "$named" != "$except" ] || continue
    if ! TESTS_DIR="$PWD" $SHELL_CMD "./$t"; then
        status=1
    fi
done
exit $status
