import Cocoa
import CoreGraphics
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

final class CaptureManager {
    static let shared = CaptureManager()
    
    // 进程级真实验证缓存：同一运行生命周期内一旦通过 WindowServer 窗口名真实验证且 Preflight 仍为 true，
    // 直接零延迟放行，杜绝闲置后冷启动热键扫描耗时，以及空桌面/全屏无标题窗口误判假阴性。
    private static var verifiedAccessInCurrentProcess = false
    
    private init() {}
    
    static func invalidateAccessCache() {
        verifiedAccessInCurrentProcess = false
    }
    
    /// 计算当前运行二进制可执行文件的 SHA-256 签名指纹
    static func currentBinaryFingerprint() -> String {
        guard let execURL = Bundle.main.executableURL,
              let data = try? Data(contentsOf: execURL) else {
            return "unknown"
        }
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
    
    /// 当检测到新编译/新安装的二进制首次启动时，自动调用 tccutil 清除旧版本的失效 TCC 权限记录
    /// 解决因 Ad-hoc 签名变更导致系统设置显示“已开启”但实际权限不生效、需手动删除重加的痛点
    @discardableResult
    static func autoResetStalePermissionsIfNeeded() -> Bool {
        let defaults = UserDefaults.standard
        let keyFingerprint = "SnapLite_LastBinarySHA256_v2"
        let currentHash = currentBinaryFingerprint()
        let savedHash = defaults.string(forKey: keyFingerprint)
        
        if savedHash != currentHash {
            resetTCCPermissionsForCurrentBundle()
            defaults.set(currentHash, forKey: keyFingerprint)
            defaults.set(false, forKey: "SnapLite_HasCompletedOnboarding")
            return true
        }
        return false
    }
    
    /// 调用 macOS 系统原生 tccutil 自动清理本应用旧版本的残留权限记录
    static func resetTCCPermissionsForCurrentBundle() {
        invalidateAccessCache()
        let bundleId = Bundle.main.bundleIdentifier ?? "com.snaplite.app"
        let services = ["ScreenCapture", "Accessibility"]
        for service in services {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            task.arguments = ["reset", service, bundleId]
            task.standardOutput = Pipe()
            task.standardError = Pipe()
            try? task.run()
            task.waitUntilExit()
        }
    }
    
    /// 真实校验当前进程是否拥有实际生效的屏幕录制权限
    /// （修复原版使用 CGDisplayCreateImage != nil 导致未授权时永远误报“已授权”的 Bug，
    ///  同时通过进程级已验缓存与 optionAll 兜底，避免全屏无标题桌面误判或冷启动耗时）
    static func hasScreenCaptureAccess() -> Bool {
        guard CGPreflightScreenCaptureAccess() else {
            verifiedAccessInCurrentProcess = false
            return false
        }
        
        if verifiedAccessInCurrentProcess {
            return true
        }
        
        let myPID = ProcessInfo.processInfo.processIdentifier
        func hasReadableOtherWindowName(options: CGWindowListOption) -> Bool {
            guard let windowList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
                return false
            }
            for win in windowList {
                let pid = win[kCGWindowOwnerPID as String] as? Int32 ?? 0
                if pid != myPID {
                    if let name = win[kCGWindowName as String] as? String, !name.isEmpty {
                        return true
                    }
                }
            }
            return false
        }
        
        if hasReadableOtherWindowName(options: [.optionOnScreenOnly]) ||
            hasReadableOtherWindowName(options: [.optionAll]) {
            verifiedAccessInCurrentProcess = true
            return true
        }
        
        return false
    }
    
    /// 请求屏幕录制权限并跳转至系统隐私设置
    static func requestScreenCaptureAccess() {
        _ = CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
    
    /// 先清理旧版失效授权记录，再重新拉起系统屏幕录制授权
    static func resetAndRequestScreenCaptureAccess() {
        invalidateAccessCache()
        let bundleId = Bundle.main.bundleIdentifier ?? "com.snaplite.app"
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        task.arguments = ["reset", "ScreenCapture", bundleId]
        try? task.run()
        task.waitUntilExit()
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            requestScreenCaptureAccess()
        }
    }
    
    /// 捕获指定屏幕的完整画面为 CGImage（零临时文件）
    static func captureScreen(_ screen: NSScreen) -> CGImage? {
        guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            return nil
        }
        return CGDisplayCreateImage(displayID)
    }
    
    /// 将 AppKit 视图选区（以屏幕左下角为原点）转换为 CGImage 像素坐标（以左上角为原点）并裁剪
    static func crop(
        image: CGImage,
        selectionInPoints: CGRect,
        screenHeight: CGFloat,
        scale: CGFloat
    ) -> CGImage? {
        let pixelX = selectionInPoints.origin.x * scale
        let pixelY = (screenHeight - (selectionInPoints.origin.y + selectionInPoints.height)) * scale
        let pixelW = selectionInPoints.width * scale
        let pixelH = selectionInPoints.height * scale
        
        let cropRect = CGRect(x: pixelX, y: pixelY, width: pixelW, height: pixelH)
        let imageRect = CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height))
        let clampedRect = cropRect.intersection(imageRect)
        
        guard !clampedRect.isNull, clampedRect.width > 1, clampedRect.height > 1 else {
            return nil
        }
        
        return image.cropping(to: clampedRect)
    }
    
    /// 将 CGImage 直接写入系统剪贴板（零磁盘写入）
    static func copyToPasteboard(image: CGImage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        
        let rep = NSBitmapImageRep(cgImage: image)
        guard let tiffData = rep.tiffRepresentation else { return }
        pasteboard.setData(tiffData, forType: .tiff)
    }
    
    /// 生成带时间戳的默认截图文件名（无非法路径字符）
    static func defaultScreenshotFileName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "简映截图_\(formatter.string(from: date)).png"
    }
    
    /// 将 CGImage 无损保存为本地 PNG（若目标扩展名为 jpg/jpeg 则编码为高质量 JPEG），采用内存编码+原子写入避免文件句柄阻塞
    static func saveImage(_ image: CGImage, to url: URL) throws {
        let ext = url.pathExtension.lowercased()
        let isJPEG = (ext == "jpg" || ext == "jpeg")
        let uti = (isJPEG ? UTType.jpeg : UTType.png).identifier as CFString
        
        guard let mutableData = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(mutableData, uti, 1, nil) else {
            throw NSError(
                domain: "com.snaplite.app.capture",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "无法初始化图像编码器"]
            )
        }
        
        if isJPEG {
            let options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: 0.92
            ]
            CGImageDestinationAddImage(destination, image, options as CFDictionary)
        } else {
            CGImageDestinationAddImage(destination, image, nil)
        }
        
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(
                domain: "com.snaplite.app.capture",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "图像编码失败"]
            )
        }
        
        let imageData = mutableData as Data
        try imageData.write(to: url, options: .atomic)
    }
}
