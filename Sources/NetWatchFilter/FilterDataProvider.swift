import Foundation
import Network
import NetWatchCore
import NetworkExtension

/// The Network framework has an `IPAddress` protocol of its own.
private typealias IPAddress = NetWatchCore.IPAddress

/// Gives macOS a verdict for every new flow. Only connection metadata is used; traffic content is never requested.
///
/// macOS has a single filter provider: `NEFilterControlProvider` exists on iOS only, so decisions,
/// reporting and the link to the app all live in this extension.
final class FilterDataProvider: NEFilterDataProvider, @unchecked Sendable {
    private let hub = FilterServer.shared.hub
    private let resolver = AppResolver()

    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        hub.resume = { [weak self] flow, allow in
            self?.resumeFlow(flow, with: Self.verdict(allow: allow))
        }
        // No static rules: every flow comes to handleNewFlow.
        nonisolated(unsafe) let finish = completionHandler
        apply(NEFilterSettings(rules: [], defaultAction: .filterData)) { finish($0) }
    }

    override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        hub.releaseAll()
        completionHandler()
    }

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        guard let flow = flow as? NEFilterSocketFlow else { return .allow() }
        switch hub.decide(connection(for: flow), flow: flow) {
        case .allow: return Self.verdict(allow: true)
        case .block: return Self.verdict(allow: false)
        case .ask: return .pause()
        }
    }

    override func handle(_ report: NEFilterReport) {
        guard let flow = report.flow else { return }
        hub.update(flowID: flow.identifier.uuidString, bytesIn: UInt64(report.bytesInboundCount),
                   bytesOut: UInt64(report.bytesOutboundCount), isClosed: report.event == .flowClosed)
    }

    private static func verdict(allow: Bool) -> NEFilterNewFlowVerdict {
        let verdict: NEFilterNewFlowVerdict = allow ? .allow() : .drop()
        if allow {
            verdict.shouldReport = true
            verdict.statisticsReportFrequency = .low
        }
        return verdict
    }

    private func connection(for flow: NEFilterSocketFlow) -> Connection {
        let (app, pid) = resolver.identity(auditToken: flow.sourceAppAuditToken ?? Data())
        let remote = Self.endpoint(flow.remoteFlowEndpoint)
        let host = flow.remoteHostname ?? remote.host
        return Connection(
            id: flow.identifier.uuidString, app: app, pid: pid,
            transport: flow.socketProtocol == IPPROTO_TCP ? .tcp : .udp,
            direction: flow.direction == .inbound ? .incoming : .outgoing,
            localPort: Self.endpoint(flow.localFlowEndpoint).port,
            remoteAddress: remote.address,
            // An address given as the host name adds nothing.
            remoteHost: host.flatMap { IPAddress($0) == nil && !$0.isEmpty ? $0 : nil },
            remotePort: remote.port, firstSeen: .now)
    }

    private static func endpoint(_ endpoint: Network.NWEndpoint?) -> (address: IPAddress?, host: String?, port: UInt16) {
        guard case .hostPort(let host, let port)? = endpoint else { return (nil, nil, 0) }
        switch host {
        case .ipv4(let address): return (IPAddress(bytes: Array(address.rawValue)), nil, port.rawValue)
        case .ipv6(let address): return (IPAddress(bytes: Array(address.rawValue)), nil, port.rawValue)
        case .name(let name, _): return (IPAddress(name), name, port.rawValue)
        @unknown default: return (nil, nil, port.rawValue)
        }
    }
}
