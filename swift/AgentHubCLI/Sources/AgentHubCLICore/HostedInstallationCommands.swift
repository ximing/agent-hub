import AgentHubContract
import AgentHubCore
import ArgumentParser
import Foundation

// T6 wiring: these commands are registered in `CLICommandExtensions.installations`.
// `installations update` keeps the slug array. `--detailed` is the object. `installations check` keeps its array and exit 5.
// There is no hosted uninstall and no launchd watch here.

struct InstallHostedCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "install", abstract: "正式安装 hosted Skill。使用 CLI 自己的登录，不读取 App 登录，也不安装后台服务。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("asset-id")) var assetID: String
    @Option var agent: [String] = []
    @Option var scope: String
    @Option var project: String?
    @Option(name: .customLong("automatic-updates")) var automaticUpdates: String?
    @Flag(name: .customLong("replace-selected")) var replaceSelected = false
    var values: [String: String] {
        var result = ["asset-id": assetID, "scope": scope]
        if let project { result["project"] = project }
        if let automaticUpdates { result["automatic-updates"] = automaticUpdates }
        return result
    }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let products = try hostedProducts(agent)
        let projectDirectory = try hostedProjectDirectory(scope: scope, project: project)
        let updates = try hostedAutomaticUpdates(automaticUpdates)
        let policy: ManagedSkillReplacePolicy = replaceSelected ? .replaceSelectedDirectory : .preserveUnmanaged
        let context = pluginContext(invocation)
        do {
            _ = try HostedInstallationEngine.destinations(products: products, home: context.home, projectDirectory: projectDirectory, replacePolicy: policy)
        } catch {
            throw mapHostedInstallationError(error)
        }
        let client = try await cliHubClient(invocation, session: session)
        let identity = try await hostedIdentity(invocation, client: client)
        let asset: Asset
        do { asset = try await client.asset(id: assetID) } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
        guard case .known(.skill) = asset.kind else {
            throw CLIFailure(exitCode: 7, errorCode: "UNSUPPORTED", message: "当前正式安装支持 Skill。这个类型尚没有已验证的原生安装能力。", details: .null)
        }
        return try await HostedCLI.install(invocation: invocation, session: session, client: client, identity: identity, asset: asset,
            products: products, projectDirectory: projectDirectory, automaticUpdates: updates, replacePolicy: policy, context: context)
    }
}

struct ListInstallationsCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "读取本机安装台账。能看见记录不等于可以修改。")
    @OptionGroup var globals: GlobalOptions
    @Option var origin: String?
    @Option var agent: String?
    @Option var scope: String?
    @Option var account: String?
    var values: [String: String] { ["origin": origin, "agent": agent, "scope": scope, "account": account].compactMapValues { $0 } }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let rows = try await hostedRows(invocation).filter { row in
            if let origin, row.origin != origin { return false }
            if let agent, row.agent != agent { return false }
            if let scope, !hostedScopeMatches(scope, row: row) { return false }
            if let account, row.accountID != account { return false }
            return true
        }
        return try finish(invocation, value: rows, text: "\(rows.count) 项安装。")
    }
}

struct GetInstallationCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "读取一条本机安装记录。")
    @OptionGroup var globals: GlobalOptions
    @Option var id: String
    var values: [String: String] { ["id": id] }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        guard let row = try await hostedRows(invocation).first(where: { $0.id == id }) else {
            throw CLIFailure.usage("installation was not found")
        }
        return try finish(invocation, value: row, text: "\(row.slug) \(row.status) \(row.path)")
    }
}

struct ConfigureInstallationCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "configure", abstract: "打开或关闭一条安装的自动更新。单次替换不会被记成偏好。")
    @OptionGroup var globals: GlobalOptions
    @Option var id: String
    @Option(name: .customLong("automatic-updates")) var automaticUpdates: String
    var values: [String: String] { ["id": id, "automatic-updates": automaticUpdates] }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let enabled = try hostedAutomaticUpdates(automaticUpdates)
        let context = pluginContext(invocation)
        let client = try await cliHubClient(invocation, session: session)
        let identity = try await hostedIdentity(invocation, client: client)
        let store = ManagedInstallationStore(directory: context.installationDirectory)
        let hostedRecord = try await store.records(identity: identity).first(where: { $0.id == id })
        let localExternal = try await store.records(identity: .localOnly).first { candidate in
            candidate.id == id && { if case .externalPlugin = candidate.origin { true } else { false } }()
        }
        guard let record = hostedRecord ?? localExternal else {
            throw CLIFailure.usage("installation was not found for this account and device")
        }
        if record.origin == .hubCheckout {
            try await store.setAutomaticUpdates(id: id, identity: identity, enabled: enabled)
        } else if case .externalPlugin = record.origin {
            guard ExternalLifecycle.mayManage(record, serviceURL: identity.serviceURL, accountID: identity.accountID, deviceID: identity.deviceID) else {
                throw CLIFailure(exitCode: 5, errorCode: "EXTERNAL_WRITE_CONFLICT", message: "安装记录不属于当前服务、账户或这台 Mac。", details: .null)
            }
            try await ExternalInstallationDispatch.configureKnown(record, enabled: enabled, context: context)
        } else {
            try await HostedCLI.configure(record: record, enabled: enabled, client: client, context: context, check: {})
        }
        return try finish(invocation, value: ["id": id, "automaticUpdates": enabled ? "true" : "false"], text: enabled ? "已开启自动更新。" : "已固定当前版本。")
    }
}

struct ReviewInvocationCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "review", abstract: "检查调用方式标记。只写审阅文件，不发布、不安装。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("asset-id")) var assetID: String
    @Option var agent: [String] = []
    @Option var scope: String
    @Option var project: String?
    @Option(name: .customLong("automatic-updates")) var automaticUpdates: String?
    @Flag(name: .customLong("replace-selected")) var replaceSelected = false
    @Option var output: String?
    var values: [String: String] {
        var result = ["asset-id": assetID, "agent": agent.joined(separator: ","), "scope": scope]
        if let project { result["project"] = project }
        if let automaticUpdates { result["automatic-updates"] = automaticUpdates }
        if let output { result["output"] = output }
        return result
    }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let products = try hostedProducts(agent)
        let projectDirectory = try hostedProjectDirectory(scope: scope, project: project)
        let updates = try hostedAutomaticUpdates(automaticUpdates)
        let policy: ManagedSkillReplacePolicy = replaceSelected ? .replaceSelectedDirectory : .preserveUnmanaged
        let context = pluginContext(invocation)
        let client = try await cliHubClient(invocation, session: session)
        let identity = try await hostedIdentity(invocation, client: client)
        let asset = try await client.asset(id: assetID)
        let report = try await HostedCLI.review(invocation: invocation, client: client, identity: identity, asset: asset, products: products,
            projectDirectory: projectDirectory, automaticUpdates: updates, replacePolicy: policy, context: context, output: output)
        return try finish(invocation, value: report, text: report.repairRequired ? "需要确认调用方式修正：\(report.reviewPath ?? "")" : "没有需要确认的调用方式修正。")
    }
}

