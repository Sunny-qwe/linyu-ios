import Foundation

enum NearbyDeviceCacheRegression {
    static func run(check: (Bool, String) -> Void) {
        // 1. 占用态广播兜底解析
        let standard = Data([0x00, 0x00, 0xC4, 0x7F, 0x0E, 0x1C, 0x71, 0x1A])
        let occupiedFlag = Data([0x01, 0x00, 0xC4, 0x7F, 0x0E, 0x1C, 0x71, 0x1A])
        let zeroMac = Data([0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        check(DeviceAddress.fallbackWaterMeterSN(manufacturerData: standard, hasWaterMeterName: false, hasKlcxkjService: false) == "C47F0E1C711A",
              "标准 0000+MAC 厂商数据正常解析")
        check(DeviceAddress.fallbackWaterMeterSN(manufacturerData: occupiedFlag, hasWaterMeterName: true, hasKlcxkjService: true) == "C47F0E1C711A",
              "同时命中 KLCXKJ-Water 名称与 FEE7 服务时兼容非 0000 前缀的 8 字节广播")
        check(DeviceAddress.fallbackWaterMeterSN(manufacturerData: occupiedFlag, hasWaterMeterName: true, hasKlcxkjService: false) == nil &&
              DeviceAddress.fallbackWaterMeterSN(manufacturerData: occupiedFlag, hasWaterMeterName: false, hasKlcxkjService: true) == nil,
              "缺少名称或 FEE7 服务时不放宽厂商前缀校验")
        check(DeviceAddress.fallbackWaterMeterSN(manufacturerData: zeroMac, hasWaterMeterName: true, hasKlcxkjService: true) == nil,
              "全零 MAC 拒绝作为兜底 SN")

        // 2. 附近设备缓存按账号隔离、合并保留 UUID/RSSI、过期清理
        let suite = "LinYu.NearbyDeviceCacheRegression.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            check(false, "附近设备缓存测试可创建独立偏好存储")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let now: TimeInterval = 1_800_000_000
        let uuid118 = UUID()
        let dev118 = KnownNearbyDevice(
            snCode: "C47F0E1C711A",
            macAddress: "C4:7F:0E:1C:71:1A",
            deviceName: "热水表-1号楼-桑梓斋-118",
            displayName: "1号楼 桑梓斋 118",
            emoji: "🚿",
            isBle: false,
            peripheralUUID: uuid118.uuidString,
            lastRssi: -88,
            lastSeenAt: now - 60
        )
        let weakNeighbor120 = KnownNearbyDevice(
            snCode: "C47F0E1C757B",
            macAddress: "C4:7F:0E:1C:75:7B",
            deviceName: "热水表-1号楼-桑梓斋-120",
            displayName: "1号楼 桑梓斋 120",
            emoji: "🚿",
            isBle: false,
            peripheralUUID: nil,
            lastRssi: -97,
            lastSeenAt: now - 3600
        )
        let expiredDevice = KnownNearbyDevice(
            snCode: "AABBCCDDEEFF",
            macAddress: "AA:BB:CC:DD:EE:FF",
            deviceName: "热水表-1号楼-桑梓斋-101",
            displayName: "1号楼 桑梓斋 101",
            emoji: "🚿",
            isBle: false,
            peripheralUUID: nil,
            lastRssi: -55,
            lastSeenAt: now - NearbyDeviceCache.retentionSeconds - 10
        )

        NearbyDeviceCache.record(expiredDevice, owner: "u1:p1:a1", now: now - NearbyDeviceCache.retentionSeconds - 10, defaults: defaults)
        NearbyDeviceCache.record(weakNeighbor120, owner: "u1:p1:a1", now: now, defaults: defaults)
        NearbyDeviceCache.record(dev118, owner: "u1:p1:a1", now: now, defaults: defaults)
        // 再次记录但无 UUID/RSSI 时保留原有 UUID/RSSI
        let updated118 = KnownNearbyDevice(
            snCode: "C47F0E1C711A",
            macAddress: "C4:7F:0E:1C:71:1A",
            deviceName: "热水表-1号楼-桑梓斋-118",
            displayName: "1号楼 桑梓斋 118",
            emoji: "🚿",
            isBle: true,
            peripheralUUID: nil,
            lastRssi: nil,
            lastSeenAt: now
        )
        let cached = NearbyDeviceCache.record(updated118, owner: "u1:p1:a1", now: now, defaults: defaults)
        check(cached.count == 2 && !cached.contains(where: { $0.snCode == "AABBCCDDEEFF" }),
              "缓存自动清理超期设备并去重保留有效条目")
        check(cached.first?.snCode == "C47F0E1C711A" && cached.first?.peripheralUUID == uuid118.uuidString &&
              cached.first?.lastRssi == -88 && cached.first?.isBle == true,
              "合并更新保留原有外设 UUID 与信号强度")
        check(NearbyDeviceCache.read(owner: "u2:p1:a2", defaults: defaults).isEmpty,
              "不同账号的附近设备缓存完全隔离")

        // 3. 别人连上 118 停止广播、仅扫到隔壁 120 时：118 仍召回展示，微弱隔墙旧设备不干扰
        let fallback1 = NearbyDeviceCache.fallbackDevices(
            cached: cached,
            liveKeys: ["C47F0E1C757B"], // 实时只扫到 120
            lastDevice: dev118,
            favorites: [],
            occupiedKeys: ["C47F0E1C711A"],
            sessionSeenKeys: [],
            inSameRoom: { _ in true },
            editing: false,
            now: now
        )
        check(fallback1.map(\.snCode) == ["C47F0E1C711A"],
              "实时仅扫到 120 时召回未广播的 118 且不重复展示 120")

        // 仅凭缓存且无上次设备/占用态时，-88 dBm(118) 仍保留，-97 dBm(120) 不占位
        let fallbackByRssi = NearbyDeviceCache.fallbackDevices(
            cached: cached,
            liveKeys: [],
            lastDevice: nil,
            favorites: [],
            occupiedKeys: [],
            sessionSeenKeys: [],
            inSameRoom: { _ in true },
            editing: false,
            now: now
        )
        check(fallbackByRssi.map(\.snCode) == ["C47F0E1C711A"],
              "浴室 -88 dBm 设备跨重启仍由缓存召回，隔壁 -97 dBm 不占位")

        // 118 若已实时扫到，则不在兜底列表中重复出现
        let fallback2 = NearbyDeviceCache.fallbackDevices(
            cached: cached,
            liveKeys: ["C47F0E1C711A"],
            lastDevice: dev118,
            favorites: [],
            occupiedKeys: ["C47F0E1C711A"],
            sessionSeenKeys: [],
            inSameRoom: { _ in true },
            editing: false,
            now: now
        )
        check(fallback2.isEmpty, "实时已扫到 118 时不重复展示，且历史弱信号 120(-97 dBm) 不会长期占位")

        // 升级首轮缓存尚空时，仅凭「上次使用设备」也能在附近设备中召回 118
        let fallbackFirstRun = NearbyDeviceCache.fallbackDevices(
            cached: [],
            liveKeys: ["C47F0E1C757B"],
            lastDevice: dev118,
            favorites: [],
            occupiedKeys: [],
            sessionSeenKeys: [],
            inSameRoom: { _ in true },
            editing: false,
            now: now
        )
        check(fallbackFirstRun.map(\.snCode) == ["C47F0E1C711A"],
              "缓存尚空时仍可凭上次使用设备在附近设备中召回 118")

        // 绑定寝室筛选仍生效；编辑态展示全部
        let roomFiltered = NearbyDeviceCache.fallbackDevices(
            cached: cached,
            liveKeys: [],
            lastDevice: dev118,
            favorites: [],
            occupiedKeys: ["C47F0E1C757B"],
            sessionSeenKeys: [],
            inSameRoom: { $0.contains("118") },
            editing: false,
            now: now
        )
        let roomEditing = NearbyDeviceCache.fallbackDevices(
            cached: cached,
            liveKeys: [],
            lastDevice: dev118,
            favorites: [],
            occupiedKeys: ["C47F0E1C757B"],
            sessionSeenKeys: [],
            inSameRoom: { $0.contains("118") },
            editing: true,
            now: now
        )
        check(roomFiltered.map(\.snCode) == ["C47F0E1C711A"] && roomEditing.count == 2,
              "寝室筛选过滤非本寝室未广播设备，编辑态显示全部")

        // 排序：已确认他人占用优先于普通未广播设备
        let strongOther = KnownNearbyDevice(
            snCode: "C47F0E1C711B",
            macAddress: "C4:7F:0E:1C:71:1B",
            deviceName: "洗手台-1号楼-桑梓斋-118",
            displayName: "1号楼 桑梓斋 118 洗手台",
            emoji: "🪥",
            isBle: false,
            peripheralUUID: nil,
            lastRssi: -55,
            lastSeenAt: now
        )
        let sorted = NearbyDeviceCache.fallbackDevices(
            cached: [dev118, strongOther],
            liveKeys: [],
            lastDevice: dev118,
            favorites: [],
            occupiedKeys: ["C47F0E1C711B"],
            sessionSeenKeys: [],
            inSameRoom: { _ in true },
            editing: false,
            now: now
        )
        check(sorted.map(\.snCode) == ["C47F0E1C711B", "C47F0E1C711A"],
              "已确认他人占用的未广播设备排在前面")

        // 4. BLE 外设 UUID 持久化与歧义保护
        let uuidA = UUID(), uuidB = UUID()
        BlePeripheralIdentityStore.record(
            addresses: ["C47F0E1C711A", "C4:7F:0E:1C:71:1A"],
            peripheralID: uuidA,
            defaults: defaults
        )
        check(BlePeripheralIdentityStore.peripheralID(for: "c4:7f:0e:1c:71:1a", defaults: defaults) == uuidA &&
              BlePeripheralIdentityStore.snCode(for: uuidA, defaults: defaults) == "C47F0E1C711A",
              "BLE 外设 UUID 与 SN/MAC 支持双向找回")
        BlePeripheralIdentityStore.record(
            addresses: ["C47F0E1C711A"],
            peripheralID: uuidB,
            defaults: defaults
        )
        check(BlePeripheralIdentityStore.peripheralID(for: "C47F0E1C711A", defaults: defaults) == nil &&
              BlePeripheralIdentityStore.snCode(for: uuidA, defaults: defaults) == nil,
              "不同外设 UUID 争用同一 SN 时拒绝返回歧义句柄")

        // 5. 占用态异常广播包的已知 MAC 精确匹配（正序/反序/长包/歧义拒绝）
        let knownSet: Set<String> = ["C47F0E1C711A", "C47F0E1C757B"]
        let longFwd = Data([0xAA, 0xBB, 0x01, 0xC4, 0x7F, 0x0E, 0x1C, 0x71, 0x1A, 0xFF])
        let longRev = Data([0x02, 0x1A, 0x71, 0x1C, 0x0E, 0x7F, 0xC4, 0x99])
        let ambiguousPayload = Data([0xC4, 0x7F, 0x0E, 0x1C, 0x71, 0x1A, 0xC4, 0x7F, 0x0E, 0x1C, 0x75, 0x7B])
        check(DeviceAddress.matchKnownSN(in: longFwd, knownHexSNs: knownSet) == "C47F0E1C711A",
              "长广播包中正序包含已知设备 MAC 时准确识别")
        check(DeviceAddress.matchKnownSN(in: longRev, knownHexSNs: knownSet) == "C47F0E1C711A",
              "长广播包中反序包含已知设备 MAC 时准确识别")
        check(DeviceAddress.matchKnownSN(in: ambiguousPayload, knownHexSNs: knownSet) == nil,
              "同一广播包同时命中两台已知设备时拒绝歧义匹配")
        check(DeviceAddress.formatMac("C47F0E1C711A") == "C4:7F:0E:1C:71:1A",
              "12位SN正确格式化为冒号分隔MAC")

        // 6. 上次使用设备被楼下饮水机(101)覆盖且缓存尚空时，仍能从账单召回本宿舍淋浴(118)并排在饮水机之前
        let water101 = KnownNearbyDevice(
            snCode: "123062048505",
            macAddress: "12:30:62:04:85:05",
            deviceName: "纯净水开水-1号楼-桑梓斋-101",
            displayName: "纯净水开水 1号楼 桑梓斋 101",
            emoji: "♨️",
            isBle: false,
            peripheralUUID: nil,
            lastRssi: nil,
            lastSeenAt: 0
        )
        let bills: [BillDTO] = [
            BillDTO(orderId: "2", consumeDate: "2026-12-27 23:00:00", consumeMoney: "0.138",
                    description: "趣智校园:纯净水开水-1号楼-桑梓斋-101", orderNo: "o2", preDeductMoney: nil,
                    deviceSnCode: "123062048505"),
            BillDTO(orderId: "1", consumeDate: "2026-12-26 22:30:00", consumeMoney: "1.20",
                    description: "趣智校园:热水表-1号楼-桑梓斋-118", orderNo: "o1", preDeductMoney: nil,
                    deviceSnCode: "C47F0E1C711A"),
        ]
        let billSeeds = NearbyDeviceCache.fromBills(bills)
        let recalled = NearbyDeviceCache.fallbackDevices(
            cached: [],
            liveKeys: ["C47F0E1C757B"], // 实时仅扫到 120
            lastDevice: water101,
            favorites: [],
            billDevices: billSeeds,
            occupiedKeys: [],
            sessionSeenKeys: [],
            inSameRoom: { _ in true },
            editing: false,
            now: now
        )
        check(recalled.map(\.snCode) == ["C47F0E1C711A", "123062048505"],
              "上次使用被饮水机覆盖且缓存为空时，仍从账单召回 118 并优先排在饮水机之前")
    }
}
