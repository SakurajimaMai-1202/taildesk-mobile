#!/usr/bin/env python3
"""兩台代管機器之間自己搭 WireGuard 通道用的小工具（只用標準函式庫，Windows 和 Linux 都能跑）。

子命令：
  hold            綁住 UDP 埠 P，問 STUN 伺服器自己對外的位址，把 {public_key, endpoint} 寫成 JSON，
                  每隔一段時間再問一次讓對應關係留著；對方的 JSON 一出現就結束，WireGuard 馬上接手同一個埠。
  conf            用自己和對方的 JSON 寫出 wg-quick 格式的設定檔。
  status          印通道狀態：握手多久以前、收發位元組、對方位址（遮掉後兩段）。不印任何金鑰。
  wait-handshake  等到第一次握手成功，或逾時。
  probe           試 TCP 連線，看通道另一頭的埠通不通。
  fetch-url       透過通道跟主機那頭的小代理要 Direct 網址，寫進本機檔案，token 先交給 Actions 遮掉。
  done            告訴主機那頭這邊做完了。
  check-peer      下載到的對方 JSON 能不能用：格式對、角色對、不是上一次執行留下來的舊檔。

私鑰只寫在本機的檔案裡，不會印出來，也不會放進 JSON。對外位址在紀錄裡只留前兩段。
"""

import argparse
import ipaddress
import json
import os
import re
import secrets
import socket
import struct
import subprocess
import sys
import time
import urllib.request

MAGIC = 0x2112A442
STUN_SERVERS = ["stun.l.google.com:19302", "stun.cloudflare.com:3478", "stun1.l.google.com:19302"]
HOST_TUNNEL_IP = "10.9.0.1"
CLIENT_TUNNEL_IP = "10.9.0.2"
TUNNEL_NET = ipaddress.ip_network("10.9.0.0/24")
EMULATOR_NET = ipaddress.ip_network("10.0.2.0/24")
KEY_RE = re.compile(r"^[A-Za-z0-9+/]{43}=$")
ENDPOINT_RE = re.compile(r"^(\d{1,3}(?:\.\d{1,3}){3}):(\d{1,5})$")
T0 = time.time()

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:  # noqa: BLE001
    pass


def say(msg):
    sys.stdout.write("[%6.1fs] %s\n" % (time.time() - T0, msg))
    sys.stdout.flush()


def mask(ip):
    """對外位址只留前兩段。"""
    parts = str(ip).split(".")
    if len(parts) != 4:
        return "x.x.x.x"
    return "%s.%s.x.x" % (parts[0], parts[1])


def mask_endpoint(endpoint):
    m = ENDPOINT_RE.match(endpoint or "")
    return "%s:%s" % (mask(m.group(1)), m.group(2)) if m else "(none)"


def valid_ipv4(text):
    try:
        return isinstance(ipaddress.ip_address(text), ipaddress.IPv4Address)
    except ValueError:
        return False


# ---- STUN ----
def stun_request():
    txid = secrets.token_bytes(12)
    return txid, struct.pack("!HHI", 0x0001, 0, MAGIC) + txid


def parse_stun(data, txid=None):
    """回傳 (ip, port)；不是 STUN 成功回應就回傳 None。txid 給了就要對得上。"""
    if len(data) < 20:
        return None
    mtype, mlen, magic = struct.unpack("!HHI", data[:8])
    if mtype != 0x0101 or magic != MAGIC:
        return None
    if txid is not None and data[8:20] != txid:
        return None
    pos, end = 20, min(len(data), 20 + mlen)
    found = None
    while pos + 4 <= end:
        atype, alen = struct.unpack("!HH", data[pos:pos + 4])
        val = data[pos + 4:pos + 4 + alen]
        if atype == 0x0020 and len(val) >= 8 and val[1] == 0x01:
            port = struct.unpack("!H", val[2:4])[0] ^ (MAGIC >> 16)
            raw = struct.unpack("!I", val[4:8])[0] ^ MAGIC
            return socket.inet_ntoa(struct.pack("!I", raw)), port
        if atype == 0x0001 and len(val) >= 8 and val[1] == 0x01 and found is None:
            found = (socket.inet_ntoa(val[4:8]), struct.unpack("!H", val[2:4])[0])
        pos += 4 + alen + ((4 - alen % 4) % 4)
    return found


