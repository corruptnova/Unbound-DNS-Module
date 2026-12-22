"""dns_ask.py UID SERVER NAME [tcp] [own] [unconnected]: ask SERVER, port 53,
for NAME's address, as the app with that uid. As on Android 11 and later,
root opens the socket and then hands it to the app (netd's fchown): the
kernel's record of who opened it still says root. own: the app opened it
itself. Prints the address, or the answer's code, or ERR."""
import os
import socket
import struct
import sys

uid, server, name, how = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4:]
tcp = "tcp" in how
if "own" in how:
    os.setuid(uid)
s = socket.socket(socket.AF_INET6 if ":" in server else socket.AF_INET,
                  socket.SOCK_STREAM if tcp else socket.SOCK_DGRAM)
if "own" not in how:
    os.fchown(s.fileno(), uid, -1)
s.settimeout(4)
q = struct.pack(">HHHHHH", 0x1234, 0x100, 1, 0, 0, 0)
q += b"".join(bytes([len(x)]) + x.encode() for x in name.split(".")) + b"\0" + struct.pack(">HH", 1, 1)
try:
    if "unconnected" in how:
        s.sendto(q, (server, 53))
        r = s.recvfrom(4096)[0]
    else:
        s.connect((server, 53))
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
