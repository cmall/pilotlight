#!/usr/bin/env python3
"""Pilotlight agent for Linux: shares this machine's stats with Pilotlight.

Speaks the same protocol as the Mac app: TLS 1.2 with a pre-shared key derived
from the network key, carrying length-prefixed JSON. It only sends; nothing a
client says is ever read as a command. Needs Python 3.8+ and OpenSSL 1.1.1+.

The Windows agent (windows/pilotlight-windows.py) loads this file too, and
replaces the parts that read the machine.
"""
import ctypes
import ctypes.util
import glob
import hashlib
import http.client
import json
import os
import platform
import queue
import random
import re
import select
import signal
import socket
import struct
import subprocess
import sys
import threading
import time
import uuid
from collections import deque

VERSION = "1.8"
PLATFORM = "linux"
CONFIG = os.environ.get("PILOTLIGHT_CONFIG", "/etc/pilotlight/config.json")
STATE_DIR = os.environ.get("STATE_DIRECTORY", "/var/lib/pilotlight")
SAMPLE_INTERVAL = 2
MAX_CLIENTS = 32
CPUS = os.cpu_count() or 1
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
PAGE = os.sysconf("SC_PAGE_SIZE") if hasattr(os, "sysconf") else 4096
TICKS = os.sysconf("SC_CLK_TCK") if hasattr(os, "sysconf") else 100


def read(path, default=""):
    try:
        with open(path, errors="replace") as f:
            return f.read()
    except OSError:
        return default


# --- Encrypted connection -------------------------------------------------

def load_openssl():
    for name in ("libssl.so.3", "libssl.so.1.1", ctypes.util.find_library("ssl")):
        if name:
            try:
                return ctypes.CDLL(name)
            except OSError:
                pass
    sys.exit("Pilotlight needs OpenSSL (libssl), which wasn't found.")


class TLS:
    """TLS-PSK through OpenSSL itself: Python's ssl module only gained it in 3.13."""
    PSK_CALLBACK = ctypes.CFUNCTYPE(ctypes.c_uint, ctypes.c_void_p, ctypes.c_char_p,
                                    ctypes.POINTER(ctypes.c_ubyte), ctypes.c_uint)

    def __init__(self, network_key):
        lib = self.lib = load_openssl()
        for name, result, arguments in (
            ("TLS_server_method", ctypes.c_void_p, []),
            ("SSL_CTX_new", ctypes.c_void_p, [ctypes.c_void_p]),
            ("SSL_CTX_ctrl", ctypes.c_long, [ctypes.c_void_p, ctypes.c_int, ctypes.c_long, ctypes.c_void_p]),
            ("SSL_CTX_set_cipher_list", ctypes.c_int, [ctypes.c_void_p, ctypes.c_char_p]),
            ("SSL_CTX_set_options", ctypes.c_uint64, [ctypes.c_void_p, ctypes.c_uint64]),
            ("SSL_CTX_set_psk_server_callback", None, [ctypes.c_void_p, self.PSK_CALLBACK]),
            ("SSL_new", ctypes.c_void_p, [ctypes.c_void_p]),
            ("SSL_free", None, [ctypes.c_void_p]),
            ("SSL_set_fd", ctypes.c_int, [ctypes.c_void_p, ctypes.c_int]),
            ("SSL_accept", ctypes.c_int, [ctypes.c_void_p]),
            ("SSL_read", ctypes.c_int, [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]),
            ("SSL_write", ctypes.c_int, [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]),
            ("SSL_shutdown", ctypes.c_int, [ctypes.c_void_p]),
        ):
            function = getattr(lib, name)
            function.restype, function.argtypes = result, arguments
        psk = hashlib.pbkdf2_hmac("sha256", network_key.encode(), b"pulsewatch.network-key.v1", 200_000, 32)

        def give_key(_ssl, identity, out, limit):
            if identity != b"pulsewatch-v1" or limit < len(psk):
                return 0
            ctypes.memmove(out, psk, len(psk))
            return len(psk)

        self.callback = self.PSK_CALLBACK(give_key)  # Kept alive: OpenSSL holds only a pointer.
        self.ctx = lib.SSL_CTX_new(lib.TLS_server_method())
        tls12 = 0x0303
        lib.SSL_CTX_ctrl(self.ctx, 123, tls12, None)  # minimum version
        lib.SSL_CTX_ctrl(self.ctx, 124, tls12, None)  # maximum version
        # No session resumption: every connection must prove it has the current key.
        lib.SSL_CTX_set_options(self.ctx, 1 << 14)  # no tickets
        lib.SSL_CTX_ctrl(self.ctx, 44, 0, None)  # no session cache
        if lib.SSL_CTX_set_cipher_list(self.ctx, b"PSK-AES128-GCM-SHA256") != 1:
            sys.exit("This OpenSSL doesn't offer PSK-AES128-GCM-SHA256.")
        lib.SSL_CTX_set_psk_server_callback(self.ctx, self.callback)


