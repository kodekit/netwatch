# Temporary: finds out how pf and macOS treat marked and injected IPv6 packets. CI only, run as root.
import fcntl, os, select, socket, struct, subprocess, sys, time
sys.argv = sys.argv[:1]
def sh(c, i=None):
    r = subprocess.run(c, shell=True, input=i, text=True, capture_output=True); return (r.stdout + r.stderr).strip()
peer = subprocess.Popen(["python3", "-u", "Tests/Firewall/peer.py"], stdout=open("/tmp/peer.log", "w")); time.sleep(3)
def heard(): return open("/tmp/peer.log").read().count("fd66::1")
H = socket.socket(socket.PF_SYSTEM, socket.SOCK_DGRAM, 2)
info = fcntl.ioctl(H, 0xC0644E03, struct.pack("I96s", 0, b"com.apple.net.utun_control"))
H.connect((struct.unpack("I96s", info)[0], 0))
h = H.getsockopt(2, 2, 32).split(b"\0")[0].decode()
sh(f"ifconfig {h} inet 10.255.77.1 10.255.77.2 mtu 1500 up"); sh(f"ifconfig {h} inet6 fe80::4e57%{h} prefixlen 64")
A = "com.apple/netwatch"
def rules(t): print("  load:", sh(f"pfctl -a {A} -f - 2>&1 | grep -i -E 'error|syntax'", t + "\n") or "ok")
def counters():
    out = sh(f"pfctl -a {A} -v -s rules 2>/dev/null").split("\n")
    for i, l in enumerate(out):
        if l.startswith("pass"): print("   ", l, "=>", " ".join(out[i + 1].split()[3:5]) if i + 1 < len(out) else "")
def inp():
    while select.select([H], [], [], 0)[0]: H.recv(70000)
S, D = socket.inet_pton(socket.AF_INET6, "fd66::1"), socket.inet_pton(socket.AF_INET6, "fd66::2")
def ck(d):
    d += b"\0" * (len(d) % 2); t = sum(struct.unpack(f"!{len(d)//2}H", d))
    while t >> 16: t = (t & 0xffff) + (t >> 16)
    return ~t & 0xffff
def l4(kind, seg, at, s=S, d=D): return seg[:at] + struct.pack("!H", ck(s + d + struct.pack("!II", len(seg), kind) + seg)) + seg[at + 2:]
def raw(kind, seg, tc):
    r = socket.socket(socket.AF_INET6, socket.SOCK_RAW, kind); r.setsockopt(41, 36, tc); r.bind(("fd66::1", 0))
    try: return r.sendto(seg, ("fd66::2", 0))
    except OSError as e: return e
udp = l4(17, struct.pack("!HHHH", 5555, 53, 12, 0) + b"ping", 6)
def syn(f): return l4(6, struct.pack("!HHIIBBHHH", 5556, 80, 1, 0, 0x50, f, 65535, 0, 0), 16)
print(sh("pfctl -E")); print(sh("sysctl net.inet6.ip6 | grep -i -E 'check|strong|forward|source'; sysctl net.inet.ip | grep -i check"))

def first():
    while select.select([H], [], [], 1)[0]:
        p = H.recv(4096)[4:]
        if p[0] >> 4 == 6 and p[24:40] == D and p[6] in (6, 17): return p
print("== refusals")
E0 = sh("route -n get default | awk '/interface/{print $2}'"); print("default interface", E0)
sh(f"ifconfig {E0} inet6 fd88::1 prefixlen 64 alias"); time.sleep(3)
print(sh(f"ifconfig {E0} | grep inet6; netstat -rnf inet6 | grep -E 'fd66|fd88'"))
def first(dst):
    while select.select([H], [], [], 1)[0]:
        p = H.recv(4096)[4:]
        if p[0] >> 4 == 6 and p[24:40] == dst and p[6] in (6, 17): return p
def stats(): return sh("netstat -s -p ip6; netstat -s -p icmp6; netstat -s -p tcp; netstat -s -p udp").split("\n")
SUB = A + "/decided"
for net in ["fd66", "fd88"]:
    S, D = (socket.inet_pton(socket.AF_INET6, f"{net}::{i}") for i in (1, 2))
    x = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM); x.bind((f"{net}::1", 7777)); x.settimeout(1); x.sendto(b"self", (f"{net}::1", 7777))
    try: print(net, "to itself:", x.recv(9))
    except OSError as e: print(net, "to itself:", e)
    rules(f"pass quick on lo0 all no state\npass quick on {h} all no state\nanchor \"decided\"\n"
          f"pass out quick route-to ({h} fd4e:7761::2) inet6 proto tcp from any to {net}::2 flags S/SA no state\n"
          f"pass out quick route-to ({h} fd4e:7761::2) inet6 proto udp from any to {net}::2 no state")
    for kind, name in [(17, "udp"), (6, "tcp")]:
        for how in ["icmp bound", "icmp free", "tunnel", "pf"]:
            sh(f"pfctl -a {SUB} -F all"); inp()
            a = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM if kind == 17 else socket.SOCK_STREAM); a.setblocking(False)
            try: a.connect((f"{net}::2", 53 if kind == 17 else 80))
            except BlockingIOError: pass
            except OSError as e: print("  connect", e); continue
            if kind == 17: a.send(b"ping")
            p = first(D)
            if not p: print("  helper saw nothing"); continue
            sp, dp = struct.unpack("!HH", p[40:44]); seg = p[40:]; at = 16 if kind == 6 else 6; before = stats()
            unreachable = b"\x01\x04\0\0\0\0\0\0" + p[:1232]
            try:
                if how.startswith("icmp"):
                    m = socket.socket(socket.AF_INET6, socket.SOCK_RAW, 58)
                    if how == "icmp bound": m.bind((f"{net}::1", 0))
                    r = m.sendto(unreachable, (f"{net}::1", 0))
                elif how == "tunnel":
                    if kind == 6: body, proto = l4(6, seg[2:4] + seg[:2] + b"\0\0\0\0" + struct.pack("!I", struct.unpack("!I", seg[4:8])[0] + 1 & 0xffffffff) + b"\x50\x14\0\0\0\0\0\0", 16, D, S), 6
                    else: body, proto = l4(58, unreachable, 2, D, S), 58
                    r = H.send(b"\0\0\0\x1e\x60\0\0\0" + struct.pack("!HBB", len(body), proto, 64) + D + S + body)
                else:
                    e = sh(f"pfctl -a {SUB} -f - 2>&1 | grep -i syntax", f"block return out quick inet6 proto {name} from {net}::1 port {sp} to {net}::2 port {dp}\n")
                    w = socket.socket(socket.AF_INET6, socket.SOCK_RAW, kind); w.bind((f"{net}::1", 0))
                    r = w.sendto(l4(kind, seg[:at] + b"\0\0" + seg[at + 2:], at, S, D), (f"{net}::2", 0))
            except OSError as e: r = e
            t = time.time()
            while time.time() - t < 1.5:
                err = a.getsockopt(socket.SOL_SOCKET, socket.SO_ERROR)
                if err: break
                time.sleep(.005)
            print(f"  {net} {name} {how}: sent {r}, error {err} {os.strerror(err) if err else ''} after {1000*(time.time()-t):.0f} ms")
            if not err: print("     ", "; ".join(y.strip() for y in stats() if y not in before and not any(k in y for k in ("total packets", "one mbuf", "delivered", "datagrams received")))[:600])
            a.close()
sh(f"pfctl -a {SUB} -F all; pfctl -a {A} -F all; ifconfig {E0} inet6 fd88::1 -alias"); peer.kill()
