import AppKit

@MainActor
final class SelectionOverlay: NSPanel, NSTextFieldDelegate {
    let screenshot: Screenshot?
    let targetScreen: NSScreen
    let isWindowCapture: Bool
    var onCancel: (() -> Void)?
    var onOutput: ((CGImage) -> Void)?
    var onPin: ((CGImage) -> Void)?

    private let selectionView: SelectionView
    private let toolbarView = NSView()
    private let status = NSTextField(labelWithString: "")
    private let copy = HUDButton("复制 ↵", primary: true, width: 78, target: nil, action: nil)
    private let full = HUDButton("选中整屏 ↵", width: 88, target: nil, action: nil)
    private let undo = HUDButton("撤销标注", symbol: "arrow.uturn.backward", target: nil, action: nil)
    private let toolsRow = NSStackView()
    private let initialRow = NSStackView()
    private var toolButtons: [HUDButton] = []
    private var textInput: (field: NSTextField, point: CGPoint)?
    private var isPresenting = false

    override var canBecomeKey: Bool { true }

    init(screen: NSScreen, image: CGImage, screenshot: Screenshot?, windowRect: CGRect? = nil) {
        self.screenshot = screenshot
        targetScreen = screen
        isWindowCapture = windowRect != nil
        selectionView = SelectionView(image: image, windowRect: windowRect,
                                      background: windowRect == nil ? nil : screenshot?.image)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hasShadow = false
        backgroundColor = .black
        acceptsMouseMovedEvents = true
        contentView = selectionView
        initialFirstResponder = selectionView

        toolbarView.appearance = NSAppearance(named: .darkAqua)
        toolbarView.wantsLayer = true
        toolbarView.layer?.backgroundColor = PinFrameStyle.graphite.cgColor
        toolbarView.layer?.borderColor = NSColor.white.withAlphaComponent(0.17).cgColor
        toolbarView.layer?.borderWidth = 1
        toolbarView.layer?.cornerRadius = 11
        toolbarView.layer?.shadowColor = NSColor.black.cgColor
        toolbarView.layer?.shadowOpacity = 0.3
        toolbarView.layer?.shadowRadius = 9
        toolbarView.layer?.shadowOffset = CGSize(width: 0, height: -3)
        selectionView.addSubview(toolbarView)

        let specs = [("调整选区", "arrow.up.and.down.and.arrow.left.and.right"),
                     ("箭头", "arrow.up.right"), ("文字", "textformat"), ("马赛克", "circle.grid.3x3.fill")]
        toolButtons = specs.enumerated().map { index, spec in
            let button = HUDButton(spec.0, symbol: spec.1, target: self, action: #selector(changeTool(_:)))
            button.tag = index
            return button
        }
        toolButtons[0].isHidden = isWindowCapture
        if isWindowCapture { selectionView.tool = .arrow }
        undo.target = self
        undo.action = #selector(undoAnnotation)
        let save = HUDButton("保存 PNG", symbol: "arrow.down.to.line", target: self, action: #selector(saveSelection))
        let pin = HUDButton("贴图", symbol: "pin", target: self, action: #selector(pinSelection))
        let more = HUDButton("更多操作", symbol: "ellipsis", target: self, action: #selector(showMore(_:)))
        copy.target = self
        copy.action = #selector(copySelection)
        copy.keyEquivalentModifierMask = []

        let separator = NSBox()
        separator.boxType = .custom
        separator.fillColor = .white.withAlphaComponent(0.24)
        separator.borderWidth = 0
        separator.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([separator.widthAnchor.constraint(equalToConstant: 1),
                                     separator.heightAnchor.constraint(equalToConstant: 20)])
        for view in toolButtons as [NSView] + [undo, separator, save, pin, more, copy] {
            toolsRow.addArrangedSubview(view)
        }

        let hint = NSTextField(labelWithString: "拖动框选截图")
        hint.textColor = .white
        hint.font = .systemFont(ofSize: 13, weight: .medium)
        full.target = self
        full.action = #selector(selectWholeScreen)
        full.keyEquivalentModifierMask = []
        for view in [hint, full, HUDButton("取消", symbol: "xmark", target: self,
                                          action: #selector(cancelSelection))] as [NSView] {
            initialRow.addArrangedSubview(view)
        }
        for row in [toolsRow, initialRow] {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 4
            row.edgeInsets = NSEdgeInsets(top: 6, left: 7, bottom: 6, right: 7)
            row.translatesAutoresizingMaskIntoConstraints = false
            toolbarView.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: toolbarView.leadingAnchor),
                row.topAnchor.constraint(equalTo: toolbarView.topAnchor)
            ])
        }
        status.font = .systemFont(ofSize: 12, weight: .medium)
        status.textColor = .white
        status.drawsBackground = true
        status.backgroundColor = PinFrameStyle.graphite
        status.alignment = .center
        status.lineBreakMode = .byTruncatingTail
        status.wantsLayer = true
        status.layer?.cornerRadius = 6
        status.layer?.masksToBounds = true
        selectionView.addSubview(status)

        selectionView.onChange = { [weak self] in self?.refreshToolbar() }
        selectionView.onLayout = { [weak self] in self?.layoutToolbar() }
        selectionView.onText = { [weak self] point in self?.beginText(at: point) }
        selectionView.onError = { [weak self] error in self?.showStatus(error.localizedDescription) }
        refreshToolbar()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if textInput != nil, event.charactersIgnoringModifiers == "\r" {
            return false
        }
        if textInput == nil, !isPresenting,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": copySelection(); return true
            case "s": saveSelection(); return true
            case "z": undoAnnotation(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if textInput != nil {
            finishText(commit: false)
        } else {
            cancelSelection()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            finishText(commit: true)
        case #selector(NSResponder.cancelOperation(_:)):
            finishText(commit: false)
        default:
            return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        finishText(commit: true, restoreFocus: false)
    }

    private func beginText(at point: CGPoint) {
        finishText(commit: true)
        let bounds: CGRect
        if let selection = selectionView.readySelection, selection.width >= 112, selection.height >= 42 {
            bounds = selection
        } else {
            bounds = selectionView.bounds
        }
        let width = min(230, max(1, bounds.width - 16))
        let height: CGFloat = 26
        let x = min(max(point.x, bounds.minX + 8), bounds.maxX - width - 8)
        let y = min(max(point.y, bounds.minY + 8), bounds.maxY - height - 8)
        let field = NSTextField(frame: CGRect(x: x, y: y, width: width, height: height))
        field.appearance = NSAppearance(named: .darkAqua)
        field.textColor = .white
        field.backgroundColor = PinFrameStyle.graphite
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15, weight: .semibold)
        field.placeholderString = "输入标注文字"
        field.setAccessibilityLabel("标注文字")
        field.delegate = self
        textInput = (field, point)
        selectionView.addSubview(field, positioned: .above, relativeTo: nil)
        refreshToolbar()
        makeFirstResponder(field)
    }

    private func finishText(commit: Bool, restoreFocus: Bool = true) {
        guard let input = textInput else { return }
        textInput = nil
        input.field.delegate = nil
        let value = (input.field.currentEditor()?.string ?? input.field.stringValue)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if restoreFocus { makeFirstResponder(selectionView) }
        input.field.removeFromSuperview()
        refreshToolbar()
        if commit, !value.isEmpty { selectionView.addText(value, at: input.point) }
    }

    private func refreshToolbar() {
        let ready = selectionView.readySelection != nil
        toolbarView.isHidden = selectionView.isAdjusting
        toolsRow.isHidden = !ready
        initialRow.isHidden = ready
        for control in toolsRow.arrangedSubviews.compactMap({ $0 as? NSControl }) {
            control.isEnabled = ready && !isPresenting
        }
        for button in toolButtons {
            button.isSelected = button.tag == (selectionView.tool.map { $0.rawValue + 1 } ?? 0)
        }
        undo.isEnabled = ready && !isPresenting && selectionView.canUndo
        full.isEnabled = !selectionView.isAdjusting && !isPresenting
        copy.keyEquivalent = copy.isEnabled && textInput == nil ? "\r" : ""
        full.keyEquivalent = !ready && full.isEnabled && textInput == nil ? "\r" : ""
        showStatus(textInput != nil ? "按 Return 添加文字" : "")
    }

    private func showStatus(_ text: String) {
        status.stringValue = text
        status.isHidden = text.isEmpty
        layoutToolbar()
    }

    private func layoutToolbar() {
        let bounds = selectionView.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let selection = selectionView.readySelection
        let size = (selection == nil ? initialRow : toolsRow).fittingSize
        let margin: CGFloat = 10
        let safeFrame = targetScreen.visibleFrame
        let screenFrame = targetScreen.frame
        let safeBounds = CGRect(x: safeFrame.minX - screenFrame.minX, y: screenFrame.maxY - safeFrame.maxY,
                                width: safeFrame.width, height: safeFrame.height).insetBy(dx: margin, dy: margin)
        let x = min(max((selection?.midX ?? bounds.midX) - size.width / 2, safeBounds.minX),
                    max(safeBounds.minX, safeBounds.maxX - size.width))
        var y = safeBounds.maxY - size.height
        if let selection {
            if selection.maxY + margin + size.height <= safeBounds.maxY {
                y = selection.maxY + margin
            } else if selection.minY - margin - size.height >= safeBounds.minY {
                y = selection.minY - margin - size.height
            }
        }
        toolbarView.frame = CGRect(origin: CGPoint(x: x, y: y), size: size).integral
        if !status.isHidden {
            let width = min(status.intrinsicContentSize.width + 16, safeBounds.width)
            let top = toolbarView.frame.minY - 28
            status.frame = CGRect(x: min(max(x, safeBounds.minX), safeBounds.maxX - width),
                                  y: top >= safeBounds.minY ? top : toolbarView.frame.maxY + 4,
                                  width: width, height: 24).integral
        }
    }

    @objc private func showMore(_ sender: NSButton) {
        finishText(commit: true)
        let menu = NSMenu()
        let actions: [(String, Selector)] = [
            ("识别文字", #selector(recognizeText)), ("选中整屏", #selector(selectWholeScreen)),
            ("取消截图", #selector(cancelSelection))
        ]
        for (title, action) in actions where !isWindowCapture || action != #selector(selectWholeScreen) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 5), in: sender)
    }

    private func outputImage() -> CGImage? {
        guard !isPresenting else { return nil }
        finishText(commit: true)
        do {
            return try selectionView.outputImage()
        } catch {
            showStatus(error.localizedDescription)
            return nil
        }
    }

    @objc private func changeTool(_ sender: NSButton) {
        finishText(commit: true)
        selectionView.tool = AnnotationTool(rawValue: sender.tag - 1)
        selectionView.updateCursorAtMouseLocation()
        makeFirstResponder(selectionView)
        refreshToolbar()
    }

    @objc private func undoAnnotation() {
        finishText(commit: true)
        selectionView.undo()
    }

    @objc private func copySelection() {
        guard let image = outputImage() else { return }
        do {
            try ImageOutput.copy(image)
            onOutput?(image)
            onCancel?()
        } catch {
            showStatus(error.localizedDescription)
        }
    }

    @objc private func pinSelection() {
        guard let image = outputImage() else { return }
        onOutput?(image)
        onPin?(image)
    }

    @objc private func saveSelection() {
        guard let image = outputImage() else { return }
        presentOutput { [self] in
            if try await ImageOutput.savePNG(image, sheetFor: self) {
                onOutput?(image)
                return "已保存 PNG"
            }
            return nil
        }
    }

    @objc private func recognizeText() {
        guard let image = outputImage() else { return }
        presentOutput { [self] in
            try await ScreenshotText.present(in: image, on: self)
            return nil
        }
    }

    private func presentOutput(_ action: @escaping @MainActor () async throws -> String?) {
        isPresenting = true
        refreshToolbar()
        Task {
            let status: String?
            do { status = try await action() }
            catch { status = error.localizedDescription }
            isPresenting = false
            refreshToolbar()
            if let status { showStatus(status) }
        }
    }

    @objc private func selectWholeScreen() {
        guard !isPresenting else { return }
        finishText(commit: true)
        selectionView.selectWholeScreen()
    }

    @objc private func cancelSelection() {
        guard attachedSheet == nil else { return }
        finishText(commit: false)
        onCancel?()
    }
}

@MainActor
private final class SelectionView: NSView {
    var onChange: (() -> Void)?
    var onLayout: (() -> Void)?
    var onText: ((CGPoint) -> Void)?
    var onError: ((Error) -> Void)?
    var tool: AnnotationTool?

    private let preview: NSImage
    private let background: NSImage?
    private let windowRect: CGRect?
    private var pointerTracking: NSTrackingArea?
    private var document: AnnotationDocument
    private var markedPreview: NSImage?
    private let minimumSize: CGFloat = 2
    private let edgeTolerance: CGFloat = 6
    private var drag: Drag?
    private var draft: (start: CGPoint, end: CGPoint, tool: AnnotationTool)?
    private var selection: CGRect?

    private enum Edge {
        case min, max
    }

    private enum Drag {
        case draw(from: CGPoint)
        case move(CGRect, from: CGPoint)
        case resize(CGRect, from: CGPoint, horizontal: Edge?, vertical: Edge?)
    }

    private enum PointerTarget {
        case draw, move, idle
        case resize(horizontal: Edge?, vertical: Edge?)
        case annotate(AnnotationTool)
    }

    var isAdjusting: Bool { drag != nil || draft != nil }
    var canUndo: Bool { document.canUndo }

    var readySelection: CGRect? {
        guard !isAdjusting, let selection,
              selection.width >= minimumSize, selection.height >= minimumSize else { return nil }
        return selection
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(image: CGImage, windowRect: CGRect? = nil, background: CGImage? = nil) {
        document = AnnotationDocument(image: image)
        preview = NSImage(cgImage: image, size: .zero)
        self.background = background.map { NSImage(cgImage: $0, size: .zero) }
        self.windowRect = windowRect
        selection = windowRect
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .cursorUpdate, .mouseMoved],
                                  owner: self, userInfo: nil)
        pointerTracking = area
        addTrackingArea(area)
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(at: pointer(for: event)) }
    override func mouseMoved(with event: NSEvent) { updateCursor(at: pointer(for: event)) }

    func updateCursorAtMouseLocation() {
        guard let window else { return }
        let location = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if bounds.contains(location) { updateCursor(at: location) }
    }

    private var imageRect: CGRect { windowRect ?? bounds }

    private func updateCursor(at point: CGPoint) {
        if let drag {
            switch drag {
            case .resize(_, _, let horizontal, let vertical):
                Self.resizeCursor(horizontal: horizontal, vertical: vertical).set()
            case .move:
                NSCursor.closedHand.set()
            case .draw:
                NSCursor.crosshair.set()
            }
            return
        }
        if subviews.contains(where: { !$0.isHidden && $0.frame.contains(point) }) {
            NSCursor.arrow.set()
            return
        }
        let cursor: NSCursor
        switch pointerTarget(at: point) {
        case .resize(let horizontal, let vertical):
            cursor = Self.resizeCursor(horizontal: horizontal, vertical: vertical)
        case .move:
            cursor = .openHand
        case .annotate(.text):
            cursor = .iBeam
        case .draw, .annotate:
            cursor = .crosshair
        case .idle:
            cursor = .arrow
        }
        cursor.set()
    }

    override func draw(_ dirtyRect: NSRect) {
        if windowRect != nil {
            PinFrameStyle.graphite.setFill()
            bounds.fill()
            background?.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            preview.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        }
        if let selection, let markedPreview {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: selection).addClip()
            markedPreview.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1,
                               respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        } else if let windowRect {
            preview.draw(in: windowRect, from: .zero, operation: .sourceOver, fraction: 1,
                         respectFlipped: true, hints: nil)
        }
        let shade = NSBezierPath(rect: bounds)
        if let selection { shade.appendRect(selection) }
        shade.windingRule = .evenOdd
        PinFrameStyle.graphite.withAlphaComponent(0.66).setFill()
        shade.fill()

        if let selection {
            if let draft, let context = NSGraphicsContext.current?.cgContext {
                draft.tool.drawDraft(in: context, from: draft.start, to: draft.end, clippedTo: selection)
            }
            let border = NSBezierPath(rect: selection)
            PinFrameStyle.edge.setStroke()
            border.lineWidth = 1.5
            border.stroke()

            if windowRect == nil, selection.width >= minimumSize, selection.height >= minimumSize {
                if drag == nil {
                    let handles = [
                        CGPoint(x: selection.minX, y: selection.minY), CGPoint(x: selection.midX, y: selection.minY),
                        CGPoint(x: selection.maxX, y: selection.minY), CGPoint(x: selection.minX, y: selection.midY),
                        CGPoint(x: selection.maxX, y: selection.midY), CGPoint(x: selection.minX, y: selection.maxY),
                        CGPoint(x: selection.midX, y: selection.maxY), CGPoint(x: selection.maxX, y: selection.maxY)
                    ]
                    NSColor.white.setStroke()
                    PinFrameStyle.jade.setFill()
                    for point in handles {
                        let handle = NSBezierPath(roundedRect: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6),
                                                  xRadius: 1.3, yRadius: 1.3)
                        handle.fill()
                        handle.stroke()
                    }
                }
                drawDimensions(for: selection)
            }
        }
    }

    private func drawDimensions(for rect: CGRect) {
        guard let pixels = Screenshot.pixelRect(in: document.image, selection: rect, in: imageRect) else { return }
        let label = NSAttributedString(string: "\(Int(pixels.width)) × \(Int(pixels.height))", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white
        ])
        let size = label.size()
        let width = size.width + 12
        let x = min(max(rect.minX, bounds.minX + 8), bounds.maxX - width - 8)
        let y = rect.minY >= 31 ? rect.minY - 29 : rect.minY + 8
        PinFrameStyle.graphite.setFill()
        NSBezierPath(roundedRect: CGRect(x: x, y: y, width: width, height: 22), xRadius: 5, yRadius: 5).fill()
        label.draw(at: CGPoint(x: x + 6, y: y + (22 - size.height) / 2))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = pointer(for: event)
        switch pointerTarget(at: point) {
        case .annotate(let tool):
            if tool == .text {
                onText?(point)
            } else {
                draft = (point, point, tool)
                onChange?()
            }
            return
        case .move:
            guard let selection else { return }
            drag = .move(selection, from: point)
            NSCursor.closedHand.set()
        case .resize(let horizontal, let vertical):
            guard let selection else { return }
            drag = .resize(selection, from: point, horizontal: horizontal, vertical: vertical)
            Self.resizeCursor(horizontal: horizontal, vertical: vertical).set()
        case .draw:
            drag = .draw(from: point)
            selection = nil
        case .idle:
            return
        }
        onChange?()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        if draft != nil, let selection {
            self.draft?.end = pointer(for: event, in: selection)
            needsDisplay = true
            return
        }
        updateSelection(event)
    }

    override func mouseUp(with event: NSEvent) {
        if let draft, let selection {
            self.draft = nil
            let end = pointer(for: event, in: selection)
            if let annotation = draft.tool.annotation(from: pixelPoint(draft.start), to: pixelPoint(end), unit: unit) {
                updateDocument { try $0.add(annotation) }
            } else {
                onChange?()
            }
            needsDisplay = true
            return
        }
        guard drag != nil else { return }
        updateSelection(event)
        drag = nil
        selection = readySelection
        onChange?()
        needsDisplay = true
        updateCursorAtMouseLocation()
    }

    func selectWholeScreen() {
        guard !isAdjusting, windowRect == nil else { return }
        selection = bounds
        onChange?()
        needsDisplay = true
    }

    func outputImage() throws -> CGImage? {
        guard let rect = readySelection else { return nil }
        if windowRect != nil { return document.output }
        guard let image = Screenshot.crop(document.output, selection: rect, in: imageRect) else {
            throw ScreenshotError.renderFailed
        }
        return image
    }

    func addText(_ value: String, at point: CGPoint) {
        guard let rect = readySelection else { return }
        let lower = pixelPoint(CGPoint(x: rect.minX, y: rect.maxY))
        let upper = pixelPoint(CGPoint(x: rect.maxX, y: rect.minY))
        let region = CGRect(origin: lower, size: CGSize(width: upper.x - lower.x, height: upper.y - lower.y))
        let annotation = Annotation.text(value, anchor: pixelPoint(point), unit: unit, bounds: region)
        updateDocument { try $0.add(annotation) }
    }

    func undo() {
        guard canUndo, !isAdjusting else { return }
        updateDocument { try $0.undo() }
    }

    private func updateDocument(_ change: (inout AnnotationDocument) throws -> Void) {
        do {
            try change(&document)
            markedPreview = canUndo ? NSImage(cgImage: document.output, size: .zero) : nil
            onChange?()
            needsDisplay = true
        } catch {
            onChange?()
            onError?(error)
        }
    }

    private var unit: CGFloat { CGFloat(document.image.width) / imageRect.width }

    private func pixelPoint(_ point: CGPoint) -> CGPoint {
        let rect = imageRect
        let yScale = CGFloat(document.image.height) / rect.height
        return CGPoint(x: (point.x - rect.minX) * unit, y: (rect.maxY - point.y) * yScale)
    }

    private func pointer(for event: NSEvent, in rect: CGRect? = nil) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        let rect = rect ?? bounds
        return CGPoint(
            x: min(max(point.x, rect.minX), rect.maxX),
            y: min(max(point.y, rect.minY), rect.maxY)
        )
    }

