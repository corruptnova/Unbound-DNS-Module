#!/bin/sh
# Run tests/test_*.sh: every one, the ones named, or with --except all but the
# ones named (CI runs them in two parts). -j N runs up to N files at once,
# each one's output printed whole when it ends (timing checks get less CPU
# each: CI runs one at a time). Prefers busybox ash in standalone mode,
# which is how the root managers run module scripts on the phone.
cd "$(dirname "$0")" || exit 1
except=0; jobs=1
while [ $# -gt 0 ]; do
    case "$1" in
        --except) except=1; shift ;;
        -j) jobs="${2:-}"; shift 2 || exit 1 ;;
        -j*) jobs="${1#-j}"; shift ;;
        *) break ;;
    esac
done
case "$jobs" in ''|*[!0-9]*|0) echo "-j needs a number of files (1 or more)" >&2; exit 1 ;; esac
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

picked=""
for t in test_*.sh; do
    named=0
    for n in "$@"; do [ "$t" = "$n" ] && named=1; done
    [ $# -eq 0 ] || [ "$named" != "$except" ] || continue
    picked="$picked $t"
done

status=0
if [ "$jobs" = 1 ]; then
    for t in $picked; do
        if ! TESTS_DIR="$PWD" $SHELL_CMD "./$t"; then
            status=1
        fi
    done
    exit $status
fi

out="$(mktemp -d)" || exit 1
trap 'rm -rf "$out"' EXIT
# show_done: the output of each file that has ended and is not shown yet.
# Its own loop variable: the launching loop's $t must stay as it is.
show_done() {
    for _ended in $picked; do
        [ -f "$out/$_ended.rc" ] && [ ! -f "$out/$_ended.shown" ] || continue
        cat "$out/$_ended.log"; : > "$out/$_ended.shown"
        [ "$(cat "$out/$_ended.rc")" = 0 ] || status=1
    done
}
# ended: how many files have ended.
ended() { _count=0; for _rc in "$out"/*.rc; do [ -e "$_rc" ] && _count=$((_count + 1)); done; echo "$_count"; }
started=0
for t in $picked; do
    while [ $((started - $(ended))) -ge "$jobs" ]; do
        sleep 1; show_done
    done
    ( TESTS_DIR="$PWD" $SHELL_CMD "./$t" > "$out/$t.log" 2>&1; echo $? > "$out/$t.rc" ) &
    started=$((started + 1))
done
wait
show_done
exit $status
