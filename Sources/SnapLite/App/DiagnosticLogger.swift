import Cocoa
import Foundation

/// 极轻量本地错误诊断日志器（默认严格关闭，零磁盘与内存开销）
/// 开启后将快捷键、截屏生命周期与未捕获异常堆栈写入 ~/Library/Logs/SnapLite/diagnostic.log（512 KB 自动轮转），
/// 绝不记录用户剪贴板内容、OCR 文本、翻译内容或任何 API 密钥。
final class DiagnosticLogger: ObservableObject, @unchecked Sendable {
    static let shared = DiagnosticLogger()
    
    private static let enabledKey = "SnapLite_DiagnosticLoggingEnabled_v1"
    private static let maxLogFileBytes: UInt64 = 512 * 1024 // 512 KB 上限，超限自动轮转
    
    private let stateLock = NSLock()
    private var _isEnabledStorage: Bool
    private let writeQueue = DispatchQueue(label: "com.snaplite.diagnostic.logger", qos: .utility)
    
    private static var previousExceptionHandler: (@convention(c) (NSException) -> Void)?
    private static var exceptionHandlerInstalled = false
    
    @Published var isEnabled: Bool {
        didSet {
            stateLock.lock()
            _isEnabledStorage = isEnabled
            stateLock.unlock()
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled {
                log("诊断日志已开启 | macOS \(ProcessInfo.processInfo.operatingSystemVersionString) | App \(Self.appVersionSummary)", category: "Logger")
            }
            refreshLogSize()
        }
    }
    
    @Published var logSizeDescription: String = "0 KB"
    @Published var hasExistingLogFile: Bool = false
    
    private init() {
        // 默认严格关闭（仅用户手动在设置中开启后才写入）
        let saved = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? false
        self._isEnabledStorage = saved
        self.isEnabled = saved
        refreshLogSize()
    }
    
    /// 线程安全只读开关检查（未开启时仅一次轻量加锁，零额外分配）
    var isEnabledThreadSafe: Bool {
        stateLock.lock()
        let v = _isEnabledStorage
        stateLock.unlock()
        return v
    }
    
    var logDirectoryURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Logs/SnapLite", isDirectory: true)
    }
    
    var logFileURL: URL {
        logDirectoryURL.appendingPathComponent("diagnostic.log")
    }
    
    var previousLogFileURL: URL {
        logDirectoryURL.appendingPathComponent("diagnostic.prev.log")
    }
    
    private static var appVersionSummary: String {
        let shortVer = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let buildVer = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(shortVer) (\(buildVer))"
    }
    
    /// 注册未捕获 Objective-C 异常兜底记录器（仅在用户开启日志时落盘）
    func installUncaughtExceptionHandler() {
        stateLock.lock()
        let alreadyInstalled = Self.exceptionHandlerInstalled
        if !alreadyInstalled {
            Self.exceptionHandlerInstalled = true
            Self.previousExceptionHandler = NSGetUncaughtExceptionHandler()
            NSSetUncaughtExceptionHandler { exception in
                DiagnosticLogger.shared.recordUncaughtExceptionSynchronously(exception)
                DiagnosticLogger.previousExceptionHandler?(exception)
            }
        }
        stateLock.unlock()
    }
    
    func log(_ message: String, level: String = "INFO", category: String = "App") {
        guard isEnabledThreadSafe else { return }
        let line = Self.formatLine(level: level, category: category, message: message)
        writeQueue.async { [weak self] in
            self?.appendLineLocked(line)
        }
    }
    
    func logError(_ message: String, category: String = "Error") {
        log(message, level: "ERROR", category: category)
    }
    
    private func recordUncaughtExceptionSynchronously(_ exception: NSException) {
        guard isEnabledThreadSafe else { return }
        let stack = exception.callStackSymbols.joined(separator: "\n  ")
        let msg = "UNCAUGHT NSException: \(exception.name.rawValue) | reason: \(exception.reason ?? "nil")\n  \(stack)"
        let line = Self.formatLine(level: "CRASH", category: "Exception", message: msg)
        writeQueue.sync {
            self.appendLineLocked(line)
        }
    }
    
    private static func formatLine(level: String, category: String, message: String) -> String {
        var tv = timeval()
        gettimeofday(&tv, nil)
        var tmVal = tm()
        var sec = tv.tv_sec
        localtime_r(&sec, &tmVal)
        let ms = Int(tv.tv_usec / 1000)
        let ts = String(
            format: "%04d-%02d-%02d %02d:%02d:%02d.%03d",
            tmVal.tm_year + 1900,
            tmVal.tm_mon + 1,
            tmVal.tm_mday,
            tmVal.tm_hour,
            tmVal.tm_min,
            tmVal.tm_sec,
            ms
        )
        return "[\(ts)] [\(level)] [\(category)] \(message)\n"
    }
    
    private func appendLineLocked(_ line: String) {
        let fm = FileManager.default
        let dir = logDirectoryURL
        let file = logFileURL
        
        let dirAttrs: [FileAttributeKey: Any] = [.posixPermissions: NSNumber(value: Int16(0o700))]
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: dirAttrs)
        } else {
            try? fm.setAttributes(dirAttrs, ofItemAtPath: dir.path)
        }
        
        // 超过 512 KB 时自动轮转覆盖旧备份，确保总磁盘占用始终 <= 1 MB
        if let attrs = try? fm.attributesOfItem(atPath: file.path),
           let size = attrs[.size] as? UInt64,
           size >= Self.maxLogFileBytes {
            try? fm.removeItem(at: previousLogFileURL)
            try? fm.moveItem(at: file, to: previousLogFileURL)
            try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: previousLogFileURL.path)
        }
        
        guard let data = line.data(using: .utf8) else { return }
        if fm.fileExists(atPath: file.path) {
            if let handle = try? FileHandle(forWritingTo: file) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        } else {
            try? data.write(to: file, options: .atomic)
            try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: file.path)
        }
        
        DispatchQueue.main.async { [weak self] in
            self?.refreshLogSize()
        }
    }
    
    func refreshLogSize() {
        let fm = FileManager.default
        var total: UInt64 = 0
        for url in [logFileURL, previousLogFileURL] {
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let sz = attrs[.size] as? UInt64 {
                total += sz
            }
        }
        let exists = total > 0
        let formatted: String
        if total == 0 {
            formatted = "0 KB"
        } else if total < 1024 {
            formatted = "\(total) B"
        } else {
            formatted = String(format: "%.1f KB", Double(total) / 1024.0)
        }
        
        let update = {
            self.hasExistingLogFile = exists
            self.logSizeDescription = formatted
        }
        if Thread.isMainThread {
            update()
        } else {
            DispatchQueue.main.async(execute: update)
        }
    }
    
    func openLogDirectory() {
        let fm = FileManager.default
        let dir = logDirectoryURL
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        NSWorkspace.shared.open(dir)
    }
    
    func openSystemCrashReportsDirectory() {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
        NSWorkspace.shared.open(dir)
    }
    
    func clearLogs() {
        writeQueue.async { [weak self] in
            guard let self = self else { return }
            let fm = FileManager.default
            try? fm.removeItem(at: self.logFileURL)
            try? fm.removeItem(at: self.previousLogFileURL)
            DispatchQueue.main.async {
                self.refreshLogSize()
            }
        }
    }
}