struct RepairInvocationCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "repair-invocation", abstract: "确认后发布调用方式修正并安装。没有 --confirm 不会上传。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("review-file")) var reviewFile: String
    @Flag var confirm = false
    @Flag(name: .customLong("replace-selected")) var replaceSelected = false
    var values: [String: String] { ["review-file": reviewFile] }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        guard confirm else { throw CLIFailure.usage("repair-invocation 需要 --confirm。未上传，也未安装。") }
        let context = pluginContext(invocation)
        let document = try hostedRead(InvocationRepairDocument.self, path: reviewFile)
        let client = try await cliHubClient(invocation, session: session)
        let identity = try await hostedIdentity(invocation, client: client)
        try hostedMatchesReview(document: document, identity: identity)
        return try await HostedCLI.repair(invocation: invocation, session: session, client: client, identity: identity, document: document,
            replacePolicy: replaceSelected ? .replaceSelectedDirectory : .preserveUnmanaged, context: context)
    }
}

struct ResolveSubscriptionsCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "resolve-subscriptions", abstract: "确认后只解除审阅过的本机旧订阅，然后继续安装。没有 --confirm 不会修改。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("review-file")) var reviewFile: String
    @Flag var confirm = false
    @Flag(name: .customLong("replace-selected")) var replaceSelected = false
    var values: [String: String] { ["review-file": reviewFile] }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        guard confirm else { throw CLIFailure.usage("resolve-subscriptions 需要 --confirm。未修改订阅，也未安装。") }
        let context = pluginContext(invocation)
        let document = try hostedRead(LegacySubscriptionDocument.self, path: reviewFile)
        let client = try await cliHubClient(invocation, session: session)
        let identity = try await hostedIdentity(invocation, client: client)
        guard document.service == identity.serviceURL, document.accountID == identity.accountID, document.deviceID == identity.deviceID else {
            throw CLIFailure.usage("审阅文件不属于当前服务、账户或这台 Mac。")
        }
        return try await HostedCLI.resolve(invocation: invocation, session: session, client: client, identity: identity, document: document,
            replacePolicy: replaceSelected ? .replaceSelectedDirectory : .preserveUnmanaged, context: context)
    }
}

struct InstallationRow: Codable, Equatable, Sendable {
    var id: String
    var slug: String
    var path: String
    var centralPath: String?
    var status: String
    var automaticUpdates: Bool
    var revisionID: String
    var origin: String
    var agent: String
    var scope: String
    var accountID: String
}

struct InstallationUpdateItem: Codable, Equatable, Sendable {
    var id: String
    var slug: String
    var origin: String
    var outcome: String
    var receiptPending: Bool
    var errorCode: String?
    var message: String?
}

struct InstallationUpdateReport: Codable, Equatable, Sendable {
    var items: [InstallationUpdateItem]
    var updated: Int
    var skipped: Int
    var failed: Int
    var receiptPending: Int
}

struct InvocationReviewReport: Codable, Equatable, Sendable {
    var repairRequired: Bool
    var assetID: String
    var baseHeadID: String?
    var findings: [String]
    var reviewPath: String?
}

private struct HostedInstallEnvelope: Encodable {
    var items: [HostedAgentInstallItem]
    var installed: Bool
    var receiptPending: Bool
}

