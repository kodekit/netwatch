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
SUB = A + "/decided"
rules(f"pass quick on lo0 all no state\npass quick on {h} all no state\nanchor \"decided\"\n"
      f"pass out quick inet6 proto tcp all flags SE/SAEW no state\n"
      f"pass out quick route-to ({h} fd4e:7761::2) inet6 proto {{ tcp udp }} from any to fd66::2 no state")
print(sh(f"pfctl -a {A} -s rules 2>/dev/null"))
for kind, name in [(17, "udp"), (6, "tcp")]:
    for verdict in ["icmp 4", "icmp 1", "pass"]:
        inp(); n = heard()
        a = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM if kind == 17 else socket.SOCK_STREAM); a.setblocking(False)
        try: a.connect(("fd66::2", 53 if kind == 17 else 80))
        except BlockingIOError: pass
        if kind == 17: a.send(b"ping")
        p = first()
        if not p: print("  helper saw nothing"); continue
        sp, dp = struct.unpack("!HH", p[40:44]); t0 = time.time(); e = ""
        if verdict == "pass":
            rule = f"pass out quick inet6 proto {name} from fd66::1 port {sp} to fd66::2 port {dp} " + ("keep state" if kind == 17 else "flags S/SA no state")
            e = sh(f"pfctl -a {SUB} -f - 2>&1 | grep -i syntax", rule + "\n")
        t1 = time.time(); seg = bytes(p[40:]); at = 16 if kind == 6 else 6
        if verdict == "pass": r = raw(kind, l4(kind, seg[:at] + b"\0\0" + seg[at + 2:], at), 0)
        else:
            m = socket.socket(socket.AF_INET6, socket.SOCK_RAW, 58); m.bind(("fd66::1", 0))
            r = m.sendto(bytes([1, int(verdict[-1]), 0, 0, 0, 0, 0, 0]) + p[:1232], ("fd66::1", 0))
        select.select([a], [a] if kind == 6 else [], [a], 3); took = time.time() - t1
        err = a.getsockopt(socket.SOL_SOCKET, socket.SO_ERROR)
        try: got = a.recv(99) if kind == 17 and not err else ""
        except OSError as x: got = repr(x)
        print(f"  {name} {verdict}: {e} sent {r}, error {err} {os.strerror(err)}, got {got}, pfctl {1000*(t1-t0):.0f} ms, app answered after {1000*took:.0f} ms, peer heard {heard()-n}")
        a.close()
print("== another load"); 
for i in range(4):
    t = time.time(); sh(f"pfctl -a {SUB} -f -", "pass out quick inet6 proto udp from fd66::1 port 1 to fd66::2 port 2 keep state\n"); print(f"  {1000*(time.time()-t):.0f} ms")
sh(f"pfctl -a {SUB} -F all; pfctl -a {A} -F all"); peer.kill()