def resolve(server):
    host, _, port = server.rpartition(":")
    try:
        info = socket.getaddrinfo(host, int(port), socket.AF_INET, socket.SOCK_DGRAM)
        return info[0][4]
    except Exception as e:  # noqa: BLE001
        say("stun: cannot resolve %s: %s" % (host, type(e).__name__))
        return None


def stun_once(sock, addr, wait=2.0, tries=3):
    """對一台伺服器問一次（最多重送 tries 次）。回傳 (ip, port) 或 None。別人送來的封包一律略過。"""
    for _ in range(tries):
        txid, pkt = stun_request()
        try:
            sock.sendto(pkt, addr)
        except OSError as e:
            say("stun: send failed: %s" % type(e).__name__)
            return None
        deadline = time.time() + wait
        while True:
            left = deadline - time.time()
            if left <= 0:
                break
            sock.settimeout(left)
            try:
                data, _src = sock.recvfrom(2048)
            except socket.timeout:
                break
            except OSError:
                # Windows 上對方回 ICMP port unreachable 會變成這個例外，不代表 socket 壞了
                continue
            got = parse_stun(data, txid)
            if got:
                return got
    return None


# ---- 金鑰 ----
def run_wg(wg, args, sudo=False, stdin=None):
    cmd = (["sudo", "-n"] if sudo else []) + [wg] + list(args)
    p = subprocess.run(cmd, input=stdin, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=20)
    return p.returncode, p.stdout.decode("utf-8", "replace").strip(), p.stderr.decode("utf-8", "replace").strip()


def ensure_key(wg, key_file):
    """沒有私鑰就產生一把，回傳公鑰。私鑰只留在 key_file。"""
    if not os.path.exists(key_file):
        rc, out, err = run_wg(wg, ["genkey"])
        if rc != 0 or not KEY_RE.match(out):
            raise RuntimeError("wg genkey failed (exit %d): %s" % (rc, err[:200]))
        fd = os.open(key_file, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="ascii", newline="\n") as f:
            f.write(out + "\n")
    with open(key_file, "r", encoding="ascii") as f:
        private = f.read().strip()
    rc, out, err = run_wg(wg, ["pubkey"], stdin=(private + "\n").encode("ascii"))
    if rc != 0 or not KEY_RE.match(out):
        raise RuntimeError("wg pubkey failed (exit %d): %s" % (rc, err[:200]))
    return out


# ---- 本機位址 ----
def private_v4(text):
    if not valid_ipv4(text):
        return False
    ip = ipaddress.ip_address(text)
    return ip.is_private and not ip.is_loopback and not ip.is_link_local and ip not in TUNNEL_NET


def lan_addresses(url_file):
    """主機這台的區網 IPv4：Direct 網址裡那個排最前面，再加上這台機器其他的私有位址。"""
    out = []
    if url_file and os.path.exists(url_file):
        try:
            with open(url_file, "r", encoding="utf-8-sig") as f:
                m = re.search(r"http://(\d{1,3}(?:\.\d{1,3}){3}):\d+", f.read())
            if m and private_v4(m.group(1)):
                out.append(m.group(1))
        except OSError:
            pass
    try:
        for ip in socket.gethostbyname_ex(socket.gethostname())[2]:
            if private_v4(ip) and ip not in out:
                out.append(ip)
    except Exception:  # noqa: BLE001
        pass
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("192.0.2.1", 9))  # 不會真的送出封包，只是問系統會用哪個來源位址
        ip = s.getsockname()[0]
        s.close()
        if private_v4(ip) and ip not in out:
            out.append(ip)
    except Exception:  # noqa: BLE001
        pass
    return out[:8]


