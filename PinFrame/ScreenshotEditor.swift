import AppKit

@MainActor
final class ScreenshotEditor: NSWindow, NSWindowDelegate {
    var onClose: (() -> Void)?
    var onPin: ((CGImage) -> Void)?
    var onOutput: ((CGImage) -> Void)?

    private let canvas: AnnotationCanvas
    private let undoButton = NSButton(title: "撤销", target: nil, action: nil)
    private let recognizeButton = NSButton(title: "识别文字", target: nil, action: nil)
    private let toolInstruction = NSTextField(labelWithString: "拖动添加箭头")

    init(image: CGImage, on screen: NSScreen) {
        canvas = AnnotationCanvas(image: image)

        let available = screen.visibleFrame
        let size = NSSize(width: min(960, available.width * 0.85), height: min(700, available.height * 0.85))
        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false
        )
        title = "截图编辑"
        setFrameOrigin(NSPoint(x: available.midX - frame.width / 2, y: available.midY - frame.height / 2))
        contentMinSize = NSSize(width: 580, height: 260)
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        delegate = self

        let tools = NSSegmentedControl(
            labels: ["箭头", "文字", "马赛克"],
            trackingMode: .selectOne, target: self, action: #selector(changeTool(_:))
        )
        tools.selectedSegment = 0
        undoButton.target = self
        undoButton.action = #selector(undoAnnotation)
        undoButton.keyEquivalent = "z"
        undoButton.keyEquivalentModifierMask = .command
        undoButton.isEnabled = false
        recognizeButton.target = self
        recognizeButton.action = #selector(recognizeText)

        let save = NSButton(title: "保存 PNG", target: self, action: #selector(saveImage))
        save.keyEquivalent = "s"
        save.keyEquivalentModifierMask = .command
        let pin = NSButton(title: "贴图", target: self, action: #selector(pinImage))
        let copy = NSButton(title: "复制", target: self, action: #selector(copyImage))
        copy.keyEquivalent = "\r"
        copy.keyEquivalentModifierMask = []
        let toolbar = NSStackView(views: [tools, undoButton, recognizeButton, save, pin, copy])
        toolbar.spacing = 8
        let instruction = toolInstruction
        instruction.textColor = .secondaryLabelColor

        let content = NSView()
        contentView = content
        for view in [canvas, toolbar, instruction] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            toolbar.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            toolbar.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 10),
            instruction.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 8),
            instruction.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            canvas.topAnchor.constraint(equalTo: instruction.bottomAnchor, constant: 8),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        canvas.onText = { [weak self] anchor, unit in self?.promptForText(anchor: anchor, unit: unit) }
        canvas.onChange = { [weak self] in self?.undoButton.isEnabled = self?.canvas.canUndo == true }
        canvas.onError = { [weak self] error in self?.showError(error) }
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "c", attachedSheet == nil {
            copyImage()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    @objc private func changeTool(_ sender: NSSegmentedControl) {
        guard let tool = AnnotationTool(rawValue: sender.selectedSegment) else { return }
        canvas.tool = tool
        toolInstruction.stringValue = tool.instruction
    }

    @objc private func undoAnnotation() { canvas.undo() }

    @objc private func copyImage() {
        do {
            try ImageOutput.copy(canvas.output)
            onOutput?(canvas.output)
            close()
        } catch {
            showError(error)
        }
    }

    @objc private func pinImage() {
        onPin?(canvas.output)
        onOutput?(canvas.output)
        close()
    }

    @objc private func saveImage() {
        let image = canvas.output
        Task {
            do {
                if try await ImageOutput.savePNG(image, sheetFor: self) { onOutput?(image) }
            } catch {
                showError(error)
            }
        }
    }

    @objc private func recognizeText() {
        let image = canvas.output
        recognizeButton.isEnabled = false
        Task {
            defer { recognizeButton.isEnabled = true }
            do {
                try await ScreenshotText.present(in: image, on: self)
            } catch {
                if isVisible, attachedSheet == nil { showError(error) }
            }
        }
    }

    private func promptForText(anchor: CGPoint, unit: CGFloat) {
        let alert = NSAlert()
        alert.messageText = "添加文字"
        alert.addButton(withTitle: "添加")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "输入标注文字"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: self) { [weak self] response in
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard response == .alertFirstButtonReturn, !text.isEmpty else { return }
            self?.canvas.add(.text(text, anchor: anchor, unit: unit))
        }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.beginSheetModal(for: self)
    }
}

@MainActor
private final class AnnotationCanvas: NSView {
    private var document: AnnotationDocument
    private var image: CGImage { document.image }
    private var start: CGPoint?
    private var end: CGPoint?

    var tool: AnnotationTool = .arrow
    var onText: ((CGPoint, CGFloat) -> Void)?
    var onChange: (() -> Void)?
    var onError: ((Error) -> Void)?
    var output: CGImage { document.output }
    var canUndo: Bool { document.canUndo }

    init(image: CGImage) {
        document = AnnotationDocument(image: image)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    private var imageRect: CGRect {
        let available = bounds.insetBy(dx: 12, dy: 12)
        guard available.width > 0, available.height > 0 else { return .zero }
        let scale = min(available.width / CGFloat(image.width), available.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = imageRect
        context.interpolationQuality = .high
        context.draw(output, in: rect)

        guard let start, let end else { return }
        tool.drawDraft(in: context, from: start, to: end, clippedTo: rect)
    }

    override func resetCursorRects() { addCursorRect(imageRect, cursor: .crosshair) }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let rect = imageRect
        guard rect.contains(point) else { return }
        if tool == .text {
            onText?(pixelPoint(point, in: rect), CGFloat(image.width) / rect.width)
        } else {
            start = point
            end = point
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard start != nil else { return }
        end = clampedPoint(for: event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let start else { return }
        let end = clampedPoint(for: event)
        self.start = nil
        self.end = nil
        needsDisplay = true
        let rect = imageRect
        guard rect.width > 0, rect.height > 0 else { return }
        let first = pixelPoint(start, in: rect)
        let last = pixelPoint(end, in: rect)
        let unit = CGFloat(image.width) / rect.width
        if let annotation = tool.annotation(from: first, to: last, unit: unit) {
            add(annotation)
        }
    }

    func add(_ annotation: Annotation) { update { try $0.add(annotation) } }

    func undo() {
        guard canUndo else { return }
        update { try $0.undo() }
    }

    private func update(_ change: (inout AnnotationDocument) throws -> Void) {
        do {
            try change(&document)
            needsDisplay = true
            onChange?()
        } catch {
            onError?(error)
        }
    }

    private func pixelPoint(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        let unit = CGFloat(image.width) / rect.width
        return CGPoint(x: (point.x - rect.minX) * unit, y: (point.y - rect.minY) * unit)
    }

    private func clampedPoint(for event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        let rect = imageRect
        return CGPoint(x: min(max(point.x, rect.minX), rect.maxX),
                       y: min(max(point.y, rect.minY), rect.maxY))
    }

}
