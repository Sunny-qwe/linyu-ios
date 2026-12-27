import Foundation

/// 曾扫描到或使用过的附近设备记录，用于设备被他人连接后停止蓝牙广播时仍可在「附近设备」中展示并中断连接。
struct KnownNearbyDevice: Codable, Equatable, Identifiable {
    let snCode: String
    let macAddress: String
    /// 原始设备名（用于寝室筛选 `DeviceInfo.inSameRoom`，不可用格式化后的 displayName 替代）
    let deviceName: String
    let displayName: String
    let emoji: String
    let isBle: Bool
    /// iOS `CBPeripheral.identifier.uuidString`，用于设备暂停广播时通过 `retrievePeripherals` 找回连接句柄
    let peripheralUUID: String?
    let lastRssi: Int?
    let lastSeenAt: TimeInterval

    var id: String { snCode }

    var normalizedKey: String {
        DeviceAddress.normalize(snCode) ?? DeviceAddress.normalize(macAddress) ?? snCode.uppercased()
    }

    var filterName: String {
        deviceName.isEmpty ? displayName : deviceName
    }
}

/// 按账号隔离的附近设备缓存，保留最近见过的本宿舍/高信号设备，换号与退出登录互不串联。
enum NearbyDeviceCache {
    static let maxEntries = 16
    static let retentionSeconds: TimeInterval = 14 * 24 * 3600
    static let strongSignalRetentionSeconds: TimeInterval = 7 * 24 * 3600
    /// 房间内/浴室设备信号阈值（实测隔一堵卫生间门约 -88 dBm）；-95/-97 dBm 这类隔壁宿舍设备若不再广播，不长期占位。
    static let strongSignalThreshold = -90

    static func read(owner: String, defaults: UserDefaults = .standard) -> [KnownNearbyDevice] {
        guard !owner.isEmpty, let data = defaults.data(forKey: key(owner)),
              let items = try? JSONDecoder().decode([KnownNearbyDevice].self, from: data) else {
            return []
        }
        return items
    }

    static func save(_ items: [KnownNearbyDevice], owner: String, defaults: UserDefaults = .standard) {
        guard !owner.isEmpty, let data = try? JSONEncoder().encode(items) else { return }
        defaults.set(data, forKey: key(owner))
    }

    @discardableResult
    static func record(
        _ incoming: KnownNearbyDevice,
        owner: String,
        now: TimeInterval = Date().timeIntervalSince1970,
        defaults: UserDefaults = .standard
    ) -> [KnownNearbyDevice] {
        guard !owner.isEmpty, !incoming.snCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return read(owner: owner, defaults: defaults)
        }
        var items = read(owner: owner, defaults: defaults)
            .filter { now - $0.lastSeenAt <= retentionSeconds }

