import AppKit

@MainActor
final class PinLibrary: ObservableObject {
    @Published var items: [PinnedImage] = []
}

@MainActor
final class PinnedImage: NSPanel, NSWindowDelegate, NSMenuDelegate {
    var onClose: (() -> Void)?
    var onClickThrough: (() -> Void)?
    let preview: NSImage

    private let imageView = PinnedImageView()
    private let onTopButton = HUDButton("置顶", width: 48, target: nil, action: nil)
    private let opacity = NSSlider(value: 100, minValue: 25, maxValue: 100, target: nil, action: nil)
    private let percent = NSTextField(labelWithString: "100%")
    private let clickThrough = NSButton(checkboxWithTitle: "鼠标穿透", target: nil, action: nil)

    override var canBecomeKey: Bool { true }

    init(image: CGImage, on screen: NSScreen, staysOnTop: Bool) {
        let available = screen.visibleFrame
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let scale = min(1 / screen.backingScaleFactor, available.width * 0.55 / width,
                        available.height * 0.55 / height)
        let size = NSSize(width: max(330, width * scale), height: max(140, height * scale + 46))
        preview = NSImage(cgImage: image, size: NSSize(width: width, height: height))
        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        title = "PinFrame 贴图"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isExcludedFromWindowsMenu = true
        minSize = NSSize(width: 330, height: 140)
        level = staysOnTop ? .floating : .normal
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        delegate = self
        setFrameOrigin(NSPoint(x: available.midX - frame.width / 2, y: available.midY - frame.height / 2))

        let content = NSView()
        content.appearance = NSAppearance(named: .darkAqua)
        content.wantsLayer = true
        content.layer?.backgroundColor = PinFrameStyle.graphite.cgColor
        contentView = content
        imageView.image = preview
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 5
        imageView.layer?.masksToBounds = true

        onTopButton.target = self
        onTopButton.action = #selector(toggleOnTop)
        onTopButton.isSelected = staysOnTop
        opacity.target = self
        opacity.action = #selector(changeOpacity)
        opacity.isContinuous = true
        opacity.trackFillColor = PinFrameStyle.jade
        opacity.setAccessibilityLabel("不透明度")
        opacity.controlSize = .small
        percent.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        percent.alignment = .right
        let opacityLabel = NSTextField(labelWithString: "不透明度")
        opacityLabel.font = .systemFont(ofSize: 11)
        clickThrough.target = self
        clickThrough.action = #selector(toggleClickThrough)
        clickThrough.controlSize = .small
        clickThrough.font = .systemFont(ofSize: 11)
        let footer = NSStackView(views: [onTopButton, opacityLabel, opacity, percent, clickThrough])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 6
        let closeButton = HUDButton("关闭贴图", symbol: "xmark", width: 30, target: self, action: #selector(close))
        closeButton.layer?.backgroundColor = PinFrameStyle.graphite.cgColor

        for view in [imageView, footer, closeButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 6),
            imageView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -6),
            imageView.topAnchor.constraint(equalTo: content.topAnchor, constant: 6),
            imageView.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -4),
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -5),
            opacity.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),
            percent.widthAnchor.constraint(equalToConstant: 34),
            closeButton.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            closeButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8)
        ])
        let menu = NSMenu()
        menu.delegate = self
        imageView.menu = menu
    }

    func windowWillClose(_ notification: Notification) { onClose?() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let toggle = NSMenuItem(title: "置顶", action: #selector(toggleOnTop), keyEquivalent: "")
        toggle.target = self
        toggle.state = level == .floating ? .on : .off
        menu.addItem(toggle)
        let opacityItem = NSMenuItem(title: "不透明度", action: nil, keyEquivalent: "")
        let levels = NSMenu()
        for value in [100, 75, 50, 25] {
            let item = NSMenuItem(title: "\(value)%", action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = value
            item.state = opacity.integerValue == value ? .on : .off
            levels.addItem(item)
        }
        opacityItem.submenu = levels
        menu.addItem(opacityItem)
        let clickThrough = NSMenuItem(title: "启用鼠标穿透", action: #selector(toggleClickThrough), keyEquivalent: "")
        clickThrough.target = self
        menu.addItem(clickThrough)
        menu.addItem(.separator())
        let close = NSMenuItem(title: "关闭贴图", action: #selector(close), keyEquivalent: "")
        close.target = self
        menu.addItem(close)
    }

    @objc private func toggleOnTop() {
        level = level == .floating ? .normal : .floating
        onTopButton.isSelected = level == .floating
    }

    @objc private func setOpacity(_ sender: NSMenuItem) {
        opacity.integerValue = sender.tag
        changeOpacity()
    }

    @objc private func changeOpacity() {
        alphaValue = CGFloat(opacity.doubleValue) / 100
        percent.stringValue = "\(opacity.integerValue)%"
    }

    @objc private func toggleClickThrough() { setClickThrough(!ignoresMouseEvents) }

    func setClickThrough(_ enabled: Bool) {
        ignoresMouseEvents = enabled
        clickThrough.state = enabled ? .on : .off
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