@MainActor
enum HostedCLI {
    static func install(invocation: Invocation, session: URLSession, client: HubAPIClient, identity: ManagedInstallationIdentity, asset: Asset,
                        products: [LocalAgentProduct], projectDirectory: URL?, automaticUpdates: Bool, replacePolicy: ManagedSkillReplacePolicy,
                        context: PluginCLIContext, completedItems: [HostedAgentInstallItem] = []) async throws -> CLIResult {
        let api = HubClientInstallationAPI(client)
        let services = try hostedServices(invocation, context: context)
        let state = HostedCLIMemory(installer: services.installer, store: services.managedStore)
        var items = completedItems
        let destinations = try HostedInstallationEngine.destinations(products: products, home: context.home, projectDirectory: projectDirectory, replacePolicy: replacePolicy)
        var stopped = false
        for (index, destination) in destinations.enumerated() {
            guard let product = destination.installProduct else { continue }
            let names = destination.products.map(\.rawValue)
            if index < items.count, items[index].status == "completed", items[index].installed, items[index].agents == names {
                continue
            }
            if stopped {
                items.append(HostedAgentInstallItem(agents: names, status: "pending", message: "前一项未完成，未开始。"))
                continue
            }
            state.reviewPath = nil
            let batch = HostedInstallationBatchDocument(products: destinations.flatMap { $0.products.map(\.rawValue) },
                completed: items.filter { $0.status == "completed" }, replacePolicy: hostedReplacePolicyName(replacePolicy))
            let hooks = hostedHooks(invocation, state: state, client: api, services: services, context: context, batch: batch)
            do {
                let authorization = try ManagedInstallationAuthorization(home: context.home, product: product, projectDirectory: projectDirectory)
                try await HostedInstallationEngine.requireServerCapability(client: api, product: product, scope: projectDirectory == nil ? "user" : "project", logicalRoot: authorization.logicalRoot)
                let current = try await api.asset(id: asset.id.raw)
                let inspection = try await HostedRepairWorkflow.reviewBeforeInstallation(asset: current, product: product,
                    projectPath: projectDirectory?.standardizedFileURL.path, automaticUpdates: automaticUpdates, client: api,
                    service: identity.serviceURL, accountID: identity.accountID, resolveDeviceID: { identity.deviceID },
                    workflowStore: services.workflowStore, onSelected: { _ in }, check: {})
                if let inspection, let review = inspection.review, let digest = inspection.archiveDigest {
                    let document = InvocationRepairDocument(service: identity.serviceURL, accountID: identity.accountID, deviceID: identity.deviceID,
                        assetID: asset.id.raw, baseHeadID: review.baseHeadID, product: product.rawValue,
                        projectPath: projectDirectory?.standardizedFileURL.path, automaticUpdates: automaticUpdates,
                        archiveDigest: digest, findings: inspection.findings, batch: batch)
                    let target = try reviewTarget(output: nil, fallbackDirectory: context.installationDirectory,
                        forbiddenRoot: destination.rootURL, fallbackName: "invocation-repair-\(asset.id.raw).json")
                    let url = try HostedRepairWorkflow.writeDocument(document, directory: target.directory, name: target.name)
                    state.reviewPath = url.path
                    items.append(HostedAgentInstallItem(agents: names, status: "pending", errorCode: "INVOCATION_REPAIR_REQUIRED",
                        message: "调用方式标记需要确认。已保存完整批次；运行 installations repair-invocation --review-file \(url.path) --confirm 后继续。本机 Skill 文件未改。",
                        reviewPath: url.path))
                    stopped = true
                    continue
                }
                var intent = try await HostedInstallationEngine.intentFor(asset: current, product: product, projectDirectory: projectDirectory,
                    automaticUpdates: automaticUpdates, identity: identity, homeDirectory: context.home, services: services, check: {})
                let result = try await HostedInstallationEngine.perform(intent: &intent, asset: current, client: api, identity: identity,
                    homeDirectory: context.home, replacePolicy: replacePolicy, services: services, hooks: hooks)
                items.append(HostedAgentInstallItem(agents: names, status: "completed", installed: result.installed, receiptPending: result.receiptPending,
                    installationID: result.installationID, entityPath: result.entityPath, message: result.status))
            } catch {
                let failure = mapHostedInstallationError(error, details: state.reviewPath.map { .object(["reviewPath": .string($0)]) } ?? .null)
                let pending = failure.errorCode == "TARGET_PATH_CONFLICT" || failure.errorCode == "INVOCATION_REPAIR_REQUIRED"
                var message = failure.message
                if failure.errorCode == "TARGET_PATH_CONFLICT", let path = state.reviewPath {
                    message += " 已保存完整批次；运行 installations resolve-subscriptions --review-file \(path) --confirm 后继续。"
                }
                items.append(HostedAgentInstallItem(agents: names, status: pending ? "pending" : "failed", errorCode: failure.errorCode,
                    message: message, reviewPath: state.reviewPath))
                stopped = true
            }
        }
        return try hostedInstallResult(invocation, items: items)
    }

    static func configure(record: ManagedInstallationRecord, enabled: Bool, client: HubAPIClient, context: PluginCLIContext, check: @escaping () throws -> Void) async throws {
        let api = HubClientInstallationAPI(client)
        let services = hostedServices(directory: context.installationDirectory, home: context.home, transport: rejectingTransport())
        try await HostedInstallationEngine.configureAutomaticUpdates(record: record, enabled: enabled, client: api, services: services, check: check)
    }

    static func review(invocation: Invocation, client: HubAPIClient, identity: ManagedInstallationIdentity, asset: Asset, products: [LocalAgentProduct],
                       projectDirectory: URL?, automaticUpdates: Bool, replacePolicy: ManagedSkillReplacePolicy,
                       context: PluginCLIContext, output: String?) async throws -> InvocationReviewReport {
        let api = HubClientInstallationAPI(client)
        let services = try hostedServices(invocation, context: context)
        let destinations = try HostedInstallationEngine.destinations(products: products, home: context.home, projectDirectory: projectDirectory, replacePolicy: replacePolicy)
        guard let destination = destinations.first, let product = destination.installProduct else { throw HostedInstallationRejection.emptySelection }
        let batch = HostedInstallationBatchDocument(products: destinations.flatMap { $0.products.map(\.rawValue) },
            replacePolicy: hostedReplacePolicyName(replacePolicy))
        let inspection = try await HostedRepairWorkflow.reviewBeforeInstallation(asset: asset, product: product,
            projectPath: projectDirectory?.standardizedFileURL.path, automaticUpdates: automaticUpdates, client: api, service: identity.serviceURL,
            accountID: identity.accountID, resolveDeviceID: { identity.deviceID }, workflowStore: services.workflowStore, onSelected: { _ in }, check: {})
        guard let review = inspection?.review, let digest = inspection?.archiveDigest else {
            return InvocationReviewReport(repairRequired: false, assetID: asset.id.raw, baseHeadID: inspection?.selectedRevisionID, findings: [], reviewPath: nil)
        }
        let document = InvocationRepairDocument(service: identity.serviceURL, accountID: identity.accountID, deviceID: identity.deviceID,
            assetID: asset.id.raw, baseHeadID: review.baseHeadID, product: product.rawValue, projectPath: projectDirectory?.standardizedFileURL.path,
            automaticUpdates: automaticUpdates, archiveDigest: digest, findings: inspection?.findings ?? [], batch: batch)
        let target = try reviewTarget(output: output, fallbackDirectory: context.installationDirectory, forbiddenRoot: destination.rootURL, fallbackName: "invocation-repair-\(asset.id.raw).json")
        let url = try HostedRepairWorkflow.writeDocument(document, directory: target.directory, name: target.name)
        return InvocationReviewReport(repairRequired: true, assetID: asset.id.raw, baseHeadID: review.baseHeadID, findings: document.findings, reviewPath: url.path)
    }