        let targetKey = incoming.normalizedKey
        let existing = items.first { $0.normalizedKey == targetKey || $0.snCode == incoming.snCode }
        let merged = KnownNearbyDevice(
            snCode: incoming.snCode,
            macAddress: incoming.macAddress.isEmpty ? (existing?.macAddress ?? incoming.snCode) : incoming.macAddress,
            deviceName: incoming.deviceName.isEmpty ? (existing?.deviceName ?? "") : incoming.deviceName,
            displayName: incoming.displayName.isEmpty ? (existing?.displayName ?? incoming.snCode) : incoming.displayName,
            emoji: incoming.emoji.isEmpty ? (existing?.emoji ?? "🚿") : incoming.emoji,
            isBle: incoming.isBle || (existing?.isBle ?? false),
            peripheralUUID: incoming.peripheralUUID ?? existing?.peripheralUUID,
            lastRssi: incoming.lastRssi ?? existing?.lastRssi,
            lastSeenAt: max(incoming.lastSeenAt, existing?.lastSeenAt ?? 0)
        )
        items.removeAll { $0.normalizedKey == targetKey || $0.snCode == incoming.snCode }
        items.insert(merged, at: 0)
        items.sort { $0.lastSeenAt > $1.lastSeenAt }
        if items.count > maxEntries {
            items = Array(items.prefix(maxEntries))
        }
        save(items, owner: owner, defaults: defaults)
        return items
    }

    /// 从近期账单中提取用户实际使用过的设备（如上次使用被饮水机覆盖、或刚安装尚未扫到空闲态时，仍可召回本宿舍淋浴设备）。
    static func fromBills(_ bills: [BillDTO], maxNonDrinking: Int = 5, maxDrinking: Int = 2) -> [KnownNearbyDevice] {
        var result: [KnownNearbyDevice] = []
        var seen = Set<String>()
        var nonDrinkingCount = 0
        var drinkingCount = 0
        for bill in bills {
            guard let rawSN = bill.deviceSnCode?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawSN.isEmpty else { continue }
            let key = DeviceAddress.normalize(rawSN) ?? rawSN.uppercased()
            guard !seen.contains(key) else { continue }
            let isDrinking = bill.isDrinkingWaterBill
            if isDrinking {
                guard drinkingCount < maxDrinking else { continue }
                drinkingCount += 1
            } else {
                guard nonDrinkingCount < maxNonDrinking else { continue }
                nonDrinkingCount += 1
            }
            seen.insert(key)
            let display = bill.displayNamePart.trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(KnownNearbyDevice(
                snCode: rawSN,
                macAddress: DeviceAddress.formatMac(rawSN),
                deviceName: bill.rawNamePart,
                displayName: display.isEmpty ? rawSN : display,
                emoji: bill.deviceEmoji,
                isBle: false,
                peripheralUUID: nil,
                lastRssi: nil,
                lastSeenAt: 0
            ))
            if nonDrinkingCount >= maxNonDrinking && drinkingCount >= maxDrinking { break }
        }
        return result
    }

    /// 选出当前未收到实时蓝牙广播、但仍应在「附近设备」中展示的已知设备。
    ///
    /// 召回条件（满足其一且不在实时扫描列表 `liveKeys` 中）：
    /// 1. 上次使用设备
    /// 2. 近期账单中实际使用过的设备（防止接一次饮水机把上次使用覆盖掉后宿舍热水器消失）
    /// 3. 常用设备
    /// 4. 云端已确认被他人占用（`occupiedKeys`）
    /// 5. 本次 App 会话中刚扫到过（`sessionSeenKeys`）
    /// 6. 近 7 天内以较强信号（≥ -85 dBm）扫到过的同房间设备
    static func fallbackDevices(
        cached: [KnownNearbyDevice],
        liveKeys: Set<String>,
        lastDevice: KnownNearbyDevice?,
        favorites: [HomeFavoriteDevice],
        billDevices: [KnownNearbyDevice] = [],
        occupiedKeys: Set<String>,
        sessionSeenKeys: Set<String>,
        inSameRoom: (String) -> Bool,
        editing: Bool,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [KnownNearbyDevice] {
        var candidates: [String: KnownNearbyDevice] = [:]
        var priorityKeys = Set<String>()

        func merge(_ item: KnownNearbyDevice, highPriority: Bool) {
            let k = item.normalizedKey
            guard !k.isEmpty, !liveKeys.contains(k), !liveKeys.contains(item.snCode) else { return }
            if highPriority { priorityKeys.insert(k) }
            if let existing = candidates[k] {
                candidates[k] = KnownNearbyDevice(
                    snCode: existing.snCode.isEmpty ? item.snCode : existing.snCode,
                    macAddress: existing.macAddress.isEmpty ? item.macAddress : existing.macAddress,
                    deviceName: existing.deviceName.isEmpty ? item.deviceName : existing.deviceName,
                    displayName: existing.displayName.isEmpty ? item.displayName : existing.displayName,
                    emoji: existing.emoji.isEmpty ? item.emoji : existing.emoji,
                    isBle: existing.isBle || item.isBle,
                    peripheralUUID: existing.peripheralUUID ?? item.peripheralUUID,
                    lastRssi: existing.lastRssi ?? item.lastRssi,
                    lastSeenAt: max(existing.lastSeenAt, item.lastSeenAt)
                )
            } else {
                candidates[k] = item
            }
        }

        if let last = lastDevice, !last.snCode.isEmpty {
            merge(last, highPriority: true)
        }
        for billDevice in billDevices where !billDevice.snCode.isEmpty {
            merge(billDevice, highPriority: true)
        }
        for fav in favorites {
            let item = KnownNearbyDevice(
                snCode: fav.snCode,
                macAddress: fav.macAddress,
                deviceName: "",
                displayName: fav.name,
                emoji: fav.emoji,
                isBle: false,
                peripheralUUID: nil,
                lastRssi: nil,
                lastSeenAt: 0
            )
            merge(item, highPriority: true)
        }
        for item in cached {
            let k = item.normalizedKey
            let isPriority = priorityKeys.contains(k)
            let isOccupied = occupiedKeys.contains(k) || occupiedKeys.contains(item.snCode)
            let isSessionSeen = sessionSeenKeys.contains(k) || sessionSeenKeys.contains(item.snCode)
            let isRecentStrong = (item.lastRssi ?? -999) >= strongSignalThreshold
                && (now - item.lastSeenAt) <= strongSignalRetentionSeconds
            guard isPriority || isOccupied || isSessionSeen || isRecentStrong else { continue }
            merge(item, highPriority: isPriority)
        }

        let lastKey = lastDevice?.normalizedKey
        func isDrinking(_ item: KnownNearbyDevice) -> Bool {
            if ["🚰", "♨️", "❄️"].contains(item.emoji) { return true }
            let text = item.filterName
            return ["饮水", "直饮", "开水", "冷水", "纯净水"].contains { text.contains($0) }
        }
        return candidates.values
            .filter { item in
                editing || inSameRoom(item.filterName)
            }
            .sorted { a, b in
                let aOcc = occupiedKeys.contains(a.normalizedKey) || occupiedKeys.contains(a.snCode)
                let bOcc = occupiedKeys.contains(b.normalizedKey) || occupiedKeys.contains(b.snCode)
                if aOcc != bOcc { return aOcc }
                let aDrink = isDrinking(a)
                let bDrink = isDrinking(b)
                if aDrink != bDrink { return !aDrink }
                let aLast = (lastKey != nil && a.normalizedKey == lastKey)
                let bLast = (lastKey != nil && b.normalizedKey == lastKey)
                if aLast != bLast { return aLast }
                let aRssi = a.lastRssi ?? -999
                let bRssi = b.lastRssi ?? -999
                if aRssi != bRssi { return aRssi > bRssi }
                if a.lastSeenAt != b.lastSeenAt { return a.lastSeenAt > b.lastSeenAt }
                return a.snCode < b.snCode
            }
    }

    private static func key(_ owner: String) -> String { "nearbyDeviceCache.\(owner)" }
}

