"""dns_ask.py UID SERVER NAME [tcp] [own] [unconnected] [mark=N] [from=IP]:
ask SERVER, port 53, for NAME's address, as the app with that uid. As on
Android 11 and later, root opens the socket and then hands it to the app
(netd's fchown): the kernel's record of who opened it still says root. own: the app opened it
itself. mark: the mark netd gives it, which chooses the network. from: the
address it is bound to. SERVER may be a link-local one (fe80::1%wlan0).
Prints the address, or the answer's code, or ERR."""
import os
import socket
import struct
import sys

uid, server, name, how = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4:]
tcp = "tcp" in how
opt = dict(h.split("=", 1) for h in how if "=" in h)
if "own" in how:
    os.setresuid(uid, uid, 0)
s = socket.socket(socket.AF_INET6 if ":" in server else socket.AF_INET,
                  socket.SOCK_STREAM if tcp else socket.SOCK_DGRAM)
if "own" in how:
    os.seteuid(0)
else:
    os.fchown(s.fileno(), uid, -1)
if "mark" in opt:
    s.setsockopt(socket.SOL_SOCKET, 36, int(opt["mark"], 0))    # SO_MARK
# The tuple says which interface: Python does not take it from the address.
to = (server.split("%")[0], 53)
if "%" in server:
    to += (0, socket.if_nametoindex(server.split("%")[1]))
if "from" in opt:
    s.bind((opt["from"], 0))
if "own" in how:
    os.setresuid(uid, uid, uid)
s.settimeout(4)
q = struct.pack(">HHHHHH", 0x1234, 0x100, 1, 0, 0, 0)
q += b"".join(bytes([len(x)]) + x.encode() for x in name.split(".")) + b"\0" + struct.pack(">HH", 1, 1)
try:
    if "unconnected" in how:
        s.sendto(q, to)
        r = s.recvfrom(4096)[0]
    else:
        s.connect(to)
        s.sendall((struct.pack(">H", len(q)) if tcp else b"") + q)
        r = s.recv(2) if tcp else s.recv(4096)
        if tcp:
            s2 = b""
            while len(s2) < struct.unpack(">H", r)[0]:
                s2 += s.recv(4096)
            r = s2
    code = r[3] & 15
    answers = struct.unpack(">H", r[6:8])[0]
    print(socket.inet_ntoa(r[-4:]) if code == 0 and answers else
          {0: "NODATA", 2: "SERVFAIL", 3: "NXDOMAIN", 5: "REFUSED"}.get(code, code))
except OSError as e:
    print("ERR", e)
