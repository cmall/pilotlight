"""Asks the local network for Pilotlight machines, as a Mac would."""
import socket
import struct
import sys
import time

name = b"".join(bytes([len(p)]) + p for p in (b"_pulsewatch", b"_tcp", b"local")) + b"\0"
question = struct.pack(">6H", 0, 0, 1, 0, 0, 0) + name + struct.pack(">HH", 12, 0x8001)  # PTR, answer to me
address = socket.gethostbyname(socket.gethostname())
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton(address))
    s.bind((address, 0))
    s.settimeout(1)
    end = time.time() + 12
    while time.time() < end:
        s.sendto(question, ("224.0.0.251", 5353))
        try:
            data = s.recv(9000)
        except OSError:
            continue
        if b"_pulsewatch" in data and struct.unpack(">H", data[6:8])[0]:
            print("Found:", data[12:])
            sys.exit()
sys.exit("Nobody answered")