    static func repair(invocation: Invocation, session: URLSession, client: HubAPIClient, identity: ManagedInstallationIdentity, document: InvocationRepairDocument,
                       replacePolicy: ManagedSkillReplacePolicy, context: PluginCLIContext) async throws -> CLIResult {
        guard document.schema == 1, let product = LocalAgentProduct(rawValue: document.product) else { throw CLIFailure.usage("审阅文件无法识别。") }
        let projectDirectory = document.projectPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let api = HubClientInstallationAPI(client)
        let services = try hostedServices(invocation, context: context)
        let resume = try await hostedResumeSelection(product: product, batch: document.batch, requestedReplacePolicy: replacePolicy,
            home: context.home, projectDirectory: projectDirectory, assetID: document.assetID, automaticUpdates: document.automaticUpdates,
            identity: identity, services: services)
        let revision = try await api.revision(assetId: document.assetID, revisionId: document.baseHeadID)
        guard let offered = try HostedRepairWorkflow.offer(revision: revision, expectedRevisionID: document.baseHeadID, assetID: document.assetID,
            service: document.service, accountID: document.accountID), offered.1 == document.archiveDigest else {
            throw CLIFailure(exitCode: 4, errorCode: "CONFLICT", message: "审阅后的版本或源包已变化，未发布修正。", details: .null)
        }
        let updated = try await HostedRepairWorkflow.publish(review: offered.0, product: product, projectPath: document.projectPath, client: api,
            store: InvocationRepairStore(directory: context.installationDirectory), workflowStore: services.workflowStore,
            deviceID: identity.deviceID, makeUUID: { UUID() }, sleep: { try await ContinuousClock().sleep(for: $0) }, check: {})
        return try await install(invocation: invocation, session: session, client: client, identity: identity, asset: updated, products: resume.products,
            projectDirectory: projectDirectory, automaticUpdates: document.automaticUpdates, replacePolicy: resume.replacePolicy,
            context: context, completedItems: resume.completed)
    }

    static func resolve(invocation: Invocation, session: URLSession, client: HubAPIClient, identity: ManagedInstallationIdentity, document: LegacySubscriptionDocument,
                        replacePolicy: ManagedSkillReplacePolicy, context: PluginCLIContext) async throws -> CLIResult {
        guard document.schema == 1, let product = LocalAgentProduct(rawValue: document.product) else { throw CLIFailure.usage("审阅文件的 Agent 无法识别。") }
        let projectDirectory = document.projectPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let services = try hostedServices(invocation, context: context)
        let resume = try await hostedResumeSelection(product: product, batch: document.batch, requestedReplacePolicy: replacePolicy,
            home: context.home, projectDirectory: projectDirectory, assetID: document.assetID, automaticUpdates: document.automaticUpdates,
            identity: identity, services: services)
        let api = HubClientInstallationAPI(client)
        try await HostedRepairWorkflow.resolveConfirmed(document: document, client: api, validate: {}, check: {})
        let asset = try await api.asset(id: document.assetID)
        return try await install(invocation: invocation, session: session, client: client, identity: identity, asset: asset, products: resume.products,
            projectDirectory: projectDirectory, automaticUpdates: document.automaticUpdates, replacePolicy: resume.replacePolicy,
            context: context, completedItems: resume.completed)
    }
}

private struct HostedResumeSelection {
    var products: [LocalAgentProduct]
    var completed: [HostedAgentInstallItem]
    var replacePolicy: ManagedSkillReplacePolicy
}

/// Revalidates the local selection before an upload or subscription mutation. The completed
/// prefix is report data only; it never supplies installation paths or skips the current review.
@MainActor
private func hostedResumeSelection(product: LocalAgentProduct, batch: HostedInstallationBatchDocument?,
                                   requestedReplacePolicy: ManagedSkillReplacePolicy, home: URL,
                                   projectDirectory: URL?, assetID: String, automaticUpdates: Bool,
                                   identity: ManagedInstallationIdentity,
                                   services: HostedInstallationServices) async throws -> HostedResumeSelection {
    var products = [product]
    var completed: [HostedAgentInstallItem] = []
    var storedPolicy: ManagedSkillReplacePolicy = .preserveUnmanaged
    if let batch {
        let decoded = batch.products.compactMap(LocalAgentProduct.init(rawValue:))
        guard decoded.count == batch.products.count, !decoded.isEmpty else { throw CLIFailure.usage("审阅文件中的原始 Agent 批次无法识别。") }
        switch batch.replacePolicy {
        case "preserveUnmanaged": storedPolicy = .preserveUnmanaged
        case "replaceSelectedDirectory": storedPolicy = .replaceSelectedDirectory
        default: throw CLIFailure.usage("审阅文件中的替换策略无法识别。")
        }
        products = decoded
        completed = batch.completed
    }
    let replacePolicy = requestedReplacePolicy == .replaceSelectedDirectory ? requestedReplacePolicy : storedPolicy
    let destinations: [InstallationAgentDestination]
    do {
        destinations = try HostedInstallationEngine.destinations(products: products, home: home,
            projectDirectory: projectDirectory, replacePolicy: replacePolicy)
    } catch {
        throw mapHostedInstallationError(error)
    }
    guard batch != nil else {
        return HostedResumeSelection(products: products, completed: completed, replacePolicy: replacePolicy)
    }
    let canonical = destinations.flatMap { $0.products.map(\.rawValue) }
    guard batch?.products == canonical,
          let current = destinations.firstIndex(where: { $0.installProduct == product }),
          completed.count == current else {
        throw CLIFailure.usage("审阅文件中的批次进度与当前确认点不一致，请重新检查安装。")
    }
    for (item, destination) in zip(completed, destinations) {
        guard item.agents == destination.products.map(\.rawValue), item.status == "completed", item.installed,
              item.errorCode == nil else {
            throw CLIFailure.usage("审阅文件中的已完成批次进度无效，请重新检查安装。")
        }
    }
    let records: [ManagedInstallationRecord]
    do { records = try await services.managedStore.records(identity: identity) }
    catch { throw mapHostedInstallationError(error) }
    for index in completed.indices {
        let destination = destinations[index]
        guard let installationID = completed[index].installationID,
              let record = records.first(where: { $0.id == installationID && $0.assetID == assetID &&
                  $0.product == destination.installProduct && $0.rootURL.standardizedFileURL == destination.rootURL.standardizedFileURL &&
                  $0.projectDirectory?.standardizedFileURL == projectDirectory?.standardizedFileURL &&
                  $0.automaticUpdates == automaticUpdates }),
              case .hubRevision = record.origin,
              await services.installer.status(record: record) == .intact else {
            throw CLIFailure(exitCode: 5, errorCode: "EXTERNAL_WRITE_CONFLICT",
                message: "审阅文件中的已完成安装已缺失或被修改；未继续原批次，请重新检查安装。", details: .null)
        }
        completed[index].receiptPending = record.receiptPending
        completed[index].entityPath = record.entityURL.path
    }
    return HostedResumeSelection(products: products, completed: completed, replacePolicy: replacePolicy)
}

