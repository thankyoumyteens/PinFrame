import AppKit
import Vision

enum ScreenshotText {
    static func recognize(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = false
        let supported = try request.supportedRecognitionLanguages()
        let preferred = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
        let languages = preferred.filter { supported.contains($0) }
        if !languages.isEmpty { request.recognitionLanguages = languages }

        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }

    @MainActor
    static func present(in image: CGImage, on window: NSWindow) async throws {
        let text = try await Task.detached(priority: .userInitiated) { try recognize(in: image) }.value
        guard window.isVisible, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = text.isEmpty ? "未识别到文字" : "识别结果"
        if !text.isEmpty {
            alert.addButton(withTitle: "复制文字")
            alert.addButton(withTitle: "关闭")
            alert.accessoryView = resultView(text)
        } else {
            alert.addButton(withTitle: "关闭")
        }
        let response = await alert.beginSheetModal(for: window)
        guard !text.isEmpty, response == .alertFirstButtonReturn else { return }
        try copy(text)
    }

    @MainActor
    static func copy(_ text: String) throws {
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        guard clipboard.setString(text, forType: .string) else { throw ScreenshotError.clipboardUnavailable }
    }

    @MainActor
    private static func resultView(_ text: String) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 240))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let view = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.maxSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.string = text
        scroll.documentView = view
        return scroll
    }
}
