import NetWatchCore
import SwiftUI
import WebKit
import os

/// Centre column: estimated locations of current connections.
struct MapPage: View {
    @Environment(DashboardModel.self) private var model
    @State private var fitRequest = 0
    @State private var isOffline = false
    @State private var isDrawable = true

    var body: some View {
        @Bindable var model = model
        let content = MapContent(model: model)
        MapView(content: content, styles: styles, fitRequest: fitRequest,
                onSelect: { model.selection = $0.map(Selection.place) }, onOffline: { isOffline = true },
                onDrawable: { isDrawable = $0 })
            .opacity(isDrawable ? 1 : 0)
            .ignoresSafeArea(edges: .bottom)
            .overlay {
                if !isDrawable {
                    ContentUnavailableView("Map cannot be drawn", systemImage: "map",
                                           description: Text("Graphics acceleration is not available. Connections and Rules still work."))
                }
            }
            .overlay(alignment: .top) {
                HStack {
                    Picker("Show on map", selection: $model.mapFilter) {
                        ForEach(MapFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Button("Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") { fitRequest += 1 }
                        .help("Fit all connections")
                }
                .padding(8)
                .glassEffect(in: .rect(cornerRadius: 12))
                .padding(.top, 10)
            }
            .overlay(alignment: .bottom) {
                MapLegend(localCount: content.localCount, isOffline: isOffline && model.preferences.usesOnlineMap)
                    .padding(.bottom, 34)
            }
            .onChange(of: styles) { isOffline = false }
    }

    private var styles: MapStyles {
        guard model.preferences.usesOnlineMap else { return MapStyles(light: nil, dark: nil) }
        return MapStyles(light: model.preferences.mapStyleLight, dark: model.preferences.mapStyleDark)
    }
}

private struct MapLegend: View {
    let localCount: Int
    let isOffline: Bool

    var body: some View {
        HStack(spacing: 12) {
            ForEach([Decision.allowed, .blocked, .unconfirmed], id: \.self) { decision in
                HStack(spacing: 5) {
                    Capsule().fill(decision.color).frame(width: 14, height: 3)
                    Text(decision.label)
                }
            }
            Text("Approximate IP location").foregroundStyle(.secondary)
            if localCount > 0 { Text("Local network: \(localCount)").foregroundStyle(.secondary) }
            if isOffline { Label("Offline map", systemImage: "wifi.slash").foregroundStyle(.secondary) }
        }
        .font(.caption)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassEffect()
    }
}

/// Exactly what map.js draws. Sent only when it changes.
struct MapContent: Encodable, Equatable {
    struct Endpoint: Encodable, Equatable {
        var id: String
        var lon: Double
        var lat: Double
        var title: String
        var detail: String
        var states: [String]
        var incoming: Bool
    }

    var origin: [Double]?
    var endpoints: [Endpoint]
    var selected: String?
    /// Connections that have no public location.
    var localCount = 0

    private enum CodingKeys: CodingKey { case origin, endpoints, selected }

    init(model: DashboardModel) {
        origin = model.origin.map { [$0.longitude, $0.latitude] }
        var groups: [Place: [Connection]] = [:]
        let source: [Connection] = if case .app(let key)? = model.selection { model.connections(of: key) } else { model.connections }
        for connection in source where model.mapFilter.includes(connection) {
            if let place = model.place(of: connection) {
                groups[place, default: []].append(connection)
            } else if connection.remoteAddress?.isPublic == false {
                localCount += 1
            }
        }
        // Busiest first: the map gives earlier endpoints priority for their labels.
        let ordered = groups.sorted { a, b in
            a.value.count != b.value.count ? a.value.count > b.value.count : a.key.id < b.key.id
        }
        endpoints = ordered.map { place, connections in
            let decisions = Set(connections.map(\.decision))
            return Endpoint(
                id: place.id, lon: place.longitude, lat: place.latitude, title: place.label,
                detail: connections.count == 1 ? "\(connections[0].direction.arrow) \(connections[0].app.name)" : "\(connections.count) connections",
                states: Decision.allCases.filter(decisions.contains).map { $0 == .unconfirmed ? "unknown" : $0.rawValue },
                incoming: connections.allSatisfy { $0.direction == .incoming })
        }
        if case .place(let id)? = model.selection { selected = id }
        if case .connection(let id)? = model.selection,
           let connection = model.connections.first(where: { $0.id == id }) { selected = model.place(of: connection)?.id }
        if let selected, !groups.keys.contains(where: { $0.id == selected }) { self.selected = nil }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(origin, forKey: .origin)
        try container.encode(endpoints, forKey: .endpoints)
        try container.encode(selected, forKey: .selected)
    }
}

struct MapStyles: Encodable, Equatable {
    var light: String?
    var dark: String?
}

/// Hosts Resources/Map/index.html. The page receives data only through `evaluateJavaScript`.
private struct MapView: NSViewRepresentable {
    let content: MapContent
    let styles: MapStyles
    let fitRequest: Int
    let onSelect: (String?) -> Void
    let onOffline: () -> Void
    let onDrawable: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // No cookies or cache on disk for the tile service.
        configuration.websiteDataStore = .nonPersistent()
        let page = BundledPageScheme(folder: Bundle.main.bundleURL.appending(path: "Contents/Resources/Map"))
        configuration.setURLSchemeHandler(page, forURLScheme: BundledPageScheme.name)
        configuration.userContentController.add(WeakHandler(context.coordinator), name: "map")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.underPageBackgroundColor = .windowBackgroundColor
        context.coordinator.webView = view
        view.load(URLRequest(url: BundledPageScheme.page))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onSelect = onSelect
        context.coordinator.onOffline = onOffline
        context.coordinator.onDrawable = onDrawable
        context.coordinator.update(content: content, styles: styles, fitRequest: fitRequest)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private static let log = Logger(subsystem: Identifiers.app, category: "map")
        weak var webView: WKWebView?
        var onSelect: (String?) -> Void = { _ in }
        var onOffline: () -> Void = {}
        var onDrawable: (Bool) -> Void = { _ in }
        private var isLoaded = false
        private var latest: (content: MapContent, styles: MapStyles, fit: Int)?
        private var sent: (content: MapContent, styles: MapStyles, fit: Int)?

        func update(content: MapContent, styles: MapStyles, fitRequest: Int) {
            latest = (content, styles, fitRequest)
            flush()
        }

        private func flush() {
            guard isLoaded, let latest else { return }
            if sent == nil {
                call("start", ["styles": latest.styles])
            } else if sent?.styles != latest.styles {
                call("setStyles", latest.styles)
            }
            if sent?.content != latest.content { call("update", latest.content) }
            if let sent, sent.fit != latest.fit { webView?.evaluateJavaScript("NetWatchMap.fit()") }
            sent = latest
        }

        private func call(_ function: String, _ argument: some Encodable) {
            guard let data = try? JSONEncoder().encode(argument) else { return }
            webView?.evaluateJavaScript("NetWatchMap.\(function)(\(String(decoding: data, as: UTF8.self)))")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            flush()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            isLoaded = false
            sent = nil
            webView.reload()
        }

        /// The page itself never navigates; attribution links open in the browser.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, url.scheme != BundledPageScheme.name else { return .allow }
            if action.navigationType == .linkActivated, url.scheme == "https" { NSWorkspace.shared.open(url) }
            return .cancel
        }

        func receive(_ body: Any) {
            guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
            switch type {
            case "select": onSelect(message["value"] as? String)
            case "offline": onOffline()
            case "drawable": onDrawable(message["value"] as? Bool ?? true)
            case "problem": Self.log.error("Map: \(message["value"] as? String ?? "", privacy: .public)")
            default: break
            }
        }
    }

    /// WKUserContentController keeps its handlers alive, so hand it a weak link.
    private final class WeakHandler: NSObject, WKScriptMessageHandler {
        private weak var coordinator: Coordinator?
        init(_ coordinator: Coordinator) { self.coordinator = coordinator }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            coordinator?.receive(message.body)
        }
    }
}