private func hostedReplacePolicyName(_ policy: ManagedSkillReplacePolicy) -> String {
    switch policy {
    case .preserveUnmanaged: "preserveUnmanaged"
    case .replaceSelectedDirectory: "replaceSelectedDirectory"
    }
}

@MainActor
private final class HostedCLIMemory {
    let installer: ManagedAssetInstaller
    let store: ManagedInstallationStore
    var present: Set<String> = []
    var reviewPath: String?
    init(installer: ManagedAssetInstaller, store: ManagedInstallationStore) {
        self.installer = installer
        self.store = store
    }
    func refresh() async {
        let records = (try? await store.records()) ?? []
        var intact: Set<String> = []
        for record in records where await installer.status(record: record) == .intact { intact.insert(record.id) }
        present = intact
    }
}

func runInstallationUpdate(_ invocation: Invocation, session: URLSession, detailed: Bool) async throws -> CLIResult {
    let context = pluginContext(invocation)
    let api = invocation.client(session: session)
    let identity = try await checkoutIdentity(invocation, api: api, home: context.home)
    let authorization = commandAuthorization(invocation: invocation, session: session, identity: identity)
    let trusted = TrustedSessionIdentity(serviceURL: identity.serviceURL, accountID: identity.accountID, deviceID: identity.deviceID)
    let store = ManagedInstallationStore(directory: context.installationDirectory)
    let hosted = try await store.records(identity: identity)
    let localExternal = try await store.records(identity: .localOnly).filter { record in
        if case .externalPlugin = record.origin { true } else { false }
    }
    var records = hosted
    let hostedIDs = Set(hosted.map(\.id))
    records.append(contentsOf: localExternal.filter { !hostedIDs.contains($0.id) })
    let items = await collectInstallationUpdates(records: records, include: { _ in true }, claim: SyncClaimSet(),
        shouldContinue: { !Task.isCancelled }, context: context, api: api, invocation: invocation,
        authorization: authorization, trusted: trusted, maintenanceIdentity: identity)
    let updatedSlugs = items.filter { $0.outcome == "updated" }.map(\.slug)
    let legacyText = "已检查 \(items.count) 个中央资产，更新 \(updatedSlugs.count) 个。"
    if !detailed {
        if let failed = items.first(where: { $0.outcome == "failed" }) {
            let failure = CLIFailure(exitCode: hostedExit(failed.errorCode), errorCode: failed.errorCode ?? "VALIDATION", message: failed.message ?? "更新未完成。", details: .null)
            return renderOutcome(json: invocation.json, requestId: invocation.requestId, code: failure.exitCode, data: try jsonValue(updatedSlugs), failure: failure, text: legacyText)
        }
        return try finish(invocation, value: updatedSlugs, text: legacyText)
    }
    let report = InstallationUpdateReport(items: items, updated: items.filter { $0.outcome == "updated" }.count,
        skipped: items.filter { $0.outcome == "skipped" }.count, failed: items.filter { $0.outcome == "failed" }.count,
        receiptPending: items.filter { $0.receiptPending }.count)
    let text = "已更新 \(report.updated) 项，跳过 \(report.skipped) 项，失败 \(report.failed) 项。"
    if let failed = items.first(where: { $0.outcome == "failed" }) {
        let failure = CLIFailure(exitCode: hostedExit(failed.errorCode), errorCode: failed.errorCode ?? "VALIDATION", message: failed.message ?? "更新未完成。", details: .null)
        return renderOutcome(json: invocation.json, requestId: invocation.requestId, code: failure.exitCode, data: try jsonValue(report), failure: failure, text: text)
    }
    return try finish(invocation, value: report, text: text)
}

