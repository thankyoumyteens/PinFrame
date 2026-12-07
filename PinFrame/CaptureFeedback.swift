import AppKit

@MainActor
final class CaptureFeedback {
    enum Outcome {
        case copied
        case saved

        var message: String {
            switch self {
            case .copied: return "整屏截图已复制"
            case .saved: return "整屏截图已保存"
            }
        }
    }

    nonisolated static let notificationKey = "showsScreenshotNotification"
    nonisolated static let soundKey = "playsScreenshotSound"

    private let defaults: UserDefaults
    private var banner: NSPanel?
    private var dismissal: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func show(_ outcome: Outcome, on target: NSScreen) {
        dismiss()
        if defaults.object(forKey: Self.soundKey) as? Bool ?? true {
            if NSSound(named: "Glass")?.play() != true { NSSound.beep() }
        }

        guard defaults.object(forKey: Self.notificationKey) as? Bool ?? true,
              let screen = NSScreen.screens.first(where: { $0.displayID == target.displayID })
                  ?? NSScreen.main else { return }

        let panel = makeBanner(outcome.message, on: screen)
        banner = panel
        panel.orderFrontRegardless()
        dismissal = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(2.5))
            } catch {
                return
            }
            self?.dismiss()
        }
    }

    @discardableResult
    func dismiss() -> Bool {
        dismissal?.cancel()
        dismissal = nil
        guard let banner else { return false }
        banner.close()
        self.banner = nil
        return true
    }

    private func makeBanner(_ message: String, on screen: NSScreen) -> NSPanel {
        let available = screen.visibleFrame
        let size = NSSize(width: 230, height: 56)
        let frame = NSRect(x: available.maxX - size.width - 14, y: available.maxY - size.height - 14,
                           width: size.width, height: size.height)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.setFrame(frame, display: false)
        panel.title = "PinFrame 截图通知"
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isExcludedFromWindowsMenu = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 20, weight: .medium)
        icon.contentTintColor = .systemGreen
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 14, weight: .medium)

        let row = NSStackView(views: [icon, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(lessThanOrEqualTo: background.trailingAnchor, constant: -16),
            row.centerYAnchor.constraint(equalTo: background.centerYAnchor)
        ])
        panel.contentView = background
        return panel
    }
}
