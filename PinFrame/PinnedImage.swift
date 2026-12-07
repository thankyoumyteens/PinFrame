import AppKit

@MainActor
final class PinnedImage: NSPanel, NSWindowDelegate {
    var onClose: (() -> Void)?
    var onClickThrough: (() -> Void)?

    init(image: CGImage, on screen: NSScreen, staysOnTop: Bool) {
        let available = screen.visibleFrame
        let pixelsPerPoint = screen.backingScaleFactor
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let scale = min(1 / pixelsPerPoint, available.width * 0.55 / width, available.height * 0.55 / height)
        let size = NSSize(width: max(120, width * scale), height: max(80, height * scale))
        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        title = "PinFrame 贴图"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isExcludedFromWindowsMenu = true
        minSize = NSSize(width: 120, height: 100)
        level = staysOnTop ? .floating : .normal
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        delegate = self
        setFrameOrigin(NSPoint(x: available.midX - frame.width / 2, y: available.midY - frame.height / 2))

        let view = PinnedImageView()
        view.image = NSImage(cgImage: image, size: NSSize(width: width, height: height))
        view.imageScaling = .scaleProportionallyUpOrDown
        let menu = NSMenu()
        let toggle = NSMenuItem(title: "置顶", action: #selector(toggleOnTop(_:)), keyEquivalent: "")
        toggle.target = self
        toggle.state = staysOnTop ? .on : .off
        menu.addItem(toggle)
        let opacity = NSMenuItem(title: "不透明度", action: nil, keyEquivalent: "")
        let levels = NSMenu()
        for percent in [100, 75, 50, 25] {
            let item = NSMenuItem(title: "\(percent)%", action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = percent
            item.state = percent == 100 ? .on : .off
            levels.addItem(item)
        }
        opacity.submenu = levels
        menu.addItem(opacity)
        let clickThrough = NSMenuItem(title: "启用鼠标穿透", action: #selector(enableClickThrough), keyEquivalent: "")
        clickThrough.target = self
        menu.addItem(clickThrough)
        menu.addItem(.separator())
        let close = NSMenuItem(title: "关闭贴图", action: #selector(close), keyEquivalent: "")
        close.target = self
        menu.addItem(close)
        view.menu = menu
        contentView = view
    }

    func windowWillClose(_ notification: Notification) { onClose?() }

    @objc private func toggleOnTop(_ sender: NSMenuItem) {
        level = level == .floating ? .normal : .floating
        sender.state = level == .floating ? .on : .off
    }

    @objc private func setOpacity(_ sender: NSMenuItem) {
        alphaValue = CGFloat(sender.tag) / 100
        for item in sender.menu?.items ?? [] { item.state = item === sender ? .on : .off }
    }

    @objc private func enableClickThrough() {
        ignoresMouseEvents = true
        onClickThrough?()
    }

    func zoom(with event: NSEvent) {
        guard event.scrollingDeltaY != 0, let available = screen?.visibleFrame else { return }
        let amount = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.015 : 0.1)
        let anchor = convertPoint(toScreen: event.locationInWindow)
        setFrame(Self.zoomedFrame(frame, by: exp(amount), around: anchor,
                                  minimum: minSize, available: available), display: true)
    }

    static func zoomedFrame(
        _ frame: NSRect, by factor: CGFloat, around anchor: NSPoint, minimum: NSSize, available: NSRect
    ) -> NSRect {
        let minimumScale = max(minimum.width / frame.width, minimum.height / frame.height)
        let maximumScale = min(available.width / frame.width, available.height / frame.height)
        let scale = min(max(factor, minimumScale), maximumScale)
        let width = frame.width * scale
        let height = frame.height * scale
        let x = anchor.x - (anchor.x - frame.minX) * scale
        let y = anchor.y - (anchor.y - frame.minY) * scale
        return NSRect(x: min(max(x, available.minX), available.maxX - width),
                      y: min(max(y, available.minY), available.maxY - height), width: width, height: height)
    }
}

@MainActor
private final class PinnedImageView: NSImageView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }

    override func scrollWheel(with event: NSEvent) { (window as? PinnedImage)?.zoom(with: event) }
}
