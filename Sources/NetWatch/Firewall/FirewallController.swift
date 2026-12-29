import Foundation
import NetWatchCore
import NetworkExtension
import Observation
import SystemExtensions

/// Installs, enables and removes the filter extension, and reports its real state.
@Observable
final class FirewallController: NSObject {
    enum State: Equatable {
        /// This copy of the app was built without the extension, so it can only monitor.
        case notIncluded
        case off
        case needsApproval
        case working
        case running
        case failed(String)
    }

    private(set) var state: State
    /// Called when the filter starts or stops.
    @ObservationIgnored var onChange: (() -> Void)?

    let link: FilterLink?
    private var deactivating = false

    override init() {
        let location = Bundle.main.bundleURL
            .appending(path: "Contents/Library/SystemExtensions/\(FilterIdentifiers.filterExtension).systemextension")
        if let bundle = Bundle(url: location), let service = FilterIdentifiers.machServiceName(in: bundle) {
            let team = bundle.object(forInfoDictionaryKey: "NetWatchTeamID") as? String
            link = FilterLink(serviceName: service, team: team)
            state = .off
        } else {
            link = nil
            state = .notIncluded
        }
        super.init()
        NotificationCenter.default.addObserver(forName: .NEFilterConfigurationDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    var isRunning: Bool { state == .running }

    func refresh() async {
        guard link != nil, state != .needsApproval, state != .working else { return }
        let manager = NEFilterManager.shared()
        do {
            try await manager.loadFromPreferences()
            update(manager.isEnabled ? .running : .off)
        } catch {
            update(.failed(error.localizedDescription))
        }
    }

    /// Activates the extension; macOS asks the user to approve it, then to allow filtering.
    func install() {
        guard link != nil else { return }
        update(.working)
        deactivating = false
        submit(.activationRequest(forExtensionWithIdentifier: FilterIdentifiers.filterExtension, queue: .main))
    }

    /// Turns filtering off and removes the extension from the system.
    func uninstall() async {
        guard link != nil else { return }
        update(.working)
        deactivating = true
        let manager = NEFilterManager.shared()
        try? await manager.loadFromPreferences()
        try? await manager.removeFromPreferences()
        submit(.deactivationRequest(forExtensionWithIdentifier: FilterIdentifiers.filterExtension, queue: .main))
    }

    private func submit(_ request: OSSystemExtensionRequest) {
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    private func enableFilter() async {
        let manager = NEFilterManager.shared()
        do {
            try await manager.loadFromPreferences()
            let configuration = NEFilterProviderConfiguration()
            configuration.filterSockets = true
            configuration.filterPackets = false
            manager.providerConfiguration = configuration
            manager.localizedDescription = "NetWatch"
            manager.isEnabled = true
            try await manager.saveToPreferences()
            update(.running)
        } catch {
            update(.failed("Filtering was not allowed: \(error.localizedDescription)"))
        }
    }

    private func update(_ new: State) {
        guard new != state else { return }
        state = new
        onChange?()
    }
}

extension FirewallController: OSSystemExtensionRequestDelegate {
    nonisolated func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                             withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        Task { @MainActor in update(.needsApproval) }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        Task { @MainActor in
            if deactivating { update(.off) }
            else if result == .willCompleteAfterReboot { update(.failed("Restart your Mac to finish installing.")) }
            else { await enableFilter() }
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: any Error) {
        let message = Self.explain(error)
        Task { @MainActor in update(.failed(message)) }
    }

    private nonisolated static func explain(_ error: any Error) -> String {
        guard let code = (error as? OSSystemExtensionError)?.code else { return error.localizedDescription }
        return switch code {
        case .unsupportedParentBundleLocation: "Move NetWatch to the Applications folder, then try again."
        case .missingEntitlement, .codeSignatureInvalid, .validationFailed:
            "macOS rejected this build's signature. It needs an Apple Developer ID with the Network Extension capability."
        case .authorizationRequired: "macOS did not allow the extension. Try again and approve it in System Settings."
        default: error.localizedDescription
        }
    }
}
