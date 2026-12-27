"""Pilotlight agent for Windows: shares this PC's stats with Pilotlight.

The protocol, history, internet checks and speed tests are the Linux agent's
(installed next to this file as pilotlight-agent.py). This file replaces the
parts that read the machine, with calls to Windows itself. It runs as LOCAL
SERVICE, an account with few rights, and only ever sends.
"""
import ctypes
import glob
import http.client
import importlib.util
import json
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import threading
import time
import uuid
import winreg
from ctypes import wintypes as w

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(os.environ.get("ProgramData", r"C:\ProgramData"), "Pilotlight")
os.environ.setdefault("PILOTLIGHT_CONFIG", os.path.join(DATA, "config.json"))
os.environ.setdefault("STATE_DIRECTORY", os.path.join(DATA, "state"))

spec = importlib.util.spec_from_file_location("pilotlight_agent", os.path.join(HERE, "pilotlight-agent.py"))
core = importlib.util.module_from_spec(spec)
spec.loader.exec_module(core)

kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
ntdll = ctypes.WinDLL("ntdll")
iphlpapi = ctypes.WinDLL("iphlpapi")
powrprof = ctypes.WinDLL("powrprof")


def registry(path, name, default=None):
    try:
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, path) as key:
            return winreg.QueryValueEx(key, name)[0]
    except OSError:
        return default


def system_information(kind, size=1 << 16):
    """NtQuerySystemInformation: what Task Manager reads, in one call for everything."""
    needed = w.ULONG(0)
    while True:
        buffer = ctypes.create_string_buffer(size)
        status = ntdll.NtQuerySystemInformation(kind, buffer, size, ctypes.byref(needed)) & 0xFFFFFFFF
        if status == 0:
            return buffer
        if status != 0xC0000004 or size > 1 << 28:  # anything but "too small"
            return None
        size = max(size * 2, needed.value + (1 << 16))


def unix_time(filetime):
    return filetime / 1e7 - 11644473600


# --- Encrypted connection -------------------------------------------------

def load_openssl():
    folder = os.path.dirname(sys.executable)
    os.add_dll_directory(folder)
    # On ARM the names end in -arm64.
    crypto, ssl = (glob.glob(os.path.join(folder, name + "-3*.dll")) for name in ("libcrypto", "libssl"))
    if not crypto or not ssl:
        sys.exit("OpenSSL is missing from %s. Run the installer again." % folder)
    ctypes.CDLL(crypto[0])
    return ctypes.CDLL(ssl[0])


def set_timeouts(sock):
    for option in (0x1006, 0x1005):  # SO_RCVTIMEO, SO_SNDTIMEO: milliseconds here
        sock.setsockopt(socket.SOL_SOCKET, option, struct.pack("I", 10_000))


# --- What this machine is -------------------------------------------------

def os_name():
    path = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion"
    name, build = registry(path, "ProductName", "Windows"), int(registry(path, "CurrentBuildNumber", "0"))
    if build >= 22000:
        name = name.replace("Windows 10", "Windows 11")  # Windows 11 still calls itself 10 here.
    return " ".join(p for p in (name, registry(path, "DisplayVersion", "")) if p)


def chip():
    name = registry(r"HARDWARE\DESCRIPTION\System\CentralProcessor\0", "ProcessorNameString", "") or ""
    return " ".join(re.sub(r"\((R|TM|r|tm)\)|\bCPU\b|\bProcessor\b|@.*$|\d+-Core", "", name).split())


def model():
    path = r"HARDWARE\DESCRIPTION\System\BIOS"
    vendor, product = (registry(path, "SystemManufacturer", "") or "").strip(), (registry(path, "SystemProductName", "") or "").strip()
    if vendor.upper() == "LENOVO":  # Its product name is a part number.
        product = (registry(path, "SystemVersion", "") or "").strip() or product
    junk = ("", "to be filled by o.e.m.", "system manufacturer", "system product name", "default string")
    if product.lower() in junk:  # Built from parts: the motherboard is the best name there is.
        vendor, product = (registry(path, "BaseBoardManufacturer", "") or "").strip(), (registry(path, "BaseBoardProduct", "") or "").strip()
    parts = [p for p in (vendor, product) if p.lower() not in junk]
    if len(parts) == 2 and parts[1].lower().startswith(parts[0].split()[0].lower()):
        parts = parts[1:]
    return " ".join(parts) or "Windows PC"


