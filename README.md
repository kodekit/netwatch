# NetWatch

A lightweight network monitor and firewall for Intel Macs running macOS Tahoe 26.

NetWatch shows which apps use the network, where the remote addresses are estimated to be, and how much data moves. Rules allow or block connections by app, address, domain, port, protocol or direction. Everything stays on your Mac: no account, no telemetry, no traffic inspection.

It needs no Apple developer account, and macOS security (System Integrity Protection, Gatekeeper) stays on.

## Build and install

Requires Xcode 26 on a Mac.

```sh
scripts/build.sh            # dist/NetWatch.app
swift test                  # after scripts/fetch-assets.sh
```

Copy `dist/NetWatch.app` to `/Applications`, open it and choose **Turn On Firewall**. macOS asks for your password once, to install a small helper. If you only want to watch, choose **Monitor** and nothing is installed.

To install a new version, choose **Quit NetWatch** in the menu bar item, replace the app and open it. NetWatch then asks you to update the helper too. Only the copy of the app that installed the helper can control it.

`open -n dist/NetWatch.app --args -SampleData YES` opens the interface with invented traffic.

## Background and dashboard

NetWatch keeps running in the menu bar after you close its window. That part records traffic, asks questions and uses little memory. The window with the map is a separate program that ends when you close it, and gives its memory back. Open it from the menu bar item or by opening NetWatch again.

Click the mode name at the bottom left of the window, or the menu bar item, to switch between **Monitor Only**, **Firewall** and **Pause Firewall**. Click a line or a marker on the map to see which app is behind it, and where the connection comes from and goes to.

## Pause, recover, remove

- **Pause**: menu bar item or the status bar. All connections are allowed until you resume.
- **Remove**: Settings, Firewall, Remove Helper. Do this before deleting the app.
- **If the network does not work and the app will not open**, run this in Terminal:

  ```sh
  sudo /Applications/NetWatch.app/Contents/Resources/helper.sh remove
  ```

## Good to know

- NetWatch asks when an app without a rule connects. The app stays blocked until you choose **Allow**. Settings, Firewall can change this to **Allow** or **Block** without asking.
- Connections wait while the question is on screen: TCP up to 45 seconds, UDP up to 30. Without an answer they are blocked, and NetWatch asks again when the app tries again.
- The firewall works while NetWatch is in the menu bar, with or without its window. **Quit NetWatch** stops the helper too, and then nothing is blocked. The same goes after a restart of the Mac until NetWatch opens. Settings, Firewall can open it at login.
- Apple's own software is allowed unless you add a rule for it, even with "Ask" or "Block". Settings, Firewall can change that.
- A new block rule also ends connections the app already has open, the next time they send something.
- Domain rules rely on the DNS answers your Mac receives while NetWatch is running. They do not work with encrypted DNS or iCloud Private Relay, but they do with a DNS service on the Mac itself, such as an ad blocker, that answers on port 53.
- Over a VPN that carries IPv6, a blocked IPv6 connection may time out instead of failing at once.
- Allowed incoming connections start about a second late. Incoming rules cover TCP. Local discovery (Bonjour, AirDrop) is not filtered.
- Locations are country-level estimates. VPNs, CDNs and cloud hosts often appear far from the real server. Lines show endpoints, not routes.
- The map tile service sees which area of the map you view, never your connections. Settings, Map can turn tiles off.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [docs/THIRD_PARTY.md](docs/THIRD_PARTY.md).
