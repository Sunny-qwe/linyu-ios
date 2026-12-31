import Foundation

enum ParityFinishRegression {
    @MainActor static func run(check: (Bool, String) -> Void) async {
        let suite = "linyu.parity-finish." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let bill = try! JSONDecoder().decode(BillDTO.self, from: Data(#"{"orderId":"1","consumeMoney":"2.5"}"#.utf8))
        BillHistoryCache.save([bill], owner: "A", defaults: defaults)
        check(BillHistoryCache.read(owner: "A", defaults: defaults)?.first?.yuan == 2.5, "账单快照保留元金额")
        check(BillHistoryCache.read(owner: "B", defaults: defaults) == nil, "不同账号不能读取账单快照")
        BillHistoryCache.save([], owner: "A", defaults: defaults)
        check(BillHistoryCache.read(owner: "A", defaults: defaults)?.isEmpty == true, "成功空账单覆盖旧快照")
        defaults.set(Data("broken".utf8), forKey: "billCache_A")
        check(BillHistoryCache.read(owner: "A", defaults: defaults) == nil, "损坏账单缓存不视为成功空账单")

        let owner = "cache-test:" + UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey: "billCache_" + owner) }
        BillHistoryCache.save([bill], owner: owner)
        let store = AppDataStore(profileOwnerProvider: { owner })
        check(store.loaded && store.bills.first?.orderId == "1", "冷启动立即展示本账号账单缓存")
        ApiClient.failBills = true
        await store.loadIfNeeded()
        check(store.bills.first?.orderId == "1" && store.billsError != nil, "有磁盘缓存仍尝试刷新，失败保留旧账单")
        ApiClient.failBills = false
        await store.loadIfNeeded()
        check(store.bills.count == 3 && store.billsError == nil, "缓存刷新失败后允许重试")

        let recovery = BleRecoveryRecord(owner: "A", snCode: "sn", orderNo: "order", startedAt: 100,
            protocolType: "20", randomNumber: "abcd", consumeDate: "consume-date")
        BleRecoveryStore.save(recovery, defaults: defaults)
        check(BleRecoveryStore.read(owner: "A", snCode: "sn", orderNo: "order", startedAt: 100, defaults: defaults)?.consumeDate == "consume-date", "蓝牙恢复保留失败上报所需消费时间戳")
        check(BleRecoveryStore.read(owner: "B", snCode: "sn", orderNo: "order", startedAt: 100, defaults: defaults) == nil, "蓝牙恢复拒绝不同账号")
        check(BleRecoveryStore.read(owner: "A", snCode: "sn", orderNo: "new", startedAt: 100, defaults: defaults) == nil, "蓝牙恢复拒绝同设备新订单")
        check(BleRecoveryStore.read(owner: "A", snCode: "sn", orderNo: "order", startedAt: 200, defaults: defaults) == nil, "蓝牙恢复拒绝不同开阀时间")
        BleRecoveryStore.remove(snCode: "sn", defaults: defaults)
        check(BleRecoveryStore.read(owner: "A", snCode: "sn", orderNo: "order", startedAt: 100, defaults: defaults) == nil, "结束后清除目标蓝牙恢复记录")

        let project = ProjectAuthContext(projectId: "1", accountId: "2", owner: "current", generation: UUID())
        var candidate = recovery
        candidate.awaitingOpenConfirmation = true
        candidate.projectId = project.projectId
        candidate.accountId = project.accountId
        candidate.authOwner = project.owner
        BleRecoveryStore.save(candidate, defaults: defaults)
        check(BleRecoveryStore.read(owner: "A", snCode: "sn", orderNo: "order", startedAt: 100, defaults: defaults) == nil,
              "未确认的开阀候选不被恢复成活跃订单")
        let saved = BleRecoveryStore.candidate(owner: "A", authOwner: project.owner, snCode: "sn", defaults: defaults)
        check(saved?.canConfirmOpen(project: project, serverOrderNo: "order") == true,
              "候选仅用服务器返回的本人确切订单号确认")
        check(saved?.canConfirmOpen(project: project, serverOrderNo: "replacement") == false &&
            saved?.canConfirmOpen(project: project, serverOrderNo: nil) == false, "未知或替换订单不确认开阀")
        let other = ProjectAuthContext(projectId: "1", accountId: "3", owner: project.owner, generation: project.generation)
        check(saved?.canConfirmOpen(project: other, serverOrderNo: "order") == false &&
            BleRecoveryStore.candidate(owner: "B", authOwner: project.owner, snCode: "sn", defaults: defaults) == nil,
              "候选不能跨项目账户恢复")
        check(SettlementNoticePolicy.shouldCorrect(createdAt: 100, notificationCreatedAt: 100, now: 100 + 1_800_000), "30分钟内允许更正同一笔结算通知")
        check(!SettlementNoticePolicy.shouldCorrect(createdAt: 100, notificationCreatedAt: 101, now: 200), "不覆盖同设备后来的通知")
        check(!SettlementNoticePolicy.shouldCorrect(createdAt: 100, notificationCreatedAt: 100, now: 100 + 1_800_001), "超过窗口不再补通知")
        check(TrendDisplayPolicy.plotX(index: 0, size: 1, width: 100, horizontalInset: 8) == 50, "单点趋势居中")
        check(TrendDisplayPolicy.plotX(index: 30, size: 31, width: 100, horizontalInset: 8) == 92, "月末趋势点保留右侧空间")
        check(TrendDisplayPolicy.axisIndices(size: 31, maxLabels: 1) == [0], "单标签横轴不除零")
        let masked = LogRedactor.mask(#"telephone=13812345678&loginCode=secret&signature=private {"password":"hidden"}"#)
        check(!masked.contains("secret") && !masked.contains("private") && !masked.contains("hidden") &&
              !masked.contains("13812345678"), "实际日志脱敏覆盖表单、JSON 及手机号")
        let identity = LogRedactor.mask(#"{"name":"测试 学生","idCardNumber":"1234512345","USERID":1234,"snCode":"设备编码","orderNo":"13200000000000000000"} accountId=998877&#"#)
        check(!identity.contains("测试") && !identity.contains("1234512345") && !identity.contains("1234") &&
              !identity.contains("998877") && identity.contains("设备编码") && identity.contains("13200000000000000000"),
              "身份信息脱敏保留可用于诊断的设备号和订单号")
        let legacy = """
        [10-26 10:00:00.001] [I] HTTP 200 GET /account/info (1ms)
          resp: {"newField":"不应导出的旧正文
        这是没有字段名的历史续行
        [10-26 10:00:00.002] [I] 结算原始响应 consumeOrder/result/query: 隐含身份信息
        [10:00:00.003] [W] 网络暂不可用
        """
        check(LogRedactor.exportLines(legacy, limit: 500) == [
            "[10-26 10:00:00.001] [I] HTTP 200 GET /account/info (1ms)",
            "[10:00:00.003] [W] 网络暂不可用",
        ], "运行日志导出省略旧请求正文、截断的 JSON 与历史结算原始响应")
        let smallLog = Data("第一行\n第二行\n".utf8)
        check(LogRedactor.trimToTailBytes(smallLog, keepBytes: smallLog.count) == smallLog,
              "未超限日志原样保留")
        let longLog = Data((1...40).map { "第\($0)行：中文日志测试 ABC\n" }.joined().utf8)
        let trimmed = LogRedactor.trimToTailBytes(longLog, keepBytes: 120)
        let trimmedText = String(data: trimmed, encoding: .utf8)
        check(trimmedText != nil && trimmed.count > 0 && trimmed.count <= 120 && trimmedText?.hasPrefix("第") == true &&
              trimmedText?.contains("第40行：中文日志测试 ABC") == true,
              "超限日志按换行边界保留尾部且 UTF-8 完整")
        let aligned = LogRedactor.alignTailAfterNewline(Data(longLog.suffix(120)))
        check(aligned == trimmed, "文件尾部切片直接调用 alignTailAfterNewline 跳过残行")
        let singleLine = Data("无换行单行数据".utf8)
        check(LogRedactor.alignTailAfterNewline(singleLine) == singleLine,
              "无换行符时不清空日志")

        let coordMasked = LogRedactor.mask(#"{"coordinates":"119.64,29.06","snCode":"SN1"} coordinates=119.64,29.06 project=123 studentName=John Smith errorCode=0"#)
        check(!coordMasked.contains("119.64") && !coordMasked.contains("29.06") &&
              !coordMasked.contains("John") && !coordMasked.contains("Smith") &&
              coordMasked.contains("SN1") && coordMasked.contains("project=123") && coordMasked.contains("errorCode=0"),
              "日志脱敏完整遮盖坐标和带空格姓名且不误吞后续字段")

        let tailURL = FileManager.default.temporaryDirectory.appendingPathComponent("linyu-tail-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: tailURL) }
        var tailLinesContent = (1...200).map { "[10-26 10:00:00.001] [I] line-\($0)" }.joined(separator: "\n") + "\n"
        tailLinesContent += (1...50).map { "  resp: legacy-noise-\($0)" }.joined(separator: "\n") + "\n"
        try? tailLinesContent.write(to: tailURL, atomically: true, encoding: .utf8)
        let tailRead = LogRedactor.readTailLines(from: tailURL, limit: 3)
        check(tailRead == LogRedactor.exportLines(tailLinesContent, limit: 3) &&
              tailRead == [
                  "[10-26 10:00:00.001] [I] line-198",
                  "[10-26 10:00:00.001] [I] line-199",
                  "[10-26 10:00:00.001] [I] line-200",
              ], "readTailLines 跳过尾部噪声行并与 exportLines 一致")

        var rgba: [UInt8] = []
        func appendColor(into target: inout [UInt8], _ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: UInt8 = 255, count: Int) {
            for _ in 0..<count { target.append(contentsOf: [r, g, b, a]) }
        }
        appendColor(into: &rgba, 220, 40, 40, count: 50)
        appendColor(into: &rgba, 40, 80, 220, count: 30)
        appendColor(into: &rgba, 40, 190, 80, count: 15)
        appendColor(into: &rgba, 220, 200, 40, count: 5)
        let palette = BackgroundThemePalette.extractColors(fromRGBA: rgba, maxColors: 5)
        check(palette.count == 4, "多主题色按主色提取出 4 个高区分度颜色")
        let filteredOut: [UInt8] = [0, 0, 0, 255, 255, 255, 255, 255, 128, 128, 128, 255, 220, 40, 40, 0]
        check(BackgroundThemePalette.extractColors(fromRGBA: filteredOut).isEmpty, "黑白灰与透明像素被过滤")
        check(BackgroundThemePalette.extractColors(fromRGBA: []).isEmpty, "空像素返回空调色板")
        var closeShades: [UInt8] = []
        appendColor(into: &closeShades, 30, 100, 220, count: 30)
        appendColor(into: &closeShades, 35, 105, 225, count: 25)
        appendColor(into: &closeShades, 40, 110, 215, count: 20)
        appendColor(into: &closeShades, 220, 120, 40, count: 10)
        let dedup = BackgroundThemePalette.extractColors(fromRGBA: closeShades, maxColors: 5)
        let second = dedup.count >= 2 ? BackgroundThemePalette.rgbComponents(of: dedup[1]) : (r: 0.0, g: 0.0, b: 0.0)
        check(dedup.count >= 2 && second.r > second.b, "相近色相去重后保留次主色")
    }
}