def case_number():
    """The case type, from the tables the maker put in the firmware."""
    provider = 0x52534D42  # "RSMB"
    size = kernel32.GetSystemFirmwareTable(provider, 0, None, 0)
    table = ctypes.create_string_buffer(size or 1)
    kernel32.GetSystemFirmwareTable(provider, 0, table, size)
    data = table.raw[8:]
    while len(data) > 6:
        kind, length = data[0], data[1]
        if kind == 3:
            return data[5] & 0x7F
        end = data.find(b"\0\0", length)  # Its strings, up to an empty one.
        if end < 0 or length < 4:
            break
        data = data[end + 2:]
    return None


def form():
    return core.case_form(case_number())


class MemoryStatus(ctypes.Structure):
    _fields_ = [("length", w.DWORD), ("load", w.DWORD)] + [(n, ctypes.c_uint64) for n in (
        "total", "available", "commit_limit", "commit_free", "virtual", "virtual_free", "extended")]


def meminfo():
    status = MemoryStatus(length=ctypes.sizeof(MemoryStatus))
    kernel32.GlobalMemoryStatusEx(ctypes.byref(status))
    return {"MemTotal": status.total, "MemAvailable": status.available}


def page_file_used():
    buffer = system_information(18)
    used = offset = 0
    while buffer:
        following, _, in_use = struct.unpack_from("<III", buffer, offset)
        used += in_use * core.PAGE
        if not following:
            break
        offset += following
    return used


def boot_time():
    buffer = system_information(3, 48)  # SystemTimeOfDayInformation
    if buffer:
        return unix_time(struct.unpack_from("<q", buffer, 0)[0])
    kernel32.GetTickCount64.restype = ctypes.c_uint64
    return time.time() - kernel32.GetTickCount64() / 1000


def is_portable():
    return powrprof.PowerDeterminePlatformRoleEx(2) in (2, 8)  # mobile, slate


def disk():
    usage = shutil.disk_usage(os.environ.get("SystemDrive", "C:") + "\\")
    return usage.free, usage.total


# --- Network --------------------------------------------------------------

class Interface(ctypes.Structure):
    """MIB_IF_ROW2"""
    _fields_ = [
        ("luid", ctypes.c_uint64), ("index", w.ULONG), ("guid", ctypes.c_byte * 16), ("alias", w.WCHAR * 257),
        ("description", w.WCHAR * 257), ("address_length", w.ULONG), ("address", ctypes.c_byte * 32),
        ("permanent_address", ctypes.c_byte * 32), ("mtu", w.ULONG), ("type", w.ULONG), ("tunnel", ctypes.c_int),
        ("media", ctypes.c_int), ("physical", ctypes.c_int), ("access", ctypes.c_int), ("direction", ctypes.c_int),
        ("flags", ctypes.c_ubyte), ("status", ctypes.c_int), ("admin_status", ctypes.c_int), ("connected", ctypes.c_int),
        ("network", ctypes.c_byte * 16), ("connection", ctypes.c_int), ("send_speed", ctypes.c_uint64),
        ("receive_speed", ctypes.c_uint64), ("in_octets", ctypes.c_uint64), ("in_counts", ctypes.c_uint64 * 8),
        ("out_octets", ctypes.c_uint64), ("out_counts", ctypes.c_uint64 * 8),
    ]

    @property
    def is_real(self):
        """A network card, not a tunnel, a virtual switch or a filter on top of a card."""
        return bool(self.flags & 1) and not self.flags & 2 and self.type in (6, 71)


def interfaces():
    table = ctypes.c_void_p()
    if iphlpapi.GetIfTable2(ctypes.byref(table)) != 0:
        return []
    try:
        count = ctypes.cast(table, ctypes.POINTER(w.ULONG))[0]
        rows = ctypes.cast(table.value + 8, ctypes.POINTER(Interface))
        return [Interface.from_buffer_copy(rows[i]) for i in range(count)]
    finally:
        iphlpapi.FreeMibTable(table)


def network_link():
    """The interface behind the default route: Wi-Fi or Ethernet, and how fast."""
    up = {i.index: i for i in interfaces() if i.status == 1}
    best = w.DWORD(0)
    target = struct.unpack("<I", socket.inet_aton("192.0.2.1"))[0]
    if iphlpapi.GetBestInterface(w.DWORD(target), ctypes.byref(best)) != 0:
        return None
    found = up.get(best.value)
    if found is None or found.type not in (6, 71):  # A VPN: look for the card under it.
        found = next((i for i in up.values() if i.is_real), None)
    if found is None:
        return None
    result = {"kind": "wifi" if found.type == 71 else "ethernet", "interface": found.alias}
    address = core.local_address()
    if address:
        result["address"] = address
    if 0 < found.receive_speed < 1 << 62:
        result["speedMbps"] = round(found.receive_speed / 1e6, 1)
    return result


