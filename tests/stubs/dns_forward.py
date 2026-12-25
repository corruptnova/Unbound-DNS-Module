# dns_forward.py UID UPSTREAM ADDR...: answers DNS lookups (UDP, port 53) on ADDRs
# with what UPSTREAM says, asked as UID: Android's DNS server for hotspot
# devices (dnsmasq), as far as the module's rules can tell.
import os, socket, sys, threading
uid, upstream, addrs = int(sys.argv[1]), sys.argv[2], sys.argv[3:]
def af(a): return socket.AF_INET6 if ":" in a else socket.AF_INET
def listener(a):
    s = socket.socket(af(a), socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(socket.getaddrinfo(a, 53, af(a), socket.SOCK_DGRAM)[0][4])
    return s
socks = [listener(a) for a in addrs]
os.setgid(uid); os.setuid(uid)
def one(s, data, who):
    u = socket.socket(af(upstream), socket.SOCK_DGRAM); u.settimeout(3)
    try:
        u.connect((upstream, 53)); u.send(data); s.sendto(u.recv(4096), who)
    except OSError:
        pass
    u.close()
def serve(s):
    while True:
        data, who = s.recvfrom(4096)
        threading.Thread(target=one, args=(s, data, who), daemon=True).start()
for s in socks[1:]: threading.Thread(target=serve, args=(s,), daemon=True).start()
serve(socks[0])
