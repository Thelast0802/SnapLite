import Cocoa
import CryptoKit
import ImageIO

@MainActor
final class ClipboardManager: ObservableObject {
    static let shared = ClipboardManager()
    
    @Published private(set) var items: [ClipboardItem] = []
    @Published var isPaused: Bool = false
    
    // 实时内存与剪贴板空间占用指标（供主控制台实时展示与超限自动清理判断）
    @Published private(set) var currentProcessMemoryBytes: UInt64 = 0
    @Published private(set) var clipboardStorageBytes: UInt64 = 0
    @Published private(set) var lastAutoClearNotice: String? = nil
    
    private let pasteboard = NSPasteboard.general
    private let store = ClipboardStore.shared
    private var pollTimer: Timer?
    private var lastChangeCount: Int
    private var memoryPollTick: Int = 0
    private var isRefreshingMemoryMetrics: Bool = false
    private var lastAutoClearTime: TimeInterval = 0
    private var hasPerformedQuitCleanup: Bool = false
    
    var pinnedCount: Int {
        items.filter { $0.isPinned }.count
    }
    
    var unpinnedCount: Int {
        items.filter { !$0.isPinned }.count
    }
    
    /// 当前纳入阈值监测的有效峰值占用（取「进程实时物理内存」与「剪贴板历史磁盘+文本占用」两者较大值）
    var monitoredFootprintBytes: UInt64 {
        max(currentProcessMemoryBytes, clipboardStorageBytes)
    }
    
    var formattedProcessMemory: String {
        ClipboardStore.formatBytes(currentProcessMemoryBytes)
    }
    
    var formattedClipboardStorage: String {
        ClipboardStore.formatBytes(clipboardStorageBytes)
    }
    
    var memoryLimitProgress: Double {
        let limit = Double(max(1, ClipboardConfig.shared.maxMemoryLimitBytes))
        return min(1.0, Double(monitoredFootprintBytes) / limit)
    }
    
    private init() {
        self.lastChangeCount = pasteboard.changeCount
        let loaded = store.loadItems()
        self.items = sortItems(loaded)
        store.pruneOrphanBlobs(keeping: self.items)
        refreshMemoryMetrics(triggerAutoClear: false)
    }
    
    // MARK: - 生命周期监听（只读轮询 changeCount，绝不篡改剪贴板）
    
