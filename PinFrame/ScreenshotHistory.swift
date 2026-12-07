import AppKit
import CryptoKit
import ImageIO
import SwiftUI

struct HistoryEntry: Identifiable, Equatable {
    let url: URL
    let date: Date

    var id: URL { url }

    func image() throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ScreenshotError.renderFailed
        }
        return image
    }

    func thumbnail(maxSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

struct HistoryStorage {
    let directory: URL
    static let limit = 30

    func entries() throws -> [HistoryEntry] {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        let children = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                     options: [.skipsHiddenFiles])
        return try children.compactMap { url -> HistoryEntry? in
            guard url.pathExtension == "png" else { return nil }
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true else { return nil }
            return HistoryEntry(url: url, date: values.contentModificationDate ?? .distantPast)
        }.sorted {
            if $0.date == $1.date { return $0.url.lastPathComponent < $1.url.lastPathComponent }
            return $0.date > $1.date
        }
    }

    func insert(_ png: Data, date: Date) throws -> [HistoryEntry] {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let digest = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        let url = directory.appendingPathComponent(digest).appendingPathExtension("png")
        let lastUse: Date
        if files.fileExists(atPath: url.path) {
            let currentDate = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            lastUse = currentDate.map { max($0, date) } ?? date
        } else {
            try png.write(to: url, options: .atomic)
            lastUse = date
        }
        try files.setAttributes([.modificationDate: lastUse], ofItemAtPath: url.path)
        let entries = try entries()
        for entry in entries.dropFirst(Self.limit) {
            try files.removeItem(at: entry.url)
        }
        return Array(entries.prefix(Self.limit))
    }

    func remove(_ entry: HistoryEntry) throws {
        try FileManager.default.removeItem(at: entry.url)
    }
}

@MainActor
final class ScreenshotHistory: ObservableObject {
    @Published private(set) var entries: [HistoryEntry] = []
    @Published private(set) var storageError: String?
    private let storage: HistoryStorage

    init() {
        let files = FileManager.default
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        storage = HistoryStorage(directory: support.appendingPathComponent("PinFrame/History", isDirectory: true))
    }

    func reload() {
        do {
            entries = Array(try storage.entries().prefix(HistoryStorage.limit))
            storageError = nil
        } catch {
            storageError = error.localizedDescription
        }
    }

    func record(_ image: CGImage) {
        let date = Date()
        Task {
            do {
                let data = try await Task.detached(priority: .utility) { try ImageOutput.png(image) }.value
                entries = try storage.insert(data, date: date)
                storageError = nil
            } catch {
                storageError = error.localizedDescription
            }
        }
    }

    func remove(_ entry: HistoryEntry) throws {
        try storage.remove(entry)
        entries.removeAll { $0.id == entry.id }
    }
}

struct ScreenshotHistoryView: View {
    @ObservedObject var history: ScreenshotHistory
    let onPin: (CGImage) -> Void
    @State private var selection: HistoryEntry.ID?
    @State private var pendingRemoval: HistoryEntry?
    @State private var error: String?
    @State private var isWorking = false

    private var selectedEntry: HistoryEntry? { history.entries.first { $0.id == selection } }

    var body: some View {
        HSplitView {
            List(selection: $selection) {
                ForEach(history.entries) { entry in
                    HStack(spacing: 10) {
                        HistoryImage(entry: entry, maxSize: 112)
                            .frame(width: 56, height: 40)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                        Text(entry.date.formatted(date: .abbreviated, time: .standard))
                            .font(.callout)
                            .monospacedDigit()
                    }
                    .padding(.vertical, 3)
                    .tag(entry.id)
                }
            }
            .frame(minWidth: 205, idealWidth: 245)

            VStack(spacing: 12) {
                if let entry = selectedEntry {
                    HistoryImage(entry: entry, maxSize: 1600)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    HStack(spacing: 8) {
                        Button("复制") { useImage(entry) { image, _ in try ImageOutput.copy(image) } }
                        Button("保存 PNG") {
                            useImage(entry) { image, window in
                                try await ImageOutput.savePNG(image, sheetFor: window)
                            }
                        }
                        Button("贴图") { useImage(entry) { image, _ in onPin(image) } }
                        Button("识别文字") {
                            useImage(entry) { image, window in
                                try await ScreenshotText.present(in: image, on: window)
                            }
                        }
                        Spacer()
                        Button("删除…", role: .destructive) { pendingRemoval = entry }
                    }
                    .disabled(isWorking)
                } else {
                    ContentUnavailableView("暂无截图", systemImage: "photo.on.rectangle",
                                           description: Text("复制、保存或贴图后，截图会出现在这里。"))
                }
                if let error = history.storageError {
                    Text(error).foregroundStyle(.secondary).font(.caption)
                }
            }
            .padding(16)
            .frame(minWidth: 425)
        }
        .onChange(of: history.entries, initial: true) { _, entries in
            if !entries.contains(where: { $0.id == selection }) { selection = entries.first?.id }
        }
        .alert("截图历史操作失败", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("关闭", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
        .confirmationDialog("删除这条历史记录？", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), titleVisibility: .visible, presenting: pendingRemoval) { entry in
            Button("删除", role: .destructive) {
                do {
                    try history.remove(entry)
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
    }

    private func useImage(_ entry: HistoryEntry, action: @escaping (CGImage, NSWindow) async throws -> Void) {
        guard !isWorking, let window = NSApp.keyWindow else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let image = try await Task.detached(priority: .userInitiated) { try entry.image() }.value
                if window.isVisible { try await action(image, window) }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct HistoryImage: View {
    let entry: HistoryEntry
    let maxSize: Int
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .task(id: entry.id) {
            image = nil
            let thumbnail = await Task.detached(priority: .utility) {
                entry.thumbnail(maxSize: maxSize)
            }.value
            if !Task.isCancelled { image = thumbnail }
        }
    }
}
