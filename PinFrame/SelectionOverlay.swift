import AppKit

@MainActor
final class SelectionOverlay: NSPanel, NSTextFieldDelegate {
    let screenshot: Screenshot
    var onCancel: (() -> Void)?
    var onOutput: ((CGImage) -> Void)?
    var onPin: ((CGImage) -> Void)?

    private let selectionView: SelectionView
    private let instruction = NSTextField(labelWithString: "拖动框选截图")
    private let copy = NSButton(title: "复制 ↵", target: nil, action: nil)
    private let full = NSButton(title: "选中整屏", target: nil, action: nil)
    private let undo = NSButton(title: "撤销", target: nil, action: nil)
    private var selectionControls: [NSControl] = []
    private var toolbarBottom: NSLayoutConstraint?
    private var toolbarTop: NSLayoutConstraint?
    private var textInput: (field: NSTextField, point: CGPoint)?
    private var isPresenting = false

    override var canBecomeKey: Bool { true }

    init(screenshot: Screenshot) {
        self.screenshot = screenshot
        selectionView = SelectionView(image: screenshot.image)
        super.init(
            contentRect: screenshot.screen.frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        setFrame(screenshot.screen.frame, display: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hasShadow = false
        backgroundColor = .black
        contentView = selectionView
        initialFirstResponder = selectionView

        let tools = NSSegmentedControl(labels: ["调整选区", "箭头", "文字", "马赛克"],
                                       trackingMode: .selectOne, target: self, action: #selector(changeTool(_:)))
        tools.selectedSegment = 0
        undo.target = self
        undo.action = #selector(undoAnnotation)
        let recognize = NSButton(title: "识别文字", target: self, action: #selector(recognizeText))
        let save = NSButton(title: "保存 PNG", target: self, action: #selector(saveSelection))
        let pin = NSButton(title: "贴图", target: self, action: #selector(pinSelection))
        copy.target = self
        copy.action = #selector(copySelection)
        copy.keyEquivalentModifierMask = []
        full.target = self
        full.action = #selector(selectWholeScreen)
        full.keyEquivalentModifierMask = []
        let cancel = NSButton(title: "取消 Esc", target: self, action: #selector(cancelSelection))
        selectionControls = [tools, undo, recognize, save, pin, copy]

        instruction.textColor = .white
        instruction.font = .systemFont(ofSize: 13, weight: .medium)
        let toolsRow = NSStackView(views: [tools, undo])
        toolsRow.spacing = 8
        let actionsRow = NSStackView(views: [recognize, save, pin, copy, full, cancel])
        actionsRow.spacing = 8
        let stack = NSStackView(views: [instruction, toolsRow, actionsRow])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let bar = NSVisualEffectView()
        bar.material = .hudWindow
        bar.blendingMode = .withinWindow
        bar.state = .active
        bar.appearance = NSAppearance(named: .darkAqua)
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 10
        bar.layer?.masksToBounds = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        selectionView.addSubview(bar)
        bar.addSubview(stack)
        let bottom = bar.bottomAnchor.constraint(equalTo: selectionView.bottomAnchor, constant: -28)
        toolbarBottom = bottom
        toolbarTop = bar.topAnchor.constraint(equalTo: selectionView.topAnchor, constant: 28)
        NSLayoutConstraint.activate([
            bar.centerXAnchor.constraint(equalTo: selectionView.centerXAnchor),
            bottom,
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: bar.bottomAnchor)
        ])
        selectionView.onChange = { [weak self] in self?.refreshToolbar() }
        selectionView.onText = { [weak self] point in self?.beginText(at: point) }
        selectionView.onError = { [weak self] error in self?.instruction.stringValue = error.localizedDescription }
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
        let bounds = selectionView.bounds
        let width = min(230, max(1, bounds.width - 16))
        let height: CGFloat = 26
        let x = min(max(point.x, bounds.minX + 8), bounds.maxX - width - 8)
        let y = min(max(point.y, bounds.minY + 8), bounds.maxY - height - 8)
        let field = NSTextField(frame: CGRect(x: x, y: y, width: width, height: height))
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
        let canOutput = ready && !isPresenting
        for control in selectionControls { control.isEnabled = canOutput }
        undo.isEnabled = canOutput && selectionView.canUndo
        full.isEnabled = !selectionView.isAdjusting && !isPresenting
        copy.keyEquivalent = canOutput && textInput == nil ? "\r" : ""
        full.keyEquivalent = !ready && full.isEnabled && textInput == nil ? "\r" : ""
        full.title = full.keyEquivalent.isEmpty ? "选中整屏" : "选中整屏 ↵"
        copy.title = copy.keyEquivalent.isEmpty ? "复制" : "复制 ↵"
        instruction.stringValue = textInput != nil ? "按 Return 添加文字" : selectionView.instruction

        if let rect = selectionView.readySelection {
            let useTop = rect.maxY > selectionView.bounds.maxY - 135 && rect.minY >= 135
            if toolbarTop?.isActive != useTop {
                toolbarTop?.isActive = false
                toolbarBottom?.isActive = false
                if useTop { toolbarTop?.isActive = true }
                else { toolbarBottom?.isActive = true }
            }
        }
    }

    private func outputImage() -> CGImage? {
        guard !isPresenting else { return nil }
        finishText(commit: true)
        do {
            return try selectionView.outputImage()
        } catch {
            instruction.stringValue = error.localizedDescription
            return nil
        }
    }

    @objc private func changeTool(_ sender: NSSegmentedControl) {
        finishText(commit: true)
        selectionView.tool = AnnotationTool(rawValue: sender.selectedSegment - 1)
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
            instruction.stringValue = error.localizedDescription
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
            if let status { instruction.stringValue = status }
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
    var onText: ((CGPoint) -> Void)?
    var onError: ((Error) -> Void)?
    var tool: AnnotationTool?

    private let preview: NSImage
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

    var isAdjusting: Bool { drag != nil || draft != nil }
    var canUndo: Bool { document.canUndo }

    var instruction: String {
        guard selection != nil else { return "拖动框选截图" }
        return tool?.instruction ?? "拖动选区或边缘调整"
    }

    var readySelection: CGRect? {
        guard !isAdjusting, let selection,
              selection.width >= minimumSize, selection.height >= minimumSize else { return nil }
        return selection
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(image: CGImage) {
        document = AnnotationDocument(image: image)
        preview = NSImage(cgImage: image, size: .zero)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func draw(_ dirtyRect: NSRect) {
        preview.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        if let selection, let markedPreview {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: selection).addClip()
            markedPreview.draw(in: bounds, from: .zero, operation: .copy, fraction: 1,
                               respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
        let shade = NSBezierPath(rect: bounds)
        if let selection { shade.appendRect(selection) }
        shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.45).setFill()
        shade.fill()

        if let selection {
            if let draft, let context = NSGraphicsContext.current?.cgContext {
                draft.tool.drawDraft(in: context, from: draft.start, to: draft.end, clippedTo: selection)
            }
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: selection)
            border.lineWidth = 1
            border.stroke()

            if readySelection != nil {
                NSColor.white.setFill()
                for x in [selection.minX, selection.maxX] {
                    for y in [selection.minY, selection.maxY] {
                        NSBezierPath(rect: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)).fill()
                    }
                }
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = pointer(for: event)
        if let selection = readySelection, let tool, selection.contains(point) {
            if tool == .text {
                onText?(point)
            } else {
                draft = (point, point, tool)
                onChange?()
            }
            return
        }
        if let selection = readySelection,
           selection.insetBy(dx: -edgeTolerance, dy: -edgeTolerance).contains(point) {
            let horizontal = edge(near: point.x, min: selection.minX, max: selection.maxX)
            let vertical = edge(near: point.y, min: selection.minY, max: selection.maxY)
            if horizontal == nil && vertical == nil {
                drag = .move(selection, from: point)
            } else {
                drag = .resize(selection, from: point, horizontal: horizontal, vertical: vertical)
            }
        } else {
            drag = .draw(from: point)
            selection = nil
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
    }

    func selectWholeScreen() {
        guard !isAdjusting else { return }
        selection = bounds
        onChange?()
        needsDisplay = true
    }

    func outputImage() throws -> CGImage? {
        guard let rect = readySelection else { return nil }
        guard let image = Screenshot.crop(document.output, selection: rect, in: bounds) else {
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

    private var unit: CGFloat { CGFloat(document.image.width) / bounds.width }

    private func pixelPoint(_ point: CGPoint) -> CGPoint {
        let yScale = CGFloat(document.image.height) / bounds.height
        return CGPoint(x: (point.x - bounds.minX) * unit, y: (bounds.maxY - point.y) * yScale)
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
