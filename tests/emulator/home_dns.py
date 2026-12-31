# home_dns.py PORT LOG [UPSTREAM[:PORT]]: a DNS server at home, for smoke.sh, on
# UDP and TCP. Every name under at-home.example has the address 198.51.100.7;
# whatever else it is asked, it passes on to UPSTREAM as it is (8.8.8.8). Each
# name it is asked goes into LOG.
import socket, struct, sys, threading

port, log = int(sys.argv[1]), sys.argv[2]
upstream, _, upstream_port = (sys.argv[3] if len(sys.argv) > 3 else "8.8.8.8").partition(":")
upstream = (upstream, int(upstream_port or 53))

def answer(query, pass_on):
    labels, at = [], 12
    while query[at]:
        labels.append(query[at + 1:at + 1 + query[at]].decode("latin-1").lower())
        at += 1 + query[at]
    end = at + 5                        # of the question: its type and class, too
    with open(log, "a") as file:
        file.write(".".join(labels) + "\n")
    if labels[-2:] != ["at-home", "example"]:
        return pass_on(query)
    is_address = query[at + 1:at + 3] == b"\0\1"
    record = b"\xc0\x0c\0\1\0\1" + struct.pack(">IH", 5, 4) + bytes([198, 51, 100, 7])
    return (query[:2] + b"\x85\x80" + struct.pack(">HHHH", 1, int(is_address), 0, 0)
            + query[12:end] + (record if is_address else b""))

def exactly(stream, count):
    data = b""
    while len(data) < count:
        piece = stream.recv(count - len(data))
        if not piece:
            raise OSError("it ended")
        data += piece
    return data

def message(stream): return exactly(stream, struct.unpack(">H", exactly(stream, 2))[0])
def framed(data): return struct.pack(">H", len(data)) + data

def over_udp(query):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as out:
        out.settimeout(4)
        out.connect(upstream)
        out.send(query)
        return out.recv(65535)

def over_tcp(query):
    with socket.create_connection(upstream, 4) as out:
        out.sendall(framed(query))
        return message(out)

def quietly(work, *what):
    def run():
        try:
            work(*what)
        except (OSError, IndexError):
            pass
    threading.Thread(target=run, daemon=True).start()

def serve_connection(connection):
    with connection:
        connection.settimeout(30)
        while True:
            connection.sendall(framed(answer(message(connection), over_tcp)))

def serve_tcp(listener):
    while True:
        quietly(serve_connection, listener.accept()[0])

listener = socket.create_server(("127.0.0.1", port))
packets = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
packets.bind(("127.0.0.1", port))
quietly(serve_tcp, listener)
while True:
    query, sender = packets.recvfrom(4096)
    quietly(lambda q, who: packets.sendto(answer(q, over_udp), who), query, sender)
