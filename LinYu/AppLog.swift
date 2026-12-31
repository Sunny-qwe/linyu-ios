import Foundation
import Combine
import UIKit

/// 一条日志
struct LogLine: Identifiable, Hashable {
    enum Level: String {
        case info = "I"
        case warn = "W"
        case error = "E"
    }

    let id = UUID()
    let time: Date
    let level: Level
    let message: String
    /// 附加内容（如请求体/响应体、帧 hex）。单独一栏，方便折叠
    let detail: String?

    private static let timeFormatterLock = NSLock()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    var timeText: String {
        Self.timeFormatterLock.lock()
        defer { Self.timeFormatterLock.unlock() }
        return Self.timeFormatter.string(from: time)
    }
}

/// 应用内日志。
///
/// ## 为什么要内置日志
///
/// 这个 App 的核心链路是「云端下费率 → 蓝牙写设备 → 采集 → 上传结算」，
/// 任何一环出错都只在现场发生，用户描述「开不了阀」和「扣错钱」看起来一样。
/// 所以每次操作的关键数据都必须落到本地文件，用户能一键导出给我看。
///
/// ## 脱敏
///
/// 手机号、loginCode、签名、明文密码一律打码。这类日志用户要发给别人，
/// 不能带凭证。
final class AppLog: ObservableObject {

    static let shared = AppLog()

    /// 内存里保留的条数上限（界面只看最近这些）
    private let maxMemoryLines = 800
    private let maxFileSize = 2 * 1024 * 1024   // 2MB

    @Published private(set) var lines: [LogLine] = []