/// `include` must return before the claim, so another lane can still update that central entity.
/// `maintenanceIdentity` is the verified current service, account, and device. It is not read from committed records.
/// Nil is only for a caller that has no verified session.
func collectInstallationUpdates(records: [ManagedInstallationRecord], include: (ManagedInstallationRecord) -> Bool, claim: SyncClaimSet,
                                shouldContinue: @Sendable () async -> Bool, context: PluginCLIContext, api: HubAPIClient,
                                invocation: Invocation, authorization: OperationAuthorization,
                                trusted: TrustedSessionIdentity?, maintenanceIdentity: ManagedInstallationIdentity? = nil) async -> [InstallationUpdateItem] {
    let installer = ManagedAssetInstaller(stateDirectory: context.installationDirectory)
    var items: [InstallationUpdateItem] = []
    var records = records
    let sessionIdentity = maintenanceIdentity ?? trusted.map {
        ManagedInstallationIdentity(serviceURL: $0.serviceURL, accountID: $0.accountID, deviceID: $0.deviceID)
    }
    if let maintenanceIdentity {
        do {
            let maintained = try await recoverHostedMaintenance(invocation: invocation, context: context, api: api,
                identity: maintenanceIdentity, authorization: authorization)
            items.append(contentsOf: maintained.items.map(maintenanceItem))
            if maintained.closed { return items }
            records = try await sessionInstallationRecords(directory: context.installationDirectory, identity: maintenanceIdentity)
        } catch is CancellationError {
            items.append(InstallationUpdateItem(id: maintenanceIdentity.deviceID, slug: "*", origin: "hubRevision", outcome: "failed",
                receiptPending: false, errorCode: "CANCELLED", message: "已取消，未写入。"))
            return items
        } catch {
            let failure = mapHostedInstallationError(error)
            items.append(InstallationUpdateItem(id: "*", slug: "*", origin: "hubRevision", outcome: "failed", receiptPending: false,
                errorCode: failure.errorCode, message: failure.message))
            return items
        }
    }
    for record in records {
        if !include(record) { continue }
        guard installationSessionOwns(record, identity: sessionIdentity) else { continue }
        guard record.automaticUpdates else { continue }
        if !(await shouldContinue()) {
            items.append(InstallationUpdateItem(id: record.id, slug: record.slug, origin: installationOriginName(record.origin), outcome: "failed",
                receiptPending: false, errorCode: "CANCELLED", message: "已取消，未写入。"))
            break
        }
        let key = record.centralEntityKey ?? record.id
        guard claim.claim(key) else { continue }
        let origin = installationOriginName(record.origin)
        if await installer.status(record: record) != .intact {
            items.append(InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "failed", receiptPending: record.receiptPending,
                errorCode: "EXTERNAL_WRITE_CONFLICT", message: "本机文件不是完整状态，未覆盖。"))
            continue
        }
        switch record.origin {
        case .externalPlugin:
            let updated = await ExternalInstallationDispatch.updateExternal(record, context: context, trusted: trusted, authorization: authorization)
            items.append(updated)
            if updated.errorCode == "CANCELLED" { break }
        case .hubCheckout:
            do {
                let asset = try await api.asset(id: record.assetID)
                try await authorization.checkpoint()
                guard let head = asset.headRevisionId?.raw, head != record.revisionID else {
                    items.append(InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "skipped", receiptPending: false, message: "已是当前版本。"))
                    continue
                }
                let revision = try await api.revision(assetId: asset.id.raw, revisionId: head)
                try await authorization.checkpoint()
                _ = try await HubCheckoutInstaller(stateDirectory: context.installationDirectory).update(record: record, asset: asset, revision: revision, access: authorization.access)
                items.append(InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "updated", receiptPending: false, message: "已更新"))
            } catch is CancellationError {
                items.append(InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "failed", receiptPending: false, errorCode: "CANCELLED", message: "已取消，未写入。"))
                break
            } catch {
                let failure = mapHostedInstallationError(error)
                items.append(InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "failed", receiptPending: false, errorCode: failure.errorCode, message: failure.message))
            }
        case .hubRevision:
            do {
                let asset = try await api.asset(id: record.assetID)
                try await authorization.checkpoint()
                guard let head = asset.headRevisionId?.raw, head != record.revisionID else {
                    items.append(InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "skipped", receiptPending: record.receiptPending, message: "已是当前版本。"))
                    continue
                }
                let outcome = try await HostedCLI.updateHosted(invocation: invocation, client: api, record: record, asset: asset, context: context, authorization: authorization)
                items.append(InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "updated", receiptPending: outcome.receiptPending,
                    message: outcome.status))
            } catch is CancellationError {
                items.append(InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "failed", receiptPending: false, errorCode: "CANCELLED", message: "已取消，未写入。"))
                break
            } catch HostedInstallationRejection.disabledRelation {
                items.append(InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "skipped", receiptPending: false, message: "绑定或订阅已停用，未重新启用。"))
            } catch {
                let failure = mapHostedInstallationError(error)
                items.append(InstallationUpdateItem(id: record.id, slug: record.slug, origin: origin, outcome: "failed", receiptPending: false, errorCode: failure.errorCode, message: failure.message))
            }
        }
    }
    return items
}

/// Hosted records must match the verified session. `localOnly` is an exception only for an external source.
private func installationSessionOwns(_ record: ManagedInstallationRecord, identity: ManagedInstallationIdentity?) -> Bool {
    if case .externalPlugin = record.origin, record.identity == .localOnly { return true }
    guard let identity else { return false }
    return record.identity == identity
}

/// Re-read after maintenance. Keeps this session's records and local-only external sources; other devices, accounts, and services stay out.
private func sessionInstallationRecords(directory: URL, identity: ManagedInstallationIdentity) async throws -> [ManagedInstallationRecord] {
    let store = ManagedInstallationStore(directory: directory)
    let owned = try await store.records(identity: identity)
    let localExternal = try await store.records(identity: .localOnly).filter { record in
        if case .externalPlugin = record.origin { true } else { false }
    }
    let seen = Set(owned.map(\.id))
    return owned + localExternal.filter { !seen.contains($0.id) }
}

private func maintenanceItem(_ item: MaintenanceItem) -> InstallationUpdateItem {
    InstallationUpdateItem(id: item.id, slug: item.slug, origin: "hubRevision", outcome: item.outcome, receiptPending: item.receiptPending,
        errorCode: item.errorCode, message: item.message)
}

extension HostedCLI {
    static func updateHosted(invocation: Invocation, client: HubAPIClient, record: ManagedInstallationRecord, asset: Asset, context: PluginCLIContext,
                             authorization: OperationAuthorization) async throws -> HostedPerformResult {
        let api = HubClientInstallationAPI(client)
        let services = try hostedServices(invocation, context: context, access: authorization.access)
        let state = HostedCLIMemory(installer: services.installer, store: services.managedStore)
        let hooks = hostedHooks(invocation, state: state, client: api, services: services, context: context, authorization: authorization)
        var intent = try await HostedInstallationEngine.intentFor(asset: asset, product: record.product, projectDirectory: record.projectDirectory,
            automaticUpdates: true, identity: record.identity, homeDirectory: record.homeDirectory, services: services, check: { try await authorization.checkpoint() })
        intent.installationID = record.id
        intent.homePath = record.homeDirectory.path
        intent.configurationPath = record.configurationRoot.path
        intent.bindingID = record.bindingID
        return try await HostedInstallationEngine.perform(intent: &intent, asset: asset, client: api, identity: record.identity,
            homeDirectory: record.homeDirectory, replacePolicy: .preserveUnmanaged, services: services, hooks: hooks, relationPolicy: .background)
    }
}

func installationOriginName(_ origin: ManagedInstallationOrigin) -> String {
    switch origin {
    case .hubCheckout: "hubCheckout"
    case .hubRevision: "hubRevision"
    case .externalPlugin: "externalPlugin"
    }
}

