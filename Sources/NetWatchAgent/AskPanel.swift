import AppKit
import NetWatchCore

/// Floating question for connections the helper is holding. Shows one app at a time and never takes focus.
/// Exists only while there is something to ask.
final class AskPanel: NSObject {
    private let agent: Agent
    private var panel: NSPanel?
    private var question: Connection?
    private var others = 0
    private var countdown: Timer?
    private let timeLeft = NSTextField(labelWithString: "")
    private let scope = NSPopUpButton()

    init(agent: Agent) {
        self.agent = agent
        super.init()
        agent.onQuestionsChanged = { [weak self] in self?.update() }
    }

    private func update() {
        let next = agent.questions.first
        let others = agent.questions.filter { $0.app.key == next?.app.key }.count - 1
        guard next?.id != question?.id || others != self.others else { return }
        question = next
        self.others = others
        countdown?.invalidate()
        guard let next else {
            panel?.close()
            panel = nil
            return
        }
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.contentView = content(next, others: others)
        panel.setContentSize(panel.contentView?.fittingSize ?? .zero)
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - panel.frame.width - 16, y: screen.maxY - 16))
        }
        panel.orderFrontRegardless()
        countDown()
        countdown = Timer.scheduledTimer(timeInterval: 1, target: self, selector: #selector(countDown), userInfo: nil, repeats: true)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView],
                            backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }

    private func content(_ question: Connection, others: Int) -> NSView {
        let isOutgoing = question.direction == .outgoing
        let port = isOutgoing ? question.remotePort : question.localPort
        let title = label("\(question.app.name) wants to \(isOutgoing ? "connect" : "accept a connection")", .boldSystemFont(ofSize: 13))
        let destination = label("\(isOutgoing ? "To" : "From") \(question.destination), port \(port) (\(question.transport.label))",
                                .systemFont(ofSize: 12), .secondaryLabelColor)
        let small = NSFont.systemFont(ofSize: 11)
        let lines = [title, destination]
            + (question.remoteAddress.flatMap { agent.locator?.place(for: $0) }.map { [label("Approx. \($0.label)", small, .secondaryLabelColor)] } ?? [])
            + (others > 0 ? [label("and \(others) more", small, .secondaryLabelColor)] : [])
        let text = stack(lines, .vertical, spacing: 2)
        text.alignment = .leading

        let icon = iconView(for: question.app)
        icon.widthAnchor.constraint(equalToConstant: 40).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 40).isActive = true

        scope.removeAllItems()
        scope.addItems(withTitles: Agent.Answer.available(for: question.app).map(\.title))
        timeLeft.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        timeLeft.textColor = .secondaryLabelColor
        let buttons = stack([timeLeft, NSView(), button("Block", #selector(block)), button("Allow", #selector(allow))], .horizontal, spacing: 8)

        let all = stack([stack([icon, text], .horizontal, spacing: 12),
                         stack([label("Remember", .systemFont(ofSize: 13)), scope], .horizontal, spacing: 8), buttons], .vertical, spacing: 12)
        all.alignment = .leading
        all.edgeInsets = NSEdgeInsets(top: 22, left: 18, bottom: 16, right: 18)
        all.widthAnchor.constraint(equalToConstant: 380).isActive = true
        buttons.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -36).isActive = true
        return all
    }

    private func iconView(for app: AppIdentity) -> NSImageView {
        let symbol = app.path.hasSuffix(".app") ? "app" : app.isSystemService ? "gearshape" : "terminal"
        let view = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        view.imageScaling = .scaleProportionallyUpOrDown
        if app.path.hasSuffix(".app") {
            // macOS can take seconds to answer, and the question must not wait for it.
            Task { if let icon = await Self.icon(of: app.path) { view.image = NSImage(cgImage: icon, size: NSSize(width: 40, height: 40)) } }
        }
        return view
    }

    @concurrent private static func icon(of path: String) async -> CGImage? {
        var frame = CGRect(x: 0, y: 0, width: 80, height: 80)
        return NSWorkspace.shared.icon(forFile: path).cgImage(forProposedRect: &frame, context: nil, hints: nil)
    }

    private func label(_ text: String, _ font: NSFont, _ color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.isSelectable = false
        label.maximumNumberOfLines = 2
        label.preferredMaxLayoutWidth = 290
        return label
    }

    private func button(_ title: String, _ action: Selector) -> NSButton { NSButton(title: title, target: self, action: action) }

    private func stack(_ views: [NSView], _ orientation: NSUserInterfaceLayoutOrientation, spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = orientation
        stack.spacing = spacing
        return stack
    }

    @objc private func countDown() {
        guard let question else { return }
        let left = HoldTime.seconds(for: question.transport) - Date.now.timeIntervalSince(question.firstSeen)
        timeLeft.stringValue = "Blocks in \(max(0, Int(left))) s"
    }

    @objc private func allow() { answer(.allow) }
    @objc private func block() { answer(.block) }

    private func answer(_ action: RuleAction) {
        guard let question else { return }
        agent.answer(question, action, Agent.Answer.available(for: question.app)[max(0, scope.indexOfSelectedItem)])
    }
}
