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
print("== raw send without rules"); n = heard(); print(" ", raw(17, udp, 0x80), raw(6, syn(2), 0x80)); time.sleep(.5); print("  peer heard", heard() - n)
print("== marks")
for r in ["tos 0x80", "dscp cs4", "dscp 0x80", "sc bk"]:
    print(" ", r); rules(f"pass out quick inet6 proto udp from any to fd66::2 {r} no state\npass out quick inet6 proto udp from any to fd66::2 no state")
    raw(17, udp, 0x80); time.sleep(.2); counters()
print("  flags SE"); rules("pass out quick inet6 proto tcp from any to fd66::2 flags SE/SAEW no state\npass out quick inet6 proto tcp from any to fd66::2 flags S/SA no state")
n = heard(); raw(6, syn(0x42), 0); time.sleep(.5); counters(); print("  peer heard", heard() - n)
def bpf():
    for i in range(256):
        try: f = os.open(f"/dev/bpf{i}", os.O_RDWR); break
        except OSError: pass
    fcntl.ioctl(f, 0x8020426c, struct.pack("16s16x", b"lo0")); fcntl.ioctl(f, 0x80044275, struct.pack("I", 1)); return f
B = bpf()
def deliver(how, p):
    try: return H.send(b"\0\0\0\x1e" + p) if how == "tunnel" else os.write(B, struct.pack("I", 30) + p)
    except OSError as e: return e
print("== deliver")
for extra in ["", "fd4e:7761::1"]:
    if extra: print("  add", extra, sh(f"ifconfig {h} inet6 {extra} prefixlen 64")); time.sleep(2)
    rules(f"pass quick on lo0 all no state\npass quick on {h} all no state\npass out quick route-to ({h} fd4e:7761::2) inet6 proto {{ tcp udp }} from any to fd66::2 no state")
    for how in ["tunnel", "lo0"]:
        for kind in ["echo", "unreachable"]:
            inp(); a = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM); a.settimeout(1); a.connect(("fd66::2", 53)); a.send(b"ping")
            if not select.select([H], [], [], 1)[0]: print("  helper saw nothing"); continue
            p = H.recv(4096)[4:]; before = sh("netstat -s -p ip6; netstat -s -p icmp6; netstat -s -p udp").split("\n")
            if kind == "echo":
                seg = p[42:44] + p[40:42] + p[44:46] + b"\0\0" + p[48:]
                q = p[:8] + D + S + l4(17, seg, 6, D, S)
            else:
                m = l4(58, b"\x01\x04\0\0\0\0\0\0" + p, 2, D, S); q = b"\x60\0\0\0" + struct.pack("!HBB", len(m), 58, 64) + D + S + m
            w = deliver(how, q)
            try: got = a.recv(100)
            except OSError as e: got = repr(e)
            print(f"  {how} {kind}: wrote {w}, app got {got}")
            if how == "tunnel" and not extra:
                after = sh("netstat -s -p ip6; netstat -s -p icmp6; netstat -s -p udp").split("\n")
                print("\n".join("      " + x.strip() for x in after if x not in before))
            a.close()
print(sh(f"ifconfig {h}")); sh(f"pfctl -a {A} -F all"); peer.kill()
