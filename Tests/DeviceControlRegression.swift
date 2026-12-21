import Foundation

enum DeviceControlRegression {
    @MainActor static func run(check: (Bool, String) -> Void) async {
        check(!ShowerChannel.ble.usesAppAutoClose && ShowerChannel.cloud.usesAppAutoClose,
              "App 自动关停只适用于云端设备")
        check(AutoCloseDeadline.remainingSeconds(deadlineMs: 6_000, nowMs: 5_999) == 1 &&
              !AutoCloseDeadline.isDue(deadlineMs: 6_000, nowMs: 5_999),
              "距截止还剩不足一秒时继续显示倒计时，不提前关阀")
        check(AutoCloseDeadline.isDue(deadlineMs: 6_000, nowMs: 6_000) &&
              AutoCloseDeadline.remainingSeconds(deadlineMs: 6_000, nowMs: 6_000) == 0,
              "云端订单到真实截止时间才满足关阀条件")
        check(!AutoCloseDeadline.isDue(deadlineMs: 0, nowMs: 6_000),
              "没有保存截止时间时不触发自动关阀")
        let a = ActiveOrderRecord(snCode: "A", orderNo: "order-A", deviceName: "A",
                                  deviceMac: "A", deviceEmoji: "", preDeduct: 0)
        let b = ActiveOrderRecord(snCode: "B", orderNo: "order-B", deviceName: "B",
                                  deviceMac: "B", deviceEmoji: "", preDeduct: 0)
        let target = DeviceNotificationTarget(accountKey: "school:user", snCode: "A",
                                               orderNo: "order-A", startedAt: 100)
        check(target.matches(accountKey: "school:user", record: a, startedAt: 100), "通知可匹配原设备原订单")
        check(!target.matches(accountKey: "school:user", record: b, startedAt: 100), "A 通知不能操作当前显示的 B")
        check(!target.matches(accountKey: "other:user", record: a, startedAt: 100), "换账号后拒绝旧通知")
        check(!target.matches(accountKey: "school:user", record: a, startedAt: 200), "同设备新一轮用水拒绝旧通知")
        check(!target.matches(accountKey: "school:user", record: nil, startedAt: 100), "已结束订单不会因通知重新开阀")
        var changed = a; changed.orderNo = "new-order"
        check(!target.matches(accountKey: "school:user", record: changed, startedAt: 100), "订单号变化拒绝旧通知")
        let pending = DeviceNotificationTarget(accountKey: "school:user", snCode: "A", orderNo: "", startedAt: 100)
        check(pending.matches(accountKey: "school:user", record: a, startedAt: 100), "通知发出后补齐订单号仍能匹配")
        check(DeviceNotificationTarget(userInfo: [:]) == nil, "旧版无设备身份通知不会退回当前设备")
        check(DeviceNotificationTarget(userInfo: target.userInfo) == target, "通知载荷完整往返")
        check(target.isSameSession(as: target), "同一已完成订单的重复投递可识别")
        check(target.isSameSession(as: pending), "补齐订单号后仍识别同笔重复投递")
        check(!target.isSameSession(as: .init(accountKey: "school:user", snCode: "A", orderNo: "new-order", startedAt: 100)), "不同订单号不被完成去重吞掉")
        check(!target.isSameSession(as: .init(accountKey: "school:user", snCode: "A", orderNo: "order-A", startedAt: 200)), "同设备新会话不被完成去重吞掉")
        check(!target.isSameSession(as: .init(accountKey: "other:user", snCode: "A", orderNo: "order-A", startedAt: 100)), "不同账号的通知不能共享完成身份")
        check(target.matchesServerOrder(record: a, orderNo: "order-A", isOwner: true), "通知停止前确认服务器原订单")
        check(!target.matchesServerOrder(record: a, orderNo: "remote-new-order", isOwner: true), "旧通知不能关闭远端重开的订单")
        check(!target.matchesServerOrder(record: a, orderNo: "order-A", isOwner: false), "通知不能关闭他人的订单")
        check(!target.matchesServerOrder(record: a, orderNo: "order-A", isOwner: nil), "通知停止需要明确的所属账户")
        var unknown = a; unknown.orderNo = ""
        check(!pending.matchesServerOrder(record: unknown, orderNo: "unknown", isOwner: true), "没有原订单号时不猜测通知目标")
        check(DeviceNotificationTarget.notificationID(snCode: "A", finished: false) != DeviceNotificationTarget.notificationID(snCode: "B", finished: false), "两台设备通知互不覆盖")
        var gate = DeviceControlGate()
        let first = gate.begin()!
        check(gate.begin() == nil, "已有控制或蓝牙结算时拒绝另一条控制链")
        gate.finish(UUID())
        check(gate.isBusy, "其它任务不能释放控制锁")
        gate.finish(first)
        let second = gate.begin()
        check(second != nil, "结算结束后允许下一台设备操作")
        gate.finish(first)
        check(gate.isBusy, "旧任务结束不能释放新的操作锁")
        gate.finish(second!)

        ApiClient.postPaths = []
        ActiveOrderStore.upsert(ActiveOrderRecord(snCode: "A", orderNo: "order-a", deviceName: "A",
                                                  deviceMac: "A", deviceEmoji: "🚿", preDeduct: 5))
        _ = await CloudShower.open(snCode: "A", allowNewOrder: false)
        check(ApiClient.postPaths == ["/order/tcpDevice/query/rateOrder/using"], "恢复空闲设备只查询，不申请新费率")
        check(ActiveOrderStore.find("A") == nil, "恢复确认设备已空闲后清理本地僵尸订单，避免反复报错死锁")

        ApiClient.postPaths = []; ApiClient.failPost = true
        ActiveOrderStore.upsert(ActiveOrderRecord(snCode: "A", orderNo: "order-a", deviceName: "A",
                                                  deviceMac: "A", deviceEmoji: "🚿", preDeduct: 5))
        _ = await CloudShower.open(snCode: "A", allowNewOrder: false)
        check(ApiClient.postPaths == ["/order/tcpDevice/query/rateOrder/using"], "恢复查询断网不会转成开阀")
        check(ActiveOrderStore.find("A") != nil, "网络异常未确认设备空闲时不误删本地活跃订单")
        ActiveOrderStore.remove("A")
        ApiClient.failPost = false
        ApiClient.postResponse = #"{"success":false,"errorCode":307,"data":{"orderNo":"old-order","isOwner":true}}"#
        if case let .resumed(orderNo, _) = await CloudShower.open(snCode: "A", allowNewOrder: false) {
            check(orderNo == "old-order", "恢复沿用服务器原订单号")
        } else { check(false, "恢复沿用服务器原订单号") }
        if case .failed = await CloudShower.open(snCode: "A", allowNewOrder: false, expectedOrderNo: "different-order") {
            check(true, "恢复时拒绝用另一笔服务器订单覆盖原订单")
        } else { check(false, "恢复时拒绝用另一笔服务器订单覆盖原订单") }
        ApiClient.postResponse = #"{"success":false,"errorCode":307,"data":{"orderNo":"other-order","isOwner":false}}"#
        if case .inUseByOthers = await CloudShower.open(snCode: "A", allowNewOrder: false) {
            check(true, "恢复拒绝他人订单")
        } else { check(false, "恢复拒绝他人订单") }
        let usingPath = "/order/tcpDevice/query/rateOrder/using"
        let closePath = "/order/tcpDevice/closeOrder"
        ApiClient.postResponse = #"{"success":false,"errorCode":307,"data":{"orderNo":"unknown-owner"}}"#
        ApiClient.postPaths = []
        if case .inUseByOthers = await CloudShower.open(snCode: "A") {
            check(ApiClient.postPaths == [usingPath], "307 未确认订单归属时禁止恢复和申请新费率")
        } else { check(false, "307 未确认订单归属时禁止恢复和申请新费率") }
        ApiClient.postPaths = []
        if case .unconfirmed = await CloudShower.close(snCode: "A", orderNo: "") {
            check(ApiClient.postPaths == [usingPath], "缺少可信订单号时不发送关阀")
        } else { check(false, "缺少可信订单号时不发送关阀") }
        ApiClient.postResponse = #"{"success":false,"errorCode":307,"data":{"snCode":"B","orderNo":"other-device","isOwner":true}}"#
        if case .inUseByOthers = await CloudShower.open(snCode: "A", allowNewOrder: false) {
            check(true, "恢复拒绝响应中身份不一致的设备")
        } else { check(false, "恢复拒绝响应中身份不一致的设备") }

        ApiClient.postResponse = #"{"success":true,"data":null}"#
        ApiClient.postPaths = []
        ApiClient.postProjects = []
        let project = ProjectAuthContext(projectId: "89", accountId: "12", owner: "1:88:11",
                                         generation: Session.shared.requestGeneration)
        let own = #"{"success":false,"errorCode":307,"data":{"snCode":"A","orderNo":"order-A","isOwner":true}}"#
        let idle = #"{"success":true,"data":null}"#
        let foreign = #"{"success":false,"errorCode":307,"data":{"orderNo":"","isOwner":false}}"#
        ApiClient.onPost = {
            if ApiClient.postPaths.last == usingPath {
                ApiClient.postResponses[usingPath] = ApiClient.postPaths.contains(closePath) ? idle : own
            }
        }
        if case .closed = await CloudShower.close(snCode: "A", orderNo: "order-A", project: project) {
            check(ApiClient.postPaths == [usingPath, closePath, usingPath], "只关闭预检确认的原订单并复核结果")
            check(ApiClient.postProjects == [project, project, project], "关阀预检、请求和复核均沿用目标项目账户")
        } else { check(false, "关阀受理后确认空闲才返回已关闭") }
        ApiClient.onPost = nil

        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath] = foreign
        if case .replaced(ownedByCurrentAccount: false) = await CloudShower.close(snCode: "A", orderNo: "order-A", project: project) {
            check(ApiClient.postPaths == [usingPath], "设备已由他人使用时结束本地原单，不发送关阀")
        } else { check(false, "他人占用与本地原单状态分开") }

        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath] = own.replacingOccurrences(of: "order-A", with: "replacement")
        if case .replaced(ownedByCurrentAccount: true) = await CloudShower.close(snCode: "A", orderNo: "order-A", project: project) {
            check(ApiClient.postPaths == [usingPath], "同账户另一订单也不能用旧订单动作关闭")
        } else { check(false, "识别同账户的另一订单") }

        // 状态响应无法归属（他设备）时，本地握有原订单号仍下发关阀再复核；
        // 复核一直无法确认原单结束时保持未确认，绝不假报成功。
        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath] = foreign.replacingOccurrences(of: "\"isOwner\":false", with: "\"isOwner\":false,\"snCode\":\"B\"")
        if case .unconfirmed = await CloudShower.close(snCode: "A", orderNo: "order-A", project: project,
                                                       confirmationPause: {}) {
            check(ApiClient.postPaths == [usingPath, closePath] + Array(repeating: usingPath, count: 9),
                  "状态未知但本地有原订单号时下发关阀并复核，无法确认不假报成功")
        } else { check(false, "状态未知时带本地订单号关阀并复核") }

        // 预检状态未知（占用但无归属信息）、关阀后复核空闲 → 已关闭，只发一次关阀。
        ApiClient.postPaths = []
        var unknownReads = 0
        ApiClient.onPost = {
            guard ApiClient.postPaths.last == usingPath else { return }
            unknownReads += 1
            ApiClient.postResponses[usingPath] = unknownReads == 1
                ? #"{"success":false,"errorCode":307,"data":null}"# : idle
        }
        if case .closed = await CloudShower.close(snCode: "A", orderNo: "order-A", project: project,
                                                  confirmationPause: {}) {
            check(ApiClient.postPaths == [usingPath, closePath, usingPath],
                  "预检未知时凭本地订单号下发关阀，复核空闲才算关闭")
        } else { check(false, "预检未知时凭本地订单号关阀") }
        ApiClient.onPost = nil
        check(CloudShower.closeOrderNo(presence: .unknown, localOrderNo: "order-A") == "order-A" &&
              CloudShower.closeOrderNo(presence: .unknown, localOrderNo: " ") == nil &&
              CloudShower.closeOrderNo(presence: .original("order-A"), localOrderNo: "stale") == "order-A" &&
              CloudShower.closeOrderNo(presence: .idle, localOrderNo: "order-A") == nil &&
              CloudShower.closeOrderNo(presence: .differentOrder(ownedByCurrentAccount: false),
                                       localOrderNo: "order-A") == nil,
              "关阀订单号：未知用本地号，已结束/被替换不再下发")

        ApiClient.postPaths = []
        ApiClient.onPost = {
            if ApiClient.postPaths.last == usingPath {
                ApiClient.postResponses[usingPath] = ApiClient.postPaths.contains(closePath) ? foreign : own
            }
        }
        if case .replaced(ownedByCurrentAccount: false) = await CloudShower.close(snCode: "A", orderNo: "order-A", project: project) {
            check(ApiClient.postPaths == [usingPath, closePath, usingPath], "原单关阀受理后被他人占用只复核，不重发关阀")
        } else { check(false, "关阀复核确认原单已结束但设备仍被占用") }
        ApiClient.onPost = nil

        let stillRunning = #"{"success":false,"errorCode":307,"data":null}"#
        for closeReply in [idle, stillRunning] {
            var statusReads = 0
            ApiClient.postPaths = []
            ApiClient.postResponses[closePath] = closeReply
            ApiClient.onPost = {
                guard ApiClient.postPaths.last == usingPath else { return }
                statusReads += 1
                ApiClient.postResponses[usingPath] = statusReads == 1 ? own : (statusReads < 6 ? stillRunning : idle)
            }
            let result = await CloudShower.close(snCode: "A", orderNo: "order-A", project: project, confirmationPause: {})
            if case .closed = result {
                check(ApiClient.postPaths == [usingPath, closePath] + Array(repeating: usingPath, count: 5),
                      "关阀受理或返回 307 后，延迟到第五次确认空闲也只发送一次关阀")
            } else { check(false, "关阀等待设备延迟回报") }
        }
        ApiClient.onPost = nil
        ApiClient.postResponses.removeValue(forKey: closePath)

        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath] = own
        if case .unconfirmed = await CloudShower.close(snCode: "A", orderNo: "order-A", project: project, confirmationPause: {}) {
            check(ApiClient.postPaths == [usingPath, closePath] + Array(repeating: usingPath, count: 9),
                  "关阀受理但一直占用时只复核，不重复关阀")
        } else { check(false, "关阀受理但一直占用时保持未确认") }
        ApiClient.postResponses.removeValue(forKey: usingPath)

        let accounts = ProjectAuthPolicy.accounts([
            .init(userId: 1, projectId: 88, accountId: 999),
            .init(userId: 1, projectId: 89, accountId: 12),
            .init(userId: 2, projectId: 90, accountId: 13),
            .init(userId: 1, projectId: 91, accountId: -1),
            .init(userId: 1, projectId: 92, accountId: 15),
            .init(userId: 1, projectId: 92, accountId: 16)
        ], userId: "1", defaultContext: .init(
            projectId: "88", accountId: "11", owner: project.owner, generation: project.generation))
        check(accounts == ["88": "11", "89": "12"], "仅接受当前用户明确关联的项目账户")

        ActiveOrderStore.clear()
        ActiveOrderStore.upsert(a)
        ActiveOrderStore.upsert(b)
        ActiveOrderStore.finish("A")
        check(!ActiveOrderStore.isRunning("A") && ActiveOrderStore.isRunning("B"), "结束 A 立即移除 A 并保留 B")
        check(ActiveOrderStore.wasFinished(snCode: "A", orderNo: "order-A"), "已结束订单身份落盘，迟到查询不能恢复")
        check(!ActiveOrderStore.wasFinished(snCode: "A", orderNo: "next-order"), "同设备的新订单不会被旧订单拦截")
        check(!ActiveOrderStore.wasFinished(snCode: "B", orderNo: "order-A"), "结束记录按设备隔离")
        ActiveOrderStore.confirmIdle("A")
        check(ActiveOrderStore.wasFinished(snCode: "A", orderNo: "order-A"), "空闲确认后仍拒绝迟到的已知旧订单")
        var noNumber = b; noNumber.orderNo = ""
        ActiveOrderStore.upsert(noNumber)
        ActiveOrderStore.finish("B")
        check(ActiveOrderStore.wasFinished(snCode: "B", orderNo: "late-number"), "结束时订单号未知先拦截延迟补号")
        ActiveOrderStore.confirmIdle("B")
        check(!ActiveOrderStore.wasFinished(snCode: "B", orderNo: "next-B"), "确认空闲后解除未知订单号拦截")
        ApiClient.postPaths = []
        ApiClient.postResponse = #"{"success":false,"errorCode":307,"data":{"orderNo":"order-A","isOwner":true}}"#
        if case .failed = await CloudShower.open(snCode: "A") {
            check(!ApiClient.postPaths.contains("/order/tcpDevice/downRate/rateOrder"), "关阀后旧订单仍在服务器时不能恢复或重复开阀")
        } else { check(false, "关阀后旧订单仍在服务器时不能恢复或重复开阀") }
        ActiveOrderStore.clear()
        check(!ActiveOrderStore.wasFinished(snCode: "A", orderNo: "order-A"), "退出账号清理结束订单身份")
        ApiClient.postResponse = #"{"success":true,"data":null}"#
        ApiClient.failPost = true
        if case .unconfirmed = await CloudShower.close(snCode: "A", orderNo: "order-A") {
            check(true, "断网关阀不冒充已关闭")
        } else { check(false, "断网关阀不冒充已关闭") }
        ApiClient.failPost = false

        let listPath = "/user/project/list"
        ApiClient.getResponses[listPath] = #"{"success":false,"data":[{"projectId":89,"accountId":12}]}"#
        Session.shared.requestGeneration = UUID()
        let failedAccounts = try? await ProjectAuthRepository.projectAccounts()
        check(failedAccounts?.count == 1, "失败的项目账户响应不能授权跨项目")

        ApiClient.getResponses[listPath] = #"{"success":true,"data":[{"projectId":89,"accountId":12}]}"#
        Session.shared.requestGeneration = UUID()
        let linked = try? await ProjectAuthRepository.context(projectId: "89", accountId: "12")
        check(linked?.projectId == "89" && linked?.accountId == "12", "服务端已关联项目启用目标账户")
        let unlinked = try? await ProjectAuthRepository.context(projectId: "89", accountId: "99")
        check(unlinked == nil, "旧订单记录不能冒用同项目下的其他账户")
        Session.shared.requestGeneration = UUID()
        check(linked.map(ProjectAuthRepository.isCurrent) == false, "重新登录后旧项目快照失效")
        ApiClient.getResponses.removeValue(forKey: listPath)

        // 中断他人占用：确认 isOwner=false 才下发 closeOrder，复核空闲才算成功
        let usingPath2 = "/order/tcpDevice/query/rateOrder/using"
        let closePath2 = "/order/tcpDevice/closeOrder"
        let foreignOrder = #"{"success":false,"errorCode":307,"data":{"snCode":"A","orderNo":"other-1","isOwner":false,"expireTimes":300}}"#
        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath2] = foreignOrder
        ApiClient.postResponses[closePath2] = #"{"success":true,"data":null}"#
        ApiClient.onPost = {
            if ApiClient.postPaths.last == usingPath2, ApiClient.postPaths.contains(closePath2) {
                ApiClient.postResponses[usingPath2] = #"{"success":true,"data":null}"#
            }
        }
        if case .freed = await CloudShower.interruptOthers(snCode: "A", confirmationPause: {}) {
            check(ApiClient.postPaths == [usingPath2, closePath2, usingPath2],
                  "中断他人会话下发关阀并复核空闲才成功")
        } else { check(false, "中断他人会话下发关阀并复核空闲才成功") }
        ApiClient.onPost = nil

        // 自己的订单绝不走中断路径
        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath2] = #"{"success":false,"errorCode":307,"data":{"snCode":"A","orderNo":"mine","isOwner":true}}"#
        if case .ownOrder = await CloudShower.interruptOthers(snCode: "A", confirmationPause: {}) {
            check(ApiClient.postPaths == [usingPath2], "中断路径不关自己的订单")
        } else { check(false, "中断路径不关自己的订单") }

        // 服务端拒绝中断：如实报仍占用并带预计剩余，不假报成功
        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath2] = foreignOrder
        ApiClient.postResponses[closePath2] = #"{"success":false,"errorCode":403,"errorMessage":"无权操作他人订单","data":null}"#
        if case let .stillOccupied(expire, accepted, _) =
            await CloudShower.interruptOthers(snCode: "A", confirmationPause: {}) {
            check(expire == 300 && !accepted && ApiClient.postPaths == [usingPath2, closePath2],
                  "服务端拒绝中断时报仍占用与预计剩余")
        } else { check(false, "服务端拒绝中断时报仍占用与预计剩余") }

        // 对方订单号被服务端隐藏：不下发关阀，只报预计剩余
        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath2] = #"{"success":false,"errorCode":307,"data":{"snCode":"A","isOwner":false,"expireTimes":120}}"#
        if case let .stillOccupied(expire, accepted, _) =
            await CloudShower.interruptOthers(snCode: "A", confirmationPause: {}) {
            check(expire == 120 && !accepted && ApiClient.postPaths == [usingPath2],
                  "无对方订单号时不盲发关阀")
        } else { check(false, "无对方订单号时不盲发关阀") }
        ApiClient.postResponses.removeValue(forKey: usingPath2)
        ApiClient.postResponses.removeValue(forKey: closePath2)

        check(CloudShower.expireRemainingSeconds(300) == 300 &&
              CloudShower.expireRemainingSeconds(nil) == nil &&
              CloudShower.expireRemainingSeconds(0) == nil &&
              CloudShower.expireRemainingSeconds(99_999) == nil,
              "expireTimes 只接受可信剩余秒数")
        let epochNow = Date(timeIntervalSince1970: 1_700_000_000)
        check(CloudShower.expireRemainingSeconds(1_700_000_600, now: epochNow) == 600 &&
              CloudShower.expireRemainingSeconds(1_700_000_600_000, now: epochNow) == 600,
              "expireTimes 为到期时间戳时换算剩余秒数")
        // Issue #24：queryUsing 提前返回空闲时，持原订单号仍应下发 closeOrder
        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath] = idle
        ApiClient.postResponses[closePath] = idle
        if case .closed = await CloudShower.close(snCode: "A", orderNo: "order-A", project: project) {
            check(ApiClient.postPaths == [usingPath, closePath, usingPath],
                  "queryUsing 提前回空闲时仍持原订单号下发 closeOrder 并复核")
        } else { check(false, "queryUsing 提前回空闲时仍可正常关阀") }

        ApiClient.postPaths = []
        ApiClient.failPost = false
        ApiClient.postResponses[usingPath] = idle
        ApiClient.postResponses[closePath] = #"{"success":false,"errorMessage":"订单已结束"}"#
        if case .closed = await CloudShower.close(snCode: "A", orderNo: "order-A", project: project) {
            check(ApiClient.postPaths == [usingPath, closePath],
                  "预检空闲后补发 closeOrder 若返回已结束文案仍正常收口")
        } else { check(false, "已结束文案应正常收口") }

        ApiClient.postPaths = []
        var sawCloseNetworkError = false
        ApiClient.onPost = {
            if ApiClient.postPaths.last == closePath && !sawCloseNetworkError {
                sawCloseNetworkError = true
                ApiClient.failPost = true
            }
        }
        ApiClient.postResponses[usingPath] = idle
        if case .unconfirmed = await CloudShower.close(snCode: "A", orderNo: "order-A", project: project) {
            check(true, "预检空闲时若补发 closeOrder 网络失败，保持未确认而非假关闭")
        } else { check(false, "预检空闲补发 closeOrder 断网不应判已关闭") }
        ApiClient.failPost = false
        ApiClient.onPost = nil
        ApiClient.postResponses.removeValue(forKey: usingPath)
        ApiClient.postResponses.removeValue(forKey: closePath)

        let stalePreDeduct = #"{"success":true,"errorCode":0,"data":{"consumeMoney":0,"preDeductMoney":5000,"preDeductMoneyAfter":5000}}"#
        let realSettled = #"{"success":true,"errorCode":0,"data":{"consumeMoney":186,"preDeductMoney":5000,"preDeductMoneyAfter":4814}}"#
        let realZeroConsume = #"{"success":true,"errorCode":0,"data":{"consumeMoney":0,"preDeductMoney":0,"preDeductMoneyAfter":0}}"#
        check(SettlementEngine.isUnsettledPreDeductResponse(stalePreDeduct), "识别 Issue #24 未结算全额预扣响应")
        check(!SettlementEngine.isUnsettledPreDeductResponse(realSettled), "已真实扣费账单不被误拦")
        check(!SettlementEngine.isUnsettledPreDeductResponse(realZeroConsume), "真实零消费不被误拦")

        // Issue #28：downRate 慢响应（+5.5s）后确认轮询仍应独立拥有完整预算
        final class FakeClock: @unchecked Sendable {
            private let lock = NSLock()
            private var value = Date(timeIntervalSince1970: 1_000)
            func now() -> Date { lock.lock(); defer { lock.unlock() }; return value }
            func advance(_ seconds: TimeInterval) { lock.lock(); defer { lock.unlock() }; value = value.addingTimeInterval(seconds) }
        }
        let ratePath = "/order/tcpDevice/downRate/rateOrder"
        let resultPath = "/order/tcpDevice/query/downRateResult"
        let waiting = #"{"success":true,"errorCode":1,"errorMessage":"网络通讯慢,请稍后再试","data":null}"#
        let openedResp = #"{"success":true,"errorCode":0,"errorMessage":"成功","data":{"deviceSnCode":"A","orderNo":"slow-open-1","state":1,"result":0}}"#

        let clock1 = FakeClock()
        var resultReads = 0
        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath] = idle
        ApiClient.postResponses[ratePath] = idle
        ApiClient.postResponses[resultPath] = waiting
        ApiClient.onPost = {
            if ApiClient.postPaths.last == ratePath {
                clock1.advance(5.5)
            } else if ApiClient.postPaths.last == resultPath {
                resultReads += 1
                if resultReads == 2 { ApiClient.postResponses[resultPath] = openedResp }
            }
        }
        if case let .opened(orderNo, _, _, _) = await CloudShower.open(
            snCode: "A",
            budgetMs: 6_000,
            project: project,
            pollPause: { clock1.advance(0.7) },
            clock: { clock1.now() }
        ) {
            check(orderNo == "slow-open-1" && resultReads == 2,
                  "downRate 慢响应后确认轮询仍独立计时并在第 2 轮确认开阀")
        } else { check(false, "downRate 慢响应不应导致第 1 轮后即超时放弃") }

        // 轮询始终未确认时，兜底查询 queryUsing 若已生成本人订单则直接恢复
        let clock2 = FakeClock()
        var fallbackQueries = 0
        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath] = idle
        ApiClient.postResponses[ratePath] = idle
        ApiClient.postResponses[resultPath] = waiting
        ApiClient.onPost = {
            if ApiClient.postPaths.last == usingPath && ApiClient.postPaths.contains(resultPath) {
                fallbackQueries += 1
                ApiClient.postResponses[usingPath] = #"{"success":false,"errorCode":307,"data":{"snCode":"A","orderNo":"fallback-open-1","isOwner":true}}"#
            }
        }
        if case let .opened(orderNo, _, _, _) = await CloudShower.open(
            snCode: "A",
            budgetMs: 12_000,
            project: project,
            pollPause: { clock2.advance(0.7) },
            clock: { clock2.now() }
        ) {
            check(orderNo == "fallback-open-1" && fallbackQueries == 1,
                  "downRateResult 全程未就绪时由 queryUsing 兜底确认开阀")
        } else { check(false, "queryUsing 已见本人订单时应兜底返回 opened") }

        // 轮询与兜底均未确认时返回 unconfirmed
        let clock3 = FakeClock()
        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath] = idle
        ApiClient.postResponses[ratePath] = idle
        ApiClient.postResponses[resultPath] = waiting
        ApiClient.onPost = nil
        if case .unconfirmed = await CloudShower.open(
            snCode: "A",
            budgetMs: 12_000,
            project: project,
            pollPause: { clock3.advance(0.7) },
            clock: { clock3.now() }
        ) {
            check(ApiClient.postPaths.filter { $0 == resultPath }.count == 12 &&
                  ApiClient.postPaths.filter { $0 == usingPath }.count == 2,
                  "轮询与兜底均未确认时返回 unconfirmed 而非 failed")
        } else { check(false, "轮询与兜底均未确认时应返回 unconfirmed") }

        ApiClient.onPost = nil
        ApiClient.postResponses.removeValue(forKey: usingPath)
        ApiClient.postResponses.removeValue(forKey: ratePath)
        ApiClient.postResponses.removeValue(forKey: resultPath)

        // Issue #24 边缘路径：恢复时 queryUsing 提前回空闲，再核对 consumeOrder/result/query
        let currentProject = ProjectAuthContext(projectId: "89", accountId: "12", owner: "1:88:11",
                                                generation: Session.shared.requestGeneration)
        let consumePath = "/order/consumeOrder/result/query"
        ActiveOrderStore.upsert(ActiveOrderRecord(snCode: "A", orderNo: "order-a", deviceName: "A",
                                                  deviceMac: "A", deviceEmoji: "🚿", preDeduct: 5))
        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath] = idle
        ApiClient.postResponses[consumePath] = stalePreDeduct
        if case let .resumed(orderNo, _) = await CloudShower.open(
            snCode: "A", allowNewOrder: false, expectedOrderNo: "order-a", project: currentProject
        ) {
            check(orderNo == "order-a" && ActiveOrderStore.find("A") != nil,
                  "恢复时 queryUsing 提前空闲但仍未结算预扣，继续恢复且不删本地记录")
        } else { check(false, "未结算预扣时应继续恢复原订单") }

        var consumeFailed = false
        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath] = idle
        ApiClient.postResponses.removeValue(forKey: consumePath)
        ApiClient.onPost = {
            if ApiClient.postPaths.last == consumePath && !consumeFailed {
                consumeFailed = true
                ApiClient.failPost = true
            }
        }
        if case .failed = await CloudShower.open(
            snCode: "A", allowNewOrder: false, expectedOrderNo: "order-a", project: currentProject
        ) {
            check(ActiveOrderStore.find("A") != nil,
                  "恢复核对结算接口网络失败时保留本地活跃订单")
        } else { check(false, "结算核对网络异常不应误判已结束") }
        ApiClient.failPost = false
        ApiClient.onPost = nil

        // 过期会话的 ProjectAuthContext 绝不能将核对结果当作已结算并删除本地活跃订单
        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath] = idle
        ApiClient.postResponses[consumePath] = stalePreDeduct
        if case .failed = await CloudShower.open(
            snCode: "A", allowNewOrder: false, expectedOrderNo: "order-a", project: project
        ) {
            check(ActiveOrderStore.find("A") != nil,
                  "会话代次过期的恢复核对不误删本地活跃订单")
        } else { check(false, "会话过期时恢复核对不应返回已恢复") }

        ApiClient.postPaths = []
        ApiClient.postResponses[usingPath] = idle
        ApiClient.postResponses[consumePath] = realSettled
        if case .failed = await CloudShower.open(
            snCode: "A", allowNewOrder: false, expectedOrderNo: "order-a", project: currentProject
        ) {
            check(ActiveOrderStore.find("A") == nil,
                  "恢复核对确认已结算后清理本地活跃订单")
        } else { check(false, "已结算订单恢复时应提示结束并清理") }
        ActiveOrderStore.remove("A")
        ApiClient.postResponses.removeValue(forKey: usingPath)
        ApiClient.postResponses.removeValue(forKey: consumePath)
    }
}
