# Architecture

```
                    NetWatchAgent (always running)                              NetWatch (only while its window is open)
nettop ──► NettopParser ──► ActivityPipeline ──► Store (SQLite) ──► Agent ◄── socket ──► DashboardModel ──► SwiftUI + map
                                   ▲                                  │
                                   │ decisions, questions    policy, answers
                                   └──────────── XPC ─────────────────┘
                                                  │
app ──first packet──► pf ──route-to──► utun ──► NetWatchHelper (root) ──released──► network
app ◄═══════════ everything after the first packet, untouched ═══════════════════► network
```

| Target | Role |
|---|---|
| `NetWatchCore` | Rules, packets, DNS and database parsing, GeoIP, activity, storage, messages between the programs. No UI. Unit tested. |
| `NetWatchSystem` | C wrappers for macOS calls Swift cannot import: utun, raw sockets, libproc, BPF. |
| `NetWatchHelper` | Root helper. Decides about each new connection, holds it for "Ask", reports to the agent. |
| `NetWatchAgent` | The part that always runs: monitor, history, rules, settings, menu bar item and questions. `Agent` ties them together. |
| `NetWatch` | The app with the dashboard window. Starts the agent, asks the agent for its state every two seconds while visible and sends it the user's changes. |

## Memory

SwiftUI and WebKit keep most of their memory after a window closes, and WebKit's map processes stay with it. The only complete way to give it back is to end the process. So the part that runs all day is a program of its own, inside the app at `Contents/Helpers`, that uses plain AppKit without either. The app itself ends when its window closes.

The app starts the agent as a child process, which outlives it. Launch Services would have Gatekeeper ask about the unnotarized agent separately, after the user has already approved the app. For the same reason the window belongs to the app and not to the agent: only Launch Services can bring a window to the front.

They talk over a Unix socket in the user's Library folder, which only that user can open (`MessageSocket`, `AgentRequest`, `AgentReply`). XPC would need a launchd service, and with it an installation step even for monitoring only. An agent from another version is replaced when the app starts.

`scripts/memory.sh` prints the footprint of every process involved. The CI log has the numbers for each build.

## The firewall

Apple's content filter API needs a paid developer account ([Apple DTS](https://developer.apple.com/forums/thread/825136)), so NetWatch uses parts of macOS that any administrator can use.

1. The packet filter, `pf`, sends the first packet of every new connection to a private `utun` interface instead of the network. The rules are in `PacketFilterRules`.
2. The helper reads it, finds the process that owns the port, validates its code signature and evaluates the rules.
3. **Allow**: the same packet is sent on with a mark that `pf` lets through. **Block**: the app gets the answer a closed port would give. **Ask**: the packet waits.

TCP has a recognisable first packet (SYN without ACK), so the rest of the connection never touches the helper or a `pf` state. UDP has none, so releasing a packet creates a `pf` state that the following ones match.

**How `pf` recognises a released packet.** TCP carries the flags SYN and ECE without CWR, which no system sends and which receivers treat as a plain SYN. Released connections therefore do not use ECN. UDP over IPv4 carries a type of service that `pf` can match. `pf` has no equivalent for IPv6, so each UDP conversation there gets a rule of its own for ten seconds, in the anchor `com.apple/netwatch/openings`. That takes about 30 ms once per conversation.

**IPv6 refusals.** macOS accepts an incoming IPv6 packet only on the interface that has its address, so the tunnel cannot answer in a server's name as it does for IPv4. The Mac sends itself an ICMPv6 "port unreachable" instead.

**Incoming connections.** A call handed over from the tunnel would be answered into the tunnel. An allowed call therefore gets a ten-second rule in the same anchor, and starts with the caller's second attempt about a second later. Calls to closed ports get no answer.

**Nothing in `/etc` changes.** macOS's own `pf.conf` evaluates every anchor below `com.apple`, so the rules live in `com.apple/netwatch`. The helper checks every 10 seconds that they are still in place and tells the agent if other software has replaced the main rules.

**Failing open or closed.** In monitor mode or while paused the rules are removed and connections do not touch the helper. If the helper crashes, new connections wait until launchd restarts it a few seconds later.

**The helper lives as long as NetWatch.** launchd starts it when the agent connects to its Mach service, which needs no password, and it keeps no rules of its own. When the agent disconnects, by quitting or crashing, the helper removes its `pf` rules at once, lets held connections go and exits five seconds later. It also exits in monitor mode and while paused. `KeepAlive` with `SuccessfulExit` false makes launchd start it again only after a crash, because leftover `pf` rules without a helper would stop every connection. That key also makes launchd start it once when the Mac starts; it then finds no agent and exits.