# --- Sampling -------------------------------------------------------------

class QueueLength:
    """Threads waiting for a processor, from the performance counters."""

    def __init__(self):
        self.pdh = None
        try:
            pdh = ctypes.WinDLL("pdh")
            query, self.counter = ctypes.c_void_p(), ctypes.c_void_p()
            if pdh.PdhOpenQueryW(None, None, ctypes.byref(query)) == 0 and pdh.PdhAddEnglishCounterW(
                    query, r"\System\Processor Queue Length", None, ctypes.byref(self.counter)) == 0:
                self.pdh, self.query = pdh, query
        except (OSError, AttributeError):
            pass

    def read(self):
        class Value(ctypes.Structure):
            _fields_ = [("status", w.DWORD), ("value", ctypes.c_double)]
        value = Value()
        if self.pdh and self.pdh.PdhCollectQueryData(self.query) == 0 and self.pdh.PdhGetFormattedCounterValue(
                self.counter, 0x200, None, ctypes.byref(value)) == 0:
            return value.value
        return 0


class Sampler(core.Sampler):
    def __init__(self):
        self.queue, self.load = QueueLength(), None
        super().__init__()

    @staticmethod
    def cpu_times():
        idle, kernel, user = ctypes.c_uint64(), ctypes.c_uint64(), ctypes.c_uint64()
        kernel32.GetSystemTimes(ctypes.byref(idle), ctypes.byref(kernel), ctypes.byref(user))
        return user.value, max(0, kernel.value - idle.value), idle.value  # Kernel time includes idle.

    @staticmethod
    def net_totals():
        real = [i for i in interfaces() if i.is_real]
        return sum(i.in_octets for i in real), sum(i.out_octets for i in real)

    @staticmethod
    def pressure(memory):
        available = memory["MemAvailable"] / max(memory["MemTotal"], 1)
        return 4 if available < 0.02 else 2 if available < 0.05 else 1

    @staticmethod
    def thermal():
        return 0  # Few PCs tell Windows, and not in a way that can be trusted.

    def sample(self):
        """Windows has no load average. This is Unix's: work running or waiting, over a minute."""
        now, cpu, net = time.monotonic(), self.cpu_times(), self.net_totals()
        spent = [max(0, a - b) for a, b in zip(cpu, self.cpu)]
        total, elapsed = sum(spent) or 1, max(now - self.at, 0.1)
        rates = [max(0, a - b) / elapsed for a, b in zip(net, self.net)]
        self.cpu, self.net, self.at = cpu, net, now
        work = (spent[0] + spent[1]) / total * core.CPUS + self.queue.read()
        self.load = work if self.load is None else self.load + (work - self.load) * min(1, elapsed / 60)
        memory = meminfo()
        return {
            "t": time.time(), "cpuUser": spent[0] / total, "cpuSystem": spent[1] / total,
            "memApp": memory["MemTotal"] - memory["MemAvailable"], "memWired": 0, "memCompressed": 0,
            "swapUsed": page_file_used(), "pressure": self.pressure(memory), "netIn": rates[0], "netOut": rates[1],
            "load1": self.load, "diskFree": disk()[0], "thermal": self.thermal(),
        }


version = ctypes.WinDLL("version")


def drives():
    """Kernel names for drives: {"\\Device\\HarddiskVolume3": "C:"}"""
    found, buffer = {}, ctypes.create_unicode_buffer(1024)
    for letter in "ABCDEFGHIJKLMNOPQRSTUVWXYZ":
        if kernel32.QueryDosDeviceW(letter + ":", buffer, 1024):
            found[buffer.value] = letter + ":"
    return found


def program_path(pid):
    """Without opening the process, which needs more rights than we have."""
    text = ctypes.create_unicode_buffer(1024)
    # A process ID and a UNICODE_STRING for the answer.
    request = ctypes.create_string_buffer(struct.pack("<QHH4xQ", pid, 0, 2046, ctypes.addressof(text)))
    if ntdll.NtQuerySystemInformation(88, request, 24, None) & 0xFFFFFFFF:
        return None
    path = text.value
    for device, letter in drives().items():
        if path.startswith(device + "\\"):
            return letter + path[len(device):]
    return path or None