def load_peer(path):
    """讀對方的 JSON 並檢查格式。格式不對就丟例外：這份檔案會被寫進設定檔，不能照單全收。"""
    with open(path, "r", encoding="utf-8-sig") as f:
        d = json.load(f)
    if not isinstance(d, dict):
        raise ValueError("peer file is not an object")
    key = d.get("public_key", "")
    endpoint = d.get("endpoint", "")
    if not isinstance(key, str) or not KEY_RE.match(key):
        raise ValueError("peer public key is not in the expected form")
    m = ENDPOINT_RE.match(endpoint) if isinstance(endpoint, str) else None
    if not m or not valid_ipv4(m.group(1)) or not (0 < int(m.group(2)) < 65536):
        raise ValueError("peer endpoint is not in the expected form")
    lan = d.get("lan_ips", [])
    if not isinstance(lan, list):
        lan = []
    lan = [x for x in lan if isinstance(x, str) and private_v4(x)][:8]
    written = d.get("written_at", 0)
    if not isinstance(written, (int, float)) or isinstance(written, bool):
        written = 0
    return {"public_key": key, "endpoint": endpoint, "lan_ips": lan, "role": str(d.get("role", ""))[:16],
            "written_at": int(written)}


def peer_ready(path):
    if not path or not os.path.exists(path):
        return False
    try:
        load_peer(path)
        return True
    except Exception:  # noqa: BLE001
        return False


# ---- hold ----
def cmd_hold(args):
    public_key = ensure_key(args.wg, args.private_key_file)
    say("key pair ready (public key %s..., private key stays in a local file)" % public_key[:6])

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.bind(("0.0.0.0", args.port))
    except OSError as e:
        print("HOLD_RESULT: cannot bind UDP port %d: %s" % (args.port, e))
        return 2
    say("bound UDP port %d" % args.port)

    servers = []
    for s in (args.stun or STUN_SERVERS):
        addr = resolve(s)
        if addr:
            servers.append((s, addr))
    if not servers:
        print("HOLD_RESULT: no STUN server could be resolved")
        return 2

    mapped = None
    keep = None
    seen = []
    for name, addr in servers:
        got = stun_once(sock, addr)
        if got:
            say("stun %s -> %s:%d" % (name, mask(got[0]), got[1]))
            seen.append(got)
            if mapped is None:
                mapped, keep = got, (name, addr)
        else:
            say("stun %s -> no answer" % name)
        if len(seen) >= 2:
            break
    if mapped is None:
        print("HOLD_RESULT: no STUN server answered, so the outside address is unknown")
        return 2
    if len(seen) >= 2:
        same = len(set(seen)) == 1
        print("STUN_MAPPING_SAME: %s (%s)" % (same, "one mapping for every destination, hole punching can work"
                                               if same else "the mapping differs per destination, the peer may not get through"))
    print("STUN_PORT_PRESERVED: %s (local %d, outside %d)" % (mapped[1] == args.port, args.port, mapped[1]))
    sys.stdout.flush()

    doc = {
        "role": args.role,
        "public_key": public_key,
        "endpoint": "%s:%d" % mapped,
        "port": args.port,
        "lan_ips": lan_addresses(args.url_file) if args.role == "host" else [],
        "written_at": int(time.time()),
    }
    tmp = args.out + ".tmp"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        json.dump(doc, f, indent=1)
    os.replace(tmp, args.out)
    say("endpoint file written: %s (outside address %s, %d LAN address(es))" % (
        os.path.basename(args.out), mask_endpoint(doc["endpoint"]), len(doc["lan_ips"])))

    # 守著這個埠：定時再問一次 STUN，對方的檔案一出現就放手
    start = time.time()
    next_keep = time.time() + args.keepalive
    changed = False
    while True:
        if peer_ready(args.peer_file):
            sock.close()
            print("HOLD_RESULT: peer file seen after %.0f s, UDP port %d released for WireGuard" % (time.time() - start, args.port))
            return 0
        if time.time() - start > args.max_seconds:
            sock.close()
            print("HOLD_RESULT: no peer file within %d s" % args.max_seconds)
            return 3
        if time.time() >= next_keep:
            got = stun_once(sock, keep[1], wait=1.0, tries=1)
            if got and got != mapped and not changed:
                changed = True
                print("STUN_MAPPING_CHANGED: the outside address moved to %s:%d while waiting; the published one is stale" % (mask(got[0]), got[1]))
                sys.stdout.flush()
            next_keep = time.time() + args.keepalive
            continue
        # 把別人送來的封包讀掉（例如對方先起來的 WireGuard 握手），不然會塞在佇列裡
        sock.settimeout(0.5)
        try:
            sock.recvfrom(2048)
        except socket.timeout:
            pass
        except OSError:
            time.sleep(0.2)


