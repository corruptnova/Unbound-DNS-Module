#!/bin/sh
# The privilege-drop helper itself (src/dropexec.c), built for the host.
# Needs a C compiler and root; skipped otherwise.
. "${TESTS_DIR:-$(dirname "$0")}/lib.sh"

CC="${CC:-$(command -v cc || command -v gcc || command -v clang)}"
[ -n "$CC" ] || { echo "test_dropexec.sh: skipped (no C compiler)"; exit 0; }
[ "$(id -u)" = 0 ] || { echo "test_dropexec.sh: skipped (needs root)"; exit 0; }

DROPEXEC="$TMP/dropexec"
assert_ok "builds without warnings" "$CC" -O2 -Wall -Wextra -Werror -o "$DROPEXEC" "$REPO_DIR/src/dropexec.c"

# A root-only folder, like /data/adb on the phone.
PRIVATE="$TMP/private"; mkdir -p "$PRIVATE/bin" "$PRIVATE/var"; chmod 0700 "$PRIVATE"
# The test program is a copy of the shell: multi-call binaries such as
# uutils' id pick their tool from the name they were run under, which is
# /dev/fd/N here (curl, the real user, does not care).
cp "$(command -v dash || command -v sh)" "$PRIVATE/bin/sh"
ids() { "$DROPEXEC" run 9999 9999 "$1" "$PRIVATE/bin/sh" -c "id $2"; }
echo ca-data > "$PRIVATE/ca.pem"; chmod 0644 "$PRIVATE/ca.pem"

assert_eq "runs as the given user" "9999" "$(ids 3003 -u)"
assert_eq "with only the given groups" "3003 9999" "$(ids 3003 -G | tr ' ' '\n' | sort -n | tr '\n' ' ' | sed 's/ $//')"
assert_eq "no supplementary groups with -" "9999" "$(ids - -G)"
status="$("$DROPEXEC" run 9999 9999 - /bin/sh -c 'grep -E "^(CapEff|CapPrm|NoNewPrivs):" /proc/self/status' | tr -s ' \t' ' ')"
assert_contains "no capabilities left" "CapEff: 0000000000000000" "$status"
assert_contains "no permitted capabilities" "CapPrm: 0000000000000000" "$status"
assert_contains "cannot gain privileges" "NoNewPrivs: 1" "$status"
assert_eq "file handed over on fd 3" "ca-data" "$("$DROPEXEC" run 9999 9999 - /bin/sh -c 'cat /proc/self/fd/3' 3< "$PRIVATE/ca.pem")"
# Fixed limits (soft = hard) for the program, whatever root had.
lim="$("$DROPEXEC" run 9999 9999 - /bin/sh -c 'cat /proc/self/limits' | awk '
    /^Max cpu time/ { print "Max cpu time: " $4 " " $5 }
    /^Max file size/ { print "Max file size: " $4 " " $5 }
    /^Max data size/ { print "Max data size: " $4 " " $5 }
    /^Max core file size/ { print "Max core file size: " $5 " " $6 }
    /^Max open files/ { print "Max open files: " $4 " " $5 }')"
assert_eq "run: fixed limits" "Max cpu time: 120 125
Max file size: 134217728 134217728
Max data size: 268435456 268435456
Max core file size: 0 0
Max open files: 128 128" "$lim"
assert_fails "run: cannot raise the CPU limit" "$DROPEXEC" run 9999 9999 - /bin/sh -c 'ulimit -t 126'
assert_fails "run: cannot raise the open files limit" "$DROPEXEC" run 9999 9999 - /bin/sh -c 'ulimit -n 129'
# A limit it cannot set (no CAP_SYS_RESOURCE, and a CPU limit below its own)
# stops it before the program, and it says which.
if command -v setpriv >/dev/null 2>&1; then
    said="$(setpriv --inh-caps=-sys_resource --bounding-set=-sys_resource -- \
        /bin/sh -c 'ulimit -t 100; exec "$1" run 9999 9999 - /bin/sh -c "echo ran"' sh "$DROPEXEC" 2>&1)"
    assert_eq "run: a limit it cannot set: says which, the program not run" \
        "dropexec: setrlimit RLIMIT_CPU: Operation not permitted" "$said"
else
    echo "test_dropexec.sh: a limit it cannot set: not checked (no setpriv)"