def description(path):
    """What Task Manager calls it: "Google Chrome" for chrome.exe."""
    size = version.GetFileVersionInfoSizeW(path, None)
    if not size:
        return None
    data, value, length = ctypes.create_string_buffer(size), ctypes.c_void_p(), w.UINT()
    if not version.GetFileVersionInfoW(path, 0, size, data):
        return None
    if not version.VerQueryValueW(data, r"\VarFileInfo\Translation", ctypes.byref(value), ctypes.byref(length)) or length.value < 4:
        return None
    language, page = struct.unpack("<HH", ctypes.string_at(value, 4))
    if not version.VerQueryValueW(data, r"\StringFileInfo\%04x%04x\FileDescription" % (language, page),
                                  ctypes.byref(value), ctypes.byref(length)) or not length.value:
        return None
    return ctypes.wstring_at(value, length.value).split("\0")[0].strip() or None


class Processes(core.Processes):
    SPECIAL = {"System": "Windows kernel", "Registry": "Windows kernel", "Secure System": "Windows kernel",
               "Memory Compression": "Compressed memory"}

    def __init__(self):
        self.descriptions = {}
        super().__init__()

    def name(self, pid, start, image):
        cached = self.names.get(pid)
        if cached and cached[0] == start:
            return cached[1], cached[2]
        path = program_path(pid)
        if pid == os.getpid():
            name = "Pilotlight"
        elif image in self.SPECIAL:
            name = self.SPECIAL[image]
        else:
            name = None
            if path:
                if path not in self.descriptions:
                    self.descriptions[path] = description(path)
                name = self.descriptions[path]
            # "Host Process for Windows Services" and the like; keep them short.
            name = (name if name and len(name) <= 40 else None) or re.sub(r"\.exe$", "", image, flags=re.I)
        self.names[pid] = (start, name, path or image)
        return name, path or image

    def snapshot(self, limit=12):
        now, buffer = time.monotonic(), system_information(5, 1 << 19)
        elapsed, groups, seen, count, offset = max(now - self.at, 0.1), {}, {}, 0, 0
        base = ctypes.addressof(buffer) if buffer else 0
        while buffer:
            following, _, memory = struct.unpack_from("<IIq", buffer, offset)
            start, user, kernel = struct.unpack_from("<qqq", buffer, offset + 32)
            length, _, text = struct.unpack_from("<HH4xQ", buffer, offset + 56)
            pid = struct.unpack_from("<Q", buffer, offset + 80)[0]
            if pid:  # 0 is the idle "process"
                # The name points into our own buffer.
                inside = base <= text and text + length <= base + len(buffer)
                image = ctypes.wstring_at(text, length // 2) if length and inside else "Process %d" % pid
                count += 1
                used, before = user + kernel, self.previous.get(pid)
                cores = max(0, used - before[1]) / 1e7 / elapsed if before and before[0] == start else 0
                seen[pid] = (start, used)
                name, detail = self.name(pid, start, image)
                group = groups.setdefault(name, {"name": name, "detail": detail, "pid": pid, "count": 0, "cpu": 0.0, "memory": 0})
                group["count"] += 1
                group["cpu"] += cores
                group["memory"] += max(0, memory)
            if not following:
                break
            offset += following
        self.previous, self.at = seen, now
        self.names = {pid: v for pid, v in self.names.items() if pid in seen}
        return self.top(groups, count, limit)


# --- Docker ---------------------------------------------------------------

class PipeHTTP(http.client.HTTPConnection):
    """HTTP over a named pipe, which Python opens like a file."""

    class Pipe:
        def __init__(self, path):
            self.file = open(path, "r+b", buffering=0)

        def sendall(self, data):
            self.file.write(data)

        def makefile(self, *_args, **_kwargs):
            return self.file

        def close(self):
            pass  # The response still reads from it, and closes it.

    def __init__(self, path):
        super().__init__("localhost")
        self.path = path

    def connect(self):
        self.sock = self.Pipe(self.path)


class Docker(core.Docker):
    PIPE = r"\\.\pipe\docker_engine"
    DENIED = "Docker is running, but it only answers administrators and members of docker-users. Run the Pilotlight installer again."

    @staticmethod
    def find():
        try:
            return Docker.PIPE if "docker_engine" in os.listdir(r"\\.\pipe" + "\\") else None
        except OSError:
            return None

    @staticmethod
    def connect(path):
        return PipeHTTP(path)


# --- Tailscale ------------------------------------------------------------

def tailscale():
    folder = registry(r"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\tailscale-ipn.exe", "Path") \
        or os.path.join(os.environ.get("ProgramFiles", r"C:\Program Files"), "Tailscale")
    program = os.path.join(folder, "tailscale.exe")
    if not os.path.exists(program):
        return {"state": "notInstalled", "warnings": []}
    result = core_tailscale(program)
    if result["state"] == "stopped" and not result.get("address"):
        # While someone's signed in, Tailscale may only answer them. Its address says enough.
        address = tailscale_address()
        if address:
            result = {"state": "connected", "warnings": [], "address": address}
    return result


def tailscale_address():
    try:
        found = {i[4][0] for i in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET)}
    except OSError:
        return None
    for address in found:
        first, second = [int(p) for p in address.split(".")[:2]]
        if first == 100 and 64 <= second <= 127:
            return address
    return None