**Who may control it.** `helper.sh` records the code signature requirement of the app that installs it, in a file only root can write. For an ad-hoc signed app that is its exact hash, so a changed copy is refused until it is installed again.

**What it is not.** NetWatch controls ordinary software. A program written to evade it could send UDP over IPv4 with the same mark, and anything running as root can remove the rules.

## Decisions

**Blocked until allowed, but only while NetWatch runs.** An app without a rule raises a question and stays blocked until the user allows it. Allowing or blocking without a question are settings (`FirewallPolicy.DefaultAction`). Version 0.3.1 allowed by default; `Preferences.version` moves those installs over once. Without NetWatch nobody can answer, so nothing is blocked then.

**Domain names come from DNS answers.** The helper reads unencrypted answers on UDP port 53 on every interface, loopback included. A DNS service on this Mac therefore works with domain rules even when it caches or uses encrypted DNS itself, if it answers on port 53. Traffic on loopback is never filtered.

**Ask holds the connection.** The app keeps retrying the first packet by itself while the question is open. Without an answer it is refused, and the next attempt asks again.

**Rules follow code signatures.** The key is `apple/<id>`, `<team>/<id>`, the path for unsigned programs, or an unverified name when the program file is gone. The helper validates the running process. Helpers of an app count as that app only when the signer matches.

**Rule order.** Destination weighs 8, app 4, port 2, protocol or direction 1. The highest total wins, Block wins a tie. This gives app + destination + port, app + destination, destination, app + port, app, then the default.

**nettop for traffic volumes.** It is the only documented, unprivileged source of per-connection byte counts for every process. It runs once per sample, every 2 seconds while the dashboard is on screen and every 5 otherwise. A run costs about 30 ms of CPU time. Its continuous mode costs the same but spins when its input ends and outlives a killed parent. The helper adds decisions to these samples, matched by `Connection.id`.

**SwiftPM and a script, no Xcode project.** `scripts/build.sh` assembles the bundle, so there is no generated project file to keep in step.

## Storage

`~/Library/Application Support/NetWatch/netwatch.sqlite`. Traffic is summed into two-minute buckets; the event log holds at most 100,000 entries. Schema changes are appended to `Store.migrations`. The helper stores no rules. `/Library/Application Support/NetWatch` holds only the signature it accepts.

## Tests

- `swift test`: rules, packets, checksums, DNS, parsing, GeoIP.
- `scripts/ci-firewall.sh`: installs the helper on a disposable CI Mac and checks live connections over IPv4, IPv6, UDP, QUIC and Network.framework, incoming calls, questions, quitting, crashes and removal.
- `scripts/ci-screenshots.sh`: records real traffic, clicks through the window, captures each view and measures memory and processor time.

## Extending

- **Another activity source**: produce `[Connection]` and pass it to `ActivityPipeline.ingest(reports:)`.
- **Another way to filter**, such as Apple's content filter: implement `HelperService`. The agent does not know how connections are held.
- **Another front end**, such as a command line tool: connect with `MessageClient` and send an `AgentRequest`.
- **Another map style or a self-hosted tile server**: Settings, Map.
- **City-level locations**: choose a GeoLite2 City or DB-IP City file in Settings. Any MMDB with the same fields works.
- **New rule criteria**: extend `Rule`, `FlowDescription` and `Rule.specificity`, and add a case to `RuleEngineTests.moreSpecificRuleWins`.

## References

- `man 5 pf.conf`, `man 8 pfctl`, `man 4 bpf`, `man 8 nettop`, `man 5 launchd.plist`
- [RFC 9293](https://www.rfc-editor.org/rfc/rfc9293) (TCP), [RFC 1071](https://www.rfc-editor.org/rfc/rfc1071) (checksums), [RFC 1035](https://www.rfc-editor.org/rfc/rfc1035) (DNS), [RFC 2474](https://www.rfc-editor.org/rfc/rfc2474) and [RFC 3168](https://www.rfc-editor.org/rfc/rfc3168) (packet marks), [RFC 4443](https://www.rfc-editor.org/rfc/rfc4443) (ICMPv6)
- [mitmproxy: transparent proxying](https://docs.mitmproxy.org/stable/howto/transparent/), for `route-to` with a Mac's own traffic
- [NSXPCListener.setConnectionCodeSigningRequirement](https://developer.apple.com/documentation/foundation/nsxpclistener)
- [MaxMind DB file format](https://maxmind.github.io/MaxMind-DB/)
- [OpenFreeMap quick start](https://openfreemap.org/quick_start/)