/// 持久化本机 `snCode / MAC <-> CBPeripheral.identifier (UUID)` 映射。
///
/// iOS 上 `CBPeripheral.identifier` 是系统为每台物理蓝牙外设生成的本机 UUID。
/// 当设备正被他人连接而暂时停止蓝牙广播时，可凭保存的 UUID 通过
/// `CBCentralManager.retrievePeripherals(withIdentifiers:)` 找回外设句柄；
/// 同时在连接后仍由 `0x23` 状态帧自报 MAC 二次核验，绝不连错设备。
enum BlePeripheralIdentityStore {
    private static let snToUuidKey = "bleIdentity.snToUuid.v1"
    private static let uuidToSnKey = "bleIdentity.uuidToSn.v1"
    private static let ambiguousKey = "bleIdentity.ambiguous.v1"

    static func record(
        addresses: [String],
        peripheralID: UUID,
        defaults: UserDefaults = .standard
    ) {
        let uuidString = peripheralID.uuidString
        var snToUuid = defaults.dictionary(forKey: snToUuidKey) as? [String: String] ?? [:]
        var uuidToSn = defaults.dictionary(forKey: uuidToSnKey) as? [String: String] ?? [:]
        var ambiguous = Set(defaults.stringArray(forKey: ambiguousKey) ?? [])

        var primarySN: String?
        for raw in addresses where !raw.isEmpty {
            let k = DeviceAddress.normalize(raw) ?? raw.uppercased()
            guard !k.isEmpty else { continue }
            if primarySN == nil { primarySN = k }
            if let existing = snToUuid[k], existing != uuidString {
                ambiguous.insert(k)
                snToUuid.removeValue(forKey: k)
            } else if !ambiguous.contains(k) {
                snToUuid[k] = uuidString
            }
        }
        if let primarySN, !ambiguous.contains(primarySN) {
            uuidToSn[uuidString] = primarySN
        }
        defaults.set(snToUuid, forKey: snToUuidKey)
        defaults.set(uuidToSn, forKey: uuidToSnKey)
        defaults.set(Array(ambiguous), forKey: ambiguousKey)
    }

    static func peripheralID(for address: String, defaults: UserDefaults = .standard) -> UUID? {
        guard !address.isEmpty else { return nil }
        let k = DeviceAddress.normalize(address) ?? address.uppercased()
        let ambiguous = Set(defaults.stringArray(forKey: ambiguousKey) ?? [])
        guard !ambiguous.contains(k) else { return nil }
        let snToUuid = defaults.dictionary(forKey: snToUuidKey) as? [String: String] ?? [:]
        guard let raw = snToUuid[k] else { return nil }
        return UUID(uuidString: raw)
    }

    static func snCode(for peripheralID: UUID, defaults: UserDefaults = .standard) -> String? {
        let uuidToSn = defaults.dictionary(forKey: uuidToSnKey) as? [String: String] ?? [:]
        guard let sn = uuidToSn[peripheralID.uuidString] else { return nil }
        let ambiguous = Set(defaults.stringArray(forKey: ambiguousKey) ?? [])
        return ambiguous.contains(sn) ? nil : sn
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: snToUuidKey)
        defaults.removeObject(forKey: uuidToSnKey)
        defaults.removeObject(forKey: ambiguousKey)
    }
}