# --- Restarts -------------------------------------------------------------

def system_events(query, limit=1):
    """The newest matching entries in Windows's System log, as XML."""
    try:
        return subprocess.run(["wevtutil", "qe", "System", "/q:" + query, "/f:xml", "/rd:true", "/c:%d" % limit],
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=20, creationflags=core.NO_WINDOW
                              ).stdout.decode("utf-8", "replace")
    except (OSError, subprocess.SubprocessError):
        return ""


class Restarts(core.Restarts):
    """Windows writes down how it went down. Its log is more certain than what we saw."""

    def __init__(self):
        self.path = os.path.join(core.STATE_DIR, "state.json")
        try:
            saved = json.loads(core.read(self.path, "{}"))
        except ValueError:
            saved = {}
        self.events, self.boot = saved.get("events", []), boot_time()
        # Counts up at every start.
        self.boot_id = str(registry(r"SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters",
                                    "BootId") or int(self.boot / 60))
        if saved.get("bootID") == self.boot_id:
            self.boot = saved.get("boot", self.boot)  # Setting the clock doesn't move it.
        elif saved.get("bootID"):
            kind, detail = self.classify()
            self.events.append({"id": core.new_id(), "date": self.boot, "downSince": saved.get("lastAlive", self.boot),
                                "kind": kind, "detail": detail})
            self.events = self.events[-50:]
        self.save()

    def follow_clock(self):
        return 0  # A PC's clock keeps running while it's off.

    def classify(self):
        # Windows writes these in its first moments; give it time to.
        time.sleep(max(0, min(45, self.boot + 45 - time.time())))
        age = int((time.time() - self.boot + 120) * 1000)
        recent = "TimeCreated[timediff(@SystemTime) <= %d]" % age
        for _ in range(4):
            crash = system_events("*[System[Provider[@Name='Microsoft-Windows-Kernel-Power'] and EventID=41 and %s]]" % recent)
            if crash:
                code = re.search(r"<Data Name=['\"]BugcheckCode['\"]>(\d+)</Data>", crash)
                if code and int(code.group(1)):
                    return "unexpectedRestart", "Windows crashed with a blue screen (stop code 0x%X)." % int(code.group(1))
                return "unexpectedRestart", "This PC went down without a normal shutdown: a power cut, a freeze or a forced restart."
            if system_events("*[System[Provider[@Name='EventLog'] and EventID=6008 and %s]]" % recent):
                return "unexpectedRestart", "Windows reported that the previous shutdown was unexpected."
            # 6005: the log has started, so what's missing now would have been there.
            if system_events("*[System[Provider[@Name='EventLog'] and EventID=6005 and %s]]" % recent):
                return "cleanRestart", "Restarted or shut down normally." + self.reason()
            time.sleep(5)
        return "restartUnknown", "Windows's log doesn't say how it went down."

    @staticmethod
    def reason():
        """Who asked for it: Windows Update, say."""
        event = system_events("*[System[Provider[@Name='User32'] and EventID=1074 and TimeCreated[timediff(@SystemTime) <= 604800000]]]")
        program = re.search(r"<Data Name=['\"]param1['\"]>([^<]*)</Data>", event)
        updating = program and re.search(r"TrustedInstaller|MoUsoCoreWorker|UsoClient|usocoreworker|wuauclt", program.group(1), re.I)
        return " Windows Update asked for it." if updating else ""

    def save(self, ending=None):
        temporary = self.path + ".new"
        try:
            os.makedirs(core.STATE_DIR, exist_ok=True)
            with open(temporary, "w") as f:
                json.dump({"bootID": self.boot_id, "boot": self.boot, "lastAlive": time.time(), "events": self.events}, f)
                f.flush()
                os.fsync(f.fileno())
            os.replace(temporary, self.path)
        except OSError as error:
            print("Can't save %s: %s" % (self.path, error), file=sys.stderr)


