#!/usr/bin/env python3
"""商店截图用的本地 Komari 演示面板：返回虚构服务器，避免截图露出真实机器。

用法：python3 tools/appstore-screenshots/fake_komari.py [端口，默认 25774] [证书.pem 私钥.key]
App 要求探针用 HTTPS：用自签根证书签发 localhost 证书，再用
`xcrun simctl keychain <UDID> add-root-cert 根证书.pem` 只让截图用的模拟器信任，
模拟器里添加探针，地址填 https://localhost:25774 即可。
"""

import json
import math
import random
import ssl
import sys
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

GB = 1024 ** 3
NOW = datetime.now(timezone.utc)

# 名称, 地区, 核数, 内存 GB, 硬盘 GB, CPU%, 内存%, 硬盘%, 价格, 周期(天), 到期(天后), 流量上限 GB, 已用 GB, 在线
SERVERS = [
    ("HK-Lite", "🇭🇰", 2, 2, 40, 12, 41, 35, 4.99, 30, 85, 1000, 210, True),
    ("JP-Tokyo", "🇯🇵", 4, 8, 80, 38, 62, 48, 12, 30, 194, 2000, 640, True),
    ("SG-01", "🇸🇬", 2, 4, 60, 91, 77, 66, 6, 30, 40, 1000, 380, True),
    ("US-LAX", "🇺🇸", 1, 1, 20, 7, 28, 22, 10.5, 365, 15, 500, 72, True),
    ("DE-FRA", "🇩🇪", 4, 6, 120, 22, 54, 71, 5, 30, 120, 2000, 1260, True),
    ("KR-Seoul", "🇰🇷", 2, 2, 30, 18, 46, 40, 8, 30, 60, 300, 95, True),
    ("UK-LON", "🇬🇧", 2, 4, 50, 9, 33, 27, 3.5, 30, 230, 1000, 150, True),
    ("NL-AMS", "🇳🇱", 1, 1, 15, 0, 0, 30, 2, 30, 9, 500, 41, False),
]


def uuid(i):
    return f"{i:08d}-0000-4000-8000-{i:012d}"


def iso(t):
    return t.strftime("%Y-%m-%dT%H:%M:%S.000000000Z")


def nodes():
    data = []
    for i, (name, region, cores, mem, disk, _, _, _, price, cycle, expire, limit, _, _) in enumerate(SERVERS, 1):
        data.append({
            "uuid": uuid(i), "name": name, "cpu_name": "AMD EPYC 7B13", "virtualization": "kvm", "arch": "amd64",
            "cpu_cores": cores, "cpu_physical_cores": cores, "os": "Debian GNU/Linux 13", "kernel_version": "6.12.0",
            "gpu_name": "None", "region": region, "mem_total": mem * GB, "swap_total": 0, "disk_total": disk * GB,
            "weight": i, "price": price, "billing_cycle": cycle, "auto_renewal": True, "currency": "$",
            "expired_at": iso(NOW + timedelta(days=expire)), "group": "", "tags": "", "hidden": False,
            "traffic_limit": limit * GB, "traffic_limit_type": "max",
            "created_at": iso(NOW - timedelta(days=200)), "updated_at": iso(NOW),
        })
    return {"status": "success", "message": "", "data": data}


def status(i, row, t, jitter=0.0):
    _, _, _, mem, disk, cpu, ram, disk_pct, _, _, _, _, used, online = row
    cpu_now = max(0.3, cpu + jitter * (8 if cpu < 80 else 4))
    return {
        "client": uuid(i), "time": iso(t), "cpu": cpu_now, "gpu": 0,
        "ram": int(mem * GB * ram / 100), "ram_total": mem * GB, "swap": 0, "swap_total": 0,
        "load": round(cpu_now / 50, 2), "load5": round(cpu / 60, 2), "load15": round(cpu / 70, 2), "temp": 0,
        "disk": int(disk * GB * disk_pct / 100), "disk_total": disk * GB,
        "net_in": random.randint(20_000, 900_000), "net_out": random.randint(20_000, 900_000),
        "net_total_up": int(used * GB * 0.45), "net_total_down": int(used * GB * 0.55),
        "traffic_up": 0, "traffic_down": 0, "process": 120, "connections": 180, "connections_udp": 6,
        "online": online, "uptime": 3_600_000, "ping": {},
    }


def latest():
    result = {uuid(i): status(i, row, NOW, random.uniform(-.3, .3)) for i, row in enumerate(SERVERS, 1)}
    return {"jsonrpc": "2.0", "id": 1, "result": result}


def records(node_id, hours):
    i = next((n for n in range(1, len(SERVERS) + 1) if uuid(n) == node_id), None)
    if i is None:
        return {"status": "success", "data": {"count": 0, "has_gpu_data": False, "records": []}}
    row = SERVERS[i - 1]
    steps = max(12, min(240, hours * 20))
    recs = []
    for k in range(steps):
        t = NOW - timedelta(hours=hours) + timedelta(hours=hours) * k / steps
        wave = math.sin(k / 5 + i) * 0.6 + random.uniform(-.4, .4)
        recs.append(status(i, row, t, wave))
    return {"status": "success", "data": {"count": len(recs), "has_gpu_data": False, "records": recs}}


PUBLIC = {"status": "success", "data": {
    "cors_origin_check_enabled": False, "description": "NS Connect 演示探针", "private_site": False,
    "record_enabled": True, "record_preserve_time": 24, "sitename": "NS Demo", "theme": "default"}}


class Handler(BaseHTTPRequestHandler):
    def _send(self, payload):
        body = json.dumps(payload, ensure_ascii=False).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urlparse(self.path)
        query = parse_qs(url.query)
        if url.path == "/api/version":
            self._send({"status": "success", "data": {"version": "1.1.0", "hash": "demo"}})
        elif url.path == "/api/public":
            self._send(PUBLIC)
        elif url.path == "/api/nodes":
            self._send(nodes())
        elif url.path == "/api/records/load":
            self._send(records(query.get("uuid", [""])[0], int(query.get("hours", ["1"])[0] or 1)))
        else:
            self.send_error(404)

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if urlparse(self.path).path == "/api/rpc2":
            self._send(latest())
        else:
            self.send_error(404)


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 25774
    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    scheme = "http"
    if len(sys.argv) > 3:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(sys.argv[2], sys.argv[3])
        server.socket = context.wrap_socket(server.socket, server_side=True)
        scheme = "https"
    print(f"Komari 演示面板：{scheme}://localhost:{port}")
    server.serve_forever()
