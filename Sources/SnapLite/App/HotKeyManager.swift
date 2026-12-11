import Cocoa
import Carbon

/// Carbon + NSEvent 双通道零延迟多热键全局管理器
/// 同时管理「截屏 / OCR (默认 ⌥A)」与「剪贴板历史 (默认 ⌥⌘V)」两套独立全局热键；
/// 具备硬件事件时间戳去重、执行后冷却防重入、休眠/息屏/锁屏唤醒自动重建通道等机制。
final class HotKeyManager: ObservableObject {
    static let shared = HotKeyManager()
    
    enum Slot: UInt32, CaseIterable {
        case capture = 1
        case clipboard = 2
    }
    
    private struct SlotRuntime {
        var hotKeyRef: EventHotKeyRef?
        var keyCode: UInt32?
        var modifiers: UInt32?
        var handler: (() -> Void)?
        var lastEventTimestamp: TimeInterval = -1
        var lastTriggerStartTime: TimeInterval = 0
        var lastTriggerEndTime: TimeInterval = 0
        var isHandling: Bool = false
    }
    
    private var slots: [Slot: SlotRuntime] = [
        .capture: SlotRuntime(),
        .clipboard: SlotRuntime()
    ]
    
    private var eventHandlerRef: EventHandlerRef?
    private var eventHandlerTarget: EventTargetRef?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    
    // 系统唤醒/解锁/屏幕变更观察者
    private var lifecycleObserversInstalled = false
    private var pendingReregisterWorkItem: DispatchWorkItem?
    
    // 截屏热键 UserDefaults 存储键
    private let keyHotKeyCode = "SnapLite_HotKeyCode"
    private let keyHotKeyModifiers = "SnapLite_HotKeyModifiers"
    private let keyHotKeyDisplay = "SnapLite_HotKeyDisplay"
    
    // 剪贴板热键 UserDefaults 存储键（默认 Option + Command + V）
    private let keyClipboardHotKeyCode = "SnapLite_ClipboardHotKeyCode"
    private let keyClipboardHotKeyModifiers = "SnapLite_ClipboardHotKeyModifiers"
    private let keyClipboardHotKeyDisplay = "SnapLite_ClipboardHotKeyDisplay"
    
    // 状态发布
    @Published var currentDisplay: String = "⌥A"
    @Published var clipboardHotKeyDisplay: String = "⌥⌘V"
    @Published var isRecording: Bool = false
    
    // 自定义四字符代码 'SNPL'
    private let signature: OSType = 0x534E504C
    
    struct Preset: Identifiable, Equatable {
        let id: String
        let name: String
        let display: String
        let keyCode: UInt32
        let modifiers: UInt32
    }
    
    static let popularPresets: [Preset] = [
        Preset(id: "opt_a", name: "Option + A (默认推荐)", display: "⌥A", keyCode: 0x00, modifiers: UInt32(optionKey)),
        Preset(id: "opt_s", name: "Option + S (CleanShot 同款)", display: "⌥S", keyCode: 0x01, modifiers: UInt32(optionKey)),
        Preset(id: "opt_d", name: "Option + D (极速单手)", display: "⌥D", keyCode: 0x02, modifiers: UInt32(optionKey)),
        Preset(id: "cmd_shift_a", name: "⌘ + Shift + A (微信同款)", display: "⌘⇧A", keyCode: 0x00, modifiers: UInt32(cmdKey | shiftKey)),
        Preset(id: "ctrl_opt_a", name: "Control + Option + A (QQ 同款)", display: "⌃⌥A", keyCode: 0x00, modifiers: UInt32(controlKey | optionKey))
    ]
    