    private let fileURL: URL
    private let queue = DispatchQueue(label: "linyu.applog", qos: .utility)
    private let df: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        return f
    }()

    private init() {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fileURL = dir.appendingPathComponent("linyu-runtime.log")
    }

    // MARK: - 写入

    func i(_ message: String, _ detail: String? = nil) { append(.info, message, detail) }
    func w(_ message: String, _ detail: String? = nil) { append(.warn, message, detail) }
    func e(_ message: String, _ detail: String? = nil) { append(.error, message, detail) }

    private func append(_ level: LogLine.Level, _ message: String, _ detail: String?) {
        guard InstalledPlugins.isInstalled(InstalledPlugins.runtimeLogID) else { return }
        let line = LogLine(
            time: Date(),
            level: level,
            message: Self.mask(message),
            detail: detail.map(Self.mask)
        )

        // 界面更新必须在主线程
        if Thread.isMainThread {
            push(line)
        } else {
            DispatchQueue.main.async { [weak self] in self?.push(line) }
        }

        // 文件写入放后台，避免阻塞蓝牙回调
        queue.async { [weak self] in
            guard let self else { return }
            var text = "[\(self.df.string(from: line.time))] [\(line.level.rawValue)] \(line.message)\n"
            if let d = line.detail, !d.isEmpty {
                text += "  \(d.replacingOccurrences(of: "\n", with: "\n  "))\n"
            }
            self.appendFile(text)
        }
    }

    private func push(_ line: LogLine) {
        lines.append(line)
        if lines.count > maxMemoryLines {
            lines.removeFirst(lines.count - maxMemoryLines)
        }
    }

    private func appendFile(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try? data.write(to: fileURL)
            return
        }
        guard let handle = try? FileHandle(forUpdating: fileURL) else { return }
        defer { try? handle.close() }
        // 超过上限时保留后半部分并按换行边界对齐，避免整文件清空丢失排障现场
        if let size = try? handle.seekToEnd(), size > UInt64(maxFileSize) {
            let keepBytes = max(1024, maxFileSize / 2)
            let startOffset = size > UInt64(keepBytes) ? size - UInt64(keepBytes) : 0
            try? handle.seek(toOffset: startOffset)
            let tail = (try? handle.readToEnd()) ?? Data()
            let trimmed = startOffset > 0 ? LogRedactor.alignTailAfterNewline(tail) : tail
            try? handle.truncate(atOffset: 0)
            try? handle.seek(toOffset: 0)
            try? handle.write(contentsOf: trimmed)
        }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    // MARK: - 导出

    static let exportLimit = 500

    struct ExportResult {
        let url: URL
        let lines: [String]
    }

    private func memoryFallbackText() -> String {
        lines.map { line in
            var text = "[\(line.timeText)] [\(line.level.rawValue)] \(line.message)"
            if let detail = line.detail, !detail.isEmpty {
                text += "\n  " + detail.replacingOccurrences(of: "\n", with: "\n  ")
            }
            return text
        }.joined(separator: "\n")
    }

    /// 异步读取「运行日志弹窗」与「导出分享」共用的最近 [limit] 条日志（不阻塞主线程）。
    func loadRecentLines(limit: Int = AppLog.exportLimit) async -> [String] {
        guard limit > 0 else { return [] }
        let fallback = await MainActor.run { self.memoryFallbackText() }
        let url = fileURL
        return await withCheckedContinuation { cont in
            queue.async {
                var recent = LogRedactor.readTailLines(from: url, limit: limit)
                if recent.isEmpty {
                    recent = LogRedactor.exportLines(fallback, limit: limit)
                }
                cont.resume(returning: recent)
            }
        }
    }

    /// 异步生成导出文件并返回实际写入的日志行，确保弹窗展示与导出内容逐行一致。
    func prepareExport(note: String? = nil) async -> ExportResult? {
        let recent = await loadRecentLines(limit: Self.exportLimit)
        guard !recent.isEmpty else {
            await MainActor.run { self.w("没有可导出的日志") }
            return nil
        }
        let headerText = await MainActor.run { self.header(note: note.map(Self.mask)) }
        let text = headerText + "\n" + recent.joined(separator: "\n") + "\n"

        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let name = "linyu-log-\(f.string(from: Date())).txt"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)

        return await withCheckedContinuation { cont in
            queue.async {
                do {
                    try text.write(to: url, atomically: true, encoding: .utf8)
                    cont.resume(returning: ExportResult(url: url, lines: recent))
                } catch {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    /// 对照 Android exportLogs：优先按块读取文件末尾 500 行，取不到再用内存。
    func exportFile(note: String? = nil) -> URL? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let name = "linyu-log-\(f.string(from: Date())).txt"

        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent(name)

        // 等待已排队的文件写入完成，确保刚发生的错误也包含在导出里。
        var recent = queue.sync {
            LogRedactor.readTailLines(from: fileURL, limit: Self.exportLimit)
        }
        if recent.isEmpty {
            recent = LogRedactor.exportLines(memoryFallbackText(), limit: Self.exportLimit)
        }
        guard !recent.isEmpty else { w("没有可导出的日志"); return nil }
        let text = header(note: note.map(Self.mask)) + "\n" + recent.joined(separator: "\n") + "\n"

        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    private func header(note: String?) -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let dfFull = DateFormatter()
        dfFull.locale = Locale(identifier: "en_US_POSIX")
        dfFull.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var s = """
        # LinYu iOS 运行日志
        导出时间: \(dfFull.string(from: Date()))
        App 版本: \(version) (\(build))
        源码版本: \(Bundle.main.object(forInfoDictionaryKey: "LinYuSourceRevision") as? String ?? "未知")
        设备: \(UIDevice.modelIdentifier) / \(UIDevice.osName) \(UIDevice.osVersion)
        登录: \(Session.shared.isLoggedIn ? "是（projectId=\(Session.shared.projectId)）" : "否")

        """
        if let note, !note.isEmpty { s += "备注: \(note)\n\n" }
        return s
    }

    func clear() {
        lines.removeAll()
        queue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.removeItem(at: self.fileURL)
        }
    }

    func clearAsync() async {
        await MainActor.run { self.lines.removeAll() }
        let url = fileURL
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async {
                try? FileManager.default.removeItem(at: url)
                cont.resume()
            }
        }
    }

    // MARK: - 脱敏

    /// 手机号、loginCode、签名、密码一律打码
    static func mask(_ s: String) -> String {
        LogRedactor.mask(s)
    }
}
