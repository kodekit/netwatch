import NetWatchCore
import SwiftUI

/// Every rule, most recent first, with an editor.
struct RulesPage: View {
    @Environment(DashboardModel.self) private var model
    @State private var selected: Rule.ID?
    @State private var edited: Rule?

    var body: some View {
        Table(model.rules, selection: $selected) {
            TableColumn("On") { rule in
                Toggle("Enabled", isOn: Binding(get: { rule.isEnabled }, set: { on in
                    var rule = rule
                    rule.isEnabled = on
                    model.save(rule)
                }))
                .labelsHidden()
            }
            .width(30)
            TableColumn("Action") { rule in
                Text(rule.action == .allow ? "Allow" : "Block")
                    .foregroundStyle(rule.action == .allow ? Palette.allowed : Palette.blocked)
            }
            .width(50)
            TableColumn("App") { Text($0.appName ?? "Any app").help($0.appKey ?? "Any app") }.width(min: 90, ideal: 140)
            TableColumn("Destination") { Text($0.destination.label) }.width(min: 110, ideal: 180)
            TableColumn("Port") { Text($0.port.map { $0.formatted(.number.grouping(.never)) } ?? "Any") }.width(50)
            TableColumn("Protocol") { Text($0.transport?.label ?? "Any") }.width(60)
            TableColumn("Lasts") { Text($0.lifetime == .always ? "Always" : "Until quit") }.width(70)
        }
        .contextMenu(forSelectionType: Rule.ID.self) { ids in
            Button("Edit…") { edit(ids.first) }
            Button("Delete", role: .destructive) { delete(ids.first) }
        } primaryAction: { edit($0.first) }
        .onDeleteCommand { delete(selected) }
        .overlay {
            if model.rules.isEmpty {
                ContentUnavailableView {
                    Label("No rules yet", systemImage: "list.bullet.rectangle")
                } description: {
                    Text("Set Allow or Block next to an app, or add a rule for an address, domain or port.")
                } actions: {
                    Button("Add Rule") { add() }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !model.firewall.isRunning && !model.isSample {
                Text("Rules are saved but not enforced while the firewall is off.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(8).background(.bar)
            }
        }
        .toolbar {
            ToolbarItem { Button("Add Rule", systemImage: "plus") { add() } }
        }
        .sheet(item: $edited) { RuleEditor(rule: $0) }
    }

    private func add() { edited = Rule(action: .block) }
    private func edit(_ id: Rule.ID?) { edited = model.rules.first { $0.id == id } }
    private func delete(_ id: Rule.ID?) {
        if let rule = model.rules.first(where: { $0.id == id }) { model.delete(rule) }
    }
}

private struct RuleEditor: View {
    @Environment(DashboardModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var rule: Rule
    @State private var destination: String
    @State private var port: String

    init(rule: Rule) {
        _rule = State(initialValue: rule)
        _destination = State(initialValue: rule.destination == .any ? "" : rule.destination.label)
        _port = State(initialValue: rule.port.map(String.init) ?? "")
    }

    var body: some View {
        let parsedDestination = Destination(userInput: destination)
        let isPortValid = port.isEmpty || UInt16(port).map { $0 > 0 } == true
        VStack(spacing: 0) {
            Form {
                Picker("Action", selection: $rule.action) {
                    Text("Allow").tag(RuleAction.allow)
                    Text("Block").tag(RuleAction.block)
                }
                .pickerStyle(.segmented)
                Picker("App", selection: $rule.appKey) {
                    Text("Any app").tag(String?.none)
                    if let key = rule.appKey, !model.rows.contains(where: { $0.id == key }) {
                        Text(rule.appName ?? key).tag(Optional(key))
                    }
                    ForEach(model.rows) { Text($0.app.name).tag(Optional($0.id)) }
                }
                Section {
                    TextField("Destination", text: $destination, prompt: Text("Any, 10.0.0.0/8 or example.com"))
                    if parsedDestination == nil { problem("Enter an IP address, a range such as 10.0.0.0/8, or a domain.") }
                    if case .domain? = parsedDestination {
                        Text("Domain rules also cover subdomains. They work only when macOS reports the host name.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TextField("Port", text: $port, prompt: Text("Any"))
                    if !isPortValid { problem("Enter a port from 1 to 65535.") }
                }
                Picker("Protocol", selection: $rule.transport) {
                    Text("Any").tag(TransportProtocol?.none)
                    ForEach(TransportProtocol.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                }
                Picker("Direction", selection: $rule.direction) {
                    Text("Any").tag(FlowDirection?.none)
                    ForEach(FlowDirection.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let parsedDestination else { return }
                    rule.destination = parsedDestination
                    rule.port = UInt16(port)
                    rule.appName = rule.appKey.flatMap { key in model.rows.first { $0.id == key }?.app.name ?? rule.appName }
                    model.save(rule)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(parsedDestination == nil || !isPortValid)
            }
            .padding()
        }
        .frame(width: 440, height: 460)
    }

    private func problem(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.red)
    }
}
