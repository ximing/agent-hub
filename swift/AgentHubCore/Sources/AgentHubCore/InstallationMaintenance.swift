import Foundation

public struct MaintenanceItem: Sendable, Equatable {
    public var id: String
    public var slug: String
    public var outcome: String
    public var message: String
    public var errorCode: String?
    public var receiptPending: Bool

    public init(id: String, slug: String, outcome: String, message: String, errorCode: String? = nil, receiptPending: Bool) {
        self.id = id
        self.slug = slug
        self.outcome = outcome
        self.message = message
        self.errorCode = errorCode
        self.receiptPending = receiptPending
    }
}

public struct MaintenanceReport: Sendable, Equatable {
    public var items: [MaintenanceItem]
    /// The ledger or recovery material could not be read. Callers must not apply, prune or mutate.
    public var closed: Bool

    public init(items: [MaintenanceItem], closed: Bool) {
        self.items = items
        self.closed = closed
    }
}

/// Finishes an admitted install that stopped before its intent or receipt was acknowledged.
/// Pinned versions and an unchanged Head still finish. This path does not compile or download.
public enum InstallationMaintenance {
    public static let receiptDeliveredMessage = "已确认安装结果，未重新下载。"
    public static let receiptWaitingMessage = "安装已保存，等待确认结果"
    public static let unreadableMessage = "恢复材料无法读取"

    @MainActor
    public static func finishPending(identity: ManagedInstallationIdentity, services: HostedInstallationServices,
                                     client: any HostedInstallationClient, hooks: HostedInstallationHooks,
                                     authorization: OperationAuthorization?) async throws -> MaintenanceReport {
        if let authorization { try await authorization.checkpoint() }
        try await hooks.check()
        let needsRecovery: Bool
        do {
            needsRecovery = try await services.managedStore.hasPendingRecovery(identity: identity)
        } catch {
            return closed(identity)
        }
        let intents: [InstallationIntent]
        do {
            intents = try await services.workflowStore.intents(service: identity.serviceURL, accountID: identity.accountID, deviceID: identity.deviceID)
        } catch {
            return closed(identity)
        }
        var items: [MaintenanceItem] = []
        if needsRecovery {
            if let authorization { try await authorization.checkpoint() }
            try await hooks.check()
            let actionable = intents.compactMap { intent -> (InstallationIntent, ManagedInstallationAuthorization)? in
                guard let home = intent.homePath else { return nil }
                guard let authority = try? ManagedInstallationAuthorization(home: URL(fileURLWithPath: home, isDirectory: true), product: intent.product,
                    projectDirectory: intent.projectPath.map { URL(fileURLWithPath: $0, isDirectory: true) },
                    configurationRoot: intent.configurationPath.map { URL(fileURLWithPath: $0, isDirectory: true) }) else { return nil }
                return (intent, authority)
            }
            // Pending recovery without a saved home is incomplete. Do not guess a directory or continue.
            if actionable.isEmpty { return unfinished(identity, items: items) }
            var failed = false
            for (intent, authority) in actionable {
                if let authorization { try await authorization.checkpoint() }
                try await hooks.check()
                do {
                    _ = try await services.installer.recover(identity: identity, authorization: authority, access: services.access())
                    try await hooks.check()
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    failed = true
                    items.append(MaintenanceItem(id: intent.installationID ?? intent.id, slug: intent.slug, outcome: "failed",
                        message: "恢复未完成。", errorCode: "RECOVERY_REQUIRED", receiptPending: false))
                }
            }
            if failed { return MaintenanceReport(items: items, closed: true) }
            let stillPending: Bool
            do { stillPending = try await services.managedStore.hasPendingRecovery(identity: identity) }
            catch { return closed(identity) }
            if stillPending { return unfinished(identity, items: items) }
        }
        let records: [ManagedInstallationRecord]
        do {
            records = try await services.managedStore.records(identity: identity)
        } catch {
            return closed(identity)
        }
        var pending = intents
        for record in records where record.receiptPending {
            guard case .hubRevision = record.origin else { continue }
            if let authorization { try await authorization.checkpoint() }
            try await hooks.check()
            var intent = intentForReceipt(record: record, identity: identity, pending: &pending, services: services)
            if intent.pendingReceipt == nil {
                intent.installationID = record.id
                intent.pendingReceipt = HostedInstallationEngine.pendingReceipt(record: record, services: services)
                do {
                    try await services.workflowStore.save(intent)
                } catch {
                    return MaintenanceReport(items: items + [MaintenanceItem(id: record.id, slug: record.slug, outcome: "failed",
                        message: unreadableMessage, errorCode: "RECOVERY_REQUIRED", receiptPending: true)], closed: true)
                }
                try await hooks.check()
            }
            do {
                try await HostedInstallationEngine.deliverReceipt(intent: &intent, identity: identity, client: client, services: services, hooks: hooks)
                items.append(MaintenanceItem(id: record.id, slug: record.slug, outcome: "updated", message: receiptDeliveredMessage,
                    receiptPending: false))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                items.append(MaintenanceItem(id: record.id, slug: record.slug, outcome: "receiptPending", message: receiptWaitingMessage,
                    receiptPending: true))
            }
        }
        return MaintenanceReport(items: items, closed: false)
    }

    private static func closed(_ identity: ManagedInstallationIdentity) -> MaintenanceReport {
        MaintenanceReport(items: [MaintenanceItem(id: identity.accountID, slug: "*", outcome: "failed", message: unreadableMessage,
            errorCode: "RECOVERY_REQUIRED", receiptPending: false)], closed: true)
    }

    private static func unfinished(_ identity: ManagedInstallationIdentity, items: [MaintenanceItem]) -> MaintenanceReport {
        MaintenanceReport(items: items + [MaintenanceItem(id: identity.accountID, slug: "*", outcome: "failed", message: "恢复未完成。",
            errorCode: "RECOVERY_REQUIRED", receiptPending: false)], closed: true)
    }

    private static func intentForReceipt(record: ManagedInstallationRecord, identity: ManagedInstallationIdentity,
                                         pending: inout [InstallationIntent], services: HostedInstallationServices) -> InstallationIntent {
        if let index = pending.firstIndex(where: {
            $0.bindingID == record.bindingID && $0.assetID == record.assetID && $0.product == record.product
                && $0.projectPath == record.projectDirectory?.path
        }) {
            pending[index].installationID = record.id
            return pending[index]
        }
        let created = InstallationIntent(id: services.makeUUID().uuidString, service: identity.serviceURL, accountID: identity.accountID,
            deviceID: identity.deviceID, assetID: record.assetID, assetName: record.assetName, slug: record.slug, product: record.product,
            projectPath: record.projectDirectory?.path, automaticUpdates: record.automaticUpdates, pinnedRevisionID: record.revisionID,
            projectID: nil, localInstanceID: identity.deviceID, deviceProjectID: nil, mappingGeneration: "0",
            profileID: services.makeUUID().uuidString, bindingID: record.bindingID, createKey: services.idempotencyKey(),
            installationID: record.id, subscriptionUncertain: false, pendingReceipt: nil,
            homePath: record.homeDirectory.path, configurationPath: record.configurationRoot.path)
        pending.append(created)
        return created
    }
}