# ---- conf ----
def cmd_conf(args):
    with open(args.mine, "r", encoding="utf-8-sig") as f:
        mine = json.load(f)
    peer = load_peer(args.peer)
    with open(args.private_key_file, "r", encoding="ascii") as f:
        private = f.read().strip()
    if not KEY_RE.match(private):
        print("CONF_RESULT: the private key file is not in the expected form")
        return 2
    port = int(mine["port"])
    routed, skipped = [], []
    if args.role == "host":
        address, allowed = HOST_TUNNEL_IP, [CLIENT_TUNNEL_IP + "/32"]
    else:
        address, allowed = CLIENT_TUNNEL_IP, [HOST_TUNNEL_IP + "/32"]
        avoid = set(x for x in re.split(r"[\s,]+", args.avoid or "") if valid_ipv4(x))
        for ip in peer["lan_ips"]:
            if ip in avoid or ipaddress.ip_address(ip) in EMULATOR_NET:
                skipped.append(ip)
            else:
                routed.append(ip)
                allowed.append(ip + "/32")
    lines = [
        "[Interface]",
        "PrivateKey = " + private,
        "ListenPort = %d" % port,
        "Address = %s/24" % address,
        "MTU = %d" % args.mtu,
        "",
        "[Peer]",
        "PublicKey = " + peer["public_key"],
        "AllowedIPs = " + ", ".join(allowed),
        "Endpoint = " + peer["endpoint"],
        "PersistentKeepalive = %d" % args.keepalive,
        "",
    ]
    fd = os.open(args.out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="ascii", newline="\n") as f:
        f.write("\n".join(lines))
    if args.routes_out:
        with open(args.routes_out, "w", encoding="utf-8", newline="\n") as f:
            json.dump({"routed": routed, "skipped": skipped, "peer_lan_ips": peer["lan_ips"]}, f)
    say("config written: %s (listen %d, address %s, peer at %s, keepalive %d s, mtu %d)" % (
        os.path.basename(args.out), port, address, mask_endpoint(peer["endpoint"]), args.keepalive, args.mtu))
    if args.role != "host":
        print("TUNNEL_ROUTES: %d host LAN address(es) go through the tunnel: %s" % (len(routed), " ".join(routed) or "none"))
        for ip in skipped:
            print("TUNNEL_ROUTE_SKIPPED: host LAN address %s collides with an address on this side" % ip)
    sys.stdout.flush()
    return 0


# ---- status / wait-handshake ----
def wg_field(args, field):
    rc, out, err = run_wg(args.wg, ["show", args.iface, field], sudo=args.sudo)
    if rc != 0:
        return None, err[:200]
    return out, ""


def handshake_age(args):
    """回傳距離上次握手的秒數；還沒握過手回傳 None；讀不到回傳 -1。"""
    out, _err = wg_field(args, "latest-handshakes")
    if out is None:
        return -1
    newest = 0
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[-1].isdigit():
            newest = max(newest, int(parts[-1]))
    return None if newest == 0 else max(0, int(time.time()) - newest)


