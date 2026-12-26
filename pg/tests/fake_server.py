#!/usr/bin/env python3
"""Fake PostgreSQL server for the failure paths of the `pg` package.

The user name chooses the login behaviour and the SQL text chooses the answer,
so one server covers every case. Port 16435 speaks the protocol, 16436 accepts
and never answers, 16437 never completes a new handshake.
"""
import base64
import hashlib
import hmac
import random
import socket
import socketserver
import struct
import threading
import time

HOST = "127.0.0.1"
PORT, SILENT_PORT, STALLED_PORT = 16435, 16436, 16437
PASSWORD = b"fakepass"

lock = threading.Lock()
commits = 0


def msg(kind, body=b""):
    return kind + struct.pack("!I", len(body) + 4) + body


def auth(code, body=b""):
    return msg(b"R", struct.pack("!I", code) + body)


def ready(status=b"I"):
    return msg(b"Z", status)


def row_description(oids):
    body = struct.pack("!H", len(oids))
    for i, oid in enumerate(oids):
        body += b"c%d\0" % i + struct.pack("!IHIhiH", 0, 0, oid, 8, -1, 0)
    return msg(b"T", body)


def data_row(values):
    body = struct.pack("!H", len(values))
    for value in values:
        body += struct.pack("!i", -1) if value is None else struct.pack("!i", len(value)) + value
    return msg(b"D", body)


def complete(tag):
    return msg(b"C", tag + b"\0")


def error(state, severity=b"ERROR"):
    body = b"S" + severity + b"\0V" + severity + b"\0C" + state + b"\0Mfake error\0\0"
    return msg(b"E", body)


NOISE = (
    msg(b"N", b"SNOTICE\0VNOTICE\0C00000\0Mnoise\0\0")
    + msg(b"S", b"application_name\0noise\0")
    + msg(b"A", struct.pack("!I", 1) + b"channel\0payload\0")
)

OK_OIDS = [20, 701]
OK_TEXT = data_row([b"42", b"1.5"])
OK_BINARY = data_row([b"42", struct.pack("!d", 1.5)])

# Answers to a simple query. `close` tells what happens after the bytes.
MALFORMED = [
    b"D" + struct.pack("!I", 3),
    b"D" + struct.pack("!I", 0xFFFFFFFF),
    msg(b"q", b"??"),
    msg(b"D", struct.pack("!H", 5000)),
    msg(b"D", struct.pack("!Hi", 1, 99) + b"x"),
    msg(b"D", struct.pack("!Hi", 1, -2)),
    msg(b"D", struct.pack("!Hi", 1, 1) + b"xyz"),
    msg(b"D", b"\0"),
    msg(b"C", b"SELECT 1"),
    msg(b"Z", b"II"),
    msg(b"Z", b"Q"),
    msg(b"E", b"SERROR\0Mno terminator"),
    msg(b"G", b"\0\0\0"),
    msg(b"H", b"\0\0\0"),
    b"D" + struct.pack("!I", 100) + b"\0\1",  # then close
    b"D" + struct.pack("!I", 100) + b"\0\1",  # then silence
    b"",  # close
    auth(0),
    msg(b"2"),
]

# Answers to a prepare round (Close, Parse, Describe, Sync).
BAD_PREPARE = [
    msg(b"3") + msg(b"1") + msg(b"t", b"\0\0") + msg(b"T", struct.pack("!H", 5000)),
    msg(b"3") + msg(b"1") + msg(b"t", b"\0\0") + msg(b"T", struct.pack("!H", 2) + b"a\0\0"),
    msg(b"3") + msg(b"1") + msg(b"t", b"\0\0") + msg(b"T", b"\0"),
    msg(b"3") + msg(b"1") + data_row([b"1"]),
]


def mutate(data, seed):
    rng = random.Random(seed)
    out = bytearray(data)
    for _ in range(rng.randint(1, 4)):
        pick = rng.randrange(5)
        at = rng.randrange(len(out)) if out else 0
        if pick == 0 and out:
            out[at] ^= 1 << rng.randrange(8)
        elif pick == 1 and out:
            out[at] = rng.choice((0, 1, 4, 127, 128, 255))
        elif pick == 2:
            del out[at : at + rng.randint(1, 8)]
        elif pick == 3:
            out[at:at] = bytes(rng.randrange(256) for _ in range(rng.randint(1, 8)))
        else:
            out[at : at + 4] = struct.pack("!I", rng.choice((0, 3, 4, 5, 2**31, 2**32 - 1)))
    return bytes(out)


