import AgentHubContract
import AgentHubCore
import Foundation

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

extension InstallationModel {
    /// Installs one native skill copy per distinct directory. Shared directories are written once.
    /// A repair or legacy-subscription confirmation pauses the rest of the batch.
    public func install(asset: Asset, products: [LocalAgentProduct], projectDirectory: URL? = nil,
                        automaticUpdates: Bool = true, replacePolicy: ManagedSkillReplacePolicy = .preserveUnmanaged) async {
        cancelBackgroundCheckForUserOperation()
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
        batchAssetSnapshot = nil
        pendingAgentInstall = PendingAgentInstallBatch(assetID: asset.id.raw,
            remaining: destinations.compactMap(\.installProduct), pausedProduct: nil, completed: [],
            projectDirectory: projectDirectory, automaticUpdates: automaticUpdates, replacePolicy: replacePolicy, destinations: destinations)
        await continuePendingAgentInstalls(asset: asset)
    }

    func resumePendingAgentInstalls(asset: Asset) async {
        guard phase == .installed, var batch = pendingAgentInstall, batch.assetID == asset.id.raw else { return }
        batchAssetSnapshot = nil // Confirmation may have changed the cloud revision.
        if let paused = batch.pausedProduct {
            batch.completed.append(paused)
            batch.pausedProduct = nil
            pendingAgentInstall = batch
        }
        await continuePendingAgentInstalls(asset: asset)
    }

    private func continuePendingAgentInstalls(asset: Asset) async {
        defer {
            if batchInstallationChanged {
                batchInstallationChanged = false
                onInstallationChanged?()
            }
            if pendingAgentInstall == nil { batchAssetSnapshot = nil }
        }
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
