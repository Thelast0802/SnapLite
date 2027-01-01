import AppKit
import Darwin
import FinderSync

@objc(SnapLiteFinderSync)
final class SnapLiteFinderSync: FIFinderSync {
    private static let lifecycleLock = NSLock()
    private static var activeInstances = 0

    private struct BoundMenuAction {
        let action: FinderMenuAction
        let selection: FinderSelection
    }

    private var actions: [Int: BoundMenuAction] = [:]
    private var actionOrder: [Int] = []
    private var nextTag = 1
    private static let maxRetainedActions = 64

    // 内存缓存偏好，彻底避免每次右键重复读盘 & JSON 解码
    private var cachedPreferences: FinderPreferences = FinderStore.shared().preferences()

    // 外置卷监听与自愈状态（全部在主线程维护）
    private var hostProvidedVolumePaths: Set<String> = []
    private var lastVolumesMtime: timespec = timespec(tv_sec: 0, tv_nsec: 0)
    private var lastMtimeCheckTime: CFAbsoluteTime = 0
    private var volumesMonitorSource: DispatchSourceFileSystemObject?
    private var volumesRebindWorkItem: DispatchWorkItem?
    private var volumesFollowUpWorkItem: DispatchWorkItem?

    override init() {
        super.init()
        Self.lifecycleLock.lock()
        Self.activeInstances += 1
        Self.lifecycleLock.unlock()

        onMain {
            self.cachedPreferences = FinderStore.shared().preferences()
            self.refreshWatchedVolumes(forceRebind: false)
            self.startVolumesDirectoryMonitor()
            // 异步预热常用 SF Symbol 与应用图标（16x16 @2x），让首次右键也能毫秒级弹出
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                FinderMenuBuilder.prewarm(preferences: self.cachedPreferences)
            }
        }

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(handleVolumeMounted(_:)), name: NSWorkspace.didMountNotification, object: nil)
        center.addObserver(self, selector: #selector(handleVolumeUnmounted(_:)), name: NSWorkspace.didUnmountNotification, object: nil)
        center.addObserver(self, selector: #selector(handleVolumeChanged(_:)), name: NSWorkspace.didRenameVolumeNotification, object: nil)
        center.addObserver(self, selector: #selector(handleSystemWake(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(handleSystemWake(_:)), name: NSWorkspace.screensDidWakeNotification, object: nil)

        // 监听主进程广播的配置与外置卷更新，并主动请求一次最新同步
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(
            self,
            selector: #selector(handlePreferencesBroadcast(_:)),
            name: FinderStore.prefsUpdatedNotification,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        dnc.addObserver(
            self,
            selector: #selector(handleHostVolumesBroadcast(_:)),
            name: FinderStore.volumesChangedNotification,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        dnc.postNotificationName(
            FinderStore.requestSyncNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    deinit {
        volumesMonitorSource?.cancel()
        volumesRebindWorkItem?.cancel()
        volumesFollowUpWorkItem?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        Self.lifecycleLock.lock()
        Self.activeInstances -= 1
        let remaining = Self.activeInstances
        Self.lifecycleLock.unlock()

        // 防止临时文件对话框销毁扩展实例后进程滞留成为僵尸进程
        if remaining == 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                Self.lifecycleLock.lock()
                let stillEmpty = Self.activeInstances == 0
                Self.lifecycleLock.unlock()
                if stillEmpty { Darwin.exit(0) }
            }
        }
    }

    // MARK: - 配置与外置卷同步回调

    @objc private func handlePreferencesBroadcast(_ note: Notification) {
        guard let encoded = note.object as? String else { return }
        if let updated = FinderStore.shared().applyBroadcastedPreferences(encodedObject: encoded) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.cachedPreferences = updated
                FinderMenuBuilder.invalidateAppCaches()
                FinderMenuBuilder.prewarm(preferences: updated)
            }
        }
    }

    @objc private func handleHostVolumesBroadcast(_ note: Notification) {
        guard let encoded = note.object as? String else { return }
        let urls = FinderStore.decodeVolumePaths(from: encoded)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.hostProvidedVolumePaths = Set(urls.map(\.path))
            self.scheduleVolumeRebind(extraURL: nil, forceRebind: true, followUpDelay: 1.0)
        }
    }

    @objc private func handleVolumeMounted(_ note: Notification) {
        let mountedURL = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let path = mountedURL?.path, path != "/" {
                self.hostProvidedVolumePaths.insert(path)
            }
            self.scheduleVolumeRebind(extraURL: mountedURL, forceRebind: true, followUpDelay: 1.2)
        }
    }

    @objc private func handleVolumeUnmounted(_ note: Notification) {
        let unmountedURL = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let path = unmountedURL?.path {
                self.hostProvidedVolumePaths.remove(path)
            }
            self.refreshWatchedVolumes(excludingPath: unmountedURL?.path, forceRebind: false)
        }
    }

    @objc private func handleVolumeChanged(_ note: Notification) {
        let changedURL = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
        DispatchQueue.main.async { [weak self] in
            self?.scheduleVolumeRebind(extraURL: changedURL, forceRebind: true, followUpDelay: 1.0)
        }
    }

    @objc private func handleSystemWake(_ note: Notification) {
        DispatchQueue.main.async { [weak self] in
            // 休眠唤醒后外置 USB/雷雳/ExFAT 硬盘通常在 1~3 秒内完成重新挂载，分两波强制重绑
            self?.scheduleVolumeRebind(extraURL: nil, forceRebind: true, followUpDelay: 2.5)
        }
    }

    /// 内核 VNODE 监听 `/Volumes` 目录变动（即使 NSWorkspace 通知延迟或被节流，只要挂载点出现/消失即刻感知）
    @MainActor
    private func startVolumesDirectoryMonitor() {
        let fd = Darwin.open("/Volumes", O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .link, .rename, .attrib],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.scheduleVolumeRebind(extraURL: nil, forceRebind: true, followUpDelay: 1.2)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        volumesMonitorSource = source
        source.resume()
    }

    @MainActor
    private func scheduleVolumeRebind(extraURL: URL?, forceRebind: Bool, followUpDelay: TimeInterval) {
        volumesRebindWorkItem?.cancel()
        volumesFollowUpWorkItem?.cancel()

        let immediate = DispatchWorkItem { [weak self] in
            self?.refreshWatchedVolumes(extraURL: extraURL, forceRebind: forceRebind)
        }
        volumesRebindWorkItem = immediate
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: immediate)

        let followUp = DispatchWorkItem { [weak self] in
            self?.refreshWatchedVolumes(extraURL: extraURL, forceRebind: true)
        }
        volumesFollowUpWorkItem = followUp
        DispatchQueue.main.asyncAfter(deadline: .now() + followUpDelay, execute: followUp)
    }

    private static func currentVolumesMtime() -> timespec {
        var st = stat()
        if stat("/Volumes", &st) == 0 {
            return st.st_mtimespec
        }
        return timespec(tv_sec: 0, tv_nsec: 0)
    }

    private static func pathExists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    /// 监听根目录与所有已挂载卷（含外置 SSD、U 盘、移动硬盘、SMB/NAS 共享盘）
    /// 当 `forceRebind == true` 时，先仅保留 `/` 再于下一轮 RunLoop 写入完整集合，
    /// 彻底规避 Apple FinderSync 在外置盘同路径卸载重挂后因 Set 相等而跳过 XPC 重注册的已知 Bug。
    @MainActor
    private func refreshWatchedVolumes(
        extraURL: URL? = nil,
        excludingPath: String? = nil,
        forceRebind: Bool = false
    ) {
        let rootURL = URL(fileURLWithPath: "/", isDirectory: true)
        var urls: Set<URL> = [rootURL]

        if let mounted = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: nil,
            options: [.skipHiddenVolumes]
        ) {
            for vol in mounted where vol.path != "/" {
                urls.insert(vol)
            }
        }

        // 补充扫描 /Volumes 下的真实挂载点（跳过指向 `/` 的 Macintosh HD 符号链接）
        let volumesRoot = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: volumesRoot,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries {
                if let vals = try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]),
                   vals.isSymbolicLink == true,
                   entry.resolvingSymlinksInPath().path == "/" {
                    continue
                }
                urls.insert(entry)
            }
        }

        // 合并主进程（非沙盒）推送的已挂载外置卷路径，确保沙盒受限时仍 100% 覆盖
        var validHostPaths: Set<String> = []
        for path in hostProvidedVolumePaths where path != "/" && Self.pathExists(path) {
            validHostPaths.insert(path)
            urls.insert(URL(fileURLWithPath: path, isDirectory: true))
        }
        hostProvidedVolumePaths = validHostPaths

        if let extraURL, extraURL.path != "/", Self.pathExists(extraURL.path) {
            urls.insert(extraURL)
        }

        if let excludingPath {
            urls = urls.filter { $0.path != excludingPath }
        }

        lastVolumesMtime = Self.currentVolumesMtime()
        lastMtimeCheckTime = CFAbsoluteTimeGetCurrent()

        let controller = FIFinderSyncController.default()
        if forceRebind && urls.count > 1 {
            controller.directoryURLs = [rootURL]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                controller.directoryURLs = urls
            }
        } else {
            controller.directoryURLs = urls
        }
    }

    /// 右键兜底自愈：若距上次检查超过 10 秒且 `/Volumes` 的 mtime 发生过变化，异步触发重绑（不阻塞当前右键菜单）
    @MainActor
    private func checkVolumesFreshnessInBackground() {
        let now = CFAbsoluteTimeGetCurrent()
        guard (now - lastMtimeCheckTime) >= 10.0 else { return }
        lastMtimeCheckTime = now
        let currentMtime = Self.currentVolumesMtime()
        if currentMtime.tv_sec != lastVolumesMtime.tv_sec || currentMtime.tv_nsec != lastVolumesMtime.tv_nsec {
            DispatchQueue.main.async { [weak self] in
                self?.scheduleVolumeRebind(extraURL: nil, forceRebind: true, followUpDelay: 1.0)
            }
        }
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard [.contextualMenuForItems, .contextualMenuForContainer, .contextualMenuForSidebar].contains(menuKind) else {
            return nil
        }

        let finder = FIFinderSyncController.default()
        let isContainer = (menuKind == .contextualMenuForContainer)
        let items = (menuKind == .contextualMenuForItems) ? (finder.selectedItemURLs() ?? []) : []
        guard let selection = FinderSelection(items: items, target: finder.targetedURL(), isContainer: isContainer) else {
            return nil
        }

        let signature = selection.menuSignature(menuKind: Int(menuKind.rawValue))
        if !FinderStore.shared().claimMenuPresentation(signature: signature) {
            return nil
        }

        var resultMenu: NSMenu?
        onMain {
            autoreleasepool {
                self.checkVolumesFreshnessInBackground()
                resultMenu = FinderMenuBuilder.buildMenu(for: selection, preferences: self.cachedPreferences) { title, action in
                    let item = NSMenuItem(title: title, action: #selector(self.handleMenuAction(_:)), keyEquivalent: "")
                    item.target = self
                    item.tag = self.registerAction(BoundMenuAction(action: action, selection: selection))
                    return item
                }
            }
        }
        return resultMenu
    }

    @MainActor
    private func registerAction(_ binding: BoundMenuAction) -> Int {
        let tag = nextTag
        nextTag += 1
        actions[tag] = binding
        actionOrder.append(tag)
        if actionOrder.count > Self.maxRetainedActions {
            let overflow = actionOrder.count - Self.maxRetainedActions
            for expired in actionOrder.prefix(overflow) {
                actions.removeValue(forKey: expired)
            }
            actionOrder.removeFirst(overflow)
        }
        return tag
    }

    private func onMain(_ work: @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.sync { work() }
        }
    }

    private var hostAppURL: URL {
        // 简映.app/Contents/PlugIns/SnapLiteFinder.appex -> 简映.app
        Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @objc private func handleMenuAction(_ sender: NSMenuItem) {
        let liveItems = FIFinderSyncController.default().selectedItemURLs() ?? []
        onMain { self.performAction(tag: sender.tag, liveItems: liveItems) }
    }

    @MainActor
    private func performAction(tag: Int, liveItems: [URL]) {
        guard let binding = actions[tag] else { return }
        let selection = binding.selection.resolved(liveItems: liveItems)

        do {
            switch binding.action {
            case .copyPaths:
                writeToPasteboard(selection.copiedPaths)
            case .copyNames:
                writeToPasteboard(selection.copiedNames)
            case .copyMarkdownLinks:
                writeToPasteboard(selection.copiedMarkdownLinks)
            case .perform(let command):
                let store = FinderStore.shared()
                let link = try store.enqueue(FinderRequest(command: command, selection: selection))
                openHost(link) { _ in }
            }
        } catch {
            Self.showError(error)
        }
    }

    private func writeToPasteboard(_ string: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(string, forType: .string)
    }

    private func openHost(_ link: URL, completion: @escaping (Error?) -> Void) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.open([link], withApplicationAt: hostAppURL, configuration: config) { _, error in
            completion(error)
            if let error {
                DispatchQueue.main.async { Self.showError(error) }
            }
        }
    }

    private static func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "简映右键操作未完成"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}
