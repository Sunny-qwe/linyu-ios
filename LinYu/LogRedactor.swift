import Foundation

enum LogRedactor {
    private static let sensitiveKeys = [
        "loginCode", "password", "oldPassword", "useCode", "code", "smsCode",
        "signature", "token", "sign", "secret", "randomNumber", "random", "telephone", "telPhone",
        "newTelephone", "userId", "accountId", "name", "realName", "studentName",
        "idCardNumber", "studentNumber", "cardNumber", "coordinates", "Authorization",
    ].joined(separator: "|")

    static func mask(_ text: String) -> String {
        var out = text.replacingOccurrences(of: #"(?<!\d)(1[3-9]\d)\d{4}(\d{4})(?!\d)"#,
            with: "$1****$2", options: .regularExpression)
        let json = #"(?i)("(?:\#(sensitiveKeys))"\s*:\s*)(?:"(?:\\.|[^"\\])*(?:"|$)|[^,}\s\]]+)"#
        out = out.replacingOccurrences(of: json, with: "$1\"***\"", options: .regularExpression)
        let form = #"(?i)(?<![\p{L}\p{N}_])((?:\#(sensitiveKeys))=)(?:[^"'&\s,{}\]]+(?:(?:,[ \t]*|[ \t]+)(?![\[\(]?[A-Za-z_][A-Za-z0-9_]*[ \t]*[:=])[^"'&\s,{}\]]+)*)"#
        out = out.replacingOccurrences(of: form, with: "$1***", options: .regularExpression)
        return out
    }

    /// 旧日志的正文可能只剩半个 JSON 或包含无字段名的载荷。导出保留主记录，
    /// 跳过正文续行，并去掉曾直接放在主记录里的原始结算响应。
    static func exportLines(_ history: String, limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        let record = #"^\[(?:\d{2}-\d{2} )?\d{2}:\d{2}:\d{2}\.\d{3}\] \[[IWE]\] "#
        let legacyPayload = #"结算原始响应|收帧非法（CRC/格式）：|0x2[12] [^\r\n]*：(?:[0-9A-Fa-f]{2}(?: |$))"#
        return history.split(whereSeparator: \.isNewline).filter {
            $0.range(of: record, options: .regularExpression) != nil &&
                $0.range(of: legacyPayload, options: .regularExpression) == nil
        }.suffix(limit).map { mask(String($0)) }
    }

    /// 已有文件按尾部字节切片后，跳过开头可能被截断的半行/半个 UTF-8 字符。
    static func alignTailAfterNewline(_ tail: Data) -> Data {
        if let newline = tail.firstIndex(of: 0x0A) {
            let next = tail.index(after: newline)
            if next < tail.endIndex {
                return Data(tail[next...])
            }
        }
        return tail
    }

    /// 从日志文件尾部按块往前读取最多 [limit] 条清洗后的记录，避免整份读取 2MB 文件。
    static func readTailLines(from fileURL: URL, limit: Int) -> [String] {
        guard limit > 0, let handle = try? FileHandle(forReadingFrom: fileURL) else { return [] }
        defer { try? handle.close() }
        guard let fileSize = try? handle.seekToEnd(), fileSize > 0 else { return [] }

        var chunkBytes = UInt64(max(64 * 1024, limit * 512))
        while true {
            let start = fileSize > chunkBytes ? fileSize - chunkBytes : 0
            do {
                try handle.seek(toOffset: start)
            } catch {
                return []
            }
            let raw = (try? handle.readToEnd()) ?? Data()
            let slice: Data
            if start > 0 {
                guard let newline = raw.firstIndex(of: 0x0A) else {
                    if chunkBytes >= fileSize { return [] }
                    chunkBytes = chunkBytes > UInt64.max / 2 ? fileSize : chunkBytes * 2
                    continue
                }
                let next = raw.index(after: newline)
                if next >= raw.endIndex {
                    if chunkBytes >= fileSize { return [] }
                    chunkBytes = chunkBytes > UInt64.max / 2 ? fileSize : chunkBytes * 2
                    continue
                }
                slice = Data(raw[next...])
            } else {
                slice = raw
            }

            let text = String(decoding: slice, as: UTF8.self)
            let cleaned = exportLines(text, limit: limit)
            if cleaned.count >= limit || start == 0 {
                return cleaned
            }
            chunkBytes = chunkBytes > UInt64.max / 2 ? fileSize : chunkBytes * 2
        }
    }

    /// 对照 Android `AppLogger.truncateKeepTail`：超限时保留尾部字节并按换行边界对齐，
    /// 避免截断 UTF-8 多字节字符或把日志整份清空。
    static func trimToTailBytes(_ data: Data, keepBytes: Int) -> Data {
        guard keepBytes > 0, data.count > keepBytes else { return data }
        return alignTailAfterNewline(Data(data.suffix(keepBytes)))
    }
}
