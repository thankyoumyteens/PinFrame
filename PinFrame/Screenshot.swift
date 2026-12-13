import AppKit
import Darwin
import ScreenCaptureKit
import UniformTypeIdentifiers

struct Screenshot {
    let image: CGImage
    let screen: NSScreen

    @MainActor
    static func capture(displayID: CGDirectDisplayID, showsCursor: Bool) async throws -> Screenshot {
        let content = try await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true
        )
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenshotError.displayUnavailable
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let image = try await capture(filter: filter, showsCursor: showsCursor)
        guard let screen = NSScreen.screens.first(where: { $0.displayID == displayID }) else {
            throw ScreenshotError.displayUnavailable
        }
        return Screenshot(image: image, screen: screen)
    }

    @MainActor
    static func capture(filter: SCContentFilter, showsCursor: Bool, windowOnly: Bool = false) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = max(1, Int((filter.contentRect.width * scale).rounded()))
        configuration.height = max(1, Int((filter.contentRect.height * scale).rounded()))
        configuration.showsCursor = showsCursor
        configuration.ignoreShadowsSingleWindow = windowOnly
        configuration.ignoreGlobalClipSingleWindow = windowOnly
        return try await SCScreenshotManager.captureImage(
            contentFilter: filter, configuration: configuration
        )
    }

    // The selection view and CGImage crop rectangles both use a top-left origin.
    static func crop(_ image: CGImage, selection: CGRect, in viewBounds: CGRect) -> CGImage? {
        guard let pixels = pixelRect(in: image, selection: selection, in: viewBounds) else { return nil }
        return image.cropping(to: pixels)
    }

    static func pixelRect(in image: CGImage, selection: CGRect, in viewBounds: CGRect) -> CGRect? {
        guard viewBounds.width > 0, viewBounds.height > 0 else { return nil }
        let selection = selection.standardized.intersection(viewBounds)
        guard !selection.isNull && !selection.isEmpty else { return nil }

        let scaleX = CGFloat(image.width) / viewBounds.width
        let scaleY = CGFloat(image.height) / viewBounds.height
        let pixels = CGRect(
            x: (selection.minX - viewBounds.minX) * scaleX,
            y: (selection.minY - viewBounds.minY) * scaleY,
            width: selection.width * scaleX,
            height: selection.height * scaleY
        ).integral
        return pixels.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

enum ScreenshotError: LocalizedError {
    case displayUnavailable
    case renderFailed
    case clipboardUnavailable

    var errorDescription: String? {
        switch self {
        case .displayUnavailable: return "无法获取目标显示器。"
        case .renderFailed: return "无法生成截图。"
        case .clipboardUnavailable: return "无法写入剪贴板。"
        }
    }
}

enum ImageOutput {
    static let saveDirectoryKey = "saveDirectoryPath"
    static let savesPNGDirectlyKey = "savesPNGDirectly"

    static func saveDirectory(for path: String) -> URL {
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        if !path.isEmpty, files.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
            return URL(fileURLWithPath: path, isDirectory: true)
        }

        return files.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? files.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    static func png(_ image: CGImage) throws -> Data {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ScreenshotError.renderFailed
        }
        return data
    }

    @MainActor
    @discardableResult
    static func savePNG(_ image: CGImage, suggestedName: String = "PinFrame.png", sheetFor window: NSWindow? = nil) async throws -> Bool {
        let defaults = UserDefaults.standard
        let directory = saveDirectory(for: defaults.string(forKey: saveDirectoryKey) ?? "")
        if defaults.bool(forKey: savesPNGDirectlyKey) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            let stem = (suggestedName as NSString).deletingPathExtension
            let name = "\(stem)-\(formatter.string(from: .now))"
            try writeUniquePNG(image, named: name, in: directory)
            return true
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        panel.directoryURL = directory

        let response: NSApplication.ModalResponse
        if let window {
            response = await panel.beginSheetModal(for: window)
        } else {
            NSApp.activate()
            response = await panel.begin()
        }
        guard response == .OK, let url = panel.url else { return false }
        panel.orderOut(nil)
        try png(image).write(to: url, options: .atomic)
        return true
    }

    static func writeUniquePNG(_ image: CGImage, named name: String, in directory: URL) throws {
        let files = FileManager.default
        let temporary = directory.appendingPathComponent(".PinFrame-\(UUID()).tmp")
        let data = try png(image)
        try data.write(to: temporary, options: .atomic)
        defer { try? files.removeItem(at: temporary) }

        var number = 1
        while true {
            let filename = number == 1 ? name : "\(name)-\(number)"
            let destination = directory.appendingPathComponent(filename).appendingPathExtension("png")
            let error = temporary.withUnsafeFileSystemRepresentation { source in
                destination.withUnsafeFileSystemRepresentation { target in
                    renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                }
            }
            switch error {
            case 0:
                return
            case EEXIST:
                number += 1
            case ENOTSUP:
                do {
                    try data.write(to: destination, options: .withoutOverwriting)
                    return
                } catch CocoaError.fileWriteFileExists {
                    number += 1
                }
            default:
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(error), userInfo: [NSFilePathErrorKey: destination.path])
            }
        }
    }

    @MainActor
    static func copy(_ image: CGImage) throws {
        let item = NSPasteboardItem()
        let data = try png(image)
        guard item.setData(data, forType: .png) else { throw ScreenshotError.clipboardUnavailable }
        if let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        guard clipboard.writeObjects([item]) else { throw ScreenshotError.clipboardUnavailable }
    }
}
