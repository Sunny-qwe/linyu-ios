import Foundation
import UIKit
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

/// 管理 iOS 17.0+ 实时活动与灵动岛生命周期（仅主程序调用，不进入扩展目标）。
/// 使用 `pushType: nil` 纯本地更新，兼容自签安装环境，无需 APNs 推送证书。
@MainActor
final class WaterLiveActivityManager {
    static let shared = WaterLiveActivityManager()

    private var pending: (plan: WaterLiveActivityPlan?, force: Bool)?
    private var syncTask: Task<Void, Never>?
    private var lastAppliedPlan: WaterLiveActivityPlan?
    private var hasAppliedOnce = false

    private init() {}

    func sync(snapshot: WidgetSnapshot, force: Bool = false) {
        #if canImport(ActivityKit) && os(iOS)
        guard #available(iOS 17.0, *) else { return }
        let desired = WaterLiveActivityPolicy.resolve(snapshot)
        if !force && hasAppliedOnce && desired == lastAppliedPlan && pending == nil {
            return
        }
        pending = (desired, force)
        guard syncTask == nil else { return }
        syncTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while let next = self.pending {
                self.pending = nil
                await self.apply(next.plan, force: next.force)
            }
            self.syncTask = nil
        }
        #endif
    }

    func endAll() {
        sync(snapshot: WidgetSnapshot(), force: true)
    }

    #if canImport(ActivityKit) && os(iOS)
    @available(iOS 17.0, *)
    private func apply(_ plan: WaterLiveActivityPlan?, force: Bool) async {
        let existing = Activity<WaterLiveActivityAttributes>.activities

        guard let plan else {
            for activity in existing {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            lastAppliedPlan = nil
            hasAppliedOnce = true
            return
        }

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            for activity in existing {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            lastAppliedPlan = nil
            hasAppliedOnce = true
            return
        }

        let match = existing.first {
            $0.attributes.owner == plan.owner &&
                ($0.activityState == .active || $0.activityState == .stale)
        }
        for activity in existing where activity.id != match?.id {
            await activity.end(nil, dismissalPolicy: .immediate)
        }

        let startDate = Date(timeIntervalSince1970: max(0, Double(plan.state.startedAtMs) / 1000))
        let staleDate = startDate.addingTimeInterval(4 * 3600)
        let content = ActivityContent(state: plan.state, staleDate: staleDate)

        if let match {
            if match.activityState == .stale || match.content.state != plan.state {
                await match.update(content)
            }
            lastAppliedPlan = plan
            hasAppliedOnce = true
            return
        }

        // iOS 不允许在后台发起新的 Live Activity；留待下次回到前台同步时补建
        guard UIApplication.shared.applicationState != .background else {
            lastAppliedPlan = nil
            hasAppliedOnce = false
            return
        }

        do {
            _ = try Activity<WaterLiveActivityAttributes>.request(
                attributes: WaterLiveActivityAttributes(owner: plan.owner),
                content: content,
                pushType: nil
            )
            lastAppliedPlan = plan
            hasAppliedOnce = true
        } catch {
            lastAppliedPlan = nil
            hasAppliedOnce = false
            AppLog.shared.w("启动实时活动失败：\(error.localizedDescription)")
        }
    }
    #endif
}
