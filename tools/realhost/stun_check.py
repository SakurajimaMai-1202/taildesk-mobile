#!/usr/bin/env python3
"""從同一個 UDP socket 問兩台公開的 STUN 伺服器，看這台機器出去的對外位址。

兩台回的埠一樣，表示對外對應跟目的地無關，兩台雲端機器之間才有機會直接打通 UDP。
只印結果，不改任何設定。"""
import os
import socket
import struct
import sys

SERVERS = [("stun.l.google.com", 19302), ("stun.cloudflare.com", 3478), ("stun1.l.google.com", 19302)]
MAGIC = 0x2112A442


def ask(sock, host, port):
    txid = os.urandom(12)
    try:
        addr = (socket.gethostbyname(host), port)
        sock.sendto(struct.pack("!HHI", 1, 0, MAGIC) + txid, addr)
        data, _ = sock.recvfrom(1500)
    except OSError as e:
        return f"{host}: no answer ({e})"
    if len(data) < 20 or data[8:20] != txid:
        return f"{host}: unexpected answer"
    pos = 20
    while pos + 4 <= len(data):
        typ, ln = struct.unpack("!HH", data[pos:pos + 4])
        val = data[pos + 4:pos + 4 + ln]
        if typ in (0x0020, 0x0001) and len(val) >= 8 and val[1] == 1:
            p = struct.unpack("!H", val[2:4])[0]
            ip = val[4:8]
            if typ == 0x0020:
                p ^= MAGIC >> 16
                ip = struct.pack("!I", struct.unpack("!I", ip)[0] ^ MAGIC)
            return (host, socket.inet_ntoa(ip), p)
        pos += 4 + ln + ((4 - ln % 4) % 4)
    return f"{host}: no mapped address in answer"


def main():
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("0.0.0.0", 0))
    sock.settimeout(4)
    print("local port:", sock.getsockname()[1])
    seen = []
    for host, port in SERVERS:
        r = ask(sock, host, port)
        if isinstance(r, tuple):
            # 對外 IP 只印前兩段，夠判斷是不是同一個
            ip = ".".join(r[1].split(".")[:2]) + ".x.x"
            print(f"{r[0]}: mapped {ip} port {r[2]}")
            seen.append((r[1], r[2]))
        else:
            print(r)
    if len(seen) >= 2:
        same = len(set(seen)) == 1
        print("STUN_RESULT:", "same mapping for every server" if same else "mapping differs per server")
        print("STUN_PORT_PRESERVED:", all(p == sock.getsockname()[1] for _, p in seen))
    else:
        print("STUN_RESULT: not enough answers")
    return 0


if __name__ == "__main__":
    sys.exit(main())
