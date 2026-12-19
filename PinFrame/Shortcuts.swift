import AppKit
import Carbon
import ServiceManagement
import SwiftUI

enum CaptureMode: UInt32, CaseIterable {
    case selection = 1
    case copyWholeScreen = 2
    case saveWholeScreen = 3

    var title: String {
        switch self {
        case .selection: return "区域截图"
        case .copyWholeScreen: return "复制整屏"
        case .saveWholeScreen: return "保存整屏为 PNG"
        }
    }

    var symbol: String {
        switch self {
        case .selection: return "viewfinder"
        case .copyWholeScreen: return "square.on.square"
        case .saveWholeScreen: return "arrow.down.to.line"
        }
    }

    var defaultShortcut: CaptureShortcut {
        switch self {
        case .selection: return .init(keyCode: kVK_ANSI_S, modifiers: controlKey | optionKey, keyName: "S")
        case .copyWholeScreen:
            return .init(keyCode: kVK_ANSI_S, modifiers: controlKey | optionKey | shiftKey, keyName: "S")
        case .saveWholeScreen:
            return .init(keyCode: kVK_ANSI_D, modifiers: controlKey | optionKey | shiftKey, keyName: "D")
        }
    }

    var defaultsKey: String { "captureShortcut.\(rawValue)" }
}

struct ShortcutSlot: Hashable {
    static let indices = 0..<3
    let mode: CaptureMode
    let index: Int
}

private enum ShortcutModifiers {
    static let keys = [
        (mask: controlKey, symbol: "⌃", name: "Control"),
        (mask: optionKey, symbol: "⌥", name: "Option"),
        (mask: shiftKey, symbol: "⇧", name: "Shift"),
        (mask: cmdKey, symbol: "⌘", name: "Command")
    ]

    static let combinations = (1..<(1 << keys.count))
        .filter { $0.nonzeroBitCount > 1 }
        .map { bits in
            keys.enumerated().reduce(0) { flags, entry in
                bits & (1 << entry.offset) == 0 ? flags : flags | entry.element.mask
            }
        }

    static func symbols(for flags: Int) -> String {
        keys.filter { flags & $0.mask != 0 }.map(\.symbol).joined()
    }
}

struct CaptureShortcut: Codable {
    let keyCode: UInt32
    let modifiers: UInt32
    let keyName: String

    init(keyCode: Int, modifiers: Int, keyName: String) {
        self.keyCode = UInt32(keyCode)
        self.modifiers = UInt32(modifiers)
        self.keyName = keyName
    }

    var title: String {
        ShortcutModifiers.symbols(for: Int(modifiers)) + keyName
    }

    var keycaps: [String] {
        ShortcutModifiers.keys.filter { Int(modifiers) & $0.mask != 0 }.map(\.symbol) + [keyName]
    }

    func matches(_ other: Self) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    static func loadBindings(for mode: CaptureMode, defaults: UserDefaults) -> [Int: Self] {
        if let data = defaults.data(forKey: mode.defaultsKey) {
            let decoder = PropertyListDecoder()
            if let bindings = try? decoder.decode([Int: Self].self, from: data) {
                return bindings.filter { ShortcutSlot.indices.contains($0.key) }
            }
            if let shortcut = try? decoder.decode(Self.self, from: data) {
                return [0: shortcut]
            }
        }
        if let value = defaults.string(forKey: mode.defaultsKey), let shortcut = Self(legacyValue: value) {
            return [0: shortcut]
        }
        return [0: mode.defaultShortcut]
    }

    private init?(legacyValue: String) {
        let keyName = String(legacyValue.suffix(1))
        let keys = ["S": kVK_ANSI_S, "D": kVK_ANSI_D, "F": kVK_ANSI_F]
        let modifiers = [
            "controlOption": controlKey | optionKey,
            "controlOptionShift": controlKey | optionKey | shiftKey,
            "commandOption": cmdKey | optionKey,
            "commandOptionShift": cmdKey | optionKey | shiftKey
        ]
        guard let key = keys[keyName], let flags = modifiers[String(legacyValue.dropLast())] else { return nil }
        self.init(keyCode: key, modifiers: flags, keyName: keyName)
    }

