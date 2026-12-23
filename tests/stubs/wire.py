"""wire.py watch IF SECONDS: print each DNS question that leaves by IPv6 on
the wire at IF (to port 53, 5335 or 5336), one line each.
wire.py ask IF MAC SERVER PORT FROM: put a question for ok.example.com on the
wire at IF, as another device on that Wi-Fi would; print the answer's address,
or "no answer". MAC: the phone's."""
import socket
import struct
import sys
import time

what, dev = sys.argv[1], sys.argv[2]
s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3))
s.bind((dev, 0))
s.settimeout(0.2)


def frames(seconds):
    """The IPv6 packets with UDP or TCP seen in that time."""
    end = time.time() + seconds
    while time.time() < end:
        try:
            f = s.recv(3000)
        except OSError:
            continue
        if f[12:14] == b"\x86\xdd" and f[20] in (6, 17):
            yield f[14:]


if what == "watch":
    print("watching", flush=True)
    for p in frames(float(sys.argv[3])):
        port = struct.unpack(">H", p[42:44])[0]
        if port in (53, 5335, 5336):
            print(socket.inet_ntop(socket.AF_INET6, p[24:40]), port, flush=True)
else:
    mac, server, port, sender = sys.argv[3:7]
    q = struct.pack(">HHHHHH", 0x4242, 0x100, 1, 0, 0, 0)
    q += b"\2ok\7example\3com\0" + struct.pack(">HH", 1, 1)
    a = socket.inet_pton(socket.AF_INET6, sender) + socket.inet_pton(socket.AF_INET6, server)
    udp = struct.pack(">HHH", 40000, int(port), 8 + len(q))
    whole = a + struct.pack(">II", 8 + len(q), 17) + udp + b"\0\0" + q
    n = sum(struct.unpack(">%dH" % ((len(whole) + 1) // 2), whole + b"\0" * (len(whole) % 2)))
    n = (n >> 16) + (n & 0xffff)
    n = ~(n + (n >> 16)) & 0xffff or 0xffff
    s.send(bytes.fromhex(mac.replace(":", "")) + s.getsockname()[4] + b"\x86\xdd"
           + struct.pack(">IHBB", 6 << 28, 8 + len(q), 17, 64) + a + udp + struct.pack(">H", n) + q)
    got = "no answer"
    for p in frames(1.5):
        if p[6] == 17 and p[48:50] == b"\x42\x42" and p[50] & 0x80:
            got = socket.inet_ntoa(p[-4:])
    print(got)