    static let clipboardPresets: [Preset] = [
        Preset(id: "opt_cmd_v", name: "Option + ⌘ + V (默认推荐)", display: "⌥⌘V", keyCode: 0x09, modifiers: UInt32(optionKey | cmdKey)),
        Preset(id: "shift_cmd_v", name: "Shift + ⌘ + V (经典历史)", display: "⇧⌘V", keyCode: 0x09, modifiers: UInt32(shiftKey | cmdKey)),
        Preset(id: "shift_cmd_c", name: "Shift + ⌘ + C (Maccy 默认)", display: "⇧⌘C", keyCode: 0x08, modifiers: UInt32(shiftKey | cmdKey)),
        Preset(id: "opt_v", name: "Option + V (极速单手)", display: "⌥V", keyCode: 0x09, modifiers: UInt32(optionKey))
    ]
    
    private init() {
        let defaults = UserDefaults.standard
        self.currentDisplay = defaults.string(forKey: keyHotKeyDisplay) ?? "⌥A"
        self.clipboardHotKeyDisplay = defaults.string(forKey: keyClipboardHotKeyDisplay) ?? "⌥⌘V"
        installSystemLifecycleObservers()
    }
    
    var currentConfig: (keyCode: UInt32, modifiers: UInt32) {
        let defaults = UserDefaults.standard
        let code = defaults.object(forKey: keyHotKeyCode) as? UInt32 ?? 0x00
        let mods = defaults.object(forKey: keyHotKeyModifiers) as? UInt32 ?? UInt32(optionKey)
        return (code, mods)
    }
    
    var clipboardConfig: (keyCode: UInt32, modifiers: UInt32) {
        let defaults = UserDefaults.standard
        // kVK_ANSI_V = 0x09, Option + Command
        let code = defaults.object(forKey: keyClipboardHotKeyCode) as? UInt32 ?? 0x09
        let mods = defaults.object(forKey: keyClipboardHotKeyModifiers) as? UInt32 ?? UInt32(optionKey | cmdKey)
        return (code, mods)
    }
    
    /// 检查指定组合键是否与另一个热键槽位冲突
    func conflictsWithOtherSlot(keyCode: UInt32, modifiers: UInt32, excluding slot: Slot) -> Bool {
        let other = (slot == .capture) ? clipboardConfig : currentConfig
        return other.keyCode == keyCode && other.modifiers == modifiers
    }
    