func mapHostedInstallationError(_ error: Error, details: JSONValue = .null) -> CLIFailure {
    if let failure = error as? CLIFailure { return failure }
    if let missing = error as? HostedReviewFileExists {
        return CLIFailure(exitCode: 2, errorCode: "VALIDATION", message: "审阅文件已存在：\(missing.name)", details: details)
    }
    if error is HostedRepairArchiveUnavailable {
        return CLIFailure(exitCode: 7, errorCode: "PRECONDITION_FAILED", message: "源包无法逐字恢复，未发布修正。", details: details)
    }
    if error is LegacySkillSubscriptionConflict.ReviewError {
        return CLIFailure(exitCode: 4, errorCode: "CONFLICT", message: "旧分发设置已变化，未继续修改。", details: details)
    }
    if let local = error as? ManagedInstallationError {
        let code: String
        let exit: Int32
        switch local {
        case .modifiedTarget: code = "EXTERNAL_WRITE_CONFLICT"; exit = 5
        case .unownedTarget: code = "TARGET_EXISTS"; exit = 5
        case .missingTarget: code = "LOCAL_FILE_MISSING"; exit = 5
        case .recoveryRequired, .corruptState: code = "RECOVERY_REQUIRED"; exit = 5
        case .ownershipMismatch: code = "OWNERSHIP_MISMATCH"; exit = 8
        case .versionConflict: code = "CONFLICT"; exit = 4
        case .busy: code = "BUSY"; exit = 2
        case .expiredPlan: code = "STALE_PLAN"; exit = 5
        case .unsupportedPayload: code = "UNSUPPORTED"; exit = 7
        case .invalidAuthorization, .invalidIdentity, .invalidSlug, .invalidPlan, .io:
            code = "VALIDATION"; exit = 2
        }
        return CLIFailure(exitCode: exit, errorCode: code, message: local.localizedDescription, details: details)
    }
    if let artifact = error as? ArtifactValidationError {
        return CLIFailure(exitCode: ProcessExitCode.forServerCode(artifact.code, fallback: 7), errorCode: artifact.code, message: "安装包校验失败，未写入文件。", details: details)
    }
    if let client = error as? HubClientError {
        if case let .invalidRequest(message) = client, message == HostedInstallationEngine.nativeGateMessage {
            return CLIFailure(exitCode: 7, errorCode: "PRECONDITION_FAILED", message: message, details: details)
        }
        var failure = mapClientError(client, deploy: true)
        if details != .null { failure.details = details }
        return failure
    }
    if let rejection = error as? HostedInstallationRejection {
        switch rejection {
        case .emptySelection: return CLIFailure.usage("请至少选择一个 Agent。")
        case .ambiguousReplace: return CLIFailure.usage("--replace-selected 只能覆盖本次选定的一个真实 Skill 目录。")
        case .disabledRelation: return CLIFailure(exitCode: 2, errorCode: "VALIDATION", message: "绑定或订阅已停用，未重新启用。", details: details)
        }
    }
    return CLIFailure(exitCode: 2, errorCode: "VALIDATION", message: "安装未完成。", details: details)
}

func hostedExit(_ code: String?) -> Int32 {
    switch code {
    case "INVOCATION_REPAIR_REQUIRED", "PRECONDITION_FAILED", "UNSUPPORTED", "PENDING_COMPILATION": 7
    case "OWNERSHIP_MISMATCH", "FORBIDDEN": 8
    case "CONFLICT": 4
    case "EXTERNAL_WRITE_CONFLICT", "TARGET_EXISTS", "TARGET_PATH_CONFLICT", "LOCAL_FILE_MISSING", "RECOVERY_REQUIRED", "STALE_PLAN": 5
    case "NETWORK", "TRANSPORT": 6
    case "UNAUTHENTICATED": 3
    default: ProcessExitCode.forServerCode(code ?? "VALIDATION", fallback: 2)
    }
}

private func hostedInstallResult(_ invocation: Invocation, items: [HostedAgentInstallItem]) throws -> CLIResult {
    let installed = !items.isEmpty && items.allSatisfy { $0.status == "completed" && $0.installed }
    let envelope = HostedInstallEnvelope(items: items, installed: installed, receiptPending: items.contains { $0.receiptPending })
    let text = items.map { "\($0.agents.joined(separator: ",")) \($0.status) \($0.message ?? "")" }.joined(separator: "\n")
    if let blocker = items.first(where: { $0.status == "failed" || ($0.status == "pending" && $0.errorCode != nil) }) {
        let failure = CLIFailure(exitCode: hostedExit(blocker.errorCode), errorCode: blocker.errorCode ?? "VALIDATION",
            message: blocker.message ?? "安装未完成。", details: blocker.reviewPath.map { .object(["reviewPath": .string($0)]) } ?? .null)
        return renderOutcome(json: invocation.json, requestId: invocation.requestId, code: failure.exitCode, data: try jsonValue(envelope), failure: failure, text: text)
    }
    return try finish(invocation, value: envelope, text: text)
}

private func hostedProducts(_ names: [String]) throws -> [LocalAgentProduct] {
    if names.isEmpty { throw CLIFailure.usage("请至少选择一个 Agent。") }
    return try names.map { name in
        guard let product = LocalAgentProduct(rawValue: name) else { throw CLIFailure.usage("unknown agent") }
        return product
    }
}

