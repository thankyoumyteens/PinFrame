import AppKit
import ScreenCaptureKit

struct WindowSnapshot {
    let image: CGImage
    let screenFrame: CGRect

    @MainActor
    func placement(on screen: NSScreen) -> CGRect {
        let visible = screen.visibleFrame
        let available = visible.insetBy(dx: 16, dy: 16)
        let ratio = CGFloat(image.width) / CGFloat(image.height)
        let frame: CGRect
        if available.contains(screenFrame), abs(screenFrame.width - screenFrame.height * ratio) < 3 {
            frame = screenFrame
        } else {
            let desiredWidth = screenFrame.width > 0 ? screenFrame.width : CGFloat(image.width) / screen.backingScaleFactor
            let width = min(desiredWidth, available.width, max(1, available.height - 56) * ratio)
            let height = width / ratio
            frame = CGRect(x: available.midX - width / 2, y: available.midY - height / 2,
                           width: width, height: height)
        }
        return CGRect(x: frame.minX - screen.frame.minX, y: screen.frame.maxY - frame.maxY,
                      width: frame.width, height: frame.height)
    }
}

@MainActor
final class WindowCapture: NSObject, SCContentSharingPickerObserver {
    private var selection: CheckedContinuation<SCContentFilter?, Error>?

    func capture(showsCursor: Bool) async throws -> WindowSnapshot? {
        let picker = SCContentSharingPicker.shared
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = .singleWindow
        configuration.allowsChangingSelectedContent = false
        picker.defaultConfiguration = configuration
        picker.add(self)
        picker.isActive = true
        defer {
            picker.remove(self)
            picker.isActive = false
        }

        let filter = try await withCheckedThrowingContinuation { continuation in
            selection = continuation
            picker.present(using: .window)
        }
        guard let filter else { return nil }
        let image = try await Screenshot.capture(filter: filter, showsCursor: showsCursor, windowOnly: true)
        let rect: CGRect
        if #available(macOS 15.2, *), let window = filter.includedWindows.first {
            rect = window.frame
        } else {
            rect = filter.contentRect
        }
        let primaryTop = NSScreen.screens.first { $0.displayID == CGMainDisplayID() }?.frame.maxY ?? 0
        let screenFrame = CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
        return WindowSnapshot(image: image, screenFrame: screenFrame)
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in finish(with: .success(nil)) }
    }

    nonisolated func contentSharingPicker(
        _ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?
    ) {
        Task { @MainActor in finish(with: .success(filter)) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in finish(with: .failure(error)) }
    }

    private func finish(with result: Result<SCContentFilter?, Error>) {
        let continuation = selection
        selection = nil
        continuation?.resume(with: result)
    }
}