def set_timeouts(sock):
    """Kernel timeouts, so the descriptor stays blocking for OpenSSL."""
    timeout = struct.pack("ll", 10, 0)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVTIMEO, timeout)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_SNDTIMEO, timeout)


class Client(threading.Thread):
    """One connected monitor. A single thread does all of its TLS."""

    def __init__(self, agent, sock):
        super().__init__(daemon=True)
        self.agent, self.sock = agent, sock
        self.outbox = queue.Queue(maxsize=200)
        self.ready = False

    def run(self):
        lib = self.agent.tls.lib
        self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        set_timeouts(self.sock)
        ssl = lib.SSL_new(self.agent.tls.ctx)
        try:
            lib.SSL_set_fd(ssl, self.sock.fileno())
            if lib.SSL_accept(ssl) != 1:
                return
            for message in self.agent.greeting():
                if not self.write(lib, ssl, frame(message)):
                    return
            self.ready = True
            scratch = ctypes.create_string_buffer(4096)
            while True:
                try:
                    if not self.write(lib, ssl, self.outbox.get(timeout=1)):
                        return
                except queue.Empty:
                    pass
                # Monitors never send anything: readable means they left.
                if select.select([self.sock], [], [], 0)[0] and lib.SSL_read(ssl, scratch, 4096) <= 0:
                    return
        except (OSError, ValueError):
            pass
        finally:
            lib.SSL_free(ssl)
            self.sock.close()
            self.agent.forget(self)

    @staticmethod
    def write(lib, ssl, data):
        for start in range(0, len(data), 1 << 20):
            part = data[start:start + (1 << 20)]
            if lib.SSL_write(ssl, part, len(part)) != len(part):
                return False
        return True

    def send(self, data):
        if self.ready:
            try:
                self.outbox.put_nowait(data)
            except queue.Full:
                pass  # A stalled client; its write will time out.


def frame(message):
    body = json.dumps(message, separators=(",", ":")).encode()
    return struct.pack(">I", len(body)) + body


def wire(kind, value):
    """The shape Swift's Codable gives an enum case with one unnamed value."""
    return {kind: {"_0": value}}


# --- What this machine is -------------------------------------------------

def os_name():
    for line in read("/etc/os-release").splitlines():
        if line.startswith("PRETTY_NAME="):
            return line.split("=", 1)[1].strip().strip('"')
    return "Linux"


def chip():
    text = read("/proc/cpuinfo")
    match = re.search(r"^model name\s*:\s*(.+)$", text, re.M)
    name = match.group(1) if match else platform.machine()
    return re.sub(r"\((R|TM|r|tm)\)|\bCPU\b|\bProcessor\b|@.*$|\d+-Core", "", name).replace("  ", " ").strip()


def model():
    board = read("/proc/device-tree/model").strip("\0\n ")
    if board:
        return board
    vendor = read("/sys/class/dmi/id/sys_vendor").strip()
    product = read("/sys/class/dmi/id/product_name").strip()
    junk = ("", "To Be Filled By O.E.M.", "System Product Name", "Default string")
    return " ".join(p for p in (vendor, product) if p not in junk) or "Linux " + platform.machine()


def meminfo():
    values = {}
    for line in read("/proc/meminfo").splitlines():
        name, _, rest = line.partition(":")
        values[name] = int(rest.split()[0]) * 1024 if rest.split() else 0
    return values


def boot_time():
    match = re.search(r"^btime (\d+)", read("/proc/stat"), re.M)
    return float(match.group(1)) if match else time.time()


def clock_offset():
    """What the clock says minus how long we've been on: jumps when the clock is set."""
    return time.time() - (time.clock_gettime(time.CLOCK_BOOTTIME) if hasattr(time, "CLOCK_BOOTTIME") else time.monotonic())


def local_address():
    """The address other machines at home use. Nothing is sent: UDP just picks a route."""
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        try:
            probe.connect(("192.0.2.1", 9))
            address = probe.getsockname()[0]
        except OSError:
            return None
    first, second = [int(p) for p in address.split(".")[:2]]
    return None if first == 127 or (first == 100 and 64 <= second <= 127) else address


def network_link():
    """The interface behind the default route: Wi-Fi or Ethernet, and how fast."""
    name = next((line.split()[0] for line in read("/proc/net/route").splitlines()[1:]
                 if line.split()[1] == "00000000" and not VIRTUAL.match(line.split()[0])), None)
    if not name:
        return None
    base = "/sys/class/net/" + name
    kind = "wifi" if os.path.exists(base + "/wireless") or os.path.exists(base + "/phy80211") else "ethernet"
    result = {"kind": kind, "interface": name}
    address = local_address()
    if address:
        result["address"] = address
    try:
        speed = int(read(base + "/speed", "0"))
        if speed > 0:
            result["speedMbps"] = speed
    except ValueError:
        pass
    return result