# --- Sleep ----------------------------------------------------------------

def watch_sleep(agent):
    """Says goodbye before sleeping, so a sleeping PC isn't taken for a crashed one."""
    callback_type = ctypes.WINFUNCTYPE(w.ULONG, ctypes.c_void_p, w.ULONG, ctypes.c_void_p)

    def changed(_context, kind, _setting):
        if kind == 4:  # PBT_APMSUSPEND
            with agent.lock:
                clients = list(agent.clients)
            for client in clients:
                client.send(core.frame({"asleep": {}}))
            time.sleep(1.5)  # Windows waits for us, for about two seconds.
        return 0

    class Parameters(ctypes.Structure):
        _fields_ = [("callback", callback_type), ("context", ctypes.c_void_p)]

    parameters, handle = Parameters(callback_type(changed), None), ctypes.c_void_p()
    if powrprof.PowerRegisterSuspendResumeNotification(2, ctypes.byref(parameters), ctypes.byref(handle)) != 0:
        print("Can't watch for sleep", file=sys.stderr)
    return parameters  # Kept alive: Windows holds only a pointer.


# --- Being found ----------------------------------------------------------

def advertise(config):
    """Bonjour, through Windows's own multicast DNS (Windows 10 and later)."""
    try:
        dnsapi = ctypes.WinDLL("dnsapi")
        construct = dnsapi.DnsServiceConstructInstance
    except (OSError, AttributeError):
        return None
    callback_type = ctypes.WINFUNCTYPE(None, w.DWORD, ctypes.c_void_p, ctypes.c_void_p)

    class Request(ctypes.Structure):
        _fields_ = [("version", w.ULONG), ("interface", w.ULONG), ("instance", ctypes.c_void_p), ("callback", callback_type),
                    ("context", ctypes.c_void_p), ("credentials", w.HANDLE), ("unicast", w.BOOL)]

    def registered(status, _context, _instance):
        print("Visible on the local network" if status == 0 else "Can't be found automatically (%d)" % status, flush=True)

    # Dots would read as separate labels.
    label = str(config.get("name") or socket.gethostname()).replace("\\", "").replace(".", "-")[:60]
    keys, values = (w.LPCWSTR * 1)("id"), (w.LPCWSTR * 1)(config["agentID"])
    construct.restype = ctypes.c_void_p
    construct.argtypes = [w.LPCWSTR, w.LPCWSTR, ctypes.c_void_p, ctypes.c_void_p, w.WORD, w.WORD, w.WORD, w.DWORD,
                          ctypes.POINTER(w.LPCWSTR), ctypes.POINTER(w.LPCWSTR)]
    instance = construct(label + "._pulsewatch._tcp.local", socket.gethostname() + ".local", None, None,
                         int(config.get("port", 52741)), 0, 0, 1, keys, values)
    if not instance:
        return None
    request = Request(1, 0, instance, callback_type(registered), None, None, False)
    status = dnsapi.DnsServiceRegister(ctypes.byref(request), None)
    if status != 9506:  # DNS_REQUEST_PENDING
        print("Can't be found automatically (%d)" % status, flush=True)
    return request


# --- Putting it together --------------------------------------------------

core_tailscale = core.tailscale
for replacement in (load_openssl, set_timeouts, os_name, chip, model, meminfo, boot_time, form, is_portable, disk, network_link,
                    Sampler, Processes, Docker, tailscale, Restarts):
    setattr(core, replacement.__name__, replacement)
core.PLATFORM = "windows"


def main():
    log = os.path.join(core.STATE_DIR, "agent.log")
    if "--console" not in sys.argv:
        os.makedirs(core.STATE_DIR, exist_ok=True)
        if os.path.exists(log) and os.path.getsize(log) > 1 << 20:
            os.replace(log, log + ".old")
        sys.stdout = sys.stderr = open(log, "a", buffering=1, encoding="utf-8")
        print(time.strftime("%Y-%m-%d %H:%M:%S"), "Starting", core.VERSION)
    try:
        config = core.load_config()
        agent = core.Agent(config)
    except Exception as error:
        print("Can't start: %r" % error)
        raise
    kept = [watch_sleep(agent), advertise(config)]
    core.start(agent)
    while kept:
        time.sleep(3600)


if __name__ == "__main__":
    main()
