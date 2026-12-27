#!/usr/bin/env python3
"""A network that cuts TLS connections by the server's name (SNI), for tests.

snicut.py PORT TO NAME LOG: listens on 127.0.0.1:PORT and passes connections on
to 127.0.0.1:TO, but resets one whose first bytes (the TLS hello, which is not
encrypted) have NAME in them. LOG gets a line for each that says something: "cut" or "passed".
"""
import socket
import struct
import sys
import threading


def pump(a, b):
    try:
        while data := a.recv(65536):
            b.sendall(data)
    except OSError:
        pass
    finally:
        try:
            b.shutdown(socket.SHUT_WR)
        except OSError:
            pass


def serve(client, to, name, log):
    try:
        hello = client.recv(65536)
        if not hello:       # given up before it said anything
            client.close()
            return
        cut = name in hello
        with open(log, "a") as f:
            f.write("cut\n" if cut else "passed\n")
        if cut:
            client.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
            client.close()
            return
        server = socket.create_connection(("127.0.0.1", to))
        server.sendall(hello)
    except OSError:
        client.close()
        return
    threading.Thread(target=pump, args=(server, client), daemon=True).start()
    pump(client, server)


def main():
    port, to, name, log = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3].encode(), sys.argv[4]
    listener = socket.create_server(("127.0.0.1", port))
    while True:
        client, _ = listener.accept()
        threading.Thread(target=serve, args=(client, to, name, log), daemon=True).start()


main()
