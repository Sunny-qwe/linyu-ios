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

    var onFallbackToNotification: (() -> Void)?

    private var pending: (plan: WaterLiveActivityPlan?, force: Bool)?
    private var syncTask: Task<Void, Never>?
    private var lastAppliedPlan: WaterLiveActivityPlan?
    private var hasAppliedOnce = false
    private var lastRequestFailed = false

    private init() {}

    /// 实时活动是否正承载当前账号的「正在使用」状态（用于避免与普通通知重复）。
    func isCoveringInUse(owner: String) -> Bool {
        #if canImport(ActivityKit) && os(iOS)
        guard #available(iOS 17.0, *), !owner.isEmpty else { return false }
        let enabled = ActivityAuthorizationInfo().areActivitiesEnabled
        let hasActive = Activity<WaterLiveActivityAttributes>.activities.contains {
            $0.attributes.owner == owner &&
                ($0.activityState == .active || $0.activityState == .stale)
        }
        return NotificationPolicy.shouldSuppressInUseNotification(
            liveActivitySupported: true,
            activitiesEnabled: enabled,
            hasActiveActivity: hasActive,
            inForeground: UIApplication.shared.applicationState != .background,
            lastRequestFailed: lastRequestFailed
        )
        #else
        return false
        #endif
    }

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
            lastRequestFailed = false
            hasAppliedOnce = true
            return
        }

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            for activity in existing {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            lastAppliedPlan = nil
            lastRequestFailed = false
            hasAppliedOnce = true
            onFallbackToNotification?()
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
            lastRequestFailed = false
            hasAppliedOnce = true
            AppNotifications.shared.clearAllInUse()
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
            lastRequestFailed = false
            hasAppliedOnce = true
            AppNotifications.shared.clearAllInUse()
        } catch {
            lastAppliedPlan = nil
            lastRequestFailed = true
            hasAppliedOnce = false
            AppLog.shared.w("启动实时活动失败：\(error.localizedDescription)")
            onFallbackToNotification?()
        }
    }
    #endif
}
