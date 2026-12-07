import Cocoa
import ApplicationServices

final class AccessibilityManager {
    static let shared = AccessibilityManager()
    
    private init() {}
    
    /// 真实检查当前进程是否已被授予实际生效的 macOS 辅助功能 (Accessibility) 权限
    static func isAccessibilityTrusted() -> Bool {
        guard AXIsProcessTrusted() else {
            return false
        }
        // 验证 AX API 是否真正可用（防止旧版签名残留导致 AXIsProcessTrusted 缓存失真）
        let systemWide = AXUIElementCreateSystemWide()
        var focusedApp: AnyObject?
        let err = AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &focusedApp)
        if err == .apiDisabled {
            return false
        }
        return true
    }
    
    /// 请求辅助功能授权：触发 macOS 原生系统授权弹窗，并打开系统设置页面
    static func requestAccessibilityAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        
        openAccessibilitySettings()
    }
    
    /// 先自动清理旧版残留的辅助功能 TCC 记录，再重新拉起系统授权
    static func resetAndRequestAccessibilityAccess() {
        let bundleId = Bundle.main.bundleIdentifier ?? "com.snaplite.app"
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        task.arguments = ["reset", "Accessibility", bundleId]
        try? task.run()
        task.waitUntilExit()
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            requestAccessibilityAccess()
        }
    }
    
    /// 打开系统设置 -> 隐私与安全性 -> 辅助功能
    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
    
    /// 静默检查并尝试触发系统授权提示弹窗
    @discardableResult
    static func promptIfUntrusted() -> Bool {
        if isAccessibilityTrusted() { return true }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }
}
