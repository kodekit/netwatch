# NetWatch: handover

A native network monitor and firewall for Intel Macs on macOS Tahoe 26 (tested on 26.7.3), for personal use. Original work: do not copy code, assets or text from Little Snitch or other products.

- What it does and how to use it: [README.md](README.md)
- How it works and why: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Read this before changing the firewall, the agent or the build.
- Licences of bundled parts: [docs/THIRD_PARTY.md](docs/THIRD_PARTY.md)

## State

| Branch | What it added |
|---|---|
| `v0.1.0` | Monitoring: apps, connections, map, history, rules without enforcement |
| `v0.1.1` | Block and allow switch in the app list |
| `v0.2.0` | Real allow, block and ask, without an Apple developer account |
| `v0.3.0` | Background agent separate from the window, mode menu, route details |
| `v0.3.1` | Every app is allowed until the user blocks it; Ask is a setting |

`v0.3.1` is the latest. Development happens on `claude/project-thread-6wttxr`, which is also the default branch.

## The parts

| Path | Program |
|---|---|
| `Sources/NetWatch` | The app: SwiftUI window with the map. Quits when the window closes. |
| `Sources/NetWatchAgent` | Always running: monitor, history, rules, menu bar, questions. AppKit only, to stay small. |
| `Sources/NetWatchHelper` | Root helper that decides about new connections. Installed with the user's password. |
| `Sources/NetWatchCore` | Shared logic without UI. Everything that can be unit tested belongs here. |
| `Sources/NetWatchSystem` | C wrappers for macOS calls Swift cannot import. |

## Build and test

```sh
scripts/build.sh           # dist/NetWatch.app, needs Xcode 26
swift test                 # after scripts/fetch-assets.sh
scripts/memory.sh "note"   # memory of every NetWatch process
```

`scripts/ci-firewall.sh` installs the helper and changes rules. Run it only on a disposable CI Mac.

GitHub Actions (`.github/workflows/build.yml`) runs on every push, on `macos-26-intel`: unit tests, live firewall checks, and a run of the app with screenshots. The app to download is the `NetWatch-intel` artifact of a run. On `claude/*` branches the screenshots are also printed in the log as a base64 archive between `BEGIN-ARCHIVE` and `END-ARCHIVE`.

## Working rules

- Read what is already there first. Test on the GitHub Intel runner, look at the screenshots, then push.
- Each version goes to its own new branch, `v0.x.y`, with `VERSION` updated. No pull requests.
- Do not design an icon. Do not test old macOS versions or old hardware unless asked.
- macOS security stays on. Ask the owner before building anything that weakens it.
- The repository is public: no personal details, screenshots of private machines or files from other products.
- Keep the code clean and small, cite sources for system behaviour, and leave room for the extensions listed in ARCHITECTURE.md.

## Tested, and not tested

Tested for `v0.3.1` on GitHub's Intel runner with macOS 26.7.3, all passing:

- 48 unit tests.
- 72 live firewall checks: allow, block and ask over IPv4, IPv6, UDP, QUIC and Network.framework, incoming calls, mode changes made by clicking, and removal. Apps without a rule stay connected with NetWatch open, closed, and after an update from the old Ask default. Also a killed helper, a helper stopped by hand, programs replaced by an update, and domain rules with a DNS service on the Mac itself. The checks fail if any NetWatch process crashes.
- Real mouse clicks on the rule switch, the mode menu and Turn On. Clicking a route on the map was tested during development on an Apple silicon runner, and is not part of the regular tests.
- Memory with the window closed: about 8 MB, against 111 MB for `v0.2.0`. With the window open on the map it is about 105 MB, nearly the same as before. Where the map can be drawn the open window needs more: 212 MB on the Apple silicon runner during development, against 222 to 231 MB.

Not tested by the project:

- The macOS password dialog itself. CI checks that it is requested, then installs the helper with `sudo`.
- System Integrity Protection on. It is off on GitHub's runners. The design does not depend on it being off.
- The map on a real screen in CI. The Intel runner cannot draw it, and an Apple silicon runner draws it only in memory. The owner has seen it work on a real Intel Mac.
- Opening at login, sleep and wake, VPN software, and use over several days.

## Known limits

- The app is not notarized, so the first launch needs Open Anyway in System Settings, Privacy & Security.
- Domain rules do not work with encrypted DNS or iCloud Private Relay. A DNS service on the Mac itself is fine if it answers on UDP port 53.
- Incoming UDP and local discovery (Bonjour, AirDrop) are not filtered. Allowed incoming TCP starts about a second late.
- With the Ask setting, apps without a rule are blocked after Quit NetWatch, because nothing can ask. Apple's own software stays allowed.
- Locations are country-level estimates unless a city database is chosen in Settings.
- A program written to evade the firewall, or anything running as root, can get around it.

If the network stops working and the app does not help:

```sh
sudo /Applications/NetWatch.app/Contents/Resources/helper.sh remove
```

## Lessons that are easy to lose

- **The default must be Allow.** With Ask as the default, the helper refused every connection of an app without a rule while NetWatch was closed, and broke other software on the owner's Mac. The owner decided that apps are allowed until blocked.
- **A helper stopped with `launchctl bootout` comes back at the next restart**, with its last saved policy. Update in the app reinstalls it.
- **Mark closures `@Sendable` when a system framework calls them on its own queue.** The agent's code belongs to the main actor by default, and Swift ends the process when such a closure runs elsewhere. In `v0.2.0` and `v0.3.0` this crashed NetWatch whenever its helper was installed but not running.
- **A new version needs the helper updated.** The helper accepts only the exact agent that installed it, by code signature. The app shows Update when they differ.
- **Never open the agent through Launch Services.** It has its own quarantine flag, so Gatekeeper would ask about it separately. The app starts it as a child process.
- **Never let the main thread touch `NSWorkspace` icons.** Drawing one waits for another process and froze the window. Request the pixels on another queue.
- **`nettop` once per sample.** Its continuous mode uses a whole core when its input is closed, and outlives its parent.
- **`pf` matches type of service on any shared bit and never for IPv6.** That is why released packets are marked in three different ways.
- **CI clicks use window coordinates** (`scripts/click.js`). Moving a control in the status bar or the lists means updating them in the CI scripts.
- **Local Network privacy** makes command line tools fail against neighbouring addresses unless they run as root. This looks like a firewall bug and is not.

## Possible next steps

Nothing is planned. If work resumes, the likeliest candidates are notarization (needs a paid Apple developer account), filtering of incoming UDP, and rules for encrypted DNS.
