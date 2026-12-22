import Foundation

/// 灵动岛与锁屏实时活动（Live Activity）的共享状态。
/// 纯 Foundation 模型，确保可在 macOS 回归测试与小组件扩展中直接编译。
struct WaterLiveActivityState: Codable, Hashable, Sendable {
    var snCode: String
    var deviceName: String
    var startedAtMs: Int64
    var preDeduct: Double
    var isStopping: Bool
    var runningCount: Int
    var stopURLString: String?
    var homeURLString: String
}

struct WaterLiveActivityPlan: Equatable, Sendable {
    let owner: String
    let state: WaterLiveActivityState
}

enum WaterLiveActivityPolicy {
    /// 根据当前快照计算实时活动的目标状态：
    /// - 未登录、无进行中订单、或开阀时间戳无效 → 返回 nil（结束所有实时活动）
    /// - 单台进行中 → 展示短设备名、计时、预扣金额与「结束用水」按钮（关闭中隐藏按钮）
    /// - 多台同时进行中 → 展示最早开始时间与数量，不提供猜测式关阀按钮，点按回首页
    static func resolve(_ snapshot: WidgetSnapshot) -> WaterLiveActivityPlan? {
        guard !snapshot.owner.isEmpty else { return nil }
        let running = snapshot.devices
            .filter { $0.running && $0.startedAt > 0 }
            .sorted { lhs, rhs in
                if lhs.startedAt != rhs.startedAt { return lhs.startedAt < rhs.startedAt }
                return lhs.id < rhs.id
            }
        guard let earliest = running.first else { return nil }

        let isStopping = snapshot.busy && (snapshot.message?.contains("关闭") == true)

        if running.count >= 2 {
            let homeURLString = WidgetCommand.url(.home, snapshot: snapshot, device: nil).absoluteString
            return WaterLiveActivityPlan(
                owner: snapshot.owner,
                state: WaterLiveActivityState(
                    snCode: "__multi__",
                    deviceName: "\(running.count) 台设备正在用水",
                    startedAtMs: earliest.startedAt,
                    preDeduct: 0,
                    isStopping: isStopping,
                    runningCount: running.count,
                    stopURLString: nil,
                    homeURLString: homeURLString
                )
            )
        }

        let showerURLString = WidgetCommand.url(.shower, snapshot: snapshot, device: earliest).absoluteString
        let rawName = earliest.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = rawName.isEmpty ? "热水器" : rawName
        let stopURLString = isStopping
            ? nil
            : WidgetCommand.url(.stop, snapshot: snapshot, device: earliest).absoluteString

        return WaterLiveActivityPlan(
            owner: snapshot.owner,
            state: WaterLiveActivityState(
                snCode: earliest.id,
                deviceName: displayName,
                startedAtMs: earliest.startedAt,
                preDeduct: earliest.preDeduct,
                isStopping: isStopping,
                runningCount: 1,
                stopURLString: stopURLString,
                homeURLString: showerURLString
            )
        )
    }
}

#if canImport(ActivityKit) && os(iOS)
import ActivityKit

@available(iOS 16.2, *)
struct WaterLiveActivityAttributes: ActivityAttributes {
    typealias ContentState = WaterLiveActivityState
    let owner: String
}
#endif