class Gone(Exception):
    pass


class Handler(socketserver.BaseRequestHandler):
    def setup(self):
        self.buf = bytearray()
        self.drip = False
        self.user = b""
        self.statements = {}
        self.status = b"I"
        self.request.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)

    def read(self, n):
        while len(self.buf) < n:
            data = self.request.recv(65536)
            if not data:
                raise Gone
            self.buf += data
        out = bytes(self.buf[:n])
        del self.buf[:n]
        return out

    def message(self):
        head = self.read(5)
        return head[:1], self.read(struct.unpack("!I", head[1:])[0] - 4)

    def send(self, data):
        if not self.drip:
            self.request.sendall(data)
            return
        for i in range(len(data)):
            self.request.sendall(data[i : i + 1])
            time.sleep(0.0003)

    def handle(self):
        try:
            self.session()
        except (Gone, OSError):
            pass

    def startup(self):
        size = struct.unpack("!I", self.read(4))[0]
        payload = self.read(size - 4)
        if size == 8 and payload == struct.pack("!I", 80877103):
            self.send(b"N")
            raise Gone
        fields = payload[4:].split(b"\0")
        self.user = dict(zip(fields[0::2], fields[1::2]))[b"user"]
        self.drip = self.user.startswith(b"drip")

    def welcome(self):
        return auth(0) + msg(b"S", b"server_version\x0016.0\0") + msg(b"K", b"\0" * 8) + ready()

    def login(self):
        user = self.user
        if user.startswith((b"scram", b"dripscram")):
            return self.scram(user.split(b"_")[-1])
        if user == b"md5":
            self.send(auth(5, b"salt"))
        elif user == b"gss":
            self.send(auth(7))
        elif user == b"saslother":
            self.send(auth(10, b"SCRAM-SHA-1\0\0"))
        elif user == b"earlyready":
            self.send(ready())
        elif user == b"authrow":
            self.send(data_row([b"1"]))
        elif user.startswith(b"fuzz"):
            self.send(mutate(self.welcome(), user))
            raise Gone
        else:
            self.send(self.welcome())
            return
        self.request.settimeout(2)
        self.read(1)
        raise Gone

    def scram(self, mode):
        self.send(auth(10, b"SCRAM-SHA-256\0\0"))
        body = self.message()[1]
        first = body[body.index(b"\0") + 5 :]
        bare = first[3:]
        nonce = bare.split(b"r=")[1] + b"fake-server-part"
        if mode == b"badnonce":
            nonce = b"x" + nonce
        salt = b"0123456789abcdef"
        salt64 = base64.b64encode(salt)
        if mode == b"badsalt":
            salt64 = b"!!!!"
        if mode == b"longsalt":
            salt64 = base64.b64encode(b"s" * 300)
        iterations = {
            b"iter": b"99999999",
            b"zeroiter": b"0",
            b"heavy": b"1000000",
            b"slowheavy": b"1000000",
        }.get(mode, b"4096")
        if mode == b"slowheavy":
            time.sleep(0.35)
        server_first = b"r=" + nonce + b",s=" + salt64 + b",i=" + iterations
        self.send(auth(11, server_first))
        final = self.message()[1]
        without_proof, proof = final.rsplit(b",p=", 1)
        salted = hashlib.pbkdf2_hmac("sha256", PASSWORD, salt, int(iterations))
        mac = lambda key, data: hmac.new(key, data, hashlib.sha256).digest()
        client_key = mac(salted, b"Client Key")
        auth_message = bare + b"," + server_first + b"," + without_proof
        signature = mac(hashlib.sha256(client_key).digest(), auth_message)
        expected = bytes(a ^ b for a, b in zip(client_key, signature))
        if base64.b64decode(proof) != expected:
            self.send(error(b"28P01", b"FATAL"))
            raise Gone
        verifier = base64.b64encode(mac(mac(salted, b"Server Key"), auth_message))
        if mode == b"badsig":
            verifier = base64.b64encode(bytes(32))
        if mode == b"nofinal":
            self.send(self.welcome())
        else:
            self.send(auth(12, b"v=" + verifier) + self.welcome())

    def session(self):
        self.startup()
        self.login()
        if self.user == b"reset":
            # read a little of the next request, then reset the connection
            self.read(5)
            linger = struct.pack("ii", 1, 0)
            self.request.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, linger)
            self.request.close()
            raise Gone
        while True:
            kind, body = self.message()
            if kind == b"X":
                return
            if kind == b"Q":
                self.simple(body[:-1])
            else:
                self.extended(kind, body)

    def simple(self, sql):
        global commits
        if sql == b"BEGIN":
            self.status = b"T"
            self.send(complete(b"BEGIN") + ready(self.status))
        elif sql == b"ROLLBACK":
            self.status = b"I"
            self.send(complete(b"ROLLBACK") + ready(self.status))
        elif sql == b"COMMIT":
            with lock:
                commits += 1
                print("COMMIT", self.user, self.client_address, len(self.buf), flush=True)
            raise Gone
        elif sql == b"commits":
            with lock:
                n = commits
            self.send(row_description([20]) + data_row([b"%d" % n]) + complete(b"SELECT 1") + ready())
        elif sql.startswith(b"M"):
            which = int(sql[1:])
            self.send(MALFORMED[which])
            if which in (14, 16):
                raise Gone
            self.request.settimeout(3)
            self.read(1)
        elif sql.startswith(b"F"):
            answer = row_description(OK_OIDS) + NOISE + OK_TEXT * 3 + complete(b"SELECT 3") + ready()
            if int(sql[1:]) % 2:
                answer = error(b"22P02") + ready()
            self.send(mutate(answer, sql))
            raise Gone
        else:
            self.send(row_description(OK_OIDS) + OK_TEXT + complete(b"SELECT 1") + ready())

    def extended(self, kind, body):
        out = []
        sql = b""
        while True:
            if kind == b"P":
                name, sql = body.split(b"\0")[:2]
                self.statements[name] = sql
                out.append(("parse", sql))
            elif kind == b"B":
                sql = self.statements[body.split(b"\0")[1]]
                out.append(("bind", sql))
            elif kind == b"S":
                break
            kind, body = self.message()
        step, sql = out[-1]
        if step == "parse":
            answer = msg(b"3") + msg(b"1") + msg(b"t", b"\0\0") + row_description(OK_OIDS) + ready()
            if sql.startswith(b"P"):
                answer = BAD_PREPARE[int(sql[1:])]
            elif sql.startswith(b"G"):
                answer = mutate(answer, sql)
                self.send(answer)
                if int(sql[1:]) % 3:
                    raise Gone
                return
        else:
            answer = msg(b"2") + OK_BINARY + complete(b"SELECT 1") + ready()
            if sql == b"NOISY":
                parts = [msg(b"2"), OK_BINARY, OK_BINARY, complete(b"SELECT 2"), ready()]
                answer = b"".join(NOISE + part for part in parts)
            elif sql == b"BADVALUES":
                values = [b"12x", b"9223372036854775808", b"0" * 40, b"", b"abc"]
                answer = msg(b"2") + data_row(values) + complete(b"SELECT 1") + ready()
            elif sql == b"SHORTFLOAT":
                answer = msg(b"2") + data_row([b"1", b"abc"]) + complete(b"SELECT 1") + ready()
            elif sql == b"LATE":
                time.sleep(1.3)
            elif sql == b"FATAL":
                self.send(error(b"57P01", b"FATAL"))
                raise Gone
            elif sql == b"DROP":
                raise Gone
            elif sql == b"IDLECLOSE":
                self.send(answer)
                raise Gone
            elif sql.startswith(b"G"):
                self.send(mutate(answer, sql + b"x"))
                raise Gone
        self.send(answer)


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def silent():
    listener = socket.create_server((HOST, SILENT_PORT), reuse_port=False)
    held = []
    while True:
        held.append(listener.accept()[0])
        if len(held) > 64:
            held.pop(0).close()


def main():
    stalled = socket.socket()
    stalled.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    stalled.bind((HOST, STALLED_PORT))
    stalled.listen(0)
    fillers = []
    for _ in range(4):
        filler = socket.socket()
        filler.setblocking(False)
        filler.connect_ex((HOST, STALLED_PORT))
        fillers.append(filler)
    threading.Thread(target=silent, daemon=True).start()
    with Server((HOST, PORT), Handler) as server:
        print("ready", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
