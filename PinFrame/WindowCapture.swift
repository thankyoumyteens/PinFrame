import AppKit
import ScreenCaptureKit

@MainActor
final class WindowCapture: NSObject, SCContentSharingPickerObserver {
    private var selection: CheckedContinuation<SCContentFilter?, Error>?

    func capture(showsCursor: Bool) async throws -> CGImage? {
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
        return try await Screenshot.capture(filter: filter, showsCursor: showsCursor, windowOnly: true)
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