def cmd_status(args):
    port, err = wg_field(args, "listen-port")
    if port is None:
        print("TUNNEL_STATUS: cannot read interface %s: %s" % (args.iface, err))
        return 1
    endpoints, _ = wg_field(args, "endpoints")
    transfer, _ = wg_field(args, "transfer")
    allowed, _ = wg_field(args, "allowed-ips")
    age = handshake_age(args)
    ep = "(none)"
    for line in (endpoints or "").splitlines():
        parts = line.split()
        if len(parts) >= 2:
            ep = mask_endpoint(parts[-1])
    rx = tx = 0
    for line in (transfer or "").splitlines():
        parts = line.split()
        if len(parts) >= 3 and parts[-1].isdigit() and parts[-2].isdigit():
            rx, tx = int(parts[-2]), int(parts[-1])
    ips = []
    for line in (allowed or "").splitlines():
        ips += line.split()[1:]
    hs = "never" if age is None else ("unreadable" if age < 0 else "%d s ago" % age)
    print("TUNNEL_STATUS: interface %s listen-port %s peer-endpoint %s latest-handshake %s received %d B sent %d B allowed-ips %s" % (
        args.iface, port, ep, hs, rx, tx, " ".join(ips) or "(none)"))
    return 0


def cmd_wait_handshake(args):
    start = time.time()
    while time.time() - start < args.timeout:
        age = handshake_age(args)
        if age is not None and age >= 0:
            print("TUNNEL_HANDSHAKE: yes, %.0f s after starting to wait" % (time.time() - start))
            return 0
        time.sleep(2)
    print("TUNNEL_HANDSHAKE: none within %d s" % args.timeout)
    return 3


# ---- probe ----
def cmd_probe(args):
    bad = 0
    for target in args.tcp:
        host, _, port = target.rpartition(":")
        t = time.time()
        try:
            s = socket.create_connection((host, int(port)), timeout=args.timeout)
            s.close()
            print("TCP_CHECK: %s open (%.0f ms)" % (target, (time.time() - t) * 1000))
        except Exception as e:  # noqa: BLE001
            bad += 1
            print("TCP_CHECK: %s not reachable (%s)" % (target, type(e).__name__))
    sys.stdout.flush()
    return 1 if bad else 0


# ---- fetch-url / done ----
URL_RE = re.compile(r"^http://(\d{1,3}(?:\.\d{1,3}){3}):(\d{1,5})/?\?token=([^&\s]+)$")


def agent_open(url, timeout, data=None):
    """直接連，不走環境裡設定的代理。"""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    req = urllib.request.Request(url, data=data, method="POST" if data is not None else "GET")
    with opener.open(req, timeout=timeout) as r:
        return r.read(8192)


def cmd_fetch_url(args):
    base = args.agent.rstrip("/")
    deadline = time.time() + args.wait
    body, last, tries = None, "", 0
    while body is None:
        tries += 1
        try:
            body = agent_open(base + "/direct-url", 10).decode("utf-8", "replace").strip()
        except Exception as e:  # noqa: BLE001
            last = type(e).__name__
            if time.time() >= deadline:
                break
            time.sleep(3)
    if body is None:
        print("DIRECT_URL_RESULT: the host agent at %s did not answer within %d s (%d tries, last error %s)" % (
            base, args.wait, tries, last))
        return 3
    m = URL_RE.match(body)
    if not m or not valid_ipv4(m.group(1)):
        print("DIRECT_URL_RESULT: the host agent answered, but not with a Direct URL (%d bytes)" % len(body))
        return 2
    ip, port, token = m.group(1), m.group(2), m.group(3)
    # 先請 Actions 把 token 遮掉，之後任何一步不小心印出來也看不到
    print("::add-mask::" + token)
    skipped = []
    if args.routes and os.path.exists(args.routes):
        try:
            with open(args.routes, "r", encoding="utf-8") as f:
                skipped = json.load(f).get("skipped", [])
        except Exception:  # noqa: BLE001
            skipped = []
    use = ip
    if ip in skipped or ipaddress.ip_address(ip) in EMULATOR_NET or not private_v4(ip):
        use = HOST_TUNNEL_IP
        print("TUNNEL_URL_REWRITTEN: the Direct URL names %s, which this side cannot route through the tunnel; using %s instead" % (ip, HOST_TUNNEL_IP))
    fd = os.open(args.out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="ascii", newline="\n") as f:
        f.write("http://%s:%s/?token=%s" % (use, port, token))
    print("DIRECT_URL_RESULT: fetched through the tunnel after %d tries (host %s, port %s, token %d characters, masked)" % (
        tries, use, port, len(token)))
    sys.stdout.flush()
    return 0


