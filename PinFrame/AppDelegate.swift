import AppKit
import SwiftUI

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let shortcuts = Shortcuts()
    private let history = ScreenshotHistory()
    private let windowCapture = WindowCapture()
    private let captureFeedback = CaptureFeedback()
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var historyWindow: NSWindow?
    private var overlay: SelectionOverlay?
    private let pins = PinLibrary()
    private var captureInProgress = false

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = PinFrameStyle.panelMark()
        statusItem = item
        shortcuts.onCapture = { [weak self] mode in self?.startCapture(mode) }
        shortcuts.onChange = { [weak self] in self?.updateMenu() }
        shortcuts.start()
        updateMenu()
    }

    func applicationWillTerminate(_ notification: Notification) {
        shortcuts.stop()
    }

    private func updateMenu() {
        let menu = NSMenu()
        let heading = NSMenuItem(title: "PinFrame", action: nil, keyEquivalent: "")
        heading.image = PinFrameStyle.panelMark()
        menu.addItem(heading)
        menu.addItem(.separator())

        func add(_ title: String, _ symbol: String, _ action: Selector,
                 key: String = "", shortcut: String? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.image = PinFrameStyle.symbol(symbol, size: 14)
            if let shortcut {
                let paragraph = NSMutableParagraphStyle()
                paragraph.tabStops = [NSTextTab(textAlignment: .right, location: 186)]
                let label = NSMutableAttributedString(string: "\(title)\t\(shortcut)", attributes: [
                    .font: NSFont.menuFont(ofSize: 0), .paragraphStyle: paragraph
                ])
                label.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                                   range: NSRange(location: (title as NSString).length + 1,
                                                  length: (shortcut as NSString).length))
                item.attributedTitle = label
            }
            menu.addItem(item)
        }

        add("区域截图", CaptureMode.selection.symbol, #selector(captureSelection),
            shortcut: shortcuts.registeredTitle(for: .selection))
        add("窗口截图", "macwindow", #selector(captureWindow))
        add("复制整屏", CaptureMode.copyWholeScreen.symbol, #selector(captureWholeScreen),
            shortcut: shortcuts.registeredTitle(for: .copyWholeScreen))
        add("保存整屏", CaptureMode.saveWholeScreen.symbol, #selector(saveWholeScreen),
            shortcut: shortcuts.registeredTitle(for: .saveWholeScreen))
        menu.addItem(.separator())
        add("截图历史", "photo.on.rectangle", #selector(showHistory))
        if pins.items.contains(where: \.ignoresMouseEvents) {
            add("关闭贴图鼠标穿透", "cursorarrow", #selector(restorePinMouseEvents))
        }
        add("设置", "gearshape", #selector(showSettings), key: ",")
        menu.addItem(.separator())
        add("退出 PinFrame", "power", #selector(quit), key: "q")
        statusItem?.menu = menu
    }

    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func captureSelection() { startCapture(.selection, fromMenu: true) }
    @objc private func captureWholeScreen() { startCapture(.copyWholeScreen, fromMenu: true) }
    @objc private func saveWholeScreen() { startCapture(.saveWholeScreen, fromMenu: true) }

    @objc private func captureWindow() {
        guard !captureInProgress, overlay?.attachedSheet == nil else { return }
        guard let screen = statusItem?.button?.window?.screen ?? NSScreen.main else {
            showError(ScreenshotError.displayUnavailable)
            return
        }
        finishSelection()
        captureFeedback.dismiss()
        captureInProgress = true
        Task {
            defer { captureInProgress = false }
            do {
                try await Task.sleep(for: .milliseconds(120))
                guard checkCapturePermission() else { return }
                let cursor = UserDefaults.standard.bool(forKey: "showsCursor")
                if let snapshot = try await windowCapture.capture(showsCursor: cursor) {
                    let target = NSScreen.screens.max {
                        Self.overlap($0.frame, snapshot.screenFrame) < Self.overlap($1.frame, snapshot.screenFrame)
                    }.flatMap { Self.overlap($0.frame, snapshot.screenFrame) > 0 ? $0 : nil } ?? screen
                    let background: Screenshot?
                    if let displayID = target.displayID {
                        background = try? await Screenshot.capture(displayID: displayID, showsCursor: false)
                    } else {
                        background = nil
                    }
                    let panel = SelectionOverlay(screen: target, image: snapshot.image, screenshot: background,
                                                 windowRect: snapshot.placement(on: target))
                    showSelection(panel, original: snapshot.image)
                }
            } catch {
                showError(error)
            }
        }
    }

    private func startCapture(_ action: CaptureMode, fromMenu: Bool = false) {
        guard !captureInProgress, overlay?.attachedSheet == nil else { return }
        if action == .selection, let overlay {
            overlay.makeKeyAndOrderFront(nil)
            return
        }

        captureInProgress = true
        Task {
            defer { captureInProgress = false }
            do {
                let frame: Screenshot
                if let overlay, !overlay.isWindowCapture, let screenshot = overlay.screenshot {
                    frame = screenshot
                    finishSelection()
                } else {
                    let closedOverlay = overlay != nil
                    finishSelection()
                    guard let screenshot = try await capture(fromMenu: fromMenu, afterOverlay: closedOverlay)
                    else { return }
                    frame = screenshot
                }

                switch action {
                case .selection:
                    let panel = SelectionOverlay(screen: frame.screen, image: frame.image, screenshot: frame)
                    showSelection(panel, original: frame.image)
                case .copyWholeScreen:
                    copyWholeScreen(frame)
                case .saveWholeScreen:
                    if try await ImageOutput.savePNG(frame.image, suggestedName: "PinFrame-整屏.png") {
                        history.record(frame.image)
                        captureFeedback.show(.saved, on: frame.screen)
                    }
                }
            } catch {
                showError(error)
            }
        }
    }

    private static func overlap(_ frame: CGRect, _ other: CGRect) -> CGFloat {
        let intersection = frame.intersection(other)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }

    private func capture(fromMenu: Bool, afterOverlay: Bool) async throws -> Screenshot? {
        let pointer = NSEvent.mouseLocation
        let pointerScreen = NSScreen.screens.first { $0.frame.contains(pointer) }
        let screen = (fromMenu ? statusItem?.button?.window?.screen : nil) ?? pointerScreen ?? NSScreen.main
        guard let displayID = screen?.displayID else { throw ScreenshotError.displayUnavailable }
        let dismissedBanner = captureFeedback.dismiss()
        if fromMenu || dismissedBanner || afterOverlay {
            // Allow the menu or banner to leave the frame before capture.
            try await Task.sleep(for: .milliseconds(120))
        }
        guard checkCapturePermission() else { return nil }
        return try await Screenshot.capture(
            displayID: displayID, showsCursor: UserDefaults.standard.bool(forKey: "showsCursor")
        )
    }

    private func showSelection(_ panel: SelectionOverlay, original: CGImage) {
        overlay = panel
        panel.onOutput = { [weak self] image in self?.history.record(image) }
        panel.onPin = { [weak self, weak panel] image in
            guard let self, let screen = panel?.targetScreen else { return }
            self.finishSelection()
            self.pin(image, on: screen)
        }
        panel.onCancel = { [weak self] in self?.finishSelection() }
        panel.orderFrontRegardless()
        panel.makeKey()
        Task { [weak self, weak panel] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, let panel, self.overlay === panel, panel.attachedSheet == nil else { return }
            if !panel.isOnActiveSpace || !panel.isVisible || !panel.occlusionState.contains(.visible)
                || !panel.isKeyWindow {
                self.finishSelection()
                if !panel.isWindowCapture, let screenshot = panel.screenshot {
                    self.copyWholeScreen(screenshot)
                } else {
                    do {
                        try ImageOutput.copy(original)
                        self.history.record(original)
                    } catch {
                        self.showError(error)
                    }
                }
            }
        }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        guard let overlay else { return }
        let currentScreen = NSScreen.screens.first { $0.displayID == overlay.targetScreen.displayID }
        if currentScreen?.frame != overlay.frame {
            finishSelection()
            if !overlay.isWindowCapture, let screenshot = overlay.screenshot { copyWholeScreen(screenshot) }
        }
    }

    private func finishSelection() {
        let panel = overlay
        overlay = nil
        panel?.close()
    }

    private func pin(_ image: CGImage, on screen: NSScreen) {
        let onTop = UserDefaults.standard.object(forKey: "pinsStayOnTop") as? Bool ?? true
        let panel = PinnedImage(image: image, on: screen, staysOnTop: onTop)
        panel.onClose = { [weak self, weak panel] in
            self?.pins.items.removeAll { $0 === panel }
            self?.updateMenu()
        }
        panel.onClickThrough = { [weak self] in self?.updateMenu() }
        pins.items.append(panel)
        panel.orderFrontRegardless()
    }

    @objc private func restorePinMouseEvents() {
        for pin in pins.items where pin.ignoresMouseEvents { pin.setClickThrough(false) }
    }

    @objc private func showHistory() {
        history.reload()
        if historyWindow == nil {
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 900, height: 600),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
            )
            window.title = "截图历史"
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 730, height: 430)
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.contentViewController = NSHostingController(rootView: ScreenshotHistoryView(history: history, pins: pins) {
                [weak self, weak window] image in
                guard let self, let screen = window?.screen ?? NSScreen.main else { return }
                self.pin(image, on: screen)
            })
            window.center()
            historyWindow = window
        }
        NSApp.activate()
        historyWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 730, height: 485),
                styleMask: [.titled, .closable], backing: .buffered, defer: false
            )
            window.title = "设置"
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.moveToActiveSpace]
            window.delegate = self
            window.contentViewController = NSHostingController(rootView: PinFrameSettings(shortcuts: shortcuts))
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        shortcuts.cancelRecording()
    }

    func windowWillClose(_ notification: Notification) {
        shortcuts.cancelRecording()
    }

    private func copyWholeScreen(_ screenshot: Screenshot) {
        do {
            try ImageOutput.copy(screenshot.image)
            history.record(screenshot.image)
            captureFeedback.show(.copied, on: screenshot.screen)
        } catch {
            showError(error)
        }
    }

    private func checkCapturePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() { return true }
        showPermissionAlert()
        return false
    }

    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "PinFrame 需要屏幕录制权限"
        alert.informativeText = "在系统设置中允许 PinFrame 录制屏幕。授权后重新打开 PinFrame，再试一次。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert(error: error)
        NSApp.activate()
        alert.runModal()
    }
}
