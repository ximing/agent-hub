import AgentHubContract
import AgentHubCore
import Foundation

/// Agents selected together, collapsed to one install per skill directory.
public struct InstallationAgentDestination: Equatable, Sendable, Identifiable {
    public let rootURL: URL
    public let logicalRoot: String
    public var products: [LocalAgentProduct]
    public var id: String { rootURL.standardizedFileURL.path }
    public var installProduct: LocalAgentProduct? { products.first }
    public var sharesAgentsSkills: Bool {
        logicalRoot == "agentsUserSkills" || logicalRoot == "agentsProjectSkills"
    }
}

struct PendingAgentInstallBatch {
    let assetID: String
    var remaining: [LocalAgentProduct]
    var pausedProduct: LocalAgentProduct?
    var completed: [LocalAgentProduct]
    let projectDirectory: URL?
    let automaticUpdates: Bool
    let replacePolicy: ManagedSkillReplacePolicy
    let destinations: [InstallationAgentDestination]
}

public enum InstallationAgentSelection {
    /// Stable `LocalAgentProduct.allCases` order. Agents that resolve to the same directory form one group.
    public static func destinations(products: [LocalAgentProduct], home: URL, projectDirectory: URL?) throws -> [InstallationAgentDestination] {
        let ordered = LocalAgentProduct.allCases.filter { products.contains($0) }
        var groups: [InstallationAgentDestination] = []
        var indexByPath: [String: Int] = [:]
        for product in ordered {
            let authorization = try ManagedInstallationAuthorization(home: home, product: product, projectDirectory: projectDirectory)
            let path = authorization.rootURL.standardizedFileURL.path
            if let index = indexByPath[path] {
                groups[index].products.append(product)
            } else {
                indexByPath[path] = groups.count
                groups.append(InstallationAgentDestination(rootURL: authorization.rootURL, logicalRoot: authorization.logicalRoot, products: [product]))
            }
        }
        return groups
    }

    public static func successStatus(for destinations: [InstallationAgentDestination]) -> String {
        let names = destinations.flatMap { $0.products.map(\.displayName) }
        guard !names.isEmpty else { return "已安装" }
        let message = "已安装到 \(names.joined(separator: "、"))"
        let shared = destinations.filter { $0.products.count > 1 }
        guard !shared.isEmpty else { return message }
        let clauses = shared.map { $0.products.map(\.displayName).joined(separator: "、") + " 共用同一目录" }
        return message + "。" + clauses.joined(separator: "；")
    }

    public static func coveredNames(destinations: [InstallationAgentDestination], completed: [LocalAgentProduct]) -> [String] {
        destinations.filter { destination in
            guard let product = destination.installProduct else { return false }
            return completed.contains(product)
        }.flatMap { $0.products.map(\.displayName) }
    }

    public static func partialFailureMessage(destinations: [InstallationAgentDestination], completed: [LocalAgentProduct],
                                              failed: LocalAgentProduct, underlying: String) -> String {
        let done = coveredNames(destinations: destinations, completed: completed)
        let failedNames = destinations.first { $0.installProduct == failed }?.products.map(\.displayName) ?? [failed.displayName]
        guard !done.isEmpty else { return underlying }
        return "已安装到 \(done.joined(separator: "、"))。\(failedNames.joined(separator: "、")) 未安装：\(underlying)"
    }
}

extension InstallationModel {
    /// Installs one native skill copy per distinct directory. Shared directories are written once.
    /// A repair or legacy-subscription confirmation pauses the rest of the batch.
    public func install(asset: Asset, products: [LocalAgentProduct], projectDirectory: URL? = nil,
                        automaticUpdates: Bool = true, replacePolicy: ManagedSkillReplacePolicy = .preserveUnmanaged) async {
        guard !isBusy else { return }
        guard case .known(.skill) = asset.kind else {
            pendingAgentInstall = nil
            phase = .failed
            failure = PresentedFailure(code: "UNSUPPORTED", message: "当前正式安装支持 Skill。这个类型尚没有已验证的原生安装能力。", status: nil)
            status = failure?.message ?? ""
            return
        }
        let destinations: [InstallationAgentDestination]
        do {
            destinations = try InstallationAgentSelection.destinations(products: products, home: homeDirectory, projectDirectory: projectDirectory)
        } catch {
            pendingAgentInstall = nil
            phase = .failed
            failure = PresentedFailure(code: "INVALID_REQUEST", message: "所选 Agent 的安装位置无效。", status: nil)
            status = failure?.message ?? ""
            return
        }
        guard !destinations.isEmpty else {
            pendingAgentInstall = nil
            phase = .failed
            failure = PresentedFailure(code: "INVALID_REQUEST", message: "请至少选择一个 Agent。", status: nil)
            status = failure?.message ?? ""
            return
        }
        pendingAgentInstall = PendingAgentInstallBatch(assetID: asset.id.raw,
            remaining: destinations.compactMap(\.installProduct), pausedProduct: nil, completed: [],
            projectDirectory: projectDirectory, automaticUpdates: automaticUpdates, replacePolicy: replacePolicy, destinations: destinations)
        await continuePendingAgentInstalls(asset: asset)
    }

