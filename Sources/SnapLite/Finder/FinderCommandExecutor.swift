import AppKit
import Foundation
import UniformTypeIdentifiers

/// 简映主进程侧的访达右键扩展控制器与命令执行引擎（非沙盒，全盘/外置盘免反复弹窗授权）
@MainActor
final class FinderCommandExecutor: NSObject, ObservableObject, NSSharingServicePickerDelegate {
    static let shared = FinderCommandExecutor()

    nonisolated static let extensionBundleID = "com.snaplite.app.finder"

    @Published var preferences: FinderPreferences = FinderPreferences.makeDefault()
    @Published var isExtensionEnabled: Bool = false
    @Published var extensionStatusHint: String = "正在检测访达扩展状态…"

    private var shareAnchorWindow: NSWindow?
    private var activeTempShareZipURL: URL?

    private override init() {
        super.init()
    }

    // MARK: - 启动初始化与配置同步

    func bootstrap() {
        loadAndSyncPreferences()
        refreshExtensionStatus()
        broadcastMountedVolumes()

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleExtensionSyncRequest),
            name: FinderStore.requestSyncNotification,
            object: nil,
            suspensionBehavior: .deliverImmediately
        )

        // 主进程常驻且已禁用 App Nap、无沙盒限制：由主进程统一监听外置盘挂载/卸载/改名/休眠唤醒，
        // 实时向沙盒扩展推送最新外置卷列表，彻底杜绝移动硬盘拔插或休眠重连后右键菜单消失
        let wsCenter = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification,
            NSWorkspace.didRenameVolumeNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification
        ] {
            wsCenter.addObserver(self, selector: #selector(handleHostVolumeOrWakeEvent(_:)), name: name, object: nil)
        }
    }

    @objc private func handleExtensionSyncRequest() {
        persistPreferences(preferences)
        broadcastMountedVolumes()
    }

    @objc private func handleHostVolumeOrWakeEvent(_ note: Notification) {
        let isWake = (note.name == NSWorkspace.didWakeNotification || note.name == NSWorkspace.screensDidWakeNotification)
        broadcastMountedVolumes()
        DispatchQueue.main.asyncAfter(deadline: .now() + (isWake ? 2.2 : 1.0)) { [weak self] in
            self?.broadcastMountedVolumes()
        }
    }

    func broadcastMountedVolumes() {
        var paths = Set<String>()
        if let mounted = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: nil,
            options: [.skipHiddenVolumes]
        ) {
            for vol in mounted where vol.path != "/" {
                paths.insert(vol.path)
            }
        }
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
                paths.insert(entry.path)
            }
        }
        guard let encoded = FinderStore.encodeVolumePaths(Array(paths).sorted()) else { return }
        DistributedNotificationCenter.default().postNotificationName(
            FinderStore.volumesChangedNotification,
            object: encoded,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    func loadAndSyncPreferences() {
        var loaded = FinderStore.shared().preferences()
        loaded.customTemplates = FinderOfficeTemplateGenerator.scanCustomTemplates()
        loaded.showingHiddenFiles = FinderPreferences.currentSystemShowsHiddenFiles()
        loaded.weTypeInstalled = Self.isWeTypeInstalled()
        loaded.xiaomiShareInstalled = Self.isXiaomiShareInstalled()
        self.preferences = loaded
        persistPreferences(loaded)
    }

    static func isWeTypeInstalled() -> Bool {
        if FileManager.default.fileExists(atPath: "/Library/Input Methods/WeType.app") { return true }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.tencent.inputmethod.wetype") != nil
    }

    static func isXiaomiShareInstalled() -> Bool {
        if FileManager.default.fileExists(atPath: "/Applications/小米互联服务.app") { return true }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.xiaomi.hyperConnect") != nil
    }

    func updatePreferences(_ mutate: (inout FinderPreferences) -> Void) {
        var next = preferences
        mutate(&next)
        next.customTemplates = FinderOfficeTemplateGenerator.scanCustomTemplates()
        self.preferences = next
        persistPreferences(next)
    }

    func reloadCustomTemplates() {
        updatePreferences { _ in }
    }

    private func persistPreferences(_ value: FinderPreferences) {
        do {
            try FinderStore.shared().save(value, broadcast: true)
        } catch {
            DiagnosticLogger.shared.logError("Failed to persist FinderPreferences: \(error.localizedDescription)", category: "Finder")
        }
    }

    // MARK: - 访达扩展状态检测与快捷开启

    func refreshExtensionStatus() {
        Task.detached(priority: .utility) {
            let status = Self.queryPluginkitStatus()
            await MainActor.run {
                self.isExtensionEnabled = status.enabled
                self.extensionStatusHint = status.hint
            }
        }
    }

    private nonisolated static func queryPluginkitStatus() -> (enabled: Bool, hint: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        proc.arguments = ["-m", "-v", "-i", extensionBundleID]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return (false, "无法查询系统扩展状态")
        }
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let lines = output.components(separatedBy: .newlines).filter { $0.contains(extensionBundleID) }
        guard let line = lines.first else {
            return (false, "尚未向系统注册，请先将 简映.app 安装至「应用程序」并运行一次")
        }
        if line.hasPrefix("+") {
            return (true, "访达右键扩展已启用（支持全盘与外置移动硬盘）")
        }
        return (false, "已在系统注册但尚未勾选，请点击右侧按钮启用或在系统设置中开启")
    }

    func enableExtensionViaPluginkit(restartFinder: Bool = true) {
        Task.detached(priority: .userInitiated) {
            let appexPath = Bundle.main.bundleURL
                .appendingPathComponent("Contents/PlugIns/SnapLiteFinder.appex").path
            if FileManager.default.fileExists(atPath: appexPath) {
                let addProc = Process()
                addProc.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
                addProc.arguments = ["-a", appexPath]
                try? addProc.run()
                addProc.waitUntilExit()
            }

            let useProc = Process()
            useProc.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            useProc.arguments = ["-e", "use", "-i", Self.extensionBundleID]
            try? useProc.run()
            useProc.waitUntilExit()

            if restartFinder {
                let killProc = Process()
                killProc.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
                killProc.arguments = ["Finder"]
                try? killProc.run()
                killProc.waitUntilExit()
                try? await Task.sleep(nanoseconds: 600_000_000)
            }

            let status = Self.queryPluginkitStatus()
            await MainActor.run {
                self.isExtensionEnabled = status.enabled
                self.extensionStatusHint = status.enabled
                    ? "访达右键扩展已生效（全盘与外置移动硬盘已就绪）"
                    : status.hint
                self.persistPreferences(self.preferences)
            }
        }
    }

    func openFinderExtensionsSystemSettings() {
        // macOS 15+ / 27.x：直达「通用 → 登录项与扩展」；旧系统回退至「扩展」
        let candidates = [
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
            "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.FinderSync",
            "x-apple.systempreferences:com.apple.preference.security"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    func openTemplatesFolderInFinder() {
        let dir = FinderOfficeTemplateGenerator.templatesDirectory
        NSWorkspace.shared.activateFileViewerSelecting([dir])
        NSWorkspace.shared.open(dir)
    }

    // MARK: - URL 路由入口（由 AppDelegate.application(_:open:) 调用）

    @discardableResult
    func handleIncomingURL(_ url: URL) -> Bool {
        guard FinderStore.isFinderURL(url) else {
            return false
        }
        if FinderStore.isSettingsURL(url) {
            AppDelegate.shared?.openFinderSettings()
            return true
        }
        Task { @MainActor in
            await self.executeRequest(url: url)
        }
        return true
    }

    private func executeRequest(url: URL) async {
        do {
            let request = try FinderStore.shared().decode(from: url)

            let anchor = mouseAnchorRect()

            switch request.command {
            case .openSettings:
                AppDelegate.shared?.openFinderSettings()

            case .openTemplatesFolder:
                openTemplatesFolderInFinder()

            case .createBuiltin(let template):
                guard let dir = request.selection.creationDirectory else {
                    showToast("请在文件夹内使用新建文件", isSuccess: false, near: anchor)
                    return
                }
                let createdURL = try await Task.detached(priority: .userInitiated) {
                    try FinderOfficeTemplateGenerator.createBuiltin(template, in: dir)
                }.value
                NSWorkspace.shared.activateFileViewerSelecting([createdURL])
                showToast("已新建 \(createdURL.lastPathComponent)", isSuccess: true, near: anchor)

            case .createCustomTemplate(let fileName):
                guard let dir = request.selection.creationDirectory else {
                    showToast("请在文件夹内使用新建文件", isSuccess: false, near: anchor)
                    return
                }
                let createdURL = try await Task.detached(priority: .userInitiated) {
                    try FinderOfficeTemplateGenerator.createFromCustomTemplate(fileName: fileName, in: dir)
                }.value
                NSWorkspace.shared.activateFileViewerSelecting([createdURL])
                showToast("已按模板新建 \(createdURL.lastPathComponent)", isSuccess: true, near: anchor)

            case .openWithApp(let bundleID):
                try await openSelection(request.selection.urls, withBundleID: bundleID)

            case .openInTerminal(let bundleID):
                guard let folder = request.selection.targetFolderForTerminal else { return }
                try await openSelection([folder], withBundleID: bundleID)

            case .chooseApplication:
                if let appURL = chooseApplicationPanel() {
                    let config = NSWorkspace.OpenConfiguration()
                    _ = try await NSWorkspace.shared.open(request.selection.urls, withApplicationAt: appURL, configuration: config)
                }

            case .toggleHiddenFiles:
                await toggleSystemHiddenFiles(near: anchor)

            case .snapLiteOCR:
                guard let imgURL = request.selection.imageURLs.first,
                      let cgImage = ImageConverterService.loadOrientedCGImage(from: imgURL) else {
                    showToast("无法读取所选图片", isSuccess: false, near: anchor)
                    return
                }
                AppDelegate.shared?.openOCRFromClipboard(image: cgImage, near: anchor)

            case .snapLiteTranslateImage:
                guard let imgURL = request.selection.imageURLs.first,
                      let cgImage = ImageConverterService.loadOrientedCGImage(from: imgURL) else {
                    showToast("无法读取所选图片", isSuccess: false, near: anchor)
                    return
                }
                AppDelegate.shared?.openTranslateFromClipboard(image: cgImage, near: anchor)

            case .snapLiteAskAIImage:
                guard let imgURL = request.selection.imageURLs.first,
                      let cgImage = ImageConverterService.loadOrientedCGImage(from: imgURL) else {
                    showToast("无法读取所选图片", isSuccess: false, near: anchor)
                    return
                }
                AppDelegate.shared?.openAskAIFromClipboard(image: cgImage, near: anchor)

            case .snapLiteAskAIText:
                guard let fileURL = request.selection.firstTextOrCodeURL else {
                    showToast("仅支持文本或代码文件问 AI", isSuccess: false, near: anchor)
                    return
                }
                let loaded = readTextFileForAI(url: fileURL)
                guard !loaded.isEmpty else {
                    showToast("文件内容为空或不支持读取", isSuccess: false, near: anchor)
                    return
                }
                AppDelegate.shared?.openAskAIFromClipboard(text: loaded, near: anchor)

            case .convertImage(let preset):
                let images = request.selection.imageURLs
                guard !images.isEmpty else { return }
                if preset == .customPanel {
                    ImageConvertPanelController.shared.show(for: images) { [weak self] result in
                        guard let self else { return }
                        if !result.outputURLs.isEmpty {
                            NSWorkspace.shared.activateFileViewerSelecting(result.outputURLs)
                        }
                        self.showToast(result.summaryToast, isSuccess: !result.outputURLs.isEmpty, near: self.mouseAnchorRect())
                    }
                } else {
                    let options = ImageConvertOptions.forPreset(preset)
                    let result = await Task.detached(priority: .userInitiated) {
                        ImageConverterService.convertBatch(urls: images, options: options)
                    }.value
                    if !result.outputURLs.isEmpty {
                        NSWorkspace.shared.activateFileViewerSelecting(result.outputURLs)
                    }
                    showToast(result.summaryToast, isSuccess: !result.outputURLs.isEmpty, near: anchor)
                }

            case .share(let mode):
                await handleShareCommand(mode: mode, selection: request.selection, near: anchor)

            case .sendToWeType:
                await handleWeTypeTransfer(selection: request.selection, near: anchor)

            case .sendToXiaomiShare:
                await handleXiaomiShareTransfer(selection: request.selection, near: anchor)
            }
        } catch {
            DiagnosticLogger.shared.logError("Finder command failed: \(error.localizedDescription)", category: "Finder")
            showToast("操作失败：\(error.localizedDescription)", isSuccess: false, near: mouseAnchorRect())
        }
    }

    // MARK: - 具体执行器实现

    private func openSelection(_ urls: [URL], withBundleID bundleID: String) async throws {
        let configured = preferences.quickApps.first(where: { $0.id == bundleID })?.resolvedURL
        guard let appURL = configured ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw NSError(
                domain: "SnapLiteFinder",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "未找到对应应用程序，请在设置中重新添加"]
            )
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        _ = try await NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: config)
    }

    private func chooseApplicationPanel() -> URL? {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "选择打开方式"
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func toggleSystemHiddenFiles(near anchor: CGRect) async {
        let current = FinderPreferences.currentSystemShowsHiddenFiles()
        let next = !current
        let success = await Task.detached(priority: .userInitiated) { () -> Bool in
            let writeProc = Process()
            writeProc.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
            writeProc.arguments = ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", next ? "TRUE" : "FALSE"]
            do {
                try writeProc.run()
                writeProc.waitUntilExit()
            } catch {
                return false
            }

            let killProc = Process()
            killProc.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            killProc.arguments = ["Finder"]
            try? killProc.run()
            killProc.waitUntilExit()
            return writeProc.terminationStatus == 0
        }.value

        if success {
            updatePreferences { $0.showingHiddenFiles = next }
            showToast(next ? "已显示系统隐藏文件" : "已隐藏系统隐藏文件", isSuccess: true, near: anchor)
        } else {
            showToast("切换隐藏文件状态失败", isSuccess: false, near: anchor)
        }
    }

    private func readTextFileForAI(url: URL) -> String {
        let maxBytes = 60 * 1024
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxBytes)) ?? Data()
        guard !data.isEmpty else { return "" }
        let body = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? data.count
        let truncatedNote = fileSize > maxBytes ? "\n\n（注：原文件共 \(fileSize) 字节，已截取前 60 KB 发送）" : ""
        return "文件名：\(url.lastPathComponent)\n路径：\(url.path)\n\n\(body)\(truncatedNote)"
    }

    // MARK: - 微信输入法隔空传送 & 小米互传桥接（支持外置移动硬盘与文件夹直传）

    private func handleWeTypeTransfer(selection: FinderSelection, near anchor: CGRect) async {
        guard Self.isWeTypeInstalled() else {
            showToast("未检测到本机安装微信输入法（WeType）", isSuccess: false, near: anchor)
            return
        }

        // 微信输入法新版原生支持文件夹与外置盘直传；写入其私有命名剪贴板，绝不污染系统通用剪贴板
        let pbName = "com.tencent.inputmethod.wetype.finder-transfer"
        let pb = NSPasteboard(name: NSPasteboard.Name(pbName))
        pb.clearContents()
        let wrote = pb.writeObjects(selection.urls as [NSURL])

        var comps = URLComponents()
        comps.scheme = "wetype-file-transfer"
        comps.host = "finder"
        comps.queryItems = [URLQueryItem(name: "pasteboard", value: pbName)]

        guard wrote, let schemeURL = comps.url else {
            showToast("拉起微信输入法隔空传送失败", isSuccess: false, near: anchor)
            return
        }
        if !NSWorkspace.shared.open(schemeURL) {
            showToast("未能打开微信输入法隔空传送，请确认微信输入法已启用", isSuccess: false, near: anchor)
        }
    }

    private func handleXiaomiShareTransfer(selection: FinderSelection, near anchor: CGRect) async {
        guard Self.isXiaomiShareInstalled() else {
            showToast("未检测到本机安装「小米互联服务」", isSuccess: false, near: anchor)
            return
        }

        do {
            let manifestDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("miclaw-file-transfer-service", isDirectory: true)
            try FileManager.default.createDirectory(at: manifestDir, withIntermediateDirectories: true)
            let manifestURL = manifestDir.appendingPathComponent("\(UUID().uuidString).json")

            // 小米互联服务要求 files 为对象数组：[{ "path": "...", "fileURL": "file://..." }]，且原生支持文件与文件夹直传
            let fileEntries: [[String: String]] = selection.urls.map { url in
                [
                    "path": url.path,
                    "fileURL": url.absoluteString
                ]
            }

            let payload: [String: Any] = [
                "files": fileEntries,
                "createdAtISO8601": ISO8601DateFormatter().string(from: Date()),
                "sourceAppBundleID": Bundle.main.bundleIdentifier ?? "com.snaplite.app"
            ]
            let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [])
            try jsonData.write(to: manifestURL, options: .atomic)

            var comps = URLComponents()
            comps.scheme = "miclaw"
            comps.host = "service-open"
            comps.queryItems = [URLQueryItem(name: "manifest", value: manifestURL.path)]
            guard let url = comps.url, NSWorkspace.shared.open(url) else {
                showToast("未能唤起小米互传，请先启动「小米互联服务」", isSuccess: false, near: anchor)
                return
            }
            // 10 分钟后兜底清理临时 manifest（正常情况下小米互联服务读取后会自行删除）
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 600) {
                try? FileManager.default.removeItem(at: manifestURL)
            }
        } catch {
            showToast("生成小米互传请求失败：\(error.localizedDescription)", isSuccess: false, near: anchor)
        }
    }

    // MARK: - 文件夹 / 文件打包 ZIP 与系统共享（解决文件夹无隔空投送/互传入口痛点）

    private func handleShareCommand(mode: FinderShareMode, selection: FinderSelection, near anchor: CGRect) async {
        let urls = selection.urls
        guard !urls.isEmpty else { return }

        switch mode {
        case .systemShare:
            if selection.containsFolder {
                showToast("正在打包文件夹以供共享…", isSuccess: true, near: anchor)
                do {
                    let tempZip = try await createZipArchive(for: urls, inTempDir: true)
                    cleanupTempShareZip()
                    activeTempShareZipURL = tempZip
                    presentSystemSharePicker(items: [tempZip], near: NSEvent.mouseLocation)
                } catch {
                    showToast("打包失败：\(error.localizedDescription)", isSuccess: false, near: anchor)
                }
            } else {
                presentSystemSharePicker(items: urls, near: NSEvent.mouseLocation)
            }

        case .packZipAndReveal:
            showToast("正在打包 ZIP…", isSuccess: true, near: anchor)
            do {
                let zipURL = try await createZipArchive(for: urls, inTempDir: false)
                NSWorkspace.shared.activateFileViewerSelecting([zipURL])
                showToast("已打包 \(zipURL.lastPathComponent) · 可直接右键用小米互传 / 微信输入法发送", isSuccess: true, near: anchor)
            } catch {
                showToast("打包失败：\(error.localizedDescription)", isSuccess: false, near: anchor)
            }

        case .packZipAndShare:
            showToast("正在打包 ZIP 并准备共享…", isSuccess: true, near: anchor)
            do {
                let zipURL = try await createZipArchive(for: urls, inTempDir: false)
                NSWorkspace.shared.activateFileViewerSelecting([zipURL])
                presentSystemSharePicker(items: [zipURL], near: NSEvent.mouseLocation)
            } catch {
                showToast("打包失败：\(error.localizedDescription)", isSuccess: false, near: anchor)
            }
        }
    }

    private func createZipArchive(for urls: [URL], inTempDir: Bool) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            guard let first = urls.first else {
                throw NSError(domain: "SnapLiteFinder", code: 1, userInfo: [NSLocalizedDescriptionKey: "未选中任何文件或文件夹"])
            }

            let baseName: String = {
                if urls.count == 1 {
                    let name = first.deletingPathExtension().lastPathComponent
                    return name.isEmpty ? first.lastPathComponent : name
                }
                return "\(first.deletingLastPathComponent().lastPathComponent)_合集"
            }()

            let destinationDir: URL
            if inTempDir {
                let dir = fm.temporaryDirectory.appendingPathComponent("SnapLiteShare-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                destinationDir = dir
            } else {
                destinationDir = first.deletingLastPathComponent()
            }

            let zipURL = FinderOfficeTemplateGenerator.uniqueURL(in: destinationDir, baseName: baseName, ext: "zip")

            let proc = Process()
            if urls.count == 1 {
                // 单文件或单文件夹：ditto -c -k --norsrc --keepParent 原生兼容中文文件名且体积零膨胀
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                proc.arguments = ["-c", "-k", "--norsrc", "--keepParent", first.path, zipURL.path]
            } else {
                // 多选文件/文件夹：使用 /usr/bin/zip 打包相对路径
                let parentDir = first.deletingLastPathComponent()
                let sameParent = urls.allSatisfy {
                    $0.deletingLastPathComponent().standardizedFileURL == parentDir.standardizedFileURL
                }
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                if sameParent {
                    proc.currentDirectoryURL = parentDir
                    proc.arguments = ["-q", "-r", "-y", zipURL.path] + urls.map(\.lastPathComponent)
                } else {
                    proc.arguments = ["-q", "-r", "-y", zipURL.path] + urls.map(\.path)
                }
            }

            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0, fm.fileExists(atPath: zipURL.path) else {
                throw NSError(
                    domain: "SnapLiteFinder",
                    code: Int(proc.terminationStatus),
                    userInfo: [NSLocalizedDescriptionKey: "压缩打包失败（请检查目录写入权限或磁盘空间）"]
                )
            }
            return zipURL
        }.value
    }

    private func presentSystemSharePicker(items: [Any], near screenPoint: NSPoint) {
        shareAnchorWindow?.close()

        let win = NSWindow(
            contentRect: NSRect(x: screenPoint.x - 1, y: screenPoint.y - 1, width: 2, height: 2),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.backgroundColor = .clear
        win.isOpaque = false
        win.hasShadow = false
        win.level = .floating
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let anchorView = NSView(frame: NSRect(x: 0, y: 0, width: 2, height: 2))
        win.contentView = anchorView
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.shareAnchorWindow = win

        let picker = NSSharingServicePicker(items: items)
        picker.delegate = self
        picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
    }

    nonisolated func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        Task { @MainActor [weak self] in
            self?.shareAnchorWindow?.close()
            self?.shareAnchorWindow = nil
            // 若用户取消分享则清理临时 ZIP；若选择了分享服务则延迟 10 分钟后清理，避免 AirDrop 尚未传完被删
            if service == nil {
                self?.cleanupTempShareZip()
            } else if let tempZip = self?.activeTempShareZipURL {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 600) {
                    try? FileManager.default.removeItem(at: tempZip.deletingLastPathComponent())
                }
                self?.activeTempShareZipURL = nil
            }
        }
    }

    private func cleanupTempShareZip() {
        if let tempZip = activeTempShareZipURL {
            try? FileManager.default.removeItem(at: tempZip.deletingLastPathComponent())
            activeTempShareZipURL = nil
        }
    }

    // MARK: - 辅助方法

    private func mouseAnchorRect() -> CGRect {
        let loc = NSEvent.mouseLocation
        return CGRect(x: loc.x - 4, y: loc.y - 4, width: 8, height: 8)
    }

    private func showToast(_ message: String, isSuccess: Bool, near rect: CGRect) {
        AppDelegate.shared?.showFloatingToast(message: message, isSuccess: isSuccess, near: rect)
    }
}
