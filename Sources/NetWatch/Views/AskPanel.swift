import AppKit
import NetWatchCore
import SwiftUI

/// Floating question for flows the filter is holding. Shows one app at a time and never takes focus.
final class AskPanelController {
    private let model: AppModel
    private var panel: NSPanel?

    init(model: AppModel) {
        self.model = model
        model.onQuestionsChanged = { [weak self] in self?.update() }
    }

    private func update() {
        guard !model.questions.isEmpty else {
            panel?.orderOut(nil)
            return
        }
        let panel = panel ?? makePanel()
        self.panel = panel
        guard !panel.isVisible else { return }
        // The panel has no size until its content has been laid out.
        if let content = panel.contentViewController?.view { panel.setContentSize(content.fittingSize) }
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - panel.frame.width - 16, y: screen.maxY - 16))
        }
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView],
                            backing: .buffered, defer: true)
        panel.level = .floating
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingController(rootView: AskView().environment(model))
        host.sizingOptions = .preferredContentSize
        panel.contentViewController = host
        return panel
    }
}

private struct AskView: View {
    @Environment(AppModel.self) private var model
    @State private var scope = AppModel.Answer.always

    var body: some View {
        if let question = model.questions.first {
            let others = model.questions.filter { $0.app.key == question.app.key }.count - 1
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    AppIcon(app: question.app, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(question.app.name) wants to \(question.direction == .outgoing ? "connect" : "accept a connection")")
                            .font(.headline)
                        Text("\(question.destination), port \(question.remotePort.formatted(.number.grouping(.never))) (\(question.transport.label))")
                            .foregroundStyle(.secondary).lineLimit(2)
                        if let place = model.place(of: question) {
                            Text("Approx. \(place.label)").font(.caption).foregroundStyle(.secondary)
                        }
                        if others > 0 { Text("and \(others) more").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                Picker("Remember", selection: $scope) {
                    Text("Always").tag(AppModel.Answer.always)
                    if question.app.path.hasSuffix(".app") { Text("Until it quits").tag(AppModel.Answer.untilQuit) }
                    Text("Just this time").tag(AppModel.Answer.once)
                }
                HStack {
                    TimelineView(.periodic(from: question.firstSeen, by: 1)) { context in
                        let left = HoldTime.seconds(for: question.transport) - context.date.timeIntervalSince(question.firstSeen)
                        Text("Blocks in \(max(0, Int(left))) s").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Spacer()
                    Button("Block") { model.answer(question, .block, scope) }
                    Button("Allow") { model.answer(question, .allow, scope) }
                }
            }
            .padding(18)
            .frame(width: 380)
        }
    }
}