    private func updateSelection(_ event: NSEvent) {
        guard let drag else { return }
        let point = pointer(for: event)
        switch drag {
        case .draw(let start):
            selection = CGRect(
                x: min(start.x, point.x), y: min(start.y, point.y),
                width: abs(point.x - start.x), height: abs(point.y - start.y)
            )
        case .move(let rect, let start):
            let x = min(max(rect.minX + point.x - start.x, bounds.minX), bounds.maxX - rect.width)
            let y = min(max(rect.minY + point.y - start.y, bounds.minY), bounds.maxY - rect.height)
            selection = CGRect(origin: CGPoint(x: x, y: y), size: rect.size)
        case .resize(let rect, let start, let horizontal, let vertical):
            let x = resizedRange(rect.minX...rect.maxX, edge: horizontal,
                                 delta: point.x - start.x, limits: bounds.minX...bounds.maxX)
            let y = resizedRange(rect.minY...rect.maxY, edge: vertical,
                                 delta: point.y - start.y, limits: bounds.minY...bounds.maxY)
            selection = CGRect(x: x.lowerBound, y: y.lowerBound,
                               width: x.upperBound - x.lowerBound, height: y.upperBound - y.lowerBound)
        }
        needsDisplay = true
    }

    private func edge(near point: CGFloat, min: CGFloat, max: CGFloat) -> Edge? {
        let distanceToMin = abs(point - min)
        let distanceToMax = abs(point - max)
        guard Swift.min(distanceToMin, distanceToMax) <= edgeTolerance else { return nil }
        return distanceToMin <= distanceToMax ? .min : .max
    }

