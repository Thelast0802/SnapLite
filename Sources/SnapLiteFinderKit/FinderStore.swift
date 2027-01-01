import Foundation

public struct FinderRequest: Codable, Sendable {
    public let command: FinderCommand
    public let selection: FinderSelection
    public let created: Date

    public init(command: FinderCommand, selection: FinderSelection, created: Date = Date()) {
        self.command = command
        self.selection = selection
        self.created = created
    }
}

public enum FinderStoreError: LocalizedError {
    case expiredRequest
    case invalidPayload

    public var errorDescription: String? {
        switch self {
        case .expiredRequest:
            return "本次右键操作已过期，请重新右键触发。"
        case .invalidPayload:
            return "无法解析访达右键操作请求，请重试。"
        }
    }
}

/// 跨沙盒通信与偏好存储层：
/// - Extension -> Host 命令：直接通过 `snaplite-finder://exec?d=<Base64URL>` 零盘直传（不污染系统剪贴板、无 TCC 写入拦截）。
/// - Host <-> Extension 偏好与挂载卷同步：各自持久化到本进程 `UserDefaults.standard` + 通过 `DistributedNotificationCenter`
///   （使用 sandbox 放行的 `object` 字符串）实时推送，完全不触碰跨容器 `cfprefsd` App Group（彻底消除 macOS 27.x Ad-hoc 下的 FAULT 与状态转储卡顿）。
public final class FinderStore: @unchecked Sendable {
    public static let urlScheme = "snaplite-finder"
    public static let groupSuffix = ".com.snaplite.finder"
    public static let fallbackGroupID = "group.com.snaplite.finder"

    public static let prefsUpdatedNotification = Notification.Name("com.snaplite.finder.prefsUpdated.v1")
    public static let requestSyncNotification = Notification.Name("com.snaplite.finder.requestSync.v1")
    public static let volumesChangedNotification = Notification.Name("com.snaplite.finder.volumesChanged.v1")

    private static let localPrefsKey = "SnapLiteFinder_Preferences_v1"

    private static let sharedInstance = FinderStore(localDefaults: .standard)

    private let localDefaults: UserDefaults
    private let leaseLock = NSLock()
    private var lastLeaseSignature: String?
    private var lastLeaseTimestamp: TimeInterval = 0

    public init(localDefaults: UserDefaults = .standard) {
        self.localDefaults = localDefaults
    }

    public static func shared() -> FinderStore {
        sharedInstance
    }

    // MARK: - 偏好读写与跨沙盒广播

    public func preferences() -> FinderPreferences {
        if let data = localDefaults.data(forKey: Self.localPrefsKey),
           let decoded = try? JSONDecoder().decode(FinderPreferences.self, from: data) {
            return decoded
        }
        return FinderPreferences.makeDefault()
    }

    /// 保存到当前进程本地 UserDefaults，并按需向扩展广播最新配置
    public func save(_ prefs: FinderPreferences, broadcast: Bool = false) throws {
        let data = try JSONEncoder().encode(prefs)
        localDefaults.set(data, forKey: Self.localPrefsKey)

        if broadcast {
            let encoded = Self.base64URLEncode(data)
            DistributedNotificationCenter.default().postNotificationName(
                Self.prefsUpdatedNotification,
                object: encoded,
                userInfo: nil,
                deliverImmediately: true
            )
        }
    }

    /// 供沙盒扩展在收到 Host 广播时解析并写入自身沙盒 UserDefaults
    public func applyBroadcastedPreferences(encodedObject: String) -> FinderPreferences? {
        guard let data = Self.base64URLDecode(encodedObject),
              let decoded = try? JSONDecoder().decode(FinderPreferences.self, from: data) else {
            return nil
        }
        localDefaults.set(data, forKey: Self.localPrefsKey)
        return decoded
    }

    // MARK: - 外置卷列表广播编解码（Host 非沙盒 -> Extension 沙盒）

    public static func encodeVolumePaths(_ paths: [String]) -> String? {
        guard let data = try? JSONEncoder().encode(paths) else { return nil }
        return base64URLEncode(data)
    }

    public static func decodeVolumePaths(from encodedObject: String) -> [URL] {
        guard let data = base64URLDecode(encodedObject),
              let paths = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return paths.compactMap { path in
            guard !path.isEmpty else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    // MARK: - Extension -> Host 请求 URL 编解码

    public func enqueue(_ request: FinderRequest) throws -> URL {
        let data = try JSONEncoder().encode(request)
        let b64 = Self.base64URLEncode(data)
        guard let url = URL(string: "\(Self.urlScheme)://exec?d=\(b64)") else {
            throw FinderStoreError.invalidPayload
        }
        return url
    }

    public static func isSettingsURL(_ url: URL) -> Bool {
        url.scheme == urlScheme && url.host == "settings"
    }

    public static func isFinderURL(_ url: URL) -> Bool {
        url.scheme == urlScheme
    }

    public func decode(from url: URL) throws -> FinderRequest {
        guard url.scheme == Self.urlScheme,
              url.host == "exec",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = comps.queryItems?.first(where: { $0.name == "d" })?.value,
              let data = Self.base64URLDecode(raw) else {
            throw FinderStoreError.invalidPayload
        }
        let request = try JSONDecoder().decode(FinderRequest.self, from: data)
        guard abs(request.created.timeIntervalSinceNow) <= 120,
              !request.selection.urls.isEmpty,
              request.selection.urls.allSatisfy(\.isFileURL) else {
            throw FinderStoreError.expiredRequest
        }
        return request
    }

    // MARK: - 零 I/O 内存去重（彻底规避 cfprefsd 跨容器写入 FAULT 与状态转储延迟）

    public func claimMenuPresentation(
        signature: String,
        now: TimeInterval = CFAbsoluteTimeGetCurrent(),
        window: TimeInterval = 0.08
    ) -> Bool {
        leaseLock.lock()
        defer { leaseLock.unlock() }
        if lastLeaseSignature == signature,
           now >= lastLeaseTimestamp,
           (now - lastLeaseTimestamp) < window {
            return false
        }
        lastLeaseSignature = signature
        lastLeaseTimestamp = now
        return true
    }

    // MARK: - Base64URL

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func base64URLDecode(_ string: String) -> Data? {
        var s = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem > 0 {
            s.append(String(repeating: "=", count: 4 - rem))
        }
        return Data(base64Encoded: s)
    }
}
