#!/usr/bin/env python3
"""主機那台機器上的小代理：只綁在通道位址上，讓另一台機器的測試腳本能問主機這邊的事。

  GET  /ping            活著就回 ok
  GET  /direct-url      Direct 網址（含 token）。只有通道另一頭拿得到。
  GET  /host/<action>   跑 host-tools.ps1 的動作；shot 回 PNG，其餘回文字
  POST /done            測試那邊做完了，代理結束

只用標準函式庫。紀錄裡不印 token，也不印查詢字串。
超過握手期限還沒有 WireGuard 握手就放棄（結束碼 3）；超過總期限也放棄（結束碼 4）。
"""

import argparse
import os
import re
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, quote, urlparse

ACTIONS = ("shot", "cursor", "probe", "notepad-text", "activate", "status", "foreground", "unfocus")
T0 = time.time()

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:  # noqa: BLE001
    pass


def say(msg):
    sys.stdout.write("[%6.1fs] %s\n" % (time.time() - T0, msg))
    sys.stdout.flush()


def redact(text):
    return re.sub(r"token=[^&\s\"']+", "token=<redacted>", text)


class State:
    def __init__(self, args):
        self.args = args
        self.done = threading.Event()
        self.lock = threading.Lock()  # 主機工具一次只跑一個，免得兩張截圖互相搶前景
        self.requests = 0
        self.url_served = 0

    def direct_url(self):
        try:
            with open(self.args.url_file, "r", encoding="utf-8-sig") as f:
                for line in f.read().splitlines():
                    line = line.strip()
                    if re.match(r"^http://\d{1,3}(\.\d{1,3}){3}:\d+/?\?token=\S+$", line):
                        return line
        except OSError:
            pass
        return ""

    def run_tool(self, action, path=None):
        cmd = ["pwsh", "-NoProfile", "-File", self.args.host_tools, "-Action", action]
        if path:
            cmd += ["-Path", path]
        with self.lock:
            try:
                p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
                return p.stdout.decode("utf-8", "replace").replace("\r", "")
            except Exception as e:  # noqa: BLE001
                return "host tool failed: %s" % type(e).__name__


def make_handler(state):
    class Handler(BaseHTTPRequestHandler):
        server_version = "rh-agent"
        sys_version = ""

        def log_message(self, fmt, *a):  # 預設的紀錄會把查詢字串印出來，關掉
            return

        def _send(self, code, body, ctype="text/plain; charset=utf-8", extra=None):
            if isinstance(body, str):
                body = body.encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            for k, v in (extra or {}).items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(body)

        def _allowed(self):
            if self.client_address[0] != state.args.allow:
                say("agent: refused a request from an address that is not the tunnel peer")
                self._send(403, "forbidden\n")
                return False
            return True

        def do_GET(self):  # noqa: N802
            if not self._allowed():
                return
            u = urlparse(self.path)
            state.requests += 1
            if u.path == "/ping":
                say("agent: GET /ping")
                self._send(200, "ok\n")
                return
            if u.path == "/direct-url":
                url = state.direct_url()
                state.url_served += 1
                say("agent: GET /direct-url -> %s" % ("sent (token not logged)" if url else "no Direct URL on this machine"))
                self._send(200 if url else 404, (url or "no direct url") + "\n")
                return
            m = re.match(r"^/host/([a-z-]+)$", u.path)
            if m and m.group(1) in ACTIONS:
                action = m.group(1)
                if action == "shot":
                    name = (parse_qs(u.query).get("name") or ["shot"])[0]
                    name = re.sub(r"[^A-Za-z0-9_-]", "", name)[:60] or "shot"
                    path = os.path.join(state.args.out, name + ".png")
                    text = redact(state.run_tool("shot", path)).strip()
                    say("agent: GET /host/shot (%s) -> %s" % (name, "png" if os.path.exists(path) else "no file"))
                    if os.path.exists(path):
                        with open(path, "rb") as f:
                            data = f.read()
                        self._send(200, data, "image/png", {"X-Host-Log": quote(text[:400])})
                    else:
                        self._send(500, text + "\n")
                    return
                text = redact(state.run_tool(action))
                say("agent: GET /host/%s -> %d bytes" % (action, len(text)))
                self._send(200, text)
                return
            say("agent: GET unknown path")
            self._send(404, "not found\n")

        def do_POST(self):  # noqa: N802
            if not self._allowed():
                return
            u = urlparse(self.path)
            if u.path == "/done":
                try:
                    n = min(int(self.headers.get("Content-Length") or 0), 400)
                except ValueError:
                    n = 0
                note = self.rfile.read(n).decode("utf-8", "replace") if n else ""
                note = re.sub(r"[^\x20-\x7e]", " ", redact(note)).strip()
                say("agent: POST /done%s" % (" (%s)" % note if note else ""))
                self._send(200, "bye\n")
                state.done.set()
                return
            self._send(404, "not found\n")

    return Handler


def handshake_seen(args):
    """有握手回傳 True，沒有回傳 False，讀不到回傳 None。"""
    try:
        p = subprocess.run([args.wg, "show", args.iface, "latest-handshakes"],
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=15)
    except Exception:  # noqa: BLE001
        return None
    if p.returncode != 0:
        return None
    for line in p.stdout.decode("utf-8", "replace").splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[-1].isdigit() and int(parts[-1]) > 0:
            return True
    return False


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bind", default="10.9.0.1")
    ap.add_argument("--port", type=int, default=7460)
    ap.add_argument("--allow", default="10.9.0.2")
    ap.add_argument("--url-file", required=True)
    ap.add_argument("--host-tools", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--wg", default="wg")
    ap.add_argument("--iface", default="rh-host")
    ap.add_argument("--handshake-deadline", type=float, default=0.0, help="epoch 秒；到這時還沒握手就放棄")
    ap.add_argument("--deadline", type=float, default=0.0, help="epoch 秒；到這時不管怎樣都結束")
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)

    state = State(args)
    server = None
    for _ in range(30):  # 通道的網卡剛起來時位址可能還綁不上，等一下再試
        try:
            server = ThreadingHTTPServer((args.bind, args.port), make_handler(state))
            break
        except OSError as e:
            say("agent: cannot bind %s:%d yet (%s)" % (args.bind, args.port, type(e).__name__))
            time.sleep(2)
    if server is None:
        print("HOST_AGENT_RESULT: could not bind %s:%d" % (args.bind, args.port))
        return 2
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    say("agent: listening on %s:%d, serving only %s" % (args.bind, args.port, args.allow))

    shaken = False
    code, result = 0, ""
    while True:
        if state.done.wait(5):
            result = "the client reported it is done (%d request(s) served, Direct URL fetched %d time(s))" % (state.requests, state.url_served)
            break
        now = time.time()
        if not shaken:
            seen = handshake_seen(args)
            if seen or state.requests > 0:
                shaken = True
                say("agent: tunnel is alive (%s)" % ("WireGuard handshake seen" if seen else "a request arrived through it"))
            elif args.handshake_deadline and now > args.handshake_deadline:
                code, result = 3, "no WireGuard handshake before the handshake deadline; the two runners never reached each other"
                break
        if args.deadline and now > args.deadline:
            code = 4
            result = "overall time limit reached without /done (%d request(s) served, handshake %s)" % (
                state.requests, "seen" if shaken else "never seen")
            break
    time.sleep(1)  # 讓 /done 的回應送完
    server.shutdown()
    print("HOST_AGENT_RESULT: %s" % result)
    sys.stdout.flush()
    return code


if __name__ == "__main__":
    sys.exit(main())