fi
"$DROPEXEC" run 9999 9999 - /bin/sh -c 'ulimit -S -t 1; ulimit -H -t 2; while :; do :; done' 2>/dev/null
assert_eq "run: CPU limit ends the program with 152" 152 "$?"
# Soft = hard would be killed by SIGKILL (137) before SIGXCPU: why the shipped
# hard limit is above the soft one.
"$DROPEXEC" run 9999 9999 - /bin/sh -c 'ulimit -t 1; while :; do :; done' 2>/dev/null
assert_eq "run: equal CPU limits end the program with 137" 137 "$?"
"$DROPEXEC" run 9999 9999 - /bin/sh -c 'ulimit -S -f 1; head -c 4096 /dev/zero' > "$TMP/big" 2>/dev/null
assert_eq "run: file size limit ends the program with 153" 153 "$?"
# Nothing else root has open reaches the user: not its other descriptors,
# nor the program's own (fd 3 here, with nothing handed over).
open_fd() { echo "[ -e /proc/self/fd/$1 ] && echo open || echo closed"; }
assert_eq "other descriptors closed" closed "$("$DROPEXEC" run 9999 9999 - /bin/sh -c "$(open_fd 5)" 5< "$PRIVATE/ca.pem")"
assert_eq "the program's descriptor closed" closed "$("$DROPEXEC" run 9999 9999 - /bin/sh -c "$(open_fd 3)" 3<&-)"
# A script still runs: its interpreter reads it through the descriptor.
printf '#!/bin/sh\necho script ran\n' > "$PRIVATE/bin/script"; chmod 0755 "$PRIVATE/bin/script"
assert_eq "a script runs" "script ran" "$("$DROPEXEC" run 9999 9999 - "$PRIVATE/bin/script" 3<&-)"
assert_fails "root-only folder stays closed" "$DROPEXEC" run 9999 9999 - /bin/cat "$PRIVATE/ca.pem"
assert_fails "refuses uid 0" "$DROPEXEC" run 0 9999 - /bin/true
assert_fails "refuses gid 0" "$DROPEXEC" run 9999 0 - /bin/true
assert_fails "refuses group 0" "$DROPEXEC" run 9999 9999 3003,0 /bin/true
assert_fails "refuses a bad number" "$DROPEXEC" run 99x 9999 - /bin/true
assert_fails "refuses a relative path" "$DROPEXEC" run 9999 9999 - true
assert_fails "missing program" "$DROPEXEC" run 9999 9999 - "$PRIVATE/bin/nothing"

# read: a folder owned by the user, like var/ for Unbound.
chown 3003:3003 "$PRIVATE/var"; chmod 0750 "$PRIVATE/var"
printf 'key\n' > "$PRIVATE/var/root.key"; chown 3003:3003 "$PRIVATE/var/root.key"
rd() { "$DROPEXEC" read 3003 3003 "$PRIVATE/var" "$1" "${2:-65536}"; }
assert_eq "reads a plain file" "key" "$(rd root.key)"
echo secret > "$PRIVATE/secret"; chmod 0600 "$PRIVATE/secret"
ln -s "$PRIVATE/secret" "$PRIVATE/var/link"
assert_fails "refuses a symbolic link" rd link
mkfifo "$PRIVATE/var/pipe"
timeout 5 "$DROPEXEC" read 3003 3003 "$PRIVATE/var" pipe 65536 >/dev/null 2>&1; exit_status=$?
[ "$exit_status" = 125 ] && pass || fail "refuses a pipe without blocking (exit $exit_status)"
mkdir "$PRIVATE/var/dir"
assert_fails "refuses a folder" rd dir
head -c 2000 /dev/zero > "$PRIVATE/var/big"; chown 3003:3003 "$PRIVATE/var/big"
assert_fails "refuses a file over the limit" rd big 1000
assert_ok "accepts a file at the limit" rd big 2000
printf 'x\n' > "$PRIVATE/var/rootonly"; chmod 0600 "$PRIVATE/var/rootonly"
assert_fails "reads with the user's rights" rd rootonly
assert_fails "refuses a path" rd ../secret
assert_fails "refuses .." rd ..

