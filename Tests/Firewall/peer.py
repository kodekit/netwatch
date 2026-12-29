#!/usr/bin/env python3
"""A pretend remote computer on its own network interface, reachable as 10.66.0.2 and fd66::2.

Answers any TCP connection, echoes UDP, and with a port number as argument also opens a connection
from 10.66.0.2 to that port on this Mac every second, and from fd66::2 to the port after it. Calls are repeated once. CI machines have no IPv6 and nobody to call them.
"""
import fcntl, os, select, socket, struct, subprocess, sys, time

CTLIOCGINFO, UTUN_OPT_IFNAME = 0xC0644E03, 2


def checksum(data):
    data += b"\0" * (len(data) % 2)
    total = sum(struct.unpack(f"!{len(data) // 2}H", data))
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return ~total & 0xFFFF


def packet(source, destination, segment):
    pseudo = source + destination + struct.pack("!II", len(segment), 6)
    segment = segment[:16] + struct.pack("!H", checksum(pseudo + segment)) + segment[18:]
    if len(source) == 16:
        return b"\0\0\0\x1e" + struct.pack("!IHBB", 0x60000000, len(segment), 6, 64) + source + destination + segment
    header = struct.pack("!BBHHHBBH", 0x45, 0, 20 + len(segment), 0, 0, 64, 6, 0) + source + destination
    return b"\0\0\0\x02" + header[:10] + struct.pack("!H", checksum(header)) + header[12:] + segment


def tcp(source_port, destination_port, sequence, acknowledged, flags):
    return struct.pack("!HHIIBBHHH", source_port, destination_port, sequence, acknowledged & 0xFFFFFFFF, 0x50, flags, 65535, 0, 0)


tunnel = socket.socket(socket.PF_SYSTEM, socket.SOCK_DGRAM, 2)
info = fcntl.ioctl(tunnel, CTLIOCGINFO, struct.pack("I96s", 0, b"com.apple.net.utun_control"))
tunnel.connect((struct.unpack("I96s", info)[0], 0))
name = tunnel.getsockopt(2, UTUN_OPT_IFNAME, 32).split(b"\0")[0].decode()
subprocess.check_call(["ifconfig", name, "inet", "10.66.0.1", "10.66.0.2", "up"])
subprocess.check_call(["ifconfig", name, "inet6", "fd66::1", "prefixlen", "64"])
subprocess.call(["route", "-n", "add", "-inet6", "fd66::2", "-interface", name], stdout=subprocess.DEVNULL)
print("peer on", name, flush=True)

target, calls, next_call = int(sys.argv[1]) if len(sys.argv) > 1 else 0, 0, 0
while True:
    if target and time.time() > next_call:
        next_call, calls = time.time() + 1, calls + 1
        port = 40000 + calls // 2 # Like a real caller, tries again after a second.
        tunnel.send(packet(socket.inet_aton("10.66.0.2"), socket.inet_aton("10.66.0.1"), tcp(port, target, 1, 0, 2)))
        tunnel.send(packet(socket.inet_pton(socket.AF_INET6, "fd66::2"), socket.inet_pton(socket.AF_INET6, "fd66::1"), tcp(port, target + 1, 1, 0, 2)))
    if not select.select([tunnel], [], [], 0.2)[0]:
        continue
    data = tunnel.recv(4096)[4:]
    if data[0] >> 4 == 4:
        size, kind, source, destination = (data[0] & 15) * 4, data[9], data[12:16], data[16:20]
    else:
        size, kind, source, destination = 40, data[6], data[8:24], data[24:40]
    segment = data[size:]
    if kind == 17:
        # Swapping both ends leaves the checksum unchanged.
        family = b"\0\0\0\x02" if size == 20 else b"\0\0\0\x1e"
        start = size - 2 * len(source)
        good = checksum(source + destination + struct.pack("!II", len(segment), 17) + segment) == 0
        print("udp", socket.inet_ntop(socket.AF_INET if size == 20 else socket.AF_INET6, source), "checksum", "ok" if good else "BAD", flush=True)
        tunnel.send(family + data[:start] + destination + source + segment[2:4] + segment[:2] + segment[4:])
    elif kind == 6:
        ours, theirs = struct.unpack("!HH", segment[:4])
        sequence, flags = struct.unpack("!I", segment[4:8])[0], segment[13]
        good = checksum(source + destination + struct.pack("!II", len(segment), 6) + segment) == 0
        if flags & 0x12 == 2:
            print("tcp", socket.inet_ntop(socket.AF_INET if size == 20 else socket.AF_INET6, source), "checksum", "ok" if good else "BAD", flush=True)
            tunnel.send(packet(destination, source, tcp(theirs, ours, 7, sequence + 1, 0x12)))
        elif flags & 0x12 == 0x12:
            print("call answered from port", ours, flush=True)
            tunnel.send(packet(destination, source, tcp(theirs, ours, 2, sequence + 1, 0x10)))
        elif len(segment) > (segment[12] >> 4) * 4:
            tunnel.send(packet(destination, source, tcp(theirs, ours, 8, sequence + len(segment) - (segment[12] >> 4) * 4, 0x10)))
