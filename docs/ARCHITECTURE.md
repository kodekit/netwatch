# Architecture

```
monitor-only:  nettop ──► NettopParser ─┐
                                        ├─► ActivityPipeline ─► Store (SQLite) ─► AppModel ─► SwiftUI + map
firewall:      FilterDataProvider ─XPC──┘        (actor)
                     ▲
                     └── FirewallPolicy (rules, mode, default) ── XPC ── AppModel
```

| Target | Role |
|---|---|
| `NetWatchCore` | Rules, address and database parsing, GeoIP, storage. No UI. Unit tested. |
| `NetWatchFilter` | System extension. Gives a verdict per flow, holds flows for "Ask", reports to the app. |
| `NetWatch` | SwiftUI app. `ActivityPipeline` does the work off the main thread; `AppModel` publishes results. |

## Decisions

**One filter provider, not two.** `NEFilterControlProvider` is marked unavailable on macOS in the SDK, and [Apple DTS confirms](https://developer.apple.com/forums/thread/760286) that macOS has a single filter provider. The extension therefore evaluates rules, records decisions and talks to the app over XPC.

**Ask holds the flow.** `pauseVerdict` and `resumeFlow(_:with:)` let a flow wait for the user. The SDK header states that TCP can wait indefinitely and UDP is dropped after 10 seconds, so NetWatch answers at 45 and 9 seconds. If the app is closed there is nobody to ask, so the flow is blocked and logged.

**Rules follow code signatures.** The key is `apple/<id>`, `<team>/<id>`, or the path for unsigned programs. In the filter the running process is validated through its audit token. Helpers count as their app only when the signer matches.

**Rule order.** Destination weighs 8, app 4, port 2, protocol or direction 1. The highest total wins, Block wins a tie. This gives app + destination + port, app + destination, destination, app + port, app, then the default.

**Failing open or closed.** A missing or unreadable policy means monitor mode. If the extension crashes, [macOS drops new flows](https://developer.apple.com/forums/thread/850772) until it restarts.

**nettop for monitoring.** It is the only documented, unprivileged source of per-connection byte counts for every process. It runs once per sample, every 2 seconds while the dashboard is on screen and every 5 otherwise. A run costs about 30 ms of CPU time. Its continuous mode costs the same but spins when its input ends and outlives a killed parent.

**SwiftPM and a script, no Xcode project.** `scripts/build.sh` assembles the bundle, so there is no generated project file to keep in step.

## Storage

`~/Library/Application Support/NetWatch/netwatch.sqlite`. Traffic is summed into two-minute buckets; the event log holds at most 100,000 entries. Schema changes are appended to `Store.migrations`. The extension keeps its own copy of the policy so that rules apply before login.

## Extending

- **Another activity source**: produce `[Connection]` and pass it to `ActivityPipeline.ingest(reports:)`.
- **Another map style or a self-hosted tile server**: Settings, Map.
- **City-level locations**: choose a GeoLite2 City or DB-IP City file in Settings. Any MMDB with the same fields works.
- **New rule criteria**: extend `Rule`, `FlowDescription` and `Rule.specificity`, and add a case to `RuleEngineTests.moreSpecificRuleWins`.

## References

- [Content filter providers](https://developer.apple.com/documentation/networkextension/content-filter-providers)
- [TN3134: Network Extension provider deployment](https://developer.apple.com/documentation/technotes/tn3134-network-extension-provider-deployment)
- [NEFilterDataProvider](https://developer.apple.com/documentation/networkextension/nefilterdataprovider)
- [MaxMind DB file format](https://maxmind.github.io/MaxMind-DB/)
- [OpenFreeMap quick start](https://openfreemap.org/quick_start/)