def cmd_done(args):
    base = args.agent.rstrip("/")
    note = (args.note or "")[:200].encode("utf-8", "replace")
    try:
        agent_open(base + "/done", 10, data=note)
        print("DONE_RESULT: the host agent was told this side is finished")
        return 0
    except Exception as e:  # noqa: BLE001
        print("DONE_RESULT: the host agent could not be reached (%s); the host stops at its own time limit" % type(e).__name__)
        return 1


def cmd_check_peer(args):
    # 同一個 run 重跑時，上一次的 artifact 還在；用寫入時間把舊檔擋掉（兩台機器的時鐘都對過時）
    d = load_peer(args.file)
    if d["role"] != args.role:
        say("TUNNEL_PEER_CHECK: the downloaded file is from role '%s', expected '%s'" % (d["role"], args.role))
        return 1
    age = int(time.time()) - d["written_at"]
    if age > args.max_age or age < -300:
        say("TUNNEL_PEER_CHECK: the downloaded file is stale (written %d s ago), waiting for a fresh one" % age)
        return 1
    say("TUNNEL_PEER_CHECK: ok (role %s, written %d s ago)" % (d["role"], age))
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)

    h = sub.add_parser("hold")
    h.add_argument("--role", choices=["host", "client"], required=True)
    h.add_argument("--port", type=int, required=True)
    h.add_argument("--out", required=True)
    h.add_argument("--peer-file", required=True)
    h.add_argument("--wg", default="wg")
    h.add_argument("--private-key-file", required=True)
    h.add_argument("--url-file", default="")
    h.add_argument("--keepalive", type=float, default=15.0)
    h.add_argument("--max-seconds", type=int, default=600)
    h.add_argument("--stun", action="append")
    h.set_defaults(fn=cmd_hold)

    c = sub.add_parser("conf")
    c.add_argument("--role", choices=["host", "client"], required=True)
    c.add_argument("--mine", required=True)
    c.add_argument("--peer", required=True)
    c.add_argument("--private-key-file", required=True)
    c.add_argument("--out", required=True)
    c.add_argument("--routes-out", default="")
    c.add_argument("--avoid", default="")
    c.add_argument("--mtu", type=int, default=1280)
    c.add_argument("--keepalive", type=int, default=5)
    c.set_defaults(fn=cmd_conf)

    for name, fn in (("status", cmd_status), ("wait-handshake", cmd_wait_handshake)):
        s = sub.add_parser(name)
        s.add_argument("--wg", default="wg")
        s.add_argument("--iface", required=True)
        s.add_argument("--sudo", action="store_true")
        if name == "wait-handshake":
            s.add_argument("--timeout", type=int, default=120)
        s.set_defaults(fn=fn)

    p = sub.add_parser("probe")
    p.add_argument("--tcp", action="append", required=True)
    p.add_argument("--timeout", type=float, default=5.0)
    p.set_defaults(fn=cmd_probe)

    u = sub.add_parser("fetch-url")
    u.add_argument("--agent", required=True)
    u.add_argument("--out", required=True)
    u.add_argument("--routes", default="")
    u.add_argument("--wait", type=int, default=120)
    u.set_defaults(fn=cmd_fetch_url)

    d = sub.add_parser("done")
    d.add_argument("--agent", required=True)
    d.add_argument("--note", default="")
    d.set_defaults(fn=cmd_done)

    k = sub.add_parser("check-peer")
    k.add_argument("--file", required=True)
    k.add_argument("--role", choices=["host", "client"], required=True)
    k.add_argument("--max-age", type=int, default=1500)
    k.set_defaults(fn=cmd_check_peer)

    args = ap.parse_args()
    try:
        return args.fn(args)
    except Exception as e:  # noqa: BLE001
        print("TUNNEL_ERROR: %s: %s" % (args.cmd, e))
        return 2


if __name__ == "__main__":
    sys.exit(main())