    /// 监听系统休眠唤醒、屏幕点亮、解锁及多显示器拓扑变更，自动重建全部热键与监听通道
    private func installSystemLifecycleObservers() {
        guard !lifecycleObserversInstalled else { return }
        lifecycleObserversInstalled = true
        
        let wsCenter = NSWorkspace.shared.notificationCenter
        let wakeNames: [NSNotification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification
        ]
        for name in wakeNames {
            wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleReregisterAfterSystemEvent()
            }
        }
        
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleReregisterAfterSystemEvent()
        }
        
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleReregisterAfterSystemEvent()
        }
    }
    
    private func scheduleReregisterAfterSystemEvent() {
        pendingReregisterWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isRecording else { return }
            DiagnosticLogger.shared.log("Rebuilding global hotkeys after system wake/screen change", category: "HotKey")
            self.rebuildAllRegistrations()
            Task { @MainActor in
                GlobalSelectionManager.shared.refreshMonitorsIfTrusted(force: true)
            }
        }
        pendingReregisterWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: item)
    }
    
    // MARK: - 公开注册 API（向后兼容旧调用）
    
    func register(action: @escaping () -> Void) {
        let cfg = currentConfig
        register(slot: .capture, keyCode: cfg.keyCode, modifiers: cfg.modifiers, action: action)
    }
    
    func register(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        register(slot: .capture, keyCode: keyCode, modifiers: modifiers, action: action)
    }
    
    func registerClipboardHotKey(action: @escaping () -> Void) {
        let cfg = clipboardConfig
        register(slot: .clipboard, keyCode: cfg.keyCode, modifiers: cfg.modifiers, action: action)
    }
    
    func unregisterClipboardHotKey() {
        if var rt = slots[.clipboard] {
            if let ref = rt.hotKeyRef {
                UnregisterEventHotKey(ref)
                rt.hotKeyRef = nil
            }
            rt.keyCode = nil
            rt.modifiers = nil
            rt.handler = nil
            slots[.clipboard] = rt
        }
    }
    
    private func register(slot: Slot, keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        var rt = slots[slot] ?? SlotRuntime()
        rt.keyCode = keyCode
        rt.modifiers = modifiers
        rt.handler = action
        slots[slot] = rt
        rebuildAllRegistrations()
    }
    
    /// 重建 Carbon 事件处理器、所有已激活槽位的 Carbon HotKey 与 NSEvent 兜底监听器
    private func rebuildAllRegistrations() {
        // 清理旧注册但保留槽位配置与回调
        for slot in Slot.allCases {
            if var rt = slots[slot], let ref = rt.hotKeyRef {
                UnregisterEventHotKey(ref)
                rt.hotKeyRef = nil
                slots[slot] = rt
            }
        }
        if let eventHandlerRef = eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
            self.eventHandlerTarget = nil
        }
        if let m = globalKeyMonitor {
            NSEvent.removeMonitor(m)
            self.globalKeyMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            self.localKeyMonitor = nil
        }
        
        let activeSlots = Slot.allCases.filter { slots[$0]?.keyCode != nil && slots[$0]?.handler != nil }
        guard !activeSlots.isEmpty else { return }
        
        var eventType = EventTypeSpec()
        eventType.eventClass = OSType(kEventClassKeyboard)
        eventType.eventKind = OSType(kEventHotKeyPressed)
        
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        
        let eventCallback: EventHandlerUPP = { _, event, userData in
            guard let userData = userData, let event = event else { return noErr }
            let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            
            if status == noErr && hotKeyID.signature == manager.signature,
               let slot = Slot(rawValue: hotKeyID.id) {
                let eventTime = GetEventTime(event)
                manager.fireHotKeyAction(for: slot, eventTimestamp: eventTime)
            }
            return noErr
        }
        
        // 优先使用顶层事件派发器目标，失败则自动回退到 ApplicationEventTarget
        var target = GetEventDispatcherTarget()
        let installStatus = InstallEventHandler(target, eventCallback, 1, &eventType, selfPtr, &eventHandlerRef)
        var allRegisteredOK = (installStatus == noErr)
        
        if allRegisteredOK {
            for slot in activeSlots {
                guard var rt = slots[slot], let code = rt.keyCode, let mods = rt.modifiers else { continue }
                let hotKeyID = EventHotKeyID(signature: signature, id: slot.rawValue)
                let st = RegisterEventHotKey(code, mods, hotKeyID, target, 0, &rt.hotKeyRef)
                slots[slot] = rt
                if st != noErr {
                    allRegisteredOK = false
                }
            }
        }
        
        if !allRegisteredOK {
            for slot in activeSlots {
                if var rt = slots[slot], let ref = rt.hotKeyRef {
                    UnregisterEventHotKey(ref)
                    rt.hotKeyRef = nil
                    slots[slot] = rt
                }
            }
            if let ref = eventHandlerRef { RemoveEventHandler(ref); eventHandlerRef = nil }
            target = GetApplicationEventTarget()
            InstallEventHandler(target, eventCallback, 1, &eventType, selfPtr, &eventHandlerRef)
            for slot in activeSlots {
                guard var rt = slots[slot], let code = rt.keyCode, let mods = rt.modifiers else { continue }
                let hotKeyID = EventHotKeyID(signature: signature, id: slot.rawValue)
                RegisterEventHotKey(code, mods, hotKeyID, target, 0, &rt.hotKeyRef)
                slots[slot] = rt
            }
        }
        eventHandlerTarget = target
        
        // NSEvent 双通道兜底监听（过滤长按 repeat，通过硬件事件时间戳严格去重）
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, !self.isRecording, !event.isARepeat else { return }
            if let matchedSlot = self.matchedSlot(for: event) {
                self.fireHotKeyAction(for: matchedSlot, eventTimestamp: event.timestamp)
            }
        }
        
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, !self.isRecording, !event.isARepeat else { return event }
            if let matchedSlot = self.matchedSlot(for: event) {
                self.fireHotKeyAction(for: matchedSlot, eventTimestamp: event.timestamp)
                return nil
            }
            return event
        }
    }
    
    private func matchedSlot(for event: NSEvent) -> Slot? {
        for slot in Slot.allCases {
            guard let rt = slots[slot],
                  let code = rt.keyCode,
                  let mods = rt.modifiers,
                  rt.handler != nil else { continue }
            if matchesConfiguredHotKey(event: event, expectedKeyCode: code, expectedCarbonMods: mods) {
                return slot
            }
        }
        return nil
    }
    
    /// 按槽位隔离的双重防重入触发器（硬件事件时间戳去重 + 执行后冷却保护）
    private func fireHotKeyAction(for slot: Slot, eventTimestamp: TimeInterval) {
        let execute = { [weak self] in
            guard let self = self, !self.isRecording else { return }
            guard var rt = self.slots[slot], !rt.isHandling else { return }
            
            // 1. 同一物理按键硬件时间戳去重
            if eventTimestamp > 0 && rt.lastEventTimestamp > 0 && abs(eventTimestamp - rt.lastEventTimestamp) < 0.18 {
                return
            }
            
            // 2. 执行后冷却保护（剪贴板支持快速连续开关，冷却期稍短）
            let now = ProcessInfo.processInfo.systemUptime
            let startCooldown: TimeInterval = (slot == .capture) ? 0.35 : 0.22
            let endCooldown: TimeInterval = (slot == .capture) ? 0.25 : 0.16
            if now - rt.lastTriggerStartTime < startCooldown || now - rt.lastTriggerEndTime < endCooldown {
                return
            }
            
            rt.lastEventTimestamp = eventTimestamp
            rt.lastTriggerStartTime = now
            rt.isHandling = true
            let callback = rt.handler
            self.slots[slot] = rt
            
            let lagMs = eventTimestamp > 0 ? max(0, Int((now - eventTimestamp) * 1000)) : -1
            DiagnosticLogger.shared.log("HotKey fired: slot=\(slot) lag=\(lagMs)ms", category: "HotKey")
            callback?()
            
            if var updated = self.slots[slot] {
                updated.lastTriggerEndTime = ProcessInfo.processInfo.systemUptime
                updated.isHandling = false
                self.slots[slot] = updated
            }
        }
        
        // 始终异步派发到下一轮主队列 RunLoop，立刻向 Carbon HIToolbox 返回 noErr，
        // 避免在 Carbon EventHandlerUPP 回调栈内同步调用截屏与 WindowServer 窗口上屏导致焦点/事件派发阻塞
        DispatchQueue.main.async(execute: execute)
    }
    
    private func matchesConfiguredHotKey(event: NSEvent, expectedKeyCode: UInt32, expectedCarbonMods: UInt32) -> Bool {
        guard UInt32(event.keyCode) == expectedKeyCode else { return false }
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        var carbonMod: UInt32 = 0
        if flags.contains(.control) { carbonMod |= UInt32(controlKey) }
        if flags.contains(.option) { carbonMod |= UInt32(optionKey) }
        if flags.contains(.shift) { carbonMod |= UInt32(shiftKey) }
        if flags.contains(.command) { carbonMod |= UInt32(cmdKey) }
        return carbonMod == expectedCarbonMods
    }
    
    // MARK: - 更新截屏热键
    
    func updateHotKey(keyCode: UInt32, modifiers: UInt32, display: String) {
        let defaults = UserDefaults.standard
        defaults.set(keyCode, forKey: keyHotKeyCode)
        defaults.set(modifiers, forKey: keyHotKeyModifiers)
        defaults.set(display, forKey: keyHotKeyDisplay)
        
        self.currentDisplay = display
        
        if let existingHandler = slots[.capture]?.handler {
            register(slot: .capture, keyCode: keyCode, modifiers: modifiers, action: existingHandler)
        }
    }
    
    func applyPreset(_ preset: Preset) {
        updateHotKey(keyCode: preset.keyCode, modifiers: preset.modifiers, display: preset.display)
    }
    
    // MARK: - 更新剪贴板热键
    
    func updateClipboardHotKey(keyCode: UInt32, modifiers: UInt32, display: String) {
        let defaults = UserDefaults.standard
        defaults.set(keyCode, forKey: keyClipboardHotKeyCode)
        defaults.set(modifiers, forKey: keyClipboardHotKeyModifiers)
        defaults.set(display, forKey: keyClipboardHotKeyDisplay)
        
        self.clipboardHotKeyDisplay = display
        
        if let existingHandler = slots[.clipboard]?.handler {
            register(slot: .clipboard, keyCode: keyCode, modifiers: modifiers, action: existingHandler)
        }
    }
    
    func applyClipboardPreset(_ preset: Preset) {
        updateClipboardHotKey(keyCode: preset.keyCode, modifiers: preset.modifiers, display: preset.display)
    }
    
    func parseEvent(_ event: NSEvent) -> (keyCode: UInt32, modifiers: UInt32, display: String)? {
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        guard !flags.isEmpty else { return nil }
        
        var carbonMod: UInt32 = 0
        var displaySymbols = ""
        
        if flags.contains(.control) {
            carbonMod |= UInt32(controlKey)
            displaySymbols += "⌃"
        }
        if flags.contains(.option) {
            carbonMod |= UInt32(optionKey)
            displaySymbols += "⌥"
        }
        if flags.contains(.shift) {
            carbonMod |= UInt32(shiftKey)
            displaySymbols += "⇧"
        }
        if flags.contains(.command) {
            carbonMod |= UInt32(cmdKey)
            displaySymbols += "⌘"
        }
        
        let char = keyDisplayChar(for: event)
        guard !char.isEmpty else { return nil }
        
        displaySymbols += char
        let carbonCode = UInt32(event.keyCode)
        
        return (carbonCode, carbonMod, displaySymbols)
    }
    
    /// 精准解析按键显示名（解决 Option 组合键导致 charactersIgnoringModifiers 在部分键盘布局异常或空白的问题）
    private func keyDisplayChar(for event: NSEvent) -> String {
        switch event.keyCode {
        case 0x00: return "A"
        case 0x01: return "S"
        case 0x02: return "D"
        case 0x03: return "F"
        case 0x04: return "H"
        case 0x05: return "G"
        case 0x06: return "Z"
        case 0x07: return "X"
        case 0x08: return "C"
        case 0x09: return "V"
        case 0x0B: return "B"
        case 0x0C: return "Q"
        case 0x0D: return "W"
        case 0x0E: return "E"
        case 0x0F: return "R"
        case 0x10: return "Y"
        case 0x11: return "T"
        case 0x1F: return "O"
        case 0x20: return "U"
        case 0x22: return "I"
        case 0x23: return "P"
        case 0x25: return "L"
        case 0x26: return "J"
        case 0x28: return "K"
        case 0x2D: return "N"
        case 0x2E: return "M"
        case 0x31: return "Space"
        default:
            return event.charactersIgnoringModifiers?.uppercased().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
    }
    
    func unregister() {
        for slot in Slot.allCases {
            if var rt = slots[slot] {
                if let ref = rt.hotKeyRef {
                    UnregisterEventHotKey(ref)
                }
                rt.hotKeyRef = nil
                rt.handler = nil
                slots[slot] = rt
            }
        }
        if let eventHandlerRef = eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
            self.eventHandlerTarget = nil
        }
        if let m = globalKeyMonitor {
            NSEvent.removeMonitor(m)
            self.globalKeyMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            self.localKeyMonitor = nil
        }
    }
    
    deinit {
        pendingReregisterWorkItem?.cancel()
        unregister()
    }
}
