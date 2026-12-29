# NetWatch

A lightweight network monitor and firewall for Intel Macs running macOS Tahoe 26.

NetWatch shows which apps use the network, where the remote addresses are estimated to be, and how much data moves. Rules allow or block connections by app, address, domain, port, protocol or direction. Everything stays on your Mac: no account, no telemetry, no traffic inspection.

## Two ways to run it

| | Monitor-only build | Firewall build |
|---|---|---|
| Live connections, map, history, export | Yes | Yes |
| Rules | Saved, not enforced | Enforced |
| Ask before connecting | No | Yes |
| Host names | Optional reverse DNS | From macOS, when supplied |
| Needs | Nothing | Paid Apple Developer account |

macOS loads a network filter only when it is signed with Apple's Network Extension entitlement, which needs a paid developer account. The app always shows which state it is in.

**Status of 0.1.1.** The monitor-only build is tested on macOS 26.7.3 on Intel. The rule logic is unit tested and macOS accepts the extension for installation, but allow, block and ask have not yet been tested on live connections, because that needs a signed build. Test the firewall build before you rely on it. The map renders correctly in memory on a CI Mac, but those virtual machines do not show it on screen, so check it once on a real display.

## Build

Requires Xcode 26 on a Mac.

```sh
scripts/build.sh            # dist/NetWatch.app, monitor only
swift test                  # after scripts/fetch-assets.sh
```

For the firewall build, create two App IDs with the Network Extensions capability, `io.github.kodekit.netwatch` (also System Extension) and `io.github.kodekit.netwatch.filter`, and the app group `<TEAM_ID>.io.github.kodekit.netwatch`. Then:

```sh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" TEAM_ID=TEAMID \
APP_PROFILE=app.provisionprofile FILTER_PROFILE=filter.provisionprofile scripts/build.sh
```

Notarize the result, copy it to `/Applications`, open it and choose **Turn On**. macOS asks you to approve the extension and then the filter.

`dist/NetWatch.app/Contents/MacOS/NetWatch -SampleData YES` opens the interface with invented traffic.

## Pause, recover, uninstall

- **Pause**: menu bar item or the status bar. All connections are allowed until you resume.
- **Remove**: Settings, Firewall, Remove Extension. Do this before deleting the app.
- **If the app will not open**: System Settings, General, Login Items & Extensions, Network Extensions, and turn NetWatch off.

## Good to know

- Locations are country-level estimates. VPNs, CDNs and cloud hosts often appear far from the real server. Lines show endpoints, not routes.
- Domain rules work only when macOS reports a host name for the connection.
- With "Ask", TCP connections wait up to 45 seconds and UDP up to 9 (macOS drops held UDP after 10). Unanswered connections are blocked and the app may retry.
- The map tile service sees which area of the map you view, never your connections. Settings, Map can turn tiles off.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [docs/THIRD_PARTY.md](docs/THIRD_PARTY.md).
