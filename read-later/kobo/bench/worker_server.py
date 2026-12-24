#!/usr/bin/env python3
"""Runs the server of the API (../../api) for the bench: `wrangler dev` with a
local D1 database, behind the bench's own certificate. Nothing leaves this
computer. Python 3 standard library only.

  python3 bench/worker_server.py --run <folder of this run>
        [--worker <the folder of the API>] [--ready-file path]

Nothing of the Worker's folder is written to: its code is copied to
<run>/worker, node_modules is linked, and the database and a made up token
live there too. The token is new for every run folder and good for nothing
else. Two listeners pass requests on to the Worker unchanged:

  - HTTPS (certificate for "localhost" from bench/setup.sh), what the plugin
    talks to;
  - plain HTTP on 127.0.0.1, for scenarios. It adds the token, so a scenario
    can play the part of Obsidian (PUT /inbox, GET /messages).

What the listeners answer themselves:

  GET  /img/<name>.png   a flat picture. Its size from the name
                         (hero-640x360.png), else 320x200
  GET  /__log            the plugin's requests: method, path, query, body,
                         status, authorized. DELETE empties it
  POST /__config         {"rules": [...]}: what goes wrong for the plugin.
                         Each rule has method, path, and
                           skip    let so many of them through first
                           count   then so many are hit (default 1)
                           status  answer this, the Worker sees nothing
                           lost    the Worker gets the request, the plugin
                                   gets no answer
                           delay   seconds before it is passed on

With BENCH_WORKER_TLS=<folder, from the Worker's> the server behind is the
reading server on the computer (../../server), which speaks
TLS itself with a certificate of its own: the plugin's listener shows that
same certificate (cert.pem and key.pem in the folder), since the plugin talks
to no other, and requests are passed on over TLS.

With --ready-file it writes {"api_url", "control_url", "token", "pid"} once
the Worker answers.
"""

import argparse
import http.client
import json
import os
import re
import secrets
import shutil
import signal
import socket
import ssl
import struct
import subprocess
import sys
import threading
import time
import urllib.parse
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BENCH = os.path.dirname(os.path.abspath(__file__))
COPIED = ("src", "migrations", "package.json", "tsconfig.json", "wrangler.jsonc")


class State:
    lock = threading.Lock()
    log = []
    rules = []
    port = None   # the Worker's
    token = None
    tls = None    # the folder with the certificate of the server behind, if it has one


def behind():
    """A connection to the server behind."""
    if State.tls:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.check_hostname = False
        context.load_verify_locations(os.path.join(State.tls, "cert.pem"))
        return http.client.HTTPSConnection("127.0.0.1", State.port, timeout=60, context=context)
    return http.client.HTTPConnection("127.0.0.1", State.port, timeout=60)