    init(event: NSEvent) {
        let flags = event.modifierFlags

        var modifiers = 0
        if flags.contains(.control) { modifiers |= controlKey }
        if flags.contains(.option) { modifiers |= optionKey }
        if flags.contains(.shift) { modifiers |= shiftKey }
        if flags.contains(.command) { modifiers |= cmdKey }
        self.init(keyCode: Int(event.keyCode), modifiers: modifiers, keyName: Self.keyName(for: event))
    }

    var isModifierOnly: Bool {
        Self.modifierKeyCodes.contains(Int(keyCode))
    }

    private static let modifierKeyCodes: Set<Int> = [
        kVK_Shift, kVK_RightShift, kVK_Control, kVK_RightControl, kVK_Option, kVK_RightOption,
        kVK_Command, kVK_RightCommand, kVK_Function, kVK_CapsLock
    ]

    func withModifiers(_ flags: Int) -> Self {
        Self(keyCode: Int(keyCode), modifiers: flags, keyName: keyName)
    }

    private static func keyName(for event: NSEvent) -> String {
        let special = [
            kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Space: "Space",
            kVK_Escape: "Esc", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down"
        ]
        if let name = special[Int(event.keyCode)] { return name }
        if let code = event.charactersIgnoringModifiers?.unicodeScalars.first?.value,
           (UInt32(NSF1FunctionKey)...UInt32(NSF20FunctionKey)).contains(code) {
            return "F\(code - UInt32(NSF1FunctionKey) + 1)"
        }
        if let characters = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers,
           !characters.isEmpty {
            return characters.uppercased()
        }
        return "Key \(event.keyCode)"
    }
}

@MainActor
final class Shortcuts: ObservableObject {
    private struct Registration {
        let id: UInt32
        let reference: EventHotKeyRef
    }

    private struct Recording {
        let slot: ShortcutSlot
        let modifiers: Int?
    }

    private nonisolated static let signature: OSType = 0x50494E46 // PINF
    private let defaults: UserDefaults
    private var eventHandler: EventHandlerRef?
    private var registrations: [ShortcutSlot: Registration] = [:]
    private var nextEventID: UInt32 = 0
    private var keyMonitor: Any?

    @Published private(set) var choices: [ShortcutSlot: CaptureShortcut] = [:]
    @Published private(set) var errors: [ShortcutSlot: String] = [:]
    @Published private var recording: Recording?

    var recordingSlot: ShortcutSlot? { recording?.slot }

    var recordingInstruction: String? {
        guard let recording else { return nil }
        guard let modifiers = recording.modifiers else { return "按下单键或组合键。" }
        if modifiers == 0 { return "按下要绑定的主键。" }
        return "已选 \(ShortcutModifiers.symbols(for: modifiers))，按下主键。"
    }

    var onCapture: ((CaptureMode) -> Void)?
    var onChange: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func start() {
        for mode in CaptureMode.allCases {
            for (index, shortcut) in CaptureShortcut.loadBindings(for: mode, defaults: defaults) {
                choices[ShortcutSlot(mode: mode, index: index)] = shortcut
            }
        }
        retry()
    }

    func stop() {
        cancelRecording()
        for registration in registrations.values { UnregisterEventHotKey(registration.reference) }
        registrations.removeAll()
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
    }

    private func slots(for mode: CaptureMode) -> [ShortcutSlot] {
        ShortcutSlot.indices.map { ShortcutSlot(mode: mode, index: $0) }
    }

    func boundSlots(for mode: CaptureMode) -> [ShortcutSlot] {
        slots(for: mode).filter { choices[$0] != nil }
    }

    func nextFreeSlot(for mode: CaptureMode) -> ShortcutSlot? {
        slots(for: mode).first { choices[$0] == nil }
    }