    func resumePendingAgentInstalls(asset: Asset) async {
        guard phase == .installed, var batch = pendingAgentInstall, batch.assetID == asset.id.raw else { return }
        if let paused = batch.pausedProduct {
            batch.completed.append(paused)
            batch.pausedProduct = nil
            pendingAgentInstall = batch
        }
        await continuePendingAgentInstalls(asset: asset)
    }

    private func continuePendingAgentInstalls(asset: Asset) async {
        while true {
            guard var batch = pendingAgentInstall, batch.assetID == asset.id.raw, batch.pausedProduct == nil else { return }
            guard !batch.remaining.isEmpty else {
                finishAgentInstallBatch(batch, asset: asset)
                return
            }
            let product = batch.remaining.removeFirst()
            pendingAgentInstall = batch
            let attempt = installationAttemptID
            await install(asset: asset, product: product, projectDirectory: batch.projectDirectory, automaticUpdates: batch.automaticUpdates, replacePolicy: batch.replacePolicy)
            guard installationAttemptID != attempt else {
                noteSkippedAgentInstall(batch, failed: product)
                pendingAgentInstall = nil
                return
            }
            guard var current = pendingAgentInstall, current.assetID == asset.id.raw else { return }
            if phase == .installed {
                current.completed.append(product)
                pendingAgentInstall = current
                continue
            }
            if canRepairInvocation || canResolveLegacySubscriptions {
                current.pausedProduct = product
                pendingAgentInstall = current
                if !current.completed.isEmpty {
                    let done = InstallationAgentSelection.coveredNames(destinations: current.destinations, completed: current.completed)
                    status = "已安装到 \(done.joined(separator: "、"))。\(status)"
                }
                return
            }
            if let failure, !current.completed.isEmpty {
                let message = InstallationAgentSelection.partialFailureMessage(destinations: current.destinations,
                    completed: current.completed, failed: product, underlying: failure.message)
                self.failure = PresentedFailure(code: failure.code, message: message, status: failure.status)
                status = message
            }
            pendingAgentInstall = nil
            return
        }
    }

    private func noteSkippedAgentInstall(_ batch: PendingAgentInstallBatch, failed: LocalAgentProduct) {
        if let failure, !batch.completed.isEmpty {
            let message = InstallationAgentSelection.partialFailureMessage(destinations: batch.destinations,
                completed: batch.completed, failed: failed, underlying: failure.message)
            self.failure = PresentedFailure(code: failure.code, message: message, status: failure.status)
            status = message
            return
        }
        guard phase == .installed else { return }
        phase = .failed
        let done = InstallationAgentSelection.coveredNames(destinations: batch.destinations, completed: batch.completed)
        let prefix = done.isEmpty ? "" : "已安装到 \(done.joined(separator: "、"))。"
        failure = PresentedFailure(code: "BUSY", message: "\(prefix)\(failed.displayName) 未安装。", status: nil)
        status = failure?.message ?? ""
    }

    private func finishAgentInstallBatch(_ batch: PendingAgentInstallBatch, asset: Asset) {
        var text = InstallationAgentSelection.successStatus(for: batch.destinations)
        let deferred = records.contains { record in
            record.assetID == asset.id.raw && record.receiptPending && batch.destinations.contains { $0.products.contains(record.product) }
        }
        if deferred {
            if !text.hasSuffix("。") { text += "。" }
            text += "联网后确认更新状态"
        }
        phase = .installed
        showSuccess(text)
        pendingAgentInstall = nil
    }
}
