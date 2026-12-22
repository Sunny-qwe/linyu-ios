import Foundation

enum NotificationKind: String {
    case inUse, finished, autoClosed, closeProblem, openFailed, occupied
    var destination: Int { self == .finished || self == .autoClosed ? 1 : 0 }
}

enum NotificationPolicy {
    static func removeLegacyPreferences(defaults: UserDefaults = .standard) {
        for key in ["notifyInUse", "notifyFinished", "notifyAutoClose", "notifyAlert"] {
            defaults.removeObject(forKey: key)
        }
    }

    /// 粗略估算标题显示宽度：ASCII 记 1，中文/符号/省略号记 2。
    static func visualUnits(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
    }

    /// 过长设备名从左侧省略，保留末尾房间号等关键标识。
    static func leftTruncatedDevice(_ name: String, maxUnits: Int) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard visualUnits(trimmed) > maxUnits else { return trimmed }
        let suffixBudget = max(2, maxUnits - 2)
        var used = 0
        var reversedSuffix: [Character] = []
        for ch in trimmed.reversed() {
            let cost = visualUnits(String(ch))
            if used + cost > suffixBudget { break }
            reversedSuffix.append(ch)
            used += cost
        }
        let suffix = String(reversedSuffix.reversed()).trimmingCharacters(in: .whitespaces)
        return suffix.isEmpty ? "…" : "…" + suffix
    }

    /// 拼接通知标题并为设备名预留宽度，避免被系统横幅从右侧硬截断。
    static func titleWithDevice(prefix: String, device: String, maxTitleUnits: Int = 26) -> String {
        let deviceBudget = max(10, maxTitleUnits - visualUnits(prefix))
        return prefix + leftTruncatedDevice(device, maxUnits: deviceBudget)
    }

    /// 仅在实时活动可覆盖当前使用状态时抑制「正在使用」通知；失败、后台无法创建或未开启时自动回退。
    static func shouldSuppressInUseNotification(
        liveActivitySupported: Bool,
        activitiesEnabled: Bool,
        hasActiveActivity: Bool,
        inForeground: Bool,
        lastRequestFailed: Bool
    ) -> Bool {
        guard liveActivitySupported, activitiesEnabled else { return false }
        if hasActiveActivity { return true }
        return inForeground && !lastRequestFailed
    }
}