def hit_rule(method, path):
    """The rule that applies to this request, counted, or {}."""
    with State.lock:
        for rule in State.rules:
            if rule["method"] == method and rule["path"] == path:
                if rule.get("skip", 0) > 0:
                    rule["skip"] -= 1
                elif rule.get("count", 1) > 0:
                    rule["count"] = rule.get("count", 1) - 1
                    return rule
    return {}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    control = False

    def log_message(self, fmt, *args):  # quiet; the request log is in /__log
        pass

    def _send(self, status, data, ctype="application/json", etag=None):
        if not isinstance(data, bytes):
            data = json.dumps(data, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        if etag:
            self.send_header("ETag", etag)
        if status != 304:
            self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _worker(self, raw):
        authorization = self.headers.get("Authorization")
        if self.control:
            authorization = "Bearer " + State.token
        headers = {"Authorization": authorization} if authorization else {}
        if self.headers.get("If-None-Match"):
            headers["If-None-Match"] = self.headers["If-None-Match"]
        if raw:
            headers["Content-Type"] = "application/json"
        worker = behind()
        try:
            worker.request(self.command, self.path, raw or None, headers)
            answer = worker.getresponse()
            return answer.status, answer.read(), "application/json", answer.getheader("ETag")
        finally:
            worker.close()

    def _route(self):
        url = urllib.parse.urlsplit(self.path)
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if url.path.startswith("/img/"):
            self._send(200, picture(os.path.basename(url.path)), "image/png")
        elif self.control and url.path.startswith("/__"):
            self._control(url.path, raw)
        elif self.control:
            self._send(*self._worker(raw))
        else:
            self._api(url, raw)

    def _api(self, url, raw):
        rule = hit_rule(self.command, url.path)
        time.sleep(rule.get("delay", 0))
        if "status" in rule:
            answer = rule["status"], b'{"error":"the bench says no"}'
        else:
            answer = self._worker(raw)
        status = answer[0]
        try:
            sent = json.loads(raw) if raw else None
        except ValueError:
            sent = raw.decode("utf-8", "replace")
        with State.lock:
            State.log.append({
                "method": self.command, "path": url.path, "status": status, "lost": bool(rule.get("lost")),
                "query": dict(urllib.parse.parse_qsl(url.query)), "body": sent,
                "authorized": self.headers.get("Authorization") == "Bearer " + State.token,
            })
        if rule.get("lost"):
            self.close_connection = True
            self.connection.close()
            return
        self._send(*answer)

    def _control(self, path, raw):
        with State.lock:
            if path == "/__log" and self.command == "GET":
                answer = list(State.log)
            elif path == "/__log" and self.command == "DELETE":
                State.log, answer = [], {"ok": True}
            elif path == "/__config" and self.command == "POST":
                State.rules = json.loads(raw)["rules"]
                answer = {"ok": True}
            else:
                self._send(404, {"error": "unknown control endpoint"})
                return
        self._send(200, answer)

    do_GET = do_POST = do_PUT = do_DELETE = _route


class ControlHandler(Handler):
    control = True


def png_bytes(width, height, rgb):
    raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))

    def chunk(kind, data):
        c = struct.pack(">I", len(data)) + kind + data
        return c + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def picture(name):
    """Any /img/<name>.png: a flat picture. Size from a WxH in the name
    (hero-640x360.png), else 320x200; colour from the name."""
    m = re.search(r"(\d+)x(\d+)", name)
    w, h = (int(m.group(1)), int(m.group(2))) if m else (320, 200)
    w, h = max(1, min(w, 2000)), max(1, min(h, 2000))
    c = zlib.crc32(name.encode())
    rgb = (64 + (c & 0x7F), 64 + ((c >> 8) & 0x7F), 64 + ((c >> 16) & 0x7F))
    return png_bytes(w, h, rgb)


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        # A client that refuses our certificate (as it should without the
        # bench CA) or hangs up is no error here.
        exc = sys.exc_info()[1]
        if isinstance(exc, (ssl.SSLError, ConnectionError, TimeoutError)):
            return
        super().handle_error(request, client_address)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def prepare(source, folder):
    """The copy of the Worker in `folder`, with its token. Returns the token."""
    os.makedirs(folder, exist_ok=True)
    for name in COPIED:
        a, b = os.path.join(source, name), os.path.join(folder, name)
        if os.path.isdir(a):
            shutil.rmtree(b, ignore_errors=True)
            shutil.copytree(a, b)
        else:
            shutil.copy(a, b)
    link = os.path.join(folder, "node_modules")
    if not os.path.islink(link):
        os.symlink(os.path.realpath(os.path.join(source, "node_modules")), link)
    # A run folder that is used again keeps its database and its token.
    variables = os.path.join(folder, ".dev.vars")
    if not os.path.exists(variables):
        with open(os.open(variables, os.O_WRONLY | os.O_CREAT, 0o600), "w") as f:
            f.write("TOKEN=" + secrets.token_hex(24) + "\n")
    with open(variables) as f:
        return f.read().strip().split("=", 1)[1]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--run", required=True)
    ap.add_argument("--worker", default=os.environ.get("BENCH_WORKER_DIR")
                    or os.path.join(BENCH, "..", "..", "api"))
    ap.add_argument("--ready-file")
    args = ap.parse_args()

    folder = os.path.join(os.path.realpath(args.run), "worker")
    State.token = prepare(args.worker, folder)
    State.port = free_port()
    if os.environ.get("BENCH_WORKER_TLS"):
        State.tls = os.path.join(folder, os.environ["BENCH_WORKER_TLS"])
    env = {"PATH": os.environ["PATH"], "HOME": folder, "CI": "1", "WRANGLER_SEND_METRICS": "false",
           "NO_COLOR": "1",
           # Else it asks Cloudflare where this computer is and keeps the
           # answer in node_modules.
           "CLOUDFLARE_CF_FETCH_ENABLED": "false"}
    wrangler = os.path.join(folder, "node_modules", ".bin", "wrangler")
    subprocess.run([wrangler, "d1", "migrations", "apply", "reading-mailbox", "--local", "--persist-to", "state"],
                   cwd=folder, env=env, check=True, stdin=subprocess.DEVNULL)
    # Its own process group, so that all of it can be stopped.
    worker = subprocess.Popen(
        [wrangler, "dev", "--ip", "127.0.0.1", "--port", str(State.port), "--inspector-port", str(free_port()),
         "--persist-to", "state"], cwd=folder, env=env, stdin=subprocess.DEVNULL, start_new_session=True)

    def stop(*_):
        try:
            os.killpg(worker.pid, signal.SIGTERM)
            worker.wait(5)
        except subprocess.TimeoutExpired:
            os.killpg(worker.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        os._exit(0)
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    for _ in range(300):
        try:
            c = behind()
            c.request("GET", "/inbox", headers={"Authorization": "Bearer " + State.token})
            # The reading server does not know the bench's token: that it answers is enough.
            if c.getresponse().status == (401 if State.tls else 200):
                break
        except OSError:
            pass
        if worker.poll() is not None:
            sys.exit("worker: wrangler stopped")
        time.sleep(0.2)
    else:
        print("worker: it does not answer", flush=True)
        stop()

    api = Server(("127.0.0.1", 0), Handler)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    if State.tls:
        tls.load_cert_chain(os.path.join(State.tls, "cert.pem"), os.path.join(State.tls, "key.pem"))
    else:
        tls.load_cert_chain(os.path.join(BENCH, "work", "tls", "server.pem"), os.path.join(BENCH, "work", "tls", "server.key"))
    # Handshake in the request thread, so a stalled client blocks nobody.
    api.socket = tls.wrap_socket(api.socket, server_side=True, do_handshake_on_connect=False)
    control = Server(("127.0.0.1", 0), ControlHandler)
    for srv in (api, control):
        threading.Thread(target=srv.serve_forever, daemon=True).start()
    info = {"api_url": "https://localhost:%d" % api.server_address[1],
            "control_url": "http://127.0.0.1:%d" % control.server_address[1],
            "token": State.token, "pid": os.getpid()}
    if args.ready_file:
        tmp = args.ready_file + ".tmp"
        with open(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
            json.dump(info, f)
        os.replace(tmp, args.ready_file)
    print("worker: ready", flush=True)
    worker.wait()
    sys.exit("worker: wrangler stopped")


if __name__ == "__main__":
    main()