# clear: a folder owned by the user (run/anchor for downloads, var/ for
# Unbound), emptied with the user's rights and without following links.
VICTIM="$TMP/victim"; mkdir -p "$VICTIM/inner"; echo keep > "$VICTIM/file"; echo keep > "$VICTIM/inner/file"
WORK="$PRIVATE/work"
fill() {
    rm -rf "$WORK"; mkdir -p "$WORK/a/b/c" "$WORK/locked/deep"
    echo x > "$WORK/f"; echo x > "$WORK/a/b/c/f"; echo x > "$WORK/locked/deep/f"
    ln -s "$VICTIM" "$WORK/link"; ln -s "$VICTIM" "$WORK/a/link"; ln -s "$VICTIM/file" "$WORK/a/b/filelink"
    : > "$WORK/rootfile"                       # root's, like anchor.conf
    chown -R 9999:9999 "$WORK"; chown 0:0 "$WORK/rootfile"
    chmod 000 "$WORK/locked"                   # the user may make its own folders unreadable
}
victim_ok() { [ "$(cat "$VICTIM/file" "$VICTIM/inner/file" 2>/dev/null)" = "keep
keep" ]; }
fill
assert_ok "empties a folder" "$DROPEXEC" clear 9999 9999 "$WORK"
assert_eq "nothing left" "" "$(ls -A "$WORK")"
victim_ok && pass || fail "links inside were followed"
assert_ok "the empty folder is root's to remove" rmdir "$WORK"
fill; ln -s "$WORK" "$PRIVATE/worklink"
assert_fails "refuses a link as the folder" "$DROPEXEC" clear 9999 9999 "$PRIVATE/worklink"
[ -f "$WORK/f" ] && pass || fail "a link given as the folder was followed"
# The user's rights: what the user may not remove stays (a root folder in it).
mkdir "$WORK/rootdir"; echo x > "$WORK/rootdir/f"; chmod 0755 "$WORK/rootdir"
assert_fails "reports what it could not remove" "$DROPEXEC" clear 9999 9999 "$WORK"
[ -f "$WORK/rootdir/f" ] && pass || fail "removed a file with root's rights"
assert_fails "bad use" "$DROPEXEC" clear 9999 9999
assert_fails "refuses uid 0" "$DROPEXEC" clear 0 9999 "$WORK"
# What the user may do to its own folders cannot make it fail: a process of
# that user may leave them unreadable, read-only or nested very deep.
empty_ok() { assert_ok "$1" "$DROPEXEC" clear 9999 9999 "$WORK" && assert_eq "$1: nothing left" "" "$(ls -A "$WORK")"; }
rm -rf "$WORK"; mkdir -p "$WORK/sub"; echo x > "$WORK/f"; echo x > "$WORK/sub/f"
chown -R 9999:9999 "$WORK"; chmod 000 "$WORK"
empty_ok "empties a folder its owner made unreadable"
rm -rf "$WORK"; mkdir -p "$WORK/ro/inner"; echo x > "$WORK/ro/f"; echo x > "$WORK/ro/inner/f"
chown -R 9999:9999 "$WORK"; chmod 0500 "$WORK/ro" "$WORK/ro/inner"
empty_ok "empties folders its owner made read-only"
deep="$(i=0; while [ $i -lt 300 ]; do printf 'd/'; i=$((i + 1)); done)"
rm -rf "$WORK"; mkdir -p "$WORK/$deep"; echo x > "$WORK/${deep}f"; ln -s "$VICTIM" "$WORK/${deep}link"
chown -R 9999:9999 "$WORK"
empty_ok "empties folders nested 300 deep"
victim_ok && pass || fail "a link at the bottom of a deep folder was followed"
# Any depth with a few descriptors, not one per level.
rm -rf "$WORK"; mkdir -p "$WORK/$deep"; echo x > "$WORK/${deep}f"; chown -R 9999:9999 "$WORK"
assert_ok "nested 300 deep with 16 descriptors" sh -c 'ulimit -n 16 && exec "$0" clear 9999 9999 "$1"' "$DROPEXEC" "$WORK"
assert_eq "with 16 descriptors: nothing left" "" "$(ls -A "$WORK")"

# probe: a question to a DNS server on loopback, with the user's rights.
assert_fails "probe refuses uid 0" "$DROPEXEC" probe 0 9999 - 53 example.com 1
assert_fails "probe refuses port 0" "$DROPEXEC" probe 9999 9999 - 0 example.com 1
assert_fails "probe refuses 0 seconds" "$DROPEXEC" probe 9999 9999 - 53 example.com 0
assert_fails "probe refuses 61 seconds" "$DROPEXEC" probe 9999 9999 - 53 example.com 61
for n in '' 'bad name' 'a..com' '.com' "$(printf '%064d' 0).com" 'a.com/x' 'a.com..'; do
    "$DROPEXEC" probe 9999 9999 - 53 "$n" 1 >/dev/null 2>&1
    assert_eq "probe refuses the name '$n'" 126 "$?"
done
for a in example.com '' '127.0.0.1 ' '1.2.3.4:53'; do
    "$DROPEXEC" probe 9999 9999 - 53 example.com 1 "$a" >/dev/null 2>&1
    assert_eq "probe refuses the address '$a'" 126 "$?"
done
"$DROPEXEC" probe 9999 9999 - 53 example.com 1 127.0.0.1 127.0.0.2 127.0.0.3 127.0.0.4 127.0.0.5 >/dev/null 2>&1
assert_eq "probe refuses more than four addresses" 126 "$?"
assert_fails "prove refuses uid 0" "$DROPEXEC" prove 0 9999 - 53 example.com 1
assert_fails "prove refuses port 0" "$DROPEXEC" prove 9999 9999 - 0 example.com 1
assert_fails "prove refuses 0 seconds" "$DROPEXEC" prove 9999 9999 - 53 example.com 0
assert_fails "prove refuses 61 seconds" "$DROPEXEC" prove 9999 9999 - 53 example.com 61
for n in '' 'bad name' 'a..com' '.com' "$(printf '%064d' 0).com" 'a.com/x' 'a.com..'; do
    "$DROPEXEC" prove 9999 9999 - 53 "$n" 1 >/dev/null 2>&1
    assert_eq "prove refuses the name '$n'" 126 "$?"
done
PORT=53971
"$DROPEXEC" prove 9999 9999 3003 "$PORT" example.com 5 >/dev/null 2>&1
assert_eq "prove: nothing listening is no answer" 125 "$?"
"$DROPEXEC" probe 9999 9999 3003 "$PORT" example.com 5 >/dev/null 2>&1
assert_eq "probe: nothing listening is no answer" 125 "$?"
if command -v python3 >/dev/null 2>&1; then
    # A server that first sends what must be ignored (another id, another
    # question, a query), then answers 3 (NXDOMAIN) if the question came
    # from a socket of uid 9999, else 2. "silent" never answers. "repeat"
    # answers only when the same question comes again, as Unbound does after
    # a slow lookup: it drops the reply to a question that took it over
    # discard-timeout (1.9 s) and answers the next one from its cache.
    # "late" answers after half a second. On 127.0.0.1, or $RESPONDER_ADDRESS.
    cat > "$TMP/responder.py" <<'EOF'
import os, socket, sys, time
port, mode, ready = int(sys.argv[1]), sys.argv[2], sys.argv[3]
# The answer's code and AD bit (default NXDOMAIN, no AD); where to write the
# question's type, AD and RD bits as it arrived (default nowhere).
rc = int(sys.argv[4]) if len(sys.argv) > 4 else 3
ad = int(sys.argv[5]) if len(sys.argv) > 5 else 0
seen = sys.argv[6] if len(sys.argv) > 6 else ''
address = os.environ.get('RESPONDER_ADDRESS', '127.0.0.1')
v6 = ':' in address
s = socket.socket(socket.AF_INET6 if v6 else socket.AF_INET, socket.SOCK_DGRAM)
s.bind((address, port))
open(ready, 'w').close()
q, peer = s.recvfrom(512)
if mode == 'late':
    time.sleep(0.5)
if mode == 'silent':
    while True:
        s.recvfrom(512)
if mode == 'repeat':
    while True:
        again, peer = s.recvfrom(512)
        if again == q:
            break
uid = None
for line in open('/proc/net/udp6' if v6 else '/proc/net/udp').read().splitlines()[1:]:
    f = line.split()
    if int(f[1].split(':')[1], 16) == peer[1]:
        uid = int(f[7])
question = q[12:]
if seen:
    open(seen, 'w').write('%d %d %d\n' % (int.from_bytes(q[-4:-2], 'big'), (q[3] >> 5) & 1, q[2] & 1))
def reply(qid, rcode, question):
    return qid + bytes([0x81, 0x80 | (0x20 if ad else 0) | rcode]) + b'\0\1\0\0\0\0\0\0' + question
s.sendto(reply(bytes([q[0] ^ 0xff, q[1]]), 0, question), peer)
s.sendto(reply(q[:2], 0, question.replace(b'example', b'exbmple')), peer)
s.sendto(q, peer)
s.sendto(reply(q[:2], rc if uid == 9999 else 2, question.upper()), peer)
EOF
    responder() {
        rm -f "$TMP/ready"
        python3 "$TMP/responder.py" "$PORT" "$1" "$TMP/ready" "${2:-3}" "${3:-0}" "${4:-}" &
        responder_pid=$!; _i=0
        while [ ! -f "$TMP/ready" ] && [ $_i -lt 50 ]; do sleep 0.1; _i=$((_i + 1)); done
    }
    rm -f "$TMP/seen"
    responder answer 3 0 "$TMP/seen"
    assert_eq "probe: the answer's code, as the user, ignoring replies that do not match" \
        3 "$("$DROPEXEC" probe 9999 9999 3003 "$PORT" Www.Example.com 5 2>&1)"
    wait "$responder_pid"
    # probe and prove share the code that asks: probe's question stays as it was.
    assert_eq "probe: asks type A (1) with AD clear and RD set" "1 0 1" "$(cat "$TMP/seen")"
    responder repeat
    _t0="$(date +%s)"
    assert_eq "probe: asks again until answered (Unbound drops a slow lookup's reply)" \
        3 "$("$DROPEXEC" probe 9999 9999 3003 "$PORT" www.example.com 5 2>&1)"
    [ $(( $(date +%s) - _t0 )) -le 3 ] && pass || fail "probe asked again only after $(( $(date +%s) - _t0 )) s"
    kill "$responder_pid" 2>/dev/null; wait "$responder_pid" 2>/dev/null
    responder silent
    _t0="$(date +%s)"
    "$DROPEXEC" probe 9999 9999 3003 "$PORT" www.example.com 2 >/dev/null 2>&1
    assert_eq "probe: no answer within the time" 125 "$?"
    [ $(( $(date +%s) - _t0 )) -le 4 ] && pass || fail "probe waited longer than asked"
    kill "$responder_pid" 2>/dev/null; wait "$responder_pid" 2>/dev/null
    # probe with addresses: these servers are asked, all at once, not 127.0.0.1.
    # at ADDRESS MODE [CODE]: a responder there, one more to end with "gone".
    others=""
    at() {
        RESPONDER_ADDRESS="$1" responder "$2" "${3:-3}"
        others="$others $responder_pid"
    }
    gone() { kill $others 2>/dev/null; wait $others 2>/dev/null; others=""; }
    ask() { "$DROPEXEC" probe 9999 9999 3003 "$PORT" www.example.com "$@" 2>/dev/null || echo "none $?"; }
    at 127.0.0.1 answer 5; at 127.0.0.2 answer 3
    assert_eq "probe: asks the server given, as the user" 3 "$(ask 5 127.0.0.2)"
    gone
    at 127.0.0.2 silent; at 127.0.0.3 answer 0
    _t0="$(date +%s)"
    assert_eq "probe: one server silent, the other answers" 0 "$(ask 5 127.0.0.2 127.0.0.3)"
    [ $(( $(date +%s) - _t0 )) -le 2 ] && pass || fail "probe: waited for the silent server"
    gone
    at 127.0.0.3 late 3
    assert_eq "probe: nothing listens at one server, the other answers" 3 "$(ask 5 127.0.0.2 127.0.0.3)"
    gone
    # Refused (5) or failed (2) by one server: another may know better.
    at 127.0.0.2 answer 5; at 127.0.0.3 late 3
    assert_eq "probe: refused by one server, answered by the other" 3 "$(ask 5 127.0.0.2 127.0.0.3)"
    gone
    at 127.0.0.2 answer 5; at 127.0.0.3 silent
    assert_eq "probe: refused by one server, the other silent" 5 "$(ask 2 127.0.0.2 127.0.0.3)"
    gone
    at 127.0.0.2 answer 2
    _t0="$(date +%s)"
    assert_eq "probe: its only server fails: said at once" 2 "$(ask 5 127.0.0.2)"
    [ $(( $(date +%s) - _t0 )) -le 2 ] && pass || fail "probe: waited although every server had answered"
    gone
    assert_eq "probe: nothing listens at any of them" "none 125" "$(ask 5 127.0.0.2 127.0.0.3)"
    if [ -e /proc/net/udp6 ] && grep -q '^0\{31\}1 ' /proc/net/if_inet6 2>/dev/null; then
        at ::1 answer 3
        assert_eq "probe: a server with an IPv6 address" 3 "$(ask 5 ::1)"
        gone
    else
        echo "note: no IPv6 here; probe is not checked with an IPv6 address"
    fi
    # prove: SOA with the AD bit set; prints "RCODE AD".
    rm -f "$TMP/seen"
    responder answer 3 1 "$TMP/seen"
    assert_eq "prove: NXDOMAIN with AD is '3 1', as the user, ignoring replies that do not match" \
        "3 1" "$("$DROPEXEC" prove 9999 9999 3003 "$PORT" Www.Example.com 5 2>&1)"
    wait "$responder_pid"
    assert_eq "prove: asks type SOA (6) with AD set and RD set" "6 1 1" "$(cat "$TMP/seen")"
    responder answer 3 0
    assert_eq "prove: NXDOMAIN without AD is '3 0'" "3 0" "$("$DROPEXEC" prove 9999 9999 3003 "$PORT" www.example.com 5 2>&1)"
    wait "$responder_pid"
    responder answer 0 1
    assert_eq "prove: NOERROR with AD is '0 1'" "0 1" "$("$DROPEXEC" prove 9999 9999 3003 "$PORT" www.example.com 5 2>&1)"
    wait "$responder_pid"
    responder repeat 3 1
    assert_eq "prove: asks again until answered" "3 1" "$("$DROPEXEC" prove 9999 9999 3003 "$PORT" www.example.com 5 2>&1)"
    kill "$responder_pid" 2>/dev/null; wait "$responder_pid" 2>/dev/null
    responder silent
    "$DROPEXEC" prove 9999 9999 3003 "$PORT" www.example.com 2 >/dev/null 2>&1
    assert_eq "prove: no answer within the time" 125 "$?"
    kill "$responder_pid" 2>/dev/null; wait "$responder_pid" 2>/dev/null
else
    echo "note: no python3; probe answers are checked against Unbound in test_unbound_live.sh"
fi

# --- local: is this server on a local network? -------------------------------------
near() { "$DROPEXEC" local 9999 9999 3003 "$1" 2>/dev/null; echo "$?"; }
for a in 10.0.0.1 10.255.255.254 172.16.0.1 172.31.255.254 192.168.0.10 169.254.7.7 100.64.0.1 100.127.255.254; do
    assert_eq "local: $a" "$a
0" "$(near "$a")"
done
for a in 9.255.255.255 11.0.0.1 172.15.255.255 172.32.0.1 192.167.255.255 192.169.0.1 100.63.255.255 100.128.0.1 \
        169.253.0.1 8.8.8.8 127.0.0.1 0.0.0.0 224.0.0.1 255.255.255.255; do
    assert_eq "local: $a is not" 1 "$(near "$a")"
done
for a in fd00::5 fc12:3456::1; do assert_eq "local: $a" "$a
0" "$(near "$a")"; done
for a in fe00::1 2001:db8::1 ::1 :: ff02::1 fe80::1 ::ffff:192.168.0.1; do
    assert_eq "local: $a is not" 1 "$(near "$a")"
done
assert_eq "local: a name that has no address" 125 "$(near nothing-here.invalid)"
assert_eq "local: an empty name" 126 "$(near "")"
assert_eq "local: no name" 126 "$("$DROPEXEC" local 9999 9999 3003 2>/dev/null; echo $?)"
# Names, as the system finds them, with that user's rights: a hosts file of ours.
if command -v unshare >/dev/null 2>&1 && unshare -m true 2>/dev/null; then
    printf '%s\n' '127.0.0.1 localhost' '192.168.7.7 nas.test' '203.0.113.9 far.test' \
        '203.0.113.9 both.test' '192.168.7.8 both.test' 'fd00::8 six.test' > "$TMP/hosts"
    chmod 0644 "$TMP/hosts"
    named() { unshare -m sh -c 'mount --bind "$1" /etc/hosts && "$2" local 9999 9999 3003 "$3"' sh "$TMP/hosts" "$DROPEXEC" "$1" 2>/dev/null; echo "$?"; }
    assert_eq "local: a name at home" "192.168.7.7
0" "$(named nas.test)"
    assert_eq "local: a name at home, IPv6" "fd00::8
0" "$(named six.test)"
    assert_eq "local: a name on the internet" 1 "$(named far.test)"
    assert_eq "local: a name with both: the one at home" "192.168.7.8
0" "$(named both.test)"
fi

done_testing
