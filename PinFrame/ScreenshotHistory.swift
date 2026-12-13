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

    var pixelSize: (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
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
    @ObservedObject var pins: PinLibrary
    let onPin: (CGImage) -> Void
    @State private var showPins = false
    @State private var selection: HistoryEntry.ID?
    @State private var pendingRemoval: HistoryEntry?
    @State private var recognized: (id: HistoryEntry.ID, text: String)?
    @State private var error: String?
    @State private var isWorking = false
    @State private var recognitionTarget: HistoryEntry.ID?

    private var selectedEntry: HistoryEntry? { history.entries.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            Picker("视图", selection: $showPins) {
                Text("截图历史").tag(false)
                Text("贴图").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 232)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            Divider()
            if showPins {
                pinnedItems
            } else {
                HStack(spacing: 0) {
                    historyList
                    Divider()
                    if let entry = selectedEntry {
                        preview(for: entry)
                    } else {
                        ContentUnavailableView("暂无截图", systemImage: "photo.on.rectangle",
                                               description: Text("复制、保存或贴图后，截图会出现在这里。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .background(PinFrameStyle.surface)
        .tint(PinFrameStyle.accent)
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
                do { try history.remove(entry) }
                catch { self.error = error.localizedDescription }
            }
        }
    }

    private var historyList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("最近 \(HistoryStorage.limit) 张")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 10)
            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(history.entries) { entry in
                        Button {
                            selection = entry.id
                        } label: {
                            HStack(spacing: 10) {
                                HistoryImage(entry: entry, maxSize: 168)
                                    .frame(width: 78, height: 49)
                                    .background(.quaternary, in: .rect(cornerRadius: 6))
                                    .clipShape(.rect(cornerRadius: 6))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.date.formatted(.dateTime.hour().minute()))
                                        .font(.callout.weight(.medium).monospacedDigit())
                                    Text(entry.date.formatted(.dateTime.month().day()))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(selection == entry.id ? PinFrameStyle.selected : .clear,
                                        in: .rect(cornerRadius: 9))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selection == entry.id ? .isSelected : [])
                        .contextMenu {
                            Button("删除…", role: .destructive) { pendingRemoval = entry }
                        }
                    }
                }
            }
            if let error = history.storageError {
                Text(error).foregroundStyle(.secondary).font(.caption).padding(.horizontal, 10)
            }
        }
        .padding(11)
        .padding(.top, 6)
        .frame(width: 203)
        .background(.quaternary.opacity(0.17))
    }

    private func preview(for entry: HistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                if let size = entry.pixelSize {
                    Text("\(size.width) × \(size.height)")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Button("删除…", role: .destructive) { pendingRemoval = entry }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("更多历史操作")
            }
            HistoryImage(entry: entry, maxSize: 1800)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
                .clipShape(.rect(cornerRadius: 10))

            HStack(spacing: 8) {
                Button {
                    recognitionTarget = entry.id
                    useImage(entry) { image, _ in
                        let text = try await Task.detached(priority: .userInitiated) {
                            try ScreenshotText.recognize(in: image)
                        }.value
                        recognized = (entry.id, text)
                    }
                } label: {
                    Label("识别文字", systemImage: "text.viewfinder")
                }
                Button {
                    useImage(entry) { image, window in
                        try await ImageOutput.savePNG(image, sheetFor: window)
                    }
                } label: {
                    Label("保存 PNG", systemImage: "arrow.down.to.line")
                }
                Button {
                    useImage(entry) { image, _ in onPin(image) }
                } label: {
                    Label("贴图", systemImage: "pin")
                }
                Spacer(minLength: 0)
                Button {
                    useImage(entry) { image, _ in try ImageOutput.copy(image) }
                } label: {
                    Label("复制", systemImage: "square.on.square")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(isWorking)
            if recognitionTarget == entry.id {
                ProgressView("识别文字…").controlSize(.small)
            } else if let recognized, recognized.id == entry.id {
                recognitionResult(recognized.text)
            }
        }
        .padding(16)
    }

    private func recognitionResult(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("识别结果").fontWeight(.semibold)
                Spacer()
                if !text.isEmpty {
                    Button("复制文字") {
                        do { try ScreenshotText.copy(text) }
                        catch { self.error = error.localizedDescription }
                    }
                }
                Button {
                    recognized = nil
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("收起识别结果")
            }
            if text.isEmpty {
                Text("未识别到文字").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    Text(text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 64)
            }
        }
        .padding(11)
        .background(PinFrameStyle.selected, in: .rect(cornerRadius: 9))
    }

    private var pinnedItems: some View {
        Group {
            if pins.items.isEmpty {
                ContentUnavailableView("暂无贴图", systemImage: "pin",
                                       description: Text("截图后选择「贴图」，可将图片留在桌面上。"))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
                        ForEach(pins.items, id: \.self) { pin in
                            VStack(spacing: 8) {
                                Image(nsImage: pin.preview).resizable().scaledToFit()
                                    .frame(height: 112)
                                HStack {
                                    Button("显示贴图") { pin.orderFrontRegardless() }
                                    Spacer()
                                    Button {
                                        pin.close()
                                    } label: {
                                        Image(systemName: "xmark")
                                    }
                                    .accessibilityLabel("关闭贴图")
                                }
                                .buttonStyle(.bordered)
                            }
                            .padding(10)
                            .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 9))
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func useImage(_ entry: HistoryEntry, action: @escaping (CGImage, NSWindow) async throws -> Void) {
        guard !isWorking, let window = NSApp.keyWindow else {
            recognitionTarget = nil
            return
        }
        isWorking = true
        Task {
            defer {
                isWorking = false
                recognitionTarget = nil
            }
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