private func hostedProjectDirectory(scope: String, project: String?) throws -> URL? {
    switch scope {
    case "global", "user":
        if project != nil { throw CLIFailure.usage("global 范围不能同时传 --project。") }
        return nil
    case "project":
        guard let project, !project.isEmpty else { throw CLIFailure.usage("--scope project 需要 --project。") }
        let path = (project as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { throw CLIFailure.usage("--project 必须是绝对路径。") }
        return URL(fileURLWithPath: path, isDirectory: true)
    default:
        throw CLIFailure.usage("scope 只能是 global、user 或 project。")
    }
}

private func hostedAutomaticUpdates(_ raw: String?) throws -> Bool {
    switch raw {
    case nil, "true": true
    case "false": false
    default: throw CLIFailure.usage("--automatic-updates 只能是 true 或 false。")
    }
}

private func hostedScopeMatches(_ scope: String, row: InstallationRow) -> Bool {
    switch scope {
    case "global", "user": row.scope == "user"
    case "project": row.scope == "project"
    default: false
    }
}

private func hostedIdentity(_ invocation: Invocation, client: HubAPIClient) async throws -> ManagedInstallationIdentity {
    let deviceID = try await requireLedgerDevice(invocation, client: client)
    let profile: Me
    do { profile = try await client.me() } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
    let service = try resolveCLIServiceURL(invocation)
    return ManagedInstallationIdentity(serviceURL: service.absoluteString, accountID: profile.account.id.raw, deviceID: deviceID)
}

private func hostedRows(_ invocation: Invocation) async throws -> [InstallationRow] {
    let context = pluginContext(invocation)
    let store = ManagedInstallationStore(directory: context.installationDirectory)
    let installer = ManagedAssetInstaller(stateDirectory: context.installationDirectory)
    var rows: [InstallationRow] = []
    for record in try await store.records() {
        rows.append(InstallationRow(id: record.id, slug: record.slug, path: record.entityURL.path, centralPath: record.centralEntityURL?.path,
            status: await installer.status(record: record).rawValue, automaticUpdates: record.automaticUpdates, revisionID: record.revisionID,
            origin: installationOriginName(record.origin), agent: record.product.rawValue,
            scope: record.projectDirectory == nil ? "user" : "project", accountID: record.identity.accountID))
    }
    return rows
}

@MainActor
private func recoverHostedMaintenance(invocation: Invocation, context: PluginCLIContext, api: HubAPIClient,
                                      identity: ManagedInstallationIdentity, authorization: OperationAuthorization) async throws -> MaintenanceReport {
    let services = try hostedServices(invocation, context: context, access: authorization.access)
    let client = HubClientInstallationAPI(api)
    let state = HostedCLIMemory(installer: services.installer, store: services.managedStore)
    let hooks = hostedHooks(invocation, state: state, client: client, services: services, context: context, authorization: authorization)
    return try await InstallationMaintenance.finishPending(identity: identity, services: services, client: client,
        hooks: hooks, authorization: authorization)
}

@MainActor
private func hostedServices(_ invocation: Invocation, context: PluginCLIContext, access: LocalInstallationAccess? = nil) throws -> HostedInstallationServices {
    let runtime = try requireRuntime(invocation)
    let service = try resolveCLIServiceURL(invocation)
    let transport = runtime.artifactTransport ?? NetworkSessionFactory.makeBoundedTransport(purpose: .artifact,
        allowsInsecureHTTPForTesting: service.scheme?.lowercased() != "https")
    return hostedServices(directory: context.installationDirectory, home: context.home, transport: transport, access: access,
        afterCommit: runtime.installationCommitInterrupt)
}

@MainActor
private func hostedServices(directory: URL, home: URL, transport: any BoundedHTTPTransport, access: LocalInstallationAccess? = nil,
                            afterCommit: (@Sendable () throws -> Void)? = nil) -> HostedInstallationServices {
    let handle = access ?? LocalInstallationAccess()
    return HostedInstallationServices(stateDirectory: directory, installer: ManagedAssetInstaller(stateDirectory: directory, afterCommit: afterCommit),
        managedStore: ManagedInstallationStore(directory: directory), workflowStore: InstallationWorkflowStore(directory: directory),
        transport: transport, access: { handle }, now: { Date() }, makeUUID: { UUID() }, sleep: { try await ContinuousClock().sleep(for: $0) },
        idempotencyKey: { UUID().uuidString })
}

@MainActor
private func hostedHooks(_ invocation: Invocation, state: HostedCLIMemory, client: any HostedInstallationClient, services: HostedInstallationServices,
                         context: PluginCLIContext, batch: HostedInstallationBatchDocument? = nil,
                         authorization: OperationAuthorization? = nil) -> HostedInstallationHooks {
    let progress = invocation.runtime?.progress
    return HostedInstallationHooks(
        check: {
            try Task.checkCancellation()
            if let authorization { try await authorization.checkpoint() }
        },
        progress: { phase, message in
            progress?.emit(OperationProgress(phase: phase, message: message ?? ""))
            if let message { FileHandle.standardError.write(Data((message + "\n").utf8)) }
        },
        refresh: { await state.refresh() },
        isPresent: { state.present.contains($0) },
        changed: {},
        noteStatus: { _, _ in },
        reviewLegacy: { intent, logicalRoot in
            let outcome = try await HostedRepairWorkflow.reviewLegacy(intent: intent, logicalRoot: logicalRoot, client: client, validate: {}, check: {})
            let document = LegacySubscriptionDocument(service: intent.service, accountID: intent.accountID, deviceID: intent.deviceID, assetID: intent.assetID,
                product: intent.product.rawValue, localInstanceID: intent.localInstanceID, logicalRoot: logicalRoot, slug: intent.slug, scope: intent.scope,
                bindingID: intent.bindingID, projectPath: intent.projectPath, projectID: intent.projectID, fingerprint: outcome.review.fingerprint,
                automaticUpdates: intent.automaticUpdates, candidates: outcome.conflicts, batch: batch)
            let name = "legacy-subscription-\(intent.id).json"
            let url = try HostedRepairWorkflow.writeDocument(document, directory: context.installationDirectory, name: name)
            state.reviewPath = url.path
        },
        receiptCleared: { _, _ in })
}

private func hostedRead<T: Decodable>(_ type: T.Type, path: String) throws -> T {
    let expanded = (path as NSString).expandingTildeInPath
    guard expanded.hasPrefix("/") else { throw CLIFailure.usage("审阅文件必须是绝对路径。") }
    do { return try HostedRepairWorkflow.readDocument(T.self, url: URL(fileURLWithPath: expanded)) }
    catch { throw CLIFailure.usage("审阅文件无法读取。") }
}

private func hostedMatchesReview(document: InvocationRepairDocument, identity: ManagedInstallationIdentity) throws {
    guard document.schema == 1, document.service == identity.serviceURL, document.accountID == identity.accountID,
          document.deviceID == identity.deviceID else {
        throw CLIFailure.usage("审阅文件不属于当前服务、账户或这台 Mac。")
    }
}

private func reviewTarget(output: String?, fallbackDirectory: URL, forbiddenRoot: URL, fallbackName: String) throws -> (directory: URL, name: String) {
    let root = forbiddenRoot.standardizedFileURL.path
    if let output {
        let url = URL(fileURLWithPath: (output as NSString).expandingTildeInPath)
        let path = url.standardizedFileURL.path
        if path == root || path.hasPrefix(root + "/") { throw CLIFailure.usage("审阅文件不能写进 Agent 的 Skill 目录。") }
        return (url.deletingLastPathComponent(), url.lastPathComponent)
    }
    return (fallbackDirectory, fallbackName)
}

private func rejectingTransport() -> any BoundedHTTPTransport { RejectingArtifactTransport() }

private struct RejectingArtifactTransport: BoundedHTTPTransport {
    func read(_ request: URLRequest, budget: HTTPReadBudget) async throws -> BoundedHTTPResponse {
        throw HTTPTransportError.disallowedURL
    }
}