    func startMonitoring() {
        stopMonitoring()
        lastChangeCount = pasteboard.changeCount
        refreshMemoryMetrics(triggerAutoClear: true)
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.checkPasteboardChanges()
                self.memoryPollTick += 1
                // 每 ~5.25 秒在后台队列巡检一次实时物理内存与剪贴板空间占用，避免高频触发主线程重绘
                if self.memoryPollTick >= 15 {
                    self.memoryPollTick = 0
                    self.refreshMemoryMetrics(triggerAutoClear: true)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.pollTimer = timer
    }
    
    func stopMonitoring() {
        pollTimer?.invalidate()
        pollTimer = nil
    }
    
    func togglePause() {
        isPaused.toggle()
        // 恢复记录时跳过暂停期间剪贴板中残留的旧内容，只记录之后的新复制
        lastChangeCount = pasteboard.changeCount
    }
    
    // MARK: - 采集逻辑
    
    private func checkPasteboardChanges() {
        let currentCount = pasteboard.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount
        
        let config = ClipboardConfig.shared
        guard config.isEnabled, !isPaused else { return }
        
        // 1. 隐私类型检测（对齐 Maccy Concealed / Transient / 密码管理器标记）
        if config.ignoreSensitiveContent, let types = pasteboard.types {
            for t in types {
                if ClipboardConfig.builtInSensitivePasteboardTypes.contains(t.rawValue) {
                    return
                }
            }
        }
        
        // 2. 来源应用过滤（自动跳过密码管理器及用户自定义忽略列表）
        let frontApp = NSWorkspace.shared.frontmostApplication
        let sourceBundleId = frontApp?.bundleIdentifier
        let sourceAppName = frontApp?.localizedName
        if config.isAppIgnored(bundleId: sourceBundleId) {
            return
        }
        
        // 3. 识别剪贴板内容类型：文件 URL → 图片 → 文本
        if let fileURLs = readCopiedFileURLs(), !fileURLs.isEmpty {
            recordFileURLs(fileURLs, sourceAppName: sourceAppName, sourceBundleId: sourceBundleId)
            return
        }
        
        let plainString = pasteboard.string(forType: .string)
        let hasMeaningfulText = !(plainString?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        
        if config.recordImages, !hasMeaningfulText, let cgImage = readCopiedCGImage() {
            recordImage(cgImage, sourceAppName: sourceAppName, sourceBundleId: sourceBundleId)
            return
        }
        
        if let text = plainString, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // 防极端巨型剪贴板文本（> 1MB）卡顿
            guard text.utf8.count <= 1_048_576 else { return }
            let rtfData = pasteboard.data(forType: .rtf)
            recordText(text, rtfData: rtfData, sourceAppName: sourceAppName, sourceBundleId: sourceBundleId)
            return
        }
        
        // 兜底：部分软件复制图片时会附带纯空白字符串
        if config.recordImages, let cgImage = readCopiedCGImage() {
            recordImage(cgImage, sourceAppName: sourceAppName, sourceBundleId: sourceBundleId)
        }
    }
    
    private func readCopiedFileURLs() -> [URL]? {
        guard let types = pasteboard.types,
              types.contains(.fileURL) else { return nil }
        guard let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty else {
            return nil
        }
        // 过滤仅携带单个临时网页图片预览的假 fileURL，只保留真实存在的本地文件/文件夹
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        return existing.isEmpty ? nil : existing
    }
    
    private func readCopiedCGImage() -> CGImage? {
        if let pngData = pasteboard.data(forType: .png),
           let src = CGImageSourceCreateWithData(pngData as CFData, nil),
           let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            return cg
        }
        if let tiffData = pasteboard.data(forType: .tiff),
           let src = CGImageSourceCreateWithData(tiffData as CFData, nil),
           let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            return cg
        }
        return nil
    }
    
    private func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
    
    private func recordText(_ text: String, rtfData: Data?, sourceAppName: String?, sourceBundleId: String?) {
        let hash = sha256Hex(Data(("text:" + text).utf8))
        let now = Date()
        
        if let existingIdx = items.firstIndex(where: { $0.contentHash == hash }) {
            var existing = items.remove(at: existingIdx)
            existing.lastUsedAt = now
            existing.useCount += 1
            if let app = sourceAppName { existing.sourceAppName = app }
            if let bid = sourceBundleId { existing.sourceAppBundleId = bid }
            items.insert(existing, at: 0)
            items = sortItems(items)
            store.saveItemsAsync(items)
            return
        }
        
        let id = UUID()
        let rtfFile = rtfData.flatMap { store.saveRTFData($0, id: id) }
        let newItem = ClipboardItem(
            id: id,
            kind: .text,
            contentHash: hash,
            text: text,
            filePaths: nil,
            imageFileName: nil,
            thumbFileName: nil,
            imageWidth: nil,
            imageHeight: nil,
            rtfFileName: rtfFile,
            ocrText: nil,
            sourceAppName: sourceAppName,
            sourceAppBundleId: sourceBundleId,
            isPinned: false,
            createdAt: now,
            lastUsedAt: now,
            useCount: 1
        )
        insertAndPrune(newItem)
    }
    
    private func recordFileURLs(_ urls: [URL], sourceAppName: String?, sourceBundleId: String?) {
        let paths = urls.map { $0.path }
        let joined = paths.joined(separator: "\n")
        let hash = sha256Hex(Data(("file:" + joined).utf8))
        let now = Date()
        
        if let existingIdx = items.firstIndex(where: { $0.contentHash == hash }) {
            var existing = items.remove(at: existingIdx)
            existing.lastUsedAt = now
            existing.useCount += 1
            items.insert(existing, at: 0)
            items = sortItems(items)
            store.saveItemsAsync(items)
            return
        }
        
        let displayNames = urls.map { $0.lastPathComponent }.joined(separator: ", ")
        let newItem = ClipboardItem(
            id: UUID(),
            kind: .fileURL,
            contentHash: hash,
            text: displayNames,
            filePaths: paths,
            imageFileName: nil,
            thumbFileName: nil,
            imageWidth: nil,
            imageHeight: nil,
            rtfFileName: nil,
            ocrText: nil,
            sourceAppName: sourceAppName,
            sourceAppBundleId: sourceBundleId,
            isPinned: false,
            createdAt: now,
            lastUsedAt: now,
            useCount: 1
        )
        insertAndPrune(newItem)
    }
    
    private func recordImage(_ cgImage: CGImage, sourceAppName: String?, sourceBundleId: String?) {
        // 用尺寸 + 缩放 32x32 指纹像素计算极速精确内容哈希，避免大图全量哈希阻塞主线程
        let hash = computeImageFingerprint(cgImage)
        let now = Date()
        
        if let existingIdx = items.firstIndex(where: { $0.contentHash == hash }) {
            var existing = items.remove(at: existingIdx)
            existing.lastUsedAt = now
            existing.useCount += 1
            if let app = sourceAppName { existing.sourceAppName = app }
            if let bid = sourceBundleId { existing.sourceAppBundleId = bid }
            items.insert(existing, at: 0)
            items = sortItems(items)
            store.saveItemsAsync(items)
            return
        }
        
        let id = UUID()
        guard let saved = store.saveImage(cgImage, id: id) else { return }
        
        let newItem = ClipboardItem(
            id: id,
            kind: .image,
            contentHash: hash,
            text: nil,
            filePaths: nil,
            imageFileName: saved.imageFile,
            thumbFileName: saved.thumbFile,
            imageWidth: saved.width,
            imageHeight: saved.height,
            rtfFileName: nil,
            ocrText: nil,
            sourceAppName: sourceAppName,
            sourceAppBundleId: sourceBundleId,
            isPinned: false,
            createdAt: now,
            lastUsedAt: now,
            useCount: 1
        )
        insertAndPrune(newItem)
        
        // SnapLite 独家优化：后台静默使用本地 Vision ANE 提取图片文字索引，让历史截图也能直接关键词搜索！
        if ClipboardConfig.shared.enableImageOCRIndex {
            scheduleBackgroundOCRIndex(for: id, cgImage: cgImage)
        }
    }
    
    private func computeImageFingerprint(_ cgImage: CGImage) -> String {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        if let ctx = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) {
            ctx.interpolationQuality = .low
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        var data = Data("img:\(cgImage.width)x\(cgImage.height):".utf8)
        data.append(contentsOf: pixels)
        return sha256Hex(data)
    }
    
    private func scheduleBackgroundOCRIndex(for itemId: UUID, cgImage: CGImage) {
        Task.detached(priority: .utility) {
            guard let blocks = try? await VisionOCRService.recognize(cgImage: cgImage),
                  !blocks.isEmpty else { return }
            let merged = VisionOCRService.mergeText(from: blocks).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !merged.isEmpty else { return }
            let clipped = merged.count > 2000 ? String(merged.prefix(2000)) : merged
            await MainActor.run {
                ClipboardManager.shared.attachOCRText(clipped, to: itemId)
            }
        }
    }
    
    private func attachOCRText(_ ocrText: String, to itemId: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == itemId }) else { return }
        items[idx].ocrText = ocrText
        store.saveItemsAsync(items)
    }
    
    // MARK: - 增删改查、实时内存巡检与自动清理
    
    private func insertAndPrune(_ item: ClipboardItem) {
        items.insert(item, at: 0)
        items = sortItems(items)
        enforceHistoryLimit()
        store.saveItemsAsync(items)
        refreshMemoryMetrics(triggerAutoClear: true)
    }
    
    func enforceHistoryLimit() {
        let limit = max(20, ClipboardConfig.shared.maxHistoryCount)
        let pinned = items.filter { $0.isPinned }
        var unpinned = items.filter { !$0.isPinned }
        if unpinned.count > limit {
            let overflow = Array(unpinned[limit...])
            unpinned = Array(unpinned.prefix(limit))
            store.deleteBlobs(for: overflow)
            items = pinned + unpinned
            store.saveItemsAsync(items)
        }
    }
    
    /// 刷新当前进程实时物理内存占用与剪贴板历史总占用（磁盘扫描在后台队列执行，绝不阻塞主线程）
    func refreshMemoryMetrics(triggerAutoClear: Bool = false) {
        guard !isRefreshingMemoryMetrics else { return }
        isRefreshingMemoryMetrics = true
        
        let procBytes = ClipboardStore.currentProcessMemoryBytes()
        var textBytes: UInt64 = 0
        for item in items {
            if let t = item.text { textBytes += UInt64(t.utf8.count) }
            if let ocr = item.ocrText { textBytes += UInt64(ocr.utf8.count) }
        }
        
        store.totalDiskUsageBytesAsync { [weak self] diskBytes in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.isRefreshingMemoryMetrics = false
                
                // 仅在物理内存波动 >= 1 MB 或首次采样时发布，避免无意义触发 SwiftUI 刷新
                let procDelta = procBytes >= self.currentProcessMemoryBytes
                    ? (procBytes - self.currentProcessMemoryBytes)
                    : (self.currentProcessMemoryBytes - procBytes)
                if self.currentProcessMemoryBytes == 0 || procDelta >= 1_048_576 {
                    self.currentProcessMemoryBytes = procBytes
                }
                
                let newStorageBytes = diskBytes + textBytes
                if self.clipboardStorageBytes != newStorageBytes {
                    self.clipboardStorageBytes = newStorageBytes
                }
                
                if triggerAutoClear {
                    self.enforceMemoryLimitIfNeeded()
                }
            }
        }
    }
    
    /// 当开启阈值保护且当前内存/剪贴板占用超过用户设定上限时，自动清理历史记录与全部缩略图缓存
    func enforceMemoryLimitIfNeeded() {
        let config = ClipboardConfig.shared
        guard config.autoClearOnMemoryLimit else { return }
        let limitBytes = config.maxMemoryLimitBytes
        guard monitoredFootprintBytes > limitBytes else { return }
        
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastAutoClearTime > 5.0 else { return }
        lastAutoClearTime = now
        
        // 1. 立即清空全部内存缩略图缓存
        store.clearThumbnailCache()
        
        // 2. 优先淘汰未置顶历史（从最旧开始清理直至低于阈值 75%；若进程物理内存超限则直接清空全部未置顶条目）
        let targetSafeBytes = UInt64(Double(limitBytes) * 0.75)
        let pinned = items.filter { $0.isPinned }
        var unpinned = items.filter { !$0.isPinned }
        var removed: [ClipboardItem] = []
        
        if currentProcessMemoryBytes > limitBytes {
            removed = unpinned
            unpinned = []
        } else {
            var estimatedStorage = clipboardStorageBytes
            while !unpinned.isEmpty && estimatedStorage > targetSafeBytes {
                let oldest = unpinned.removeLast()
                removed.append(oldest)
                let blobSize = store.blobBytes(for: oldest)
                let textSize = UInt64((oldest.text?.utf8.count ?? 0) + (oldest.ocrText?.utf8.count ?? 0))
                let delta = blobSize + textSize
                estimatedStorage = estimatedStorage > delta ? (estimatedStorage - delta) : 0
            }
        }
        
        if !removed.isEmpty {
            items = pinned + unpinned
            store.deleteBlobsSync(for: removed)
            store.saveItemsSync(items)
        }
        
        // 更新清理后指标与时间提示
        self.currentProcessMemoryBytes = ClipboardStore.currentProcessMemoryBytes()
        let newDisk = store.totalDiskUsageBytes()
        let newText = items.reduce(UInt64(0)) { $0 + UInt64(($1.text?.utf8.count ?? 0) + ($1.ocrText?.utf8.count ?? 0)) }
        self.clipboardStorageBytes = newDisk + newText
        
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        let timeStr = df.string(from: Date())
        if !removed.isEmpty {
            self.lastAutoClearNotice = "\(timeStr) 超过 \(config.formattedMaxMemoryLimit) 阈值，已自动清理 \(removed.count) 条历史并清空缩略图缓存"
        } else {
            self.lastAutoClearNotice = "\(timeStr) 超过 \(config.formattedMaxMemoryLimit) 阈值，已自动清空全部缩略图缓存"
        }
    }
    
    /// 退出软件时自动清理剪贴板（同步执行，保证退出前彻底释放磁盘文件与缩略图缓存）
    func performQuitCleanupIfNeeded() {
        guard !hasPerformedQuitCleanup else { return }
        hasPerformedQuitCleanup = true
        
        let config = ClipboardConfig.shared
        guard config.clearOnQuit else { return }
        
        store.clearThumbnailCache()
        if config.clearOnQuitKeepPinned {
            let toRemove = items.filter { !$0.isPinned }
            if !toRemove.isEmpty {
                items = items.filter { $0.isPinned }
                store.deleteBlobsSync(for: toRemove)
                store.saveItemsSync(items)
            }
        } else {
            let all = items
            if !all.isEmpty {
                items = []
                store.deleteBlobsSync(for: all)
                store.saveItemsSync([])
            }
        }
    }
    
    private func sortItems(_ list: [ClipboardItem]) -> [ClipboardItem] {
        let pinned = list.filter { $0.isPinned }.sorted { $0.lastUsedAt > $1.lastUsedAt }
        let unpinned = list.filter { !$0.isPinned }.sorted { $0.lastUsedAt > $1.lastUsedAt }
        return pinned + unpinned
    }
    
    func togglePin(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].isPinned.toggle()
        items = sortItems(items)
        store.saveItemsAsync(items)
    }
    
    func deleteItem(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: idx)
        store.deleteBlobs(for: [removed])
        store.saveItemsAsync(items)
        refreshMemoryMetrics(triggerAutoClear: false)
    }
    
    /// 清除所有未置顶历史（同步清空全部缩略图缓存，保护置顶条目）
    func clearUnpinnedHistory() {
        let toRemove = items.filter { !$0.isPinned }
        store.clearThumbnailCache()
        guard !toRemove.isEmpty else {
            refreshMemoryMetrics(triggerAutoClear: false)
            return
        }
        items = items.filter { $0.isPinned }
        store.deleteBlobsSync(for: toRemove)
        store.saveItemsAsync(items)
        refreshMemoryMetrics(triggerAutoClear: false)
    }
    
    /// 彻底清除包含置顶在内的全部历史（同步清空全部缩略图缓存）
    func clearAllHistoryIncludingPinned() {
        let all = items
        items = []
        store.clearThumbnailCache()
        store.deleteBlobsSync(for: all)
        store.saveItemsAsync([])
        refreshMemoryMetrics(triggerAutoClear: false)
    }
    
    // MARK: - Maccy 风格实时模糊搜索（支持文本、图片 OCR 索引、文件名、来源应用名与空格多词搜索）
    
    func filteredItems(query: String) -> [ClipboardItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        
        let tokens = trimmed
            .lowercased()
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return items }
        
        var scored: [(item: ClipboardItem, score: Int)] = []
        for item in items {
            let haystack = searchableText(for: item).lowercased()
            guard !haystack.isEmpty else { continue }
            
            var totalScore = 0
            var allMatched = true
            for token in tokens {
                if let range = haystack.range(of: token) {
                    // 越靠前匹配分越高
                    let offset = haystack.distance(from: haystack.startIndex, to: range.lowerBound)
                    totalScore += max(20, 100 - min(offset, 80))
                } else if isFuzzySubsequence(token, in: haystack) {
                    totalScore += 12
                } else {
                    allMatched = false
                    break
                }
            }
            if allMatched {
                if item.isPinned { totalScore += 15 }
                scored.append((item, totalScore))
            }
        }
        
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.item.lastUsedAt > rhs.item.lastUsedAt
            }
            .map { $0.item }
    }
    
    private func searchableText(for item: ClipboardItem) -> String {
        var parts: [String] = []
        if let t = item.text, !t.isEmpty { parts.append(t) }
        if let ocr = item.ocrText, !ocr.isEmpty { parts.append(ocr) }
        if let paths = item.filePaths, !paths.isEmpty { parts.append(paths.joined(separator: " ")) }
        if let app = item.sourceAppName, !app.isEmpty { parts.append(app) }
        return parts.joined(separator: " ")
    }
    
    private func isFuzzySubsequence(_ needle: String, in haystack: String) -> Bool {
        guard needle.count <= 32 else { return false }
        var needleIdx = needle.startIndex
        for ch in haystack {
            if ch == needle[needleIdx] {
                needleIdx = needle.index(after: needleIdx)
                if needleIdx == needle.endIndex {
                    return true
                }
            }
        }
        return false
    }
    
    // MARK: - 显式写回剪贴板与可选自动粘贴（严格遵守红线 1：仅由用户主动点选/按键触发）
    
    func selectAndPaste(
        item: ClipboardItem,
        plainTextOnly: Bool = false,
        forceCopyOnly: Bool = false,
        targetApp: NSRunningApplication?
    ) {
        writeItemToSystemPasteboard(item, plainTextOnly: plainTextOnly)
        
        // 更新最近使用时间并置顶，避免重复产生新条目
        if let idx = items.firstIndex(where: { $0.id == item.id }) {
            items[idx].lastUsedAt = Date()
            items[idx].useCount += 1
            items = sortItems(items)
            store.saveItemsAsync(items)
        }
        
        let shouldAutoPaste = !forceCopyOnly && ClipboardConfig.shared.autoPaste
        guard shouldAutoPaste,
              AccessibilityManager.isAccessibilityTrusted(),
              let app = targetApp,
              !app.isTerminated,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else {
            return
        }
        
        Task { @MainActor in
            app.activate(options: [])
            let activated = await waitUntilFrontmost(pid: app.processIdentifier, timeoutMs: 260)
            try? await Task.sleep(nanoseconds: activated ? 50_000_000 : 80_000_000)
            Self.postCommandV()
        }
    }
    
    func writeItemToSystemPasteboard(_ item: ClipboardItem, plainTextOnly: Bool = false) {
        pasteboard.clearContents()
        
        switch item.kind {
        case .text:
            let text = item.text ?? ""
            if !plainTextOnly,
               let rtfFile = item.rtfFileName,
               let rtfData = store.loadRTFData(fileName: rtfFile) {
                pasteboard.declareTypes([.rtf, .string], owner: nil)
                pasteboard.setData(rtfData, forType: .rtf)
                pasteboard.setString(text, forType: .string)
            } else {
                pasteboard.setString(text, forType: .string)
            }
            
        case .image:
            if let img = store.loadFullNSImage(for: item),
               let tiff = img.tiffRepresentation {
                pasteboard.setData(tiff, forType: .tiff)
            } else if let cg = store.loadFullCGImage(for: item) {
                let rep = NSBitmapImageRep(cgImage: cg)
                if let tiff = rep.tiffRepresentation {
                    pasteboard.setData(tiff, forType: .tiff)
                }
            }
            
        case .fileURL:
            if let paths = item.filePaths, !paths.isEmpty {
                if plainTextOnly {
                    pasteboard.setString(paths.joined(separator: "\n"), forType: .string)
                } else {
                    let nsURLs = paths.map { NSURL(fileURLWithPath: $0) }
                    pasteboard.writeObjects(nsURLs)
                }
            }
        }
        
        // 立刻同步 changeCount，确保自身写回绝不会触发重复采集
        lastChangeCount = pasteboard.changeCount
    }
    
    private func waitUntilFrontmost(pid: pid_t, timeoutMs: Int) async -> Bool {
        let stepMs = 20
        let steps = max(1, timeoutMs / stepMs)
        for _ in 0..<steps {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                return true
            }
            try? await Task.sleep(nanoseconds: UInt64(stepMs) * 1_000_000)
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }
    
    /// 模拟原生 ⌘V 粘贴到刚才激活的宿主应用（kVK_ANSI_V = 0x09）
    private static func postCommandV() {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        let vKeyCode: CGKeyCode = 0x09
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
            return
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