    private func pointerTarget(at point: CGPoint) -> PointerTarget {
        guard let selection = readySelection else { return .draw }
        if windowRect != nil {
            if let tool, selection.contains(point) { return .annotate(tool) }
            return .idle
        }
        guard selection.insetBy(dx: -edgeTolerance, dy: -edgeTolerance).contains(point) else { return .draw }
        let horizontal = edge(near: point.x, min: selection.minX, max: selection.maxX)
        let vertical = edge(near: point.y, min: selection.minY, max: selection.maxY)
        if horizontal != nil || vertical != nil {
            return .resize(horizontal: horizontal, vertical: vertical)
        }
        if let tool { return .annotate(tool) }
        return .move
    }

    private static func resizeCursor(horizontal: Edge?, vertical: Edge?) -> NSCursor {
        if #available(macOS 15, *) {
            let position: NSCursor.FrameResizePosition
            switch (horizontal, vertical) {
            case (.min, .min): position = .topLeft
            case (.min, .max): position = .bottomLeft
            case (.max, .min): position = .topRight
            case (.max, .max): position = .bottomRight
            case (.min, nil): position = .left
            case (.max, nil): position = .right
            case (nil, .min): position = .top
            case (nil, .max): position = .bottom
            case (nil, nil): return .crosshair
            }
            return .frameResize(position: position, directions: .all)
        }
        if let horizontal, let vertical {
            return horizontal == vertical ? downRightCursor : upRightCursor
        }
        return horizontal == nil ? .resizeUpDown : .resizeLeftRight
    }

    private static let downRightCursor = diagonalResizeCursor(flipped: true)
    private static let upRightCursor = diagonalResizeCursor(flipped: false)

    private static func diagonalResizeCursor(flipped: Bool) -> NSCursor {
        let size = NSSize(width: 24, height: 24)
        let image = NSImage(size: size, flipped: flipped) { _ in
            let path = NSBezierPath()
            path.move(to: CGPoint(x: 5, y: 5))
            path.line(to: CGPoint(x: 19, y: 19))
            path.move(to: CGPoint(x: 5, y: 11))
            path.line(to: CGPoint(x: 5, y: 5))
            path.line(to: CGPoint(x: 11, y: 5))
            path.move(to: CGPoint(x: 13, y: 19))
            path.line(to: CGPoint(x: 19, y: 19))
            path.line(to: CGPoint(x: 19, y: 13))
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.lineWidth = 4
            NSColor.white.setStroke()
            path.stroke()
            path.lineWidth = 2
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: 12, y: 12))
    }

    private func resizedRange(_ range: ClosedRange<CGFloat>, edge: Edge?, delta: CGFloat,
                              limits: ClosedRange<CGFloat>) -> ClosedRange<CGFloat> {
        switch edge {
        case .min:
            let lower = min(max(range.lowerBound + delta, limits.lowerBound), range.upperBound - minimumSize)
            return lower...range.upperBound
        case .max:
            let upper = max(min(range.upperBound + delta, limits.upperBound), range.lowerBound + minimumSize)
            return range.lowerBound...upper
        case nil:
            return range
        }
    }
}
