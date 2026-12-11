import Cocoa
import Darwin
import ImageIO
import UniformTypeIdentifiers

/// 轻量级剪贴板历史磁盘与缩略图缓存存储层（零第三方/SwiftData 依赖，保证 SnapLite 2MB 级极小体积与毫秒级冷启动）
final class ClipboardStore {
    static let shared = ClipboardStore()
    
    private let fm = FileManager.default
    private let ioQueue = DispatchQueue(label: "com.snaplite.clipboard.store", qos: .utility)
    private let thumbCache = NSCache<NSString, NSImage>()
    
    let rootDirectory: URL
    let blobsDirectory: URL
    let indexFileURL: URL
    
    private init() {
        let fallbackAppSupport = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fallbackAppSupport
        self.rootDirectory = appSupport.appendingPathComponent("SnapLite/Clipboard", isDirectory: true)
        self.blobsDirectory = rootDirectory.appendingPathComponent("blobs", isDirectory: true)
        self.indexFileURL = rootDirectory.appendingPathComponent("history.json", isDirectory: false)
        
        thumbCache.countLimit = 80
        thumbCache.totalCostLimit = 12 * 1024 * 1024
        
        ensurePrivateDirectories()
    }
    
    /// 确保剪贴板目录仅当前用户可读写 (0700)，并标记排除在未加密云端/系统备份之外
    private func ensurePrivateDirectories() {
        let dirAttrs: [FileAttributeKey: Any] = [.posixPermissions: NSNumber(value: Int16(0o700))]
        if !fm.fileExists(atPath: rootDirectory.path) {
            try? fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true, attributes: dirAttrs)
        } else {
            try? fm.setAttributes(dirAttrs, ofItemAtPath: rootDirectory.path)
        }
        if !fm.fileExists(atPath: blobsDirectory.path) {
            try? fm.createDirectory(at: blobsDirectory, withIntermediateDirectories: true, attributes: dirAttrs)
        } else {
            try? fm.setAttributes(dirAttrs, ofItemAtPath: blobsDirectory.path)
        }
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableRoot = rootDirectory
        try? mutableRoot.setResourceValues(resourceValues)
    }
    
    private static func writePrivateData(_ data: Data, to url: URL, fm: FileManager) throws {
        try data.write(to: url, options: [.atomic])
        try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: url.path)
    }
    
    /// 严格校验单级 Blob 文件名，彻底阻断 `..` / `/` 目录穿越读取或误删风险
    private static func safeBlobURL(fileName: String?, in blobsDir: URL) -> URL? {
        guard let raw = fileName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw != ".",
              raw != "..",
              !raw.contains("/"),
              !raw.contains("\\"),
              (raw as NSString).lastPathComponent == raw else {
            return nil
        }
        let candidate = blobsDir.appendingPathComponent(raw, isDirectory: false).standardizedFileURL
        let basePrefix = blobsDir.standardizedFileURL.path + "/"
        guard candidate.path.hasPrefix(basePrefix) else { return nil }
        return candidate
    }
    
    // MARK: - 元数据读写
    
    func loadItems() -> [ClipboardItem] {
        guard let data = try? Data(contentsOf: indexFileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ClipboardItem].self, from: data)) ?? []
    }
    
    func saveItemsAsync(_ items: [ClipboardItem]) {
        let snapshot = items
        ioQueue.async { [indexFileURL, fm] in
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(snapshot) else { return }
            try? Self.writePrivateData(data, to: indexFileURL, fm: fm)
        }
    }
    
    /// 同步保存元数据索引（专用于退出软件时确保 100% 落盘完毕再终止进程）
    func saveItemsSync(_ items: [ClipboardItem]) {
        let snapshot = items
        ioQueue.sync {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(snapshot) else { return }
            try? Self.writePrivateData(data, to: indexFileURL, fm: fm)
        }
    }
    
    /// 立即清空内存中的全部缩略图缓存
    func clearThumbnailCache() {
        thumbCache.removeAllObjects()
    }
    
    // MARK: - 图片与富文本外部 Blob 存储
    
    /// 将 CGImage 同步生成 PNG 原图与轻量缩略图写入磁盘，返回文件名与像素尺寸
    func saveImage(_ cgImage: CGImage, id: UUID) -> (imageFile: String, thumbFile: String, width: Int, height: Int)? {
        ensurePrivateDirectories()
        
        let imageFileName = "\(id.uuidString).png"
        let thumbFileName = "\(id.uuidString)_thumb.png"
        guard let imageURL = Self.safeBlobURL(fileName: imageFileName, in: blobsDirectory),
              let thumbURL = Self.safeBlobURL(fileName: thumbFileName, in: blobsDirectory) else {
            return nil
        }
        
        guard writePNG(cgImage: cgImage, to: imageURL) else { return nil }
        
        // 生成高度不超过 96px（Retina 显示 48pt）的小缩略图，供历史列表丝滑渲染
        let thumbImage = makeThumbnail(from: cgImage, maxPixelDimension: 128) ?? cgImage
        _ = writePNG(cgImage: thumbImage, to: thumbURL)
        
        let thumbNS = NSImage(cgImage: thumbImage, size: NSSize(width: thumbImage.width, height: thumbImage.height))
        thumbCache.setObject(thumbNS, forKey: thumbFileName as NSString)
        
        return (imageFileName, thumbFileName, cgImage.width, cgImage.height)
    }
    
    /// 将可选富文本 RTF 数据存入磁盘
    func saveRTFData(_ data: Data, id: UUID) -> String? {
        guard data.count > 0 && data.count <= 512 * 1024 else { return nil }
        ensurePrivateDirectories()
        let fileName = "\(id.uuidString).rtf"
        guard let url = Self.safeBlobURL(fileName: fileName, in: blobsDirectory) else { return nil }
        do {
            try Self.writePrivateData(data, to: url, fm: fm)
            return fileName
        } catch {
            return nil
        }
    }
    
    func loadRTFData(fileName: String) -> Data? {
        guard let url = Self.safeBlobURL(fileName: fileName, in: blobsDirectory) else { return nil }
        return try? Data(contentsOf: url)
    }
    
    /// 获取列表缩略图（优先内存缓存，极速零卡顿）
    func loadThumbnail(for item: ClipboardItem) -> NSImage? {
        let fileName = item.thumbFileName ?? item.imageFileName
        guard let url = Self.safeBlobURL(fileName: fileName, in: blobsDirectory) else { return nil }
        let cacheKey = url.lastPathComponent as NSString
        if let cached = thumbCache.object(forKey: cacheKey) {
            return cached
        }
        guard let img = NSImage(contentsOf: url) else { return nil }
        thumbCache.setObject(img, forKey: cacheKey)
        return img
    }
    
    /// 按需加载原图 NSImage（用于右侧预览面板与粘贴回填）
    func loadFullNSImage(for item: ClipboardItem) -> NSImage? {
        guard let url = Self.safeBlobURL(fileName: item.imageFileName, in: blobsDirectory) else { return nil }
        return NSImage(contentsOf: url)
    }
    
    /// 按需加载原图 CGImage（用于对接 Vision OCR / 翻译 / 问 AI）
    func loadFullCGImage(for item: ClipboardItem) -> CGImage? {
        guard let url = Self.safeBlobURL(fileName: item.imageFileName, in: blobsDirectory) else { return nil }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
    
    /// 删除单个或多个条目关联的磁盘文件（异步）
    func deleteBlobs(for items: [ClipboardItem]) {
        let namesToDelete = blobFileNames(for: items)
        guard !namesToDelete.isEmpty else { return }
        ioQueue.async { [blobsDirectory, fm] in
            for name in namesToDelete {
                if let url = Self.safeBlobURL(fileName: name, in: blobsDirectory) {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }
    
    /// 删除单个或多个条目关联的磁盘文件（同步，专用于退出软件或超限清理时立即回收空间）
    func deleteBlobsSync(for items: [ClipboardItem]) {
        let namesToDelete = blobFileNames(for: items)
        guard !namesToDelete.isEmpty else { return }
        ioQueue.sync {
            for name in namesToDelete {
                if let url = Self.safeBlobURL(fileName: name, in: blobsDirectory) {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }
    
    private func blobFileNames(for items: [ClipboardItem]) -> [String] {
        var names: [String] = []
        for item in items {
            if let f = item.imageFileName { names.append(f) }
            if let t = item.thumbFileName {
                names.append(t)
                thumbCache.removeObject(forKey: t as NSString)
            }
            if let r = item.rtfFileName { names.append(r) }
        }
        return names
    }
    
    /// 清理不再被任何有效记录引用的孤儿文件
    func pruneOrphanBlobs(keeping items: [ClipboardItem]) {
        var validNames = Set<String>()
        for item in items {
            if let f = item.imageFileName { validNames.insert(f) }
            if let t = item.thumbFileName { validNames.insert(t) }
            if let r = item.rtfFileName { validNames.insert(r) }
        }
        ioQueue.async { [blobsDirectory, fm] in
            guard let files = try? fm.contentsOfDirectory(at: blobsDirectory, includingPropertiesForKeys: nil) else { return }
            for file in files {
                if !validNames.contains(file.lastPathComponent) {
                    try? fm.removeItem(at: file)
                }
            }
        }
    }
    
    /// 计算剪贴板历史目录当前占用的总字节数
    func totalDiskUsageBytes() -> UInt64 {
        Self.computeDirectoryBytes(at: rootDirectory)
    }
    
    /// 后台异步计算剪贴板历史目录总字节数，避免 FileManager.enumerator 阻塞主线程
    func totalDiskUsageBytesAsync(completion: @escaping @Sendable (UInt64) -> Void) {
        let dir = rootDirectory
        ioQueue.async {
            let total = Self.computeDirectoryBytes(at: dir)
            completion(total)
        }
    }
    
    private static func computeDirectoryBytes(at directory: URL) -> UInt64 {
        let localFM = FileManager()
        var totalBytes: UInt64 = 0
        if let enumerator = localFM.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let fileURL as URL in enumerator {
                if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
                   let size = values.fileSize, size > 0 {
                    totalBytes += UInt64(size)
                }
            }
        }
        return totalBytes
    }
    
    /// 计算单条记录关联的磁盘文件字节大小（用于超限按需精准淘汰）
    func blobBytes(for item: ClipboardItem) -> UInt64 {
        var bytes: UInt64 = 0
        let names = [item.imageFileName, item.thumbFileName, item.rtfFileName].compactMap { $0 }
        for name in names {
            if let url = Self.safeBlobURL(fileName: name, in: blobsDirectory),
               let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize, size > 0 {
                bytes += UInt64(size)
            }
        }
        return bytes
    }
    
    /// 读取当前进程在 macOS 活动监视器中的真实物理内存占用（phys_footprint，微秒级 Mach 内核调用）
    static func currentProcessMemoryBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kerr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return info.phys_footprint
    }
    
    /// 统一字节格式化输出（B / KB / MB / GB）
    static func formatBytes(_ bytes: UInt64) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        } else if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024.0)
        } else if bytes < 1024 * 1024 * 1024 {
            return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
        } else {
            return String(format: "%.2f GB", Double(bytes) / (1024.0 * 1024.0 * 1024.0))
        }
    }
    
    /// 计算剪贴板历史目录当前占用的总磁盘大小（人类可读字符串）
    func formattedDiskUsage() -> String {
        Self.formatBytes(totalDiskUsageBytes())
    }
    
    // MARK: - 图像编码工具
    
    private func writePNG(cgImage: CGImage, to url: URL) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        let ok = CGImageDestinationFinalize(dest)
        if ok {
            try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: url.path)
        }
        return ok
    }
    
    private func makeThumbnail(from cgImage: CGImage, maxPixelDimension: CGFloat) -> CGImage? {
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        guard w > 0, h > 0 else { return nil }
        let maxSide = max(w, h)
        if maxSide <= maxPixelDimension { return cgImage }
        
        let scale = maxPixelDimension / maxSide
        let newW = max(1, Int(round(w * scale)))
        let newH = max(1, Int(round(h * scale)))
        
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return ctx.makeImage()
    }
}