    func registeredTitle(for mode: CaptureMode) -> String? {
        let titles = boundSlots(for: mode).compactMap { slot in
            registrations[slot] == nil ? nil : choices[slot]?.title
        }
        return titles.isEmpty ? nil : titles.joined(separator: " / ")
    }

    var hasUnregisteredBindings: Bool {
        choices.contains { slot, shortcut in registrations[slot] == nil && !shortcut.isModifierOnly }
    }

    func retry() {
        for mode in CaptureMode.allCases {
            for slot in boundSlots(for: mode) where registrations[slot] == nil {
                if let shortcut = choices[slot] { set(shortcut, for: slot) }
            }
        }
    }

    func beginRecording(for slot: ShortcutSlot, modifiers: Int? = nil, in window: NSWindow) {
        cancelRecording()
        recording = Recording(slot: slot, modifiers: modifiers)
        errors[slot] = nil
        var candidate: CaptureShortcut?
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self, weak window] event in
            guard let self, let window, event.window === window else { return event }
            switch event.type {
            case .keyDown:
                if !event.isARepeat { candidate = CaptureShortcut(event: event) }
            case .keyUp:
                if let candidate, candidate.keyCode == UInt32(event.keyCode) {
                    self.finishRecording(candidate)
                }
            default:
                break
            }
            return nil
        }
        if keyMonitor == nil {
            cancelRecording()
            errors[slot] = "无法开始录制快捷键。"
        }
    }

    func cancelRecording() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        recording = nil
    }

    func remove(_ slot: ShortcutSlot) {
        if recordingSlot == slot { cancelRecording() }
        if let old = registrations.removeValue(forKey: slot) { UnregisterEventHotKey(old.reference) }
        choices[slot] = nil
        errors[slot] = nil
        saveBindings(for: slot.mode)
        onChange?()
    }

    private func finishRecording(_ shortcut: CaptureShortcut) {
        guard let recording, !shortcut.isModifierOnly else { return }
        let binding = recording.modifiers.map { shortcut.withModifiers($0) } ?? shortcut
        cancelRecording()
        set(binding, for: recording.slot)
    }

    private func handleHotKey(id: UInt32) {
        guard let slot = registrations.first(where: { $0.value.id == id })?.key,
              let shortcut = choices[slot] else { return }
        if recording != nil {
            finishRecording(shortcut)
        } else {
            onCapture?(slot.mode)
        }
    }

    func set(_ shortcut: CaptureShortcut, for slot: ShortcutSlot) {
        guard ShortcutSlot.indices.contains(slot.index) else { return }
        guard !shortcut.isModifierOnly else {
            errors[slot] = "请修改此快捷键，为修饰键加上一个主键。"
            return
        }
        let matchesCurrent = choices[slot]?.matches(shortcut) == true
        if registrations[slot] != nil && matchesCurrent {
            errors[slot] = nil
            return
        }

        if let conflict = choices.first(where: {
            $0.key != slot && $0.value.matches(shortcut) && (!matchesCurrent || registrations[$0.key] != nil)
        })?.key {
            errors[slot] = "\(shortcut.title) 已用于「\(conflict.mode.title)」。"
            return
        }

        guard let registration = registerHotKey(shortcut, for: slot) else { return }
        if let old = registrations.updateValue(registration, forKey: slot) { UnregisterEventHotKey(old.reference) }
        choices[slot] = shortcut
        errors[slot] = nil
        saveBindings(for: slot.mode)
        onChange?()
    }

    private func saveBindings(for mode: CaptureMode) {
        var bindings: [Int: CaptureShortcut] = [:]
        for slot in boundSlots(for: mode) {
            bindings[slot.index] = choices[slot]
        }
        if let data = try? PropertyListEncoder().encode(bindings) {
            defaults.set(data, forKey: mode.defaultsKey)
        }
    }

    private func registerHotKey(_ shortcut: CaptureShortcut, for slot: ShortcutSlot) -> Registration? {
        guard installHandler() else {
            errors[slot] = "无法启动全局快捷键。"
            return nil
        }

        nextEventID &+= 1
        let id = nextEventID
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode, shortcut.modifiers,
            EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &reference
        )
        guard status == noErr, let reference else {
            let existing = registrations[slot] == nil ? "" : "当前仍使用 \(choices[slot]?.title ?? "")。"
            errors[slot] = "无法注册 \(shortcut.title)，该组合可能已被占用。\(existing)"
            return nil
        }

        return Registration(id: id, reference: reference)
    }

    private func installHandler() -> Bool {
        if eventHandler != nil { return true }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var identity = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                    nil, MemoryLayout<EventHotKeyID>.size, nil, &identity
                )
                guard status == noErr, identity.signature == Shortcuts.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let shortcuts = Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue()
                let id = identity.id
                DispatchQueue.main.async { shortcuts.handleHotKey(id: id) }
                return noErr
            },
            1, &type, Unmanaged.passUnretained(self).toOpaque(), &eventHandler
        )
        return status == noErr
    }
}

