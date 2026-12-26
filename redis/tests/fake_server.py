#!/usr/bin/env python3
"""Fake RESP2 server for the failure paths of the `redis` package.

The command name chooses the behaviour, so one server covers every case.
Port 16398 serves the protocol; port 16397 never completes a new handshake.
"""
import socket
import socketserver
import threading
import time

HOST = "127.0.0.1"
PORT = 16398
STALLED_PORT = 16397

NESTED = b"*4\r\n$5\r\nhe\r\nl\r\n:-42\r\n*2\r\n+ok\r\n$-1\r\n-ERR boom\r\n"

BROKEN = {
    b"BADTYPE": b"?oops\r\n",
    b"BADLEN": b"$abc\r\n",
    b"BADINT": b":12a\r\n",
    b"BADBULKEND": b"$3\r\nabcXY",
    b"BADARRAY": b"*-2\r\n",
    b"BADCR": b"+OK\rX",
    b"BADLF": b"+a\nb\r\n",
    b"BADRANGE": b":99999999999999999999\r\n",
    b"EMPTYINT": b":\r\n",
    b"EXTRA": b"+OK\r\n+EXTRA\r\n",
    b"HUGEBULK": b"$99999999\r\n",
    b"HUGEARRAY": b"*100000\r\n",
    b"LONGLINE": b"+" + b"x" * (2 * 1024 * 1024),
    b"TOODEEP": b"*1\r\n" * 20000 + b":1\r\n",
}

lock = threading.Lock()
stats = {"count": 0, "after_refusal": 0}


class Handler(socketserver.BaseRequestHandler):
    def setup(self):
        self.buf = bytearray()
        self.request.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)

    def fill(self):
        data = self.request.recv(65536)
        if not data:
            raise EOFError
        self.buf += data

    def line(self):
        while b"\r\n" not in self.buf:
            self.fill()
        end = self.buf.index(b"\r\n")
        line = bytes(self.buf[:end])
        del self.buf[: end + 2]
        return line

    def command(self):
        head = self.line()
        args = []
        for _ in range(int(head[1:])):
            size = int(self.line()[1:])
            while len(self.buf) < size + 2:
                self.fill()
            args.append(bytes(self.buf[:size]))
            del self.buf[: size + 2]
        return args

    def send(self, data):
        self.request.sendall(data)

    def refuse(self, message):
        """Reject a handshake command and count whatever arrives afterwards."""
        self.send(message)
        if self.buf or self.request.recv(65536):
            with lock:
                stats["after_refusal"] += 1

    def handle(self):
        try:
            while self.serve(self.command()):
                pass
        except (EOFError, ConnectionError):
            pass

    def serve(self, args):
        name = args[0].upper()
        if name == b"PING":
            self.send(b"+PONG\r\n")
        elif name == b"AUTH":
            if args[-1] != b"open-sesame":
                self.refuse(b"-WRONGPASS invalid password\r\n")
                return False
            self.send(b"+OK\r\n")
        elif name == b"SELECT":
            if args[1] == b"13":
                self.refuse(b"-ERR DB index is out of range\r\n")
                return False
            self.send(b"+OK\r\n")
        elif name == b"WHOLE":
            self.send(NESTED)
        elif name == b"BYTES":
            for i in range(len(NESTED)):
                self.send(NESTED[i : i + 1])
                time.sleep(0.002)
        elif name in BROKEN:
            self.send(BROKEN[name])
        elif name == b"HALF":
            self.send(b"$10\r\nabc")
            return False
        elif name == b"HANGUP":
            return False
        elif name == b"BYE":
            self.send(b"+OK\r\n")
            return False
        elif name == b"LATE":
            time.sleep(0.5)
            self.send(b"+LATE\r\n")
        elif name == b"DRIP":
            for _ in range(100):
                self.send(b"+")
                time.sleep(0.02)
        elif name == b"COUNT":
            with lock:
                stats["count"] += 1
        elif name == b"SEEN":
            with lock:
                self.send(b":%d\r\n" % stats["count"])
        elif name == b"REFUSALS":
            with lock:
                self.send(b":%d\r\n" % stats["after_refusal"])
        elif name == b"SIZE":
            self.send(b":%d\r\n" % len(args[1]))
        elif name == b"STUCK":
            # never read again: the rest of the request cannot be delivered
            time.sleep(1)
            return False
        elif name == b"SLOWREAD":
            # stop reading for a while so that the client has to wait to send
            self.send(b"+OK\r\n")
            time.sleep(0.3)
        else:
            self.send(b"-ERR unknown command\r\n")
        return True


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def stalled_listener():
    """A listener with a full accept queue: further SYNs are dropped."""
    listener = socket.socket()
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind((HOST, STALLED_PORT))
    listener.listen(0)
    fillers = []
    for _ in range(4):
        filler = socket.socket()
        filler.setblocking(False)
        filler.connect_ex((HOST, STALLED_PORT))
        fillers.append(filler)
    return listener, fillers


if __name__ == "__main__":
    keep = stalled_listener()
    with Server((HOST, PORT), Handler) as server:
        print("ready", flush=True)
        server.serve_forever()
