import Foundation

/// A user-facing stage reported by a real model operation. No duration or percentage is estimated.
public enum BackgroundActivityStage: String, Equatable, Sendable {
    case checking, preparing, downloading, validating, installing, syncing, waiting

    public var label: String {
        switch self {
        case .checking: "检查"
        case .preparing: "准备"
        case .downloading: "下载"
        case .validating: "校验"
        case .installing: "安装"
        case .syncing: "同步"
        case .waiting: "等待"
        }
    }
}

public struct BackgroundActivityItem: Identifiable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var detail: String
    public var stage: BackgroundActivityStage

    public init(id: String, title: String, detail: String, stage: BackgroundActivityStage) {
        self.id = id
        self.title = title
        self.detail = detail
        self.stage = stage
    }
}

public struct BackgroundActivitySnapshot: Equatable, Sendable {
    public var items: [BackgroundActivityItem]
    public var count: Int { items.count }
    public var primary: BackgroundActivityItem? { items.first }

    public init(items: [BackgroundActivityItem]) {
        self.items = items
    }
}

/// An identity-gated success message. A view may schedule dismissal without an old timer clearing a newer message.
public struct TransientOperationStatus: Identifiable, Equatable, Sendable {
    public let id: Int
    public let message: String

    public init(id: Int, message: String) {
        self.id = id
        self.message = message
    }
}

@MainActor
public enum BackgroundActivityProjection {
    public static func make(
        installations: InstallationModel,
        externalInstallations: ExternalInstallationCoordinator,
        githubSync: GitHubSkillSyncModel,
        skillCheckouts: LocalSkillCheckoutModel,
        externalSources: [String: BackgroundActivityItem]
    ) -> BackgroundActivitySnapshot {
        var items: [BackgroundActivityItem] = []

        if installations.isBusy {
            let stage: BackgroundActivityStage = switch installations.phase {
            case .preparing: .preparing
            case .compiling: .validating
            case .downloading: .downloading
            case .installing: .installing
            default: .checking
            }
            let detail = switch installations.phase {
            case .preparing, .compiling, .downloading, .installing:
                installations.status.isEmpty ? "正在处理安装" : installations.status
            default:
                "正在检查本机安装记录和云端更新"
            }
            items.append(.init(
                id: "cloud-installation",
                title: "云端安装与更新",
                detail: detail,
                stage: stage
            ))
        }
        if let activity = externalInstallations.activity {
            items.append(activity)
        }
        if let activity = externalInstallations.checkoutActivity {
            items.append(activity)
        }
        if externalInstallations.activity == nil, externalInstallations.checkoutActivity == nil,
           let activity = externalInstallations.automaticUpdateActivity {
            items.append(activity)
        }
        if githubSync.isSyncing || !githubSync.syncingAssetIDs.isEmpty {
            let count = githubSync.syncingAssetIDs.count
            let fallback = count > 0 ? "正在同步 \(count) 个 Skill" : "正在检查关联的 GitHub 上游"
            items.append(.init(
                id: "github-sync",
                title: "GitHub 同步",
                detail: githubSync.activityDetail.isEmpty ? fallback : githubSync.activityDetail,
                stage: githubSync.activityStage
            ))
        }
        if externalInstallations.metadataSync.isSyncing {
            items.append(.init(
                id: "external-metadata-sync",
                title: "云端引用元数据",
                detail: "正在同步来源、版本和指纹，不上传 Skill 内容",
                stage: .syncing
            ))
        }
        if var activity = skillCheckouts.activity {
            if skillCheckouts.queuedOperationCount > 1 {
                activity.detail += " · 队列共 \(skillCheckouts.queuedOperationCount) 项"
            }
            items.append(activity)
        }
        items.append(contentsOf: externalSources.values.sorted { $0.id < $1.id })

        if let waiting = installations.waitingStatus {
            items.append(.init(id: "cloud-installation-waiting", title: "云端安装", detail: waiting, stage: .waiting))
        }
        if let waiting = externalInstallations.waitingStatus {
            items.append(.init(id: "external-installation-waiting", title: "外部来源安装", detail: waiting, stage: .waiting))
        }
        return BackgroundActivitySnapshot(items: items)
    }
}

public extension AppModel {
    var backgroundActivitySnapshot: BackgroundActivitySnapshot {
        BackgroundActivityProjection.make(
            installations: installations,
            externalInstallations: externalInstallations,
            githubSync: githubSync,
            skillCheckouts: skillCheckouts,
            externalSources: externalSourceActivities
        )
    }

    func updateExternalSourceActivity(id: String, activity: BackgroundActivityItem?) {
        externalSourceActivities[id] = activity
    }
}
