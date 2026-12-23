"""Checks a running agent from outside: python test.py [host] (network key "test-key"). Needs Python 3.13."""
import hashlib
import json
import socket
import ssl
import struct
import sys
import time

HOST = sys.argv[1] if len(sys.argv) > 1 else "localhost"


def connect(key):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
    context.maximum_version = ssl.TLSVersion.TLSv1_2
    context.set_ciphers("PSK-AES128-GCM-SHA256")
    psk = hashlib.pbkdf2_hmac("sha256", key.encode(), b"pulsewatch.network-key.v1", 200_000, 32)
    context.set_psk_client_callback(lambda _hint: ("pulsewatch-v1", psk))
    return context.wrap_socket(socket.create_connection((HOST, 52741), timeout=15))


def messages(seconds):
    stream, end = connect("test-key").makefile("rb"), time.time() + seconds
    while time.time() < end:
        yield json.loads(stream.read(struct.unpack(">I", stream.read(4))[0]))


seen, samples = {}, []
for message in messages(20):
    (kind, value), = message.items()
    if kind == "sample":
        samples.append(value["_0"])
    else:
        seen[kind] = value.get("_0", value)

hello, last = seen["hello"], samples[-1]
print("hello", json.dumps(hello))
print("sample", json.dumps(last), len(samples))
print("processes", seen["processes"]["processCount"],
      [(g["name"], g["count"], round(g["cpu"], 2), g["memory"] >> 20) for g in seen["processes"]["groups"]])
for kind in ("docker", "tailscale", "link", "events"):
    print(kind, json.dumps(seen.get(kind))[:500])
internet = seen.get("internet", {})
print("internet", {k: internet.get(k) for k in ("isUp", "latencyMs", "speedTests", "nextSpeedTest")})

assert hello["platform"] == "windows" and hello["name"] and hello["model"] and hello["chip"]
assert hello["osVersion"].startswith("Windows")
assert hello["memoryTotal"] > 1 << 30 and hello["diskTotal"] > 1 << 30
assert 0 < time.time() - hello["bootTime"] < 86400 * 365
assert len(samples) >= 8
assert 0 < last["memApp"] < hello["memoryTotal"] and last["diskFree"] > 0
assert any(s["cpuUser"] + s["cpuSystem"] > 0 for s in samples) and all(s["cpuUser"] + s["cpuSystem"] <= 1.001 for s in samples)
names = {g["name"] for g in seen["processes"]["groups"]}
assert "Host Process for Windows Services" in names, names
assert any(s["netIn"] + s["netOut"] > 0 for s in samples)
assert seen["processes"]["processCount"] > 20
assert seen["link"]["kind"] in ("ethernet", "wifi") and seen["link"]["address"]
assert {"docker", "tailscale", "events", "trend", "history"} <= set(seen)
assert internet["isUp"]
if "--speed" in sys.argv:
    if not internet["speedTests"]:
        # Cloudflare turns away GitHub's machines when many of them ask at once.
        print("internet: no speed test result; see the output below")
if "--event" in sys.argv:
    assert seen["events"][-1]["kind"] == sys.argv[sys.argv.index("--event") + 1], seen["events"]

try:
    wrong = connect("wrong")
    data = wrong.recv(1)
    raise SystemExit("A wrong key got %d bytes" % len(data)) if data else ConnectionError
except (OSError, ssl.SSLError):
    print("A wrong key is refused")
