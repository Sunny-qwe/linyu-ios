import Foundation

/// 对照 Android data/MacFormat：派生地址仅是查询候选，不代表已确认同一台表。
enum DeviceAddress {
    static func normalize(_ value: String) -> String? {
        let hex = value.filter { $0.isLetter || $0.isNumber }.uppercased()
        guard hex.count == 12, hex.allSatisfy({ "0123456789ABCDEF".contains($0) }) else { return nil }
        return hex
    }
    static func lookupVariants(_ value: String) -> [String] {
        guard let hex = normalize(value), let first = UInt8(hex.prefix(2), radix: 16), first & 0xC0 != 0 else { return [value] }
        let derived = String(format: "%02x", first & 0x3F) + hex.dropFirst(2).lowercased()
        return derived == value ? [value] : [value, derived]
    }
    static func advertisedSN(_ data: Data?) -> String? {
        guard let data, data.count == 8 else { return nil }
        let bytes = Array(data)
        guard bytes[0] == 0, bytes[1] == 0 else { return nil }
        return bytes.dropFirst(2).map { String(format: "%02X", $0) }.joined()
    }

    /// 兼容水表被他人占用时厂商前缀字节非 `00 00` 的广播包：
    /// 仅在广播名含 `KLCXKJ-Water` **且** 服务 UUID 含 `FEE7`、厂商数据仍为 8 字节时取后 6 字节作候选 SN，
    /// 后续仍需服务端台账确认，避免误收无关外设。
    static func fallbackWaterMeterSN(
        manufacturerData: Data?,
        hasWaterMeterName: Bool,
        hasKlcxkjService: Bool
    ) -> String? {
        if let strict = advertisedSN(manufacturerData) { return strict }
        guard hasWaterMeterName && hasKlcxkjService,
              let data = manufacturerData, data.count == 8 else { return nil }
        let bytes = Array(data)
        let macBytes = bytes.dropFirst(2)
        guard macBytes.contains(where: { $0 != 0 }) else { return nil }
        return macBytes.map { String(format: "%02X", $0) }.joined()
    }

    /// 将 12 位十六进制 SN 格式化为冒号分隔 MAC，格式不符则原样返回。
    static func formatMac(_ sn: String) -> String {
        guard let hex = normalize(sn) else { return sn }
        return stride(from: 0, to: 12, by: 2).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            let end = hex.index(start, offsetBy: 2)
            return String(hex[start..<end])
        }.joined(separator: ":")
    }

    /// 当设备占用态下广播包格式变化（长度/前缀/字节序变化）时，从原始广播数据中精确匹配已知水表 6 字节 MAC（正序或反序）。
    /// 仅当唯一命中一台已知设备时返回，避免误认。
    static func matchKnownSN(in data: Data?, knownHexSNs: Set<String>) -> String? {
        guard let data, data.count >= 6, !knownHexSNs.isEmpty else { return nil }
        var matched: String?
        for sn in knownHexSNs {
            guard let hex = normalize(sn) else { continue }
            var forward: [UInt8] = []
            forward.reserveCapacity(6)
            var idx = hex.startIndex
            for _ in 0..<6 {
                let next = hex.index(idx, offsetBy: 2)
                guard let byte = UInt8(hex[idx..<next], radix: 16) else { forward.removeAll(); break }
                forward.append(byte)
                idx = next
            }
            guard forward.count == 6, forward.contains(where: { $0 != 0 }) else { continue }
            let fwdData = Data(forward)
            let revData = Data(forward.reversed())
            if data.range(of: fwdData) != nil || data.range(of: revData) != nil {
                if let prev = matched, prev != hex { return nil }
                matched = hex
            }
        }
        return matched
    }
}

enum DeviceLookup {
    static func load(_ address: String) async throws -> DeviceInfo? {
        guard !address.isEmpty else { return nil }
        let generation = Session.shared.requestGeneration
        for candidate in DeviceAddress.lookupVariants(address) {
            try Task.checkCancellation()
            let raw = try await ApiClient.get("/device/info/mac", query: ["macAddress": candidate], tag: "deviceInfo")
            let response = try ApiClient.decode(DeviceInfo.self, from: raw, path: "deviceInfo")
            guard response.success else { return nil }
            if let info = response.data {
                await ProjectAuthRepository.remember(info, generation: generation)
                return info
            }
        }
        return nil
    }
}

struct ConfirmedDeviceMap {
    private var devices: [String: UUID] = [:]
    private var ambiguous: Set<String> = []
    private func key(_ value: String) -> String { DeviceAddress.normalize(value) ?? value }
    func isAmbiguous(_ value: String) -> Bool { ambiguous.contains(key(value)) }
    func peripheralID(for value: String) -> UUID? { devices[key(value)] }
    mutating func register(_ values: [String], id: UUID) {
        for value in values where !value.isEmpty {
            let k = key(value)
            if let previous = devices[k], previous != id {
                ambiguous.insert(k)
                devices.removeValue(forKey: k)
            } else if !ambiguous.contains(k) { devices[k] = id }
        }
    }
}