# SMBIOS case types: what the maker says it's in.
CASES = {"laptop": (8, 9, 10, 14, 31, 32), "handheld": (11,), "tablet": (30,), "server": (17, 23, 25, 28, 29),
         "mini": (35, 36), "desktop": (3, 4, 5, 6, 7, 13, 15, 16, 24)}


def form():
    """What sort of machine it is, if anything says."""
    if os.path.exists("/etc/synoinfo.conf") or os.path.exists("/etc/unraid-version") or os.path.isdir("/etc/ix-applications") \
            or "truenas" in read("/etc/version").lower() or os.path.exists("/etc/config/uLinux.conf"):
        return "nas"
    try:
        run = subprocess.run(["systemd-detect-virt"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=5)
        virtual = run.stdout.decode().strip()
    except (OSError, subprocess.SubprocessError):
        virtual = "none"
    if virtual not in ("", "none"):
        return "container" if virtual in ("lxc", "lxc-libvirt", "docker", "podman", "systemd-nspawn", "openvz", "wsl") else "vm"
    if read("/proc/device-tree/model"):
        return "board"
    return case_form(read("/sys/class/dmi/id/chassis_type").strip())


def case_form(number):
    return next((kind for kind, numbers in CASES.items() if str(number) in map(str, numbers)), None)


def is_portable():
    return bool(glob.glob("/sys/class/power_supply/BAT*"))


def disk():
    info = os.statvfs("/")
    return info.f_bavail * info.f_frsize, info.f_blocks * info.f_frsize


# --- Sampling -------------------------------------------------------------

VIRTUAL = re.compile(r"^(lo|docker|veth|br-|virbr|tailscale|tun|tap|wg|cni|flannel|cali|bond_masters|dummy|zt)")


class Sampler:
    def __init__(self):
        self.cpu = self.cpu_times()
        self.net = self.net_totals()
        self.at = time.monotonic()

    @staticmethod
    def cpu_times():
        fields = [int(v) for v in read("/proc/stat").split("\n", 1)[0].split()[1:9]]
        fields += [0] * (8 - len(fields))
        user, nice, system, idle, iowait, irq, softirq, steal = fields
        return user + nice, system + irq + softirq + steal, idle + iowait

    @staticmethod
    def net_totals():
        received = sent = 0
        for line in read("/proc/net/dev").splitlines()[2:]:
            name, _, rest = line.partition(":")
            fields = rest.split()
            if len(fields) >= 9 and not VIRTUAL.match(name.strip()):
                received += int(fields[0])
                sent += int(fields[8])
        return received, sent

    @staticmethod
    def pressure(memory):
        """1 normal, 2 warning, 4 critical: how much time tasks spend waiting for memory."""
        match = re.search(r"^full avg10=([\d.]+)", read("/proc/pressure/memory"), re.M)
        stalled = float(match.group(1)) if match else 0
        available = memory.get("MemAvailable", 0) / max(memory.get("MemTotal", 1), 1)
        if stalled > 20 or available < 0.02:
            return 4
        return 2 if stalled > 5 or available < 0.05 else 1

    @staticmethod
    def thermal():
        """Matches macOS's scale: 0 fine, 2 serious, 3 critical, from each zone's own limits."""
        worst = 0
        for zone in glob.glob("/sys/class/thermal/thermal_zone*"):
            try:
                now = int(read(zone + "/temp", "0"))
            except ValueError:
                continue
            for trip in glob.glob(zone + "/trip_point_*_type"):
                kind = read(trip).strip()
                try:
                    limit = int(read(trip.replace("_type", "_temp"), "0"))
                except ValueError:
                    continue
                if limit > 40_000 and now >= limit:
                    worst = max(worst, {"critical": 3, "hot": 2}.get(kind, 0))
        return worst

    def sample(self):
        now, cpu, net = time.monotonic(), self.cpu_times(), self.net_totals()
        spent = [max(0, a - b) for a, b in zip(cpu, self.cpu)]
        total, elapsed = sum(spent) or 1, max(now - self.at, 0.1)
        rates = [max(0, a - b) / elapsed for a, b in zip(net, self.net)]
        self.cpu, self.net, self.at = cpu, net, now
        memory = meminfo()
        size = memory.get("MemTotal", 0)
        return {
            "t": time.time(), "cpuUser": spent[0] / total, "cpuSystem": spent[1] / total,
            "memApp": max(0, size - memory.get("MemAvailable", 0)), "memWired": 0, "memCompressed": 0,
            "swapUsed": max(0, memory.get("SwapTotal", 0) - memory.get("SwapFree", 0)),
            "pressure": self.pressure(memory), "netIn": rates[0], "netOut": rates[1],
            "load1": os.getloadavg()[0], "diskFree": disk()[0], "thermal": self.thermal(),
        }


class Processes:
    """Top programs by CPU and memory, helpers folded into one entry."""

    def __init__(self):
        self.previous, self.names, self.at = {}, {}, time.monotonic()
        self.snapshot()

    def name(self, pid, start, comm):
        cached = self.names.get(pid)
        if cached and cached[0] == start:
            return cached[1], cached[2]
        arguments = [a for a in read("/proc/%s/cmdline" % pid).split("\0") if a]
        if not arguments:
            name, detail = "Linux kernel", "Kernel threads"
        else:
            detail = arguments[0]
            # Some daemons rewrite their arguments: "nginx: worker process".
            name = os.path.basename(detail.split(" ")[0]).rstrip(":") or comm
            if re.match(r"^(python|node|ruby|perl|java|bash|sh)[\d.]*$", name):
                script = next((a for a in arguments[1:] if not a.startswith("-")), None)
                if script and "/" in script:
                    name, detail = os.path.basename(script), script
        self.names[pid] = (start, name, detail)
        return name, detail

    def snapshot(self, limit=12):
        now = time.monotonic()
        elapsed = max(now - self.at, 0.1)
        groups, seen, count = {}, {}, 0
        for pid in filter(str.isdigit, os.listdir("/proc")):
            stat = read("/proc/%s/stat" % pid)
            end = stat.rfind(")")
            if end < 0:
                continue
            count += 1
            comm, fields = stat[stat.find("(") + 1:end], stat[end + 2:].split()
            used, start = int(fields[11]) + int(fields[12]), fields[19]
            before = self.previous.get(pid)
            cores = max(0, used - before[1]) / TICKS / elapsed if before and before[0] == start else 0
            seen[pid] = (start, used)
            pages = read("/proc/%s/statm" % pid).split()
            # Without shared pages, so a server's many workers don't count them many times.
            memory = max(0, int(pages[1]) - int(pages[2])) * PAGE if len(pages) > 2 else 0
            name, detail = self.name(pid, start, comm)
            group = groups.setdefault(name, {"name": name, "detail": detail, "pid": int(pid), "count": 0, "cpu": 0.0, "memory": 0})
            group["count"] += 1
            group["cpu"] += cores
            group["memory"] += memory
        self.previous, self.at = seen, now
        self.names = {pid: v for pid, v in self.names.items() if pid in seen}
        return self.top(groups, count, limit)

    @staticmethod
    def top(groups, count, limit):
        for group in groups.values():
            if group["count"] > 1:
                del group["pid"]
        everything = list(groups.values())
        by_cpu = [g for g in sorted(everything, key=lambda g: -g["cpu"])[:limit] if g["cpu"] >= 0.001]
        by_memory = sorted(everything, key=lambda g: -g["memory"])[:limit]
        top = {g["name"]: g for g in by_cpu + by_memory}
        return {"t": time.time(), "groups": sorted(top.values(), key=lambda g: -g["cpu"]), "processCount": count,
                "hiddenCount": 0, "hiddenCPU": 0, "visibleMemory": sum(g["memory"] for g in everything)}


class UnixHTTP(http.client.HTTPConnection):
    def __init__(self, path):
        super().__init__("localhost", timeout=8)
        self.path = path

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect(self.path)


class Docker:
    DENIED = "Docker is running, but the pilotlight user isn't in the docker group."
    SOCKETS = ("/var/run/docker.sock", "/run/podman/podman.sock")

    def __init__(self):
        self.previous = {}

    @classmethod
    def find(cls):
        return next((p for p in cls.SOCKETS if os.path.exists(p)), None)

    connect = staticmethod(UnixHTTP)

    @classmethod
    def get(cls, path, url):
        connection = cls.connect(path)
        try:
            connection.request("GET", url)
            response = connection.getresponse()
            body = response.read()
            if response.status != 200:
                raise OSError("HTTP %d" % response.status)
            return json.loads(body)
        finally:
            connection.close()

    def snapshot(self):
        now = time.time()
        path = self.find()
        if not path:
            return {"t": now, "problem": "Docker isn't installed or isn't running.", "containers": []}
        try:
            version = self.get(path, "/version")
            listing = self.get(path, "/containers/json?all=1")
        except PermissionError:
            return {"t": now, "engine": "Docker", "problem": self.DENIED, "containers": []}
        except (OSError, ValueError, http.client.HTTPException) as error:
            return {"t": now, "problem": "Docker isn't answering: %s" % error, "containers": []}
        containers, seen = [], {}
        for item in listing:
            full = item["Id"]
            container = {
                "id": full[:12], "name": (item.get("Names") or [full[:12]])[0].lstrip("/"), "image": item.get("Image", ""),
                "state": item.get("State", "unknown"), "status": item.get("Status", ""), "created": item.get("Created", 0),
            }
            if container["state"] == "running":
                try:
                    self.measure(self.get(path, "/containers/%s/stats?stream=false&one-shot=true" % full), full, container, seen)
                except (OSError, ValueError, http.client.HTTPException):
                    pass
            containers.append(container)
        self.previous = seen
        containers.sort(key=lambda c: (c["state"] != "running", c["name"].lower()))
        name = (version.get("Platform") or {}).get("Name") or "Docker"
        return {"t": now, "engine": "%s · Engine %s" % (name, version.get("Version", "?")), "containers": containers}

    def measure(self, stats, full, container, seen):
        now = time.monotonic()
        used = ((stats.get("cpu_stats") or {}).get("cpu_usage") or {}).get("total_usage", 0)
        memory = stats.get("memory_stats") or {}
        if "usage" in memory:
            detail = memory.get("stats") or {}
            container["memory"] = max(0, memory["usage"] - detail.get("inactive_file", detail.get("total_inactive_file", 0)))
            container["memoryLimit"] = memory.get("limit", 0)
        networks = (stats.get("networks") or {}).values()
        received, sent = sum(n["rx_bytes"] for n in networks), sum(n["tx_bytes"] for n in networks)
        before = self.previous.get(full)
        if before and now - before[0] > 0.5:
            elapsed = now - before[0]
            container["cpu"] = max(0, used - before[1]) / (elapsed * 1e9)
            container["netIn"] = max(0, received - before[2]) / elapsed
            container["netOut"] = max(0, sent - before[3]) / elapsed
        seen[full] = (now, used, received, sent)


def tailscale(program="tailscale"):
    try:
        output = subprocess.run([program, "status", "--json", "--peers=false"], stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, timeout=8, creationflags=NO_WINDOW).stdout
    except FileNotFoundError:
        return {"state": "notInstalled", "warnings": []}
    except (OSError, subprocess.SubprocessError):
        return {"state": "stopped", "warnings": []}
    try:
        status = json.loads(output)
    except ValueError:
        return {"state": "stopped", "warnings": []}
    me, backend = status.get("Self") or {}, status.get("BackendState")
    state = {"Running": "offline" if me.get("Online") is False else "connected", "Starting": "offline",
             "NeedsLogin": "needsLogin", "NeedsMachineAuth": "needsLogin"}.get(backend, "stopped")
    result = {"state": state, "warnings": (status.get("Health") or [])[:3] if state in ("connected", "offline") else []}
    if status.get("TailscaleIPs"):
        result["address"] = status["TailscaleIPs"][0]
    if me.get("DNSName"):
        result["dnsName"] = me["DNSName"].rstrip(".")
    if status.get("Version"):
        result["version"] = status["Version"].split("-")[0]
    client = status.get("ClientVersion") or {}
    if not client.get("RunningLatest") and client.get("LatestVersion"):
        result["update"] = client["LatestVersion"]
    match = re.match(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)", me.get("KeyExpiry") or "")
    if match:
        import calendar
        expiry = calendar.timegm(time.strptime(match.group(1), "%Y-%m-%dT%H:%M:%S"))
        if expiry > 0:
            result["keyExpiry"] = expiry
    return result


# --- Internet --------------------------------------------------------------

class Internet:
    """Is it up, how far away is it, and how fast."""
    TARGETS = ("1.1.1.1", "8.8.8.8", "9.9.9.9")
    HOST = "speed.cloudflare.com"

    def __init__(self, config, changed):
        self.changed = changed
        self.interval = float(config.get("speedTestHours", 6)) * 3600
        self.path = os.path.join(STATE_DIR, "internet.json")
        try:
            saved = json.loads(read(self.path, "{}"))
        except ValueError:
            saved = {}
        now = time.time()
        self.health = {
            "t": now, "hasLocalNetwork": True, "since": now, "outages": saved.get("outages", []),
            "latency": [p for p in saved.get("latency", []) if p["t"] > now - 86400], "speedTests": saved.get("speedTests", []),
            "speedTestsEnabled": self.interval > 0, "isSpeedTester": self.interval > 0, "speedTestRunning": False,
        }
        for outage in self.health["outages"]:
            outage.setdefault("end", outage["start"])  # Still open when we stopped: nobody knows when it ended.
        last = self.health["speedTests"][-1]["t"] if self.health["speedTests"] else 0
        if self.interval > 0:
            self.health["nextSpeedTest"] = max(now + random.uniform(300, 900), last + self.interval)
        self.failures, self.failing_since, self.minute = 0, None, []
        self.offset = clock_offset()

    def connect_time(self):
        best = None
        for target in self.TARGETS:
            start = time.monotonic()
            try:
                socket.create_connection((target, 443), timeout=3).close()
            except OSError:
                continue
            taken = (time.monotonic() - start) * 1000
            best = min(best or taken, taken)
        return best

    def check(self):
        health, latency = self.health, self.connect_time()
        self.follow_clock()
        now = time.time()
        health["t"], health["hasLocalNetwork"] = now, network_link() is not None
        if latency is None:
            health.pop("latencyMs", None)
            self.failures += 1
            self.failing_since = self.failing_since or now
            if self.failures >= 2 and health.get("isUp") is not False:
                health.update(isUp=False, since=self.failing_since)
                if health["hasLocalNetwork"]:
                    health["outages"] = (health["outages"] + [{"id": new_id(), "start": self.failing_since}])[-200:]
        else:
            health["latencyMs"], self.failures, self.failing_since = latency, 0, None
            if health.get("isUp") is not True:
                for outage in health["outages"]:
                    outage.setdefault("end", now)
                health.update(isUp=True, since=now)
        self.minute.append(latency)
        if len(self.minute) >= 2:
            good = [m for m in self.minute if m is not None]
            point = {"t": now}
            if good:
                point["ms"] = sum(good) / len(good)
            health["latency"] = [p for p in health["latency"] if p["t"] > now - 86400] + [point]
            self.minute = []
            self.save()
        self.changed(json.loads(json.dumps(health)))
        if health.get("isUp") and health.get("nextSpeedTest", now + 1) <= now:
            health["nextSpeedTest"] = now + self.interval
            self.test_speed()

    def follow_clock(self):
        """Without this, a Pi that starts with yesterday's time logs a day-long outage."""
        offset = clock_offset()
        step, self.offset = offset - self.offset, offset
        if abs(step) < 30:
            return
        if self.failing_since:
            self.failing_since += step
        self.health["since"] += step
        for outage in self.health["outages"]:
            if "end" not in outage:
                outage["start"] += step

    def save(self):
        try:
            with open(self.path + ".new", "w") as f:
                json.dump({k: self.health[k] for k in ("outages", "latency", "speedTests")}, f)
            os.replace(self.path + ".new", self.path)
        except OSError as error:
            print("Can't save %s: %s" % (self.path, error), file=sys.stderr)

    def test_speed(self):
        self.health["speedTestRunning"] = True
        self.changed(json.loads(json.dumps(self.health)))
        down, up = self.measure(self.download), self.measure(self.upload)
        self.health["speedTestRunning"] = False
        if down and up:
            result = {"id": new_id(), "t": time.time(), "download": down, "upload": up}
            if self.health.get("latencyMs"):
                result["latencyMs"] = self.health["latencyMs"]
            self.health["speedTests"] = (self.health["speedTests"] + [result])[-500:]
            self.save()
        self.changed(json.loads(json.dumps(self.health)))

    def measure(self, transfer, workers=6, warmup=2.0, length=8.0):
        """Bits per second across several connections, ignoring the slow start."""
        counts, stop, problems = [0] * workers, threading.Event(), []

        def work(index):
            connection = http.client.HTTPSConnection(self.HOST, timeout=10)
            try:
                while not stop.is_set():
                    transfer(connection, counts, index, stop)
            except (OSError, http.client.HTTPException) as error:
                if not stop.is_set():
                    problems.append(error)
            finally:
                connection.close()

        threads = [threading.Thread(target=work, args=(i,), daemon=True) for i in range(workers)]
        for thread in threads:
            thread.start()
        time.sleep(warmup)
        before, start = sum(counts), time.monotonic()
        time.sleep(length)
        moved, elapsed = sum(counts) - before, time.monotonic() - start
        stop.set()
        for thread in threads:
            thread.join(12)
        if not moved:
            print("Speed test failed: %r" % (problems[:1] or "nothing arrived"), file=sys.stderr, flush=True)
        return moved * 8 / elapsed

    @staticmethod
    def download(connection, counts, index, stop):
        connection.request("GET", "/__down?bytes=25000000", headers={"User-Agent": "speed-test"})
        response = connection.getresponse()
        if response.status != 200:
            raise http.client.HTTPException("HTTP %d" % response.status)
        while not stop.is_set():
            data = response.read(1 << 16)
            if not data:
                return
            counts[index] += len(data)

    @staticmethod
    def upload(connection, counts, index, stop, size=10_000_000):
        connection.putrequest("POST", "/__up")
        for name, value in (("User-Agent", "speed-test"), ("Content-Type", "application/octet-stream"), ("Content-Length", str(size))):
            connection.putheader(name, value)
        connection.endheaders()
        block, sent = bytes(1 << 16), 0
        while sent < size:
            if stop.is_set():
                raise http.client.HTTPException("done")
            part = block[:size - sent]
            connection.send(part)
            sent += len(part)
            counts[index] += len(part)
        response = connection.getresponse()
        response.read()
        if response.status != 200:
            raise http.client.HTTPException("HTTP %d" % response.status)


def new_id():
    return str(uuid.uuid4()).upper()


# --- Restarts -------------------------------------------------------------

class Restarts:
    """Tells a normal restart from a crash or power cut."""

    def __init__(self):
        self.path = os.path.join(STATE_DIR, "state.json")
        try:
            saved = json.loads(read(self.path, "{}"))
        except ValueError:
            saved = {}
        self.events, self.boot = saved.get("events", []), boot_time()
        boot_id = read("/proc/sys/kernel/random/boot_id").strip()
        if saved.get("bootID") and saved["bootID"] != boot_id:
            if saved.get("ending") == "shutdown":
                kind, detail = "cleanRestart", "Restarted or shut down normally."
            elif saved.get("ending") == "stopped":
                kind, detail = "restartUnknown", "Pilotlight wasn't running when this machine went down, so it can't tell whether the shutdown was normal."
            else:
                kind, detail = "unexpectedRestart", "This machine went down without a normal shutdown: a kernel panic, power loss or forced restart."
            self.events.append({"id": str(uuid.uuid4()).upper(), "date": self.boot, "downSince": saved.get("lastAlive", self.boot),
                                "kind": kind, "detail": detail})
            self.events = self.events[-50:]
        self.boot_id = boot_id
        self.save()

    def follow_clock(self):
        """A Raspberry Pi starts with the time it had when it stopped, until the
        internet tells it better. Returns how far the start moved, if it did."""
        boot = boot_time()
        step = boot - self.boot
        if abs(step) < 5:
            return 0
        for event in self.events:
            if event["date"] == self.boot:
                event["date"] = boot
        self.boot = boot
        self.save()
        return step

    def save(self, ending=None):
        temporary = self.path + ".new"
        try:
            os.makedirs(STATE_DIR, exist_ok=True)
            with open(temporary, "w") as f:
                json.dump({"bootID": self.boot_id, "lastAlive": time.time(), "ending": ending, "events": self.events}, f)
                f.flush()
                os.fsync(f.fileno())
            os.replace(temporary, self.path)
        except OSError as error:
            print("Can't save %s: %s" % (self.path, error), file=sys.stderr)

    def leaving(self):
        try:
            state = subprocess.run(["systemctl", "is-system-running"], stdout=subprocess.PIPE, timeout=3).stdout.decode().strip()
        except (OSError, subprocess.SubprocessError):
            state = ""
        self.save("shutdown" if state == "stopping" else "stopped")


# --- Putting it together --------------------------------------------------

def average(samples):
    result = dict(samples[-1])
    for key in ("cpuUser", "cpuSystem", "netIn", "netOut", "load1"):
        result[key] = sum(s[key] for s in samples) / len(samples)
    for key in ("memApp", "swapUsed"):
        result[key] = sum(s[key] for s in samples) // len(samples)
    for key in ("pressure", "thermal"):
        result[key] = max(s[key] for s in samples)
    return result


class Agent:
    def __init__(self, config):
        self.config = config
        self.tls = TLS(config["networkKey"])
        self.lock = threading.Lock()
        self.clients = set()
        self.restarts = Restarts()
        self.form = form()
        self.fine, self.coarse, self.bucket, self.minute = deque(maxlen=1800), deque(maxlen=1440), [], None
        self.latest = {}

    def hello(self):
        memory = meminfo()
        address = (self.latest.get("tailscale") or {}).get("address")
        result = {
            "protocolVersion": 1, "agentID": self.config["agentID"], "name": self.config.get("name") or socket.gethostname().split(".")[0],
            "model": model(), "chip": chip(), "osVersion": os_name(), "cpuCount": CPUS, "memoryTotal": memory.get("MemTotal", 0),
            "diskTotal": disk()[1], "bootTime": self.restarts.boot, "appVersion": VERSION, "platform": PLATFORM,
            "portable": is_portable(), "bootID": self.restarts.boot_id, "addresses": [address] if address else [],
        }
        if self.form:
            result["form"] = self.form
        return result

    def trend(self, points=40):
        now, step = time.time(), 3600 / points
        buckets = [[] for _ in range(points)]
        for sample in self.fine:
            index = int((sample["t"] - (now - 3600)) / step)
            if 0 <= index < points:
                buckets[index].append(sample)
        means = [average(b) if b else None for b in buckets]
        return {"end": now, "interval": step,
                "cpu": [m and round(m["cpuUser"] + m["cpuSystem"], 3) for m in means],
                "memory": [m and m["memApp"] for m in means],
                "network": [m and round(m["netIn"] + m["netOut"]) for m in means]}

    def greeting(self):
        # Small things first and the history last: widgets hang up after the trend.
        with self.lock:
            messages = [wire("hello", self.hello()), wire("events", self.restarts.events)]
            if self.fine:
                messages.append(wire("sample", self.fine[-1]))
            messages += [wire(kind, value) for kind, value in self.latest.items() if value]
            messages += [wire("trend", self.trend()), {"history": {"fine": list(self.fine), "coarse": list(self.coarse)}}]
            return messages

    def broadcast(self, kind, value):
        with self.lock:
            if kind != "sample":
                self.latest[kind] = value
            clients = list(self.clients)
        if clients:
            data = frame(wire(kind, value))
            for client in clients:
                client.send(data)

    def forget(self, client):
        with self.lock:
            self.clients.discard(client)

    def record(self, sample):
        with self.lock:
            self.fine.append(sample)
            minute = int(sample["t"] // 60)
            if self.minute not in (None, minute) and self.bucket:
                self.coarse.append(average(self.bucket))
                self.bucket = []
            self.minute = minute
            self.bucket.append(sample)

    def sample_forever(self):
        sampler, processes, tick = Sampler(), Processes(), 0
        following = time.monotonic()
        while True:
            following = max(following + SAMPLE_INTERVAL, time.monotonic())
            time.sleep(max(0, following - time.monotonic()))
            sample = sampler.sample()
            self.record(sample)
            self.broadcast("sample", sample)
            if tick % 3 == 0:
                self.broadcast("processes", processes.snapshot())
            if tick % 5 == 0:
                self.follow_clock()
            if tick % 30 == 0:
                self.restarts.save()
            tick += 1

    def follow_clock(self):
        step = self.restarts.follow_clock()
        if not step:
            return
        if abs(step) > 30:
            with self.lock:
                # The last sample may already have the right time.
                # By identity: the last minute is in two of these lists.
                for sample in {id(s): s for s in [*self.fine, *self.coarse, *self.bucket]}.values():
                    if step < 0 or sample["t"] < time.time() - step / 2:
                        sample["t"] += step
        self.broadcast_only(wire("hello", self.hello()))
        self.broadcast_only(wire("events", self.restarts.events))

    def broadcast_only(self, message):
        with self.lock:
            clients = list(self.clients)
        for client in clients:
            client.send(frame(message))

    def watch_docker(self):
        """On its own thread: a slow Docker mustn't hold up anything else."""
        docker, tick = Docker(), 0
        while True:
            containers = docker.snapshot()
            if containers.get("engine") or tick % 10 == 0:
                self.broadcast("docker", containers)
            tick += 1
            time.sleep(6)

    def watch_network(self):
        while True:
            status = tailscale()
            if status != self.latest.get("tailscale"):
                self.broadcast("tailscale", status)
            link = network_link()
            if link and link != self.latest.get("link"):
                self.broadcast("link", link)
            time.sleep(60)

    def watch_internet(self):
        internet = Internet(self.config, lambda health: self.broadcast("internet", health))
        if "--test-speed" in sys.argv:
            internet.health["nextSpeedTest"] = 0
        while True:
            internet.check()
            time.sleep(30)

    def serve(self):
        port = int(self.config.get("port", 52741))
        try:
            listener = socket.create_server(("", port), family=socket.AF_INET6, dualstack_ipv6=True)
        except (OSError, ValueError):
            listener = socket.create_server(("", port))
        print("Sharing as “%s” on port %d" % (self.hello()["name"], port), flush=True)
        while True:
            sock, _ = listener.accept()
            client = Client(self, sock)
            with self.lock:
                full = len(self.clients) >= MAX_CLIENTS
                if not full:
                    self.clients.add(client)
            if full:
                sock.close()
            else:
                client.start()


def start(agent):
    def essential(work):
        try:
            work()
        except BaseException:
            import traceback
            traceback.print_exc()
            os._exit(1)  # systemd starts it again

    for work in (agent.sample_forever, agent.watch_docker, agent.watch_network, agent.watch_internet, agent.serve):
        threading.Thread(target=essential, args=(work,), daemon=True).start()


def load_config():
    try:
        with open(CONFIG) as f:
            return json.load(f)
    except (OSError, ValueError) as error:
        sys.exit("Can't read %s: %s. Run the installer first." % (CONFIG, error))


def main():
    agent = Agent(load_config())

    def leave(*_):
        agent.restarts.leaving()
        os._exit(0)

    signal.signal(signal.SIGTERM, leave)
    signal.signal(signal.SIGINT, leave)

    start(agent)
    while True:
        signal.pause()


if __name__ == "__main__":
    main()
