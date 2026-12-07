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
    private var editors: [UUID: ScreenshotEditor] = [:]
    private var pins: [UUID: PinnedImage] = [:]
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
        item.button?.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "PinFrame")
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
        for (mode, action) in [
            (CaptureMode.selection, #selector(captureSelection)),
            (.copyWholeScreen, #selector(captureWholeScreen)),
            (.saveWholeScreen, #selector(saveWholeScreen))
        ] {
            let menuTitle = mode == .copyWholeScreen ? mode.title : mode.title + "…"
            let title = shortcuts.registeredTitle(for: mode).map { "\(menuTitle)   \($0)" } ?? menuTitle
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        let windowCapture = NSMenuItem(title: "窗口截图…", action: #selector(captureWindow), keyEquivalent: "")
        windowCapture.target = self
        menu.addItem(windowCapture)
        menu.addItem(.separator())
        let history = NSMenuItem(title: "截图历史…", action: #selector(showHistory), keyEquivalent: "")
        history.target = self
        menu.addItem(history)
        if pins.values.contains(where: \.ignoresMouseEvents) {
            let restore = NSMenuItem(title: "关闭贴图鼠标穿透", action: #selector(restorePinMouseEvents), keyEquivalent: "")
            restore.target = self
            menu.addItem(restore)
        }
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "设置…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let quit = NSMenuItem(title: "退出 PinFrame", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        statusItem?.menu = menu
    }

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
                if let image = try await windowCapture.capture(showsCursor: cursor) {
                    edit(image, on: screen)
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
                if let overlay {
                    frame = overlay.screenshot
                    finishSelection()
                } else {
                    guard let screenshot = try await capture(fromMenu: fromMenu) else { return }
                    frame = screenshot
                }

                switch action {
                case .selection:
                    showSelection(for: frame)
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

    private func capture(fromMenu: Bool) async throws -> Screenshot? {
        let pointer = NSEvent.mouseLocation
        let pointerScreen = NSScreen.screens.first { $0.frame.contains(pointer) }
        let screen = (fromMenu ? statusItem?.button?.window?.screen : nil) ?? pointerScreen ?? NSScreen.main
        guard let displayID = screen?.displayID else { throw ScreenshotError.displayUnavailable }
        let dismissedBanner = captureFeedback.dismiss()
        if fromMenu || dismissedBanner {
            // Allow the menu or banner to leave the frame before capture.
            try await Task.sleep(for: .milliseconds(120))
        }
        guard checkCapturePermission() else { return nil }
        return try await Screenshot.capture(
            displayID: displayID, showsCursor: UserDefaults.standard.bool(forKey: "showsCursor")
        )
    }

    private func showSelection(for screenshot: Screenshot) {
        let panel = SelectionOverlay(screenshot: screenshot)
        overlay = panel
        panel.onOutput = { [weak self] image in self?.history.record(image) }
        panel.onPin = { [weak self] image in
            self?.finishSelection()
            self?.pin(image, on: screenshot.screen)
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
                self.copyWholeScreen(screenshot)
            }
        }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        guard let overlay else { return }
        let screenshot = overlay.screenshot
        let currentScreen = NSScreen.screens.first { $0.displayID == screenshot.screen.displayID }
        if currentScreen?.frame != overlay.frame {
            finishSelection()
            copyWholeScreen(screenshot)
        }
    }

    private func finishSelection() {
        let panel = overlay
        overlay = nil
        panel?.close()
    }

    private func edit(_ image: CGImage, on screen: NSScreen) {
        let id = UUID()
        let editor = ScreenshotEditor(image: image, on: screen)
        editor.onClose = { [weak self] in self?.editors[id] = nil }
        editor.onOutput = { [weak self] image in self?.history.record(image) }
        editor.onPin = { [weak self, weak editor] image in
            self?.pin(image, on: editor?.screen ?? screen)
        }
        editors[id] = editor
        NSApp.activate()
        editor.makeKeyAndOrderFront(nil)
    }

    private func pin(_ image: CGImage, on screen: NSScreen) {
        let id = UUID()
        let onTop = UserDefaults.standard.object(forKey: "pinsStayOnTop") as? Bool ?? true
        let panel = PinnedImage(image: image, on: screen, staysOnTop: onTop)
        panel.onClose = { [weak self] in
            self?.pins[id] = nil
            self?.updateMenu()
        }
        panel.onClickThrough = { [weak self] in self?.updateMenu() }
        pins[id] = panel
        panel.orderFrontRegardless()
    }

    @objc private func restorePinMouseEvents() {
        for pin in pins.values { pin.ignoresMouseEvents = false }
        updateMenu()
    }

    @objc private func showHistory() {
        history.reload()
        if historyWindow == nil {
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 820, height: 510),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
            )
            window.title = "截图历史"
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 640, height: 300)
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.contentViewController = NSHostingController(rootView: ScreenshotHistoryView(history: history) {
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
                contentRect: CGRect(x: 0, y: 0, width: 420, height: 590),
                styleMask: [.titled, .closable], backing: .buffered, defer: false
            )
            window.title = "PinFrame 设置"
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