struct PinFrameSettings: View {
    @ObservedObject var shortcuts: Shortcuts
    @AppStorage("showsCursor") private var showsCursor = false
    @AppStorage("pinsStayOnTop") private var pinsStayOnTop = true
    @AppStorage(ImageOutput.saveDirectoryKey) private var saveDirectoryPath = ""
    @AppStorage(ImageOutput.savesPNGDirectlyKey) private var savesPNGDirectly = false
    @AppStorage(CaptureFeedback.notificationKey) private var showsScreenshotNotification = true
    @AppStorage(CaptureFeedback.soundKey) private var playsScreenshotSound = true

    @State private var pane: Pane = .shortcuts
    @State private var loginStatus: SMAppService.Status = .notRegistered
    @State private var loginError: String?

    private enum Pane: String, CaseIterable {
        case general = "通用"
        case shortcuts = "快捷键"
        case capture = "截图与贴图"
        case save = "保存"

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .shortcuts: return "keyboard"
            case .capture: return "viewfinder"
            case .save: return "folder"
            }
        }

        var title: String { self == .shortcuts ? "全局快捷键" : rawValue }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Pane.allCases, id: \.self) { item in
                    Button {
                        shortcuts.cancelRecording()
                        pane = item
                    } label: {
                        Label(item.rawValue, systemImage: item.symbol)
                            .font(.body.weight(pane == item ? .semibold : .regular))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 9)
                            .background(pane == item ? PinFrameStyle.selected : .clear, in: .rect(cornerRadius: 8))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(pane == item ? .isSelected : [])
                }
                Spacer()
            }
            .padding(13)
            .frame(width: 166)
            .background(.quaternary.opacity(0.18))
            Divider()
            Form {
                Section {
                    switch pane {
                    case .general:
                        loginItemSettings
                    case .shortcuts:
                        ForEach(CaptureMode.allCases, id: \.self) { shortcutRecorder(for: $0) }
                        if let instruction = shortcuts.recordingInstruction {
                            Text(instruction).font(.caption).foregroundStyle(.secondary)
                        }
                        if shortcuts.hasUnregisteredBindings {
                            Button("重试注册", action: shortcuts.retry)
                        }
                    case .capture:
                        Toggle("截图包含鼠标指针", isOn: $showsCursor)
                        Toggle("整屏截图后显示通知", isOn: $showsScreenshotNotification)
                        Toggle("整屏截图后播放声音", isOn: $playsScreenshotSound)
                        Toggle("贴图默认置顶", isOn: $pinsStayOnTop)
                    case .save:
                        Toggle("直接保存 PNG", isOn: $savesPNGDirectly)
                        LabeledContent("默认保存位置") {
                            let path = ImageOutput.saveDirectory(for: saveDirectoryPath).path
                            HStack {
                                Label((path as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                                    .truncationMode(.middle)
                                    .lineLimit(1)
                                    .help(path)
                                Button("更改…", action: chooseSaveDirectory)
                            }
                        }
                    }
                } header: {
                    Text(pane.title).font(.title2.weight(.semibold)).padding(.bottom, 6)
                }
            }
            .formStyle(.grouped)
            .toggleStyle(.switch)
        }
        .background(PinFrameStyle.surface)
        .tint(PinFrameStyle.accent)
        .frame(minWidth: 700, minHeight: 450)
    }

    private var loginItemSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("登录时启动", isOn: Binding(
                get: { loginStatus == .enabled || loginStatus == .requiresApproval },
                set: setLaunchAtLogin
            ))
            if loginStatus == .requiresApproval {
                Text("请在系统设置中允许 PinFrame 登录时启动。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("打开登录项设置", action: SMAppService.openSystemSettingsLoginItems)
            }
            if let loginError {
                Text(loginError).font(.caption).foregroundStyle(.red)
            }
        }
        .onAppear { loginStatus = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            loginStatus = SMAppService.mainApp.status
            if loginStatus == .enabled { loginError = nil }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        loginError = nil
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            let status = service.status
            let matches = enabled ? status == .enabled || status == .requiresApproval : status == .notRegistered
            if !matches { loginError = error.localizedDescription }
        }
        loginStatus = service.status
    }

    private func chooseSaveDirectory() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.prompt = "选择"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = ImageOutput.saveDirectory(for: saveDirectoryPath)
        Task {
            let response = await panel.beginSheetModal(for: window)
            guard response == .OK, let url = panel.url else { return }
            saveDirectoryPath = url.path
        }
    }

    private func shortcutRecorder(for mode: CaptureMode) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(mode.title, systemImage: mode.symbol).fontWeight(.medium)
            ForEach(shortcuts.boundSlots(for: mode), id: \.self) { slot in
                if let shortcut = shortcuts.choices[slot] {
                    HStack {
                        Spacer(minLength: 0)
                        HStack(spacing: 4) {
                            ForEach(Array(shortcut.keycaps.enumerated()), id: \.offset) { _, key in
                                Text(key)
                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .frame(minWidth: 25, minHeight: 23)
                                    .background(.background, in: .rect(cornerRadius: 5))
                                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary) }
                            }
                        }
                        .accessibilityLabel(shortcut.title)
                        shortcutMenu(for: slot, title: "修改")
                            .accessibilityLabel(shortcuts.recordingSlot == slot ? "取消录制" : "修改 \(shortcut.title)")
                        Button("移除") { shortcuts.remove(slot) }
                            .accessibilityLabel("移除 \(shortcut.title)")
                    }
                    .buttonStyle(.borderless)
                    bindingError(for: slot)
                }
            }
            if let slot = shortcuts.nextFreeSlot(for: mode) {
                shortcutMenu(for: slot, title: "添加快捷键")
                    .buttonStyle(.bordered)
                bindingError(for: slot)
            }
        }
    }

    @ViewBuilder
    private func shortcutMenu(for slot: ShortcutSlot, title: String) -> some View {
        if shortcuts.recordingSlot == slot {
            Button("取消录制", action: shortcuts.cancelRecording)
        } else {
            Menu(title) {
                Button("直接录制单键或组合键…") { beginRecording(for: slot) }
                Divider()
                Button("不加修饰键") { beginRecording(for: slot, modifiers: 0) }
                ForEach(ShortcutModifiers.keys.reversed(), id: \.mask) { key in
                    Button("\(key.symbol) \(key.name)") { beginRecording(for: slot, modifiers: key.mask) }
                }
                Menu("多个修饰键") {
                    ForEach(ShortcutModifiers.combinations, id: \.self) { modifiers in
                        Button(ShortcutModifiers.symbols(for: modifiers)) {
                            beginRecording(for: slot, modifiers: modifiers)
                        }
                    }
                }
            }
        }
    }

    private func beginRecording(for slot: ShortcutSlot, modifiers: Int? = nil) {
        if let window = NSApp.keyWindow {
            shortcuts.beginRecording(for: slot, modifiers: modifiers, in: window)
        }
    }

    @ViewBuilder
    private func bindingError(for slot: ShortcutSlot) -> some View {
        if let error = shortcuts.errors[slot] {
            Text(error).font(.caption).foregroundStyle(.red)
        }
    }
}
