import AgentHubContract
import AgentHubCore
import ArgumentParser
import Darwin
import Foundation

private enum SyncIntervals {
    static let hosted: TimeInterval = 30
    static let externalInstall: TimeInterval = 60
    static let hubCheckout: TimeInterval = 30
    static let externalCheckout: TimeInterval = 60
    static let metadata: TimeInterval = 60
    static let corruptGitHubMinutes = 30
}

struct SyncCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sync",
        abstract: "按当前开关同步。只在这个进程里运行，退出后停止，不安装后台服务。进度随阶段写到标准错误。",
        subcommands: [SyncRunCommand.self]
    )
}

struct SyncRunCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "run", abstract: "跑一轮，或在这个进程里按间隔重复。退出后停止，不安装后台服务。watch 只保留最近的条目，退出码仍包含更早的失败。")
    @OptionGroup var globals: GlobalOptions
    @Flag(name: .customLong("once")) var once = false
    @Flag(name: .customLong("watch")) var watch = false
    @Option(name: .customLong("report-file")) var reportFile: String?
    @Flag(name: .customLong("overwrite")) var overwrite = false
    var values: [String: String] {
        var result: [String: String] = [:]
        if once { result["once"] = "true" }
        if watch { result["watch"] = "true" }
        if overwrite { result["overwrite"] = "true" }
        if let reportFile { result["report-file"] = reportFile }
        return result
    }

    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        if once == watch { throw CLIFailure.usage("sync run 需要且只能指定 --once 或 --watch。") }
        let runtime = try requireRuntime(invocation)
        if runtime.installSyncSignal { SyncSignal.install(runtime.syncCancellation) }
        let progress = LineProgress(forward: runtime.progress)
        let report = await SyncScheduler.run(
            mode: watch ? .watch : .once,
            lanes: syncLanes(invocation, runtime: runtime, session: session),
            account: { await readSyncAccount(invocation, session: session) },
            clock: runtime.syncClock,
            cancellation: runtime.syncCancellation,
            progress: progress,
            maxRounds: runtime.syncMaxRounds
        )
        let envelope = SyncRunEnvelope(report)
        var writeFailure: CLIFailure?
        if let reportFile {
            let path = (reportFile as NSString).expandingTildeInPath
            if path.isEmpty || path.contains("\0") { throw CLIFailure.usage("--report-file 的路径无效。") }
            let activity = ActivityReport(schedule: report)
            do {
                try ActivityReportStore.write(activity, to: URL(fileURLWithPath: path), overwrite: overwrite)
            } catch {
                writeFailure = activityFailure(error)
            }
        }
        return syncCommandResult(invocation, progress: progress, report: report, data: try jsonValue(envelope), writeFailure: writeFailure)
    }
}

struct JobsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "jobs",
        abstract: "读取一个服务端任务。不提供任务列表，也不读取另一个进程的内存。",
        subcommands: [JobsGetCommand.self, JobsWaitCommand.self]
    )
}

struct JobsGetCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "get", abstract: "读取一个任务。未知状态会原样保留。")
    @OptionGroup var globals: GlobalOptions
    @Option var id: String
    var values: [String: String] { ["id": id] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let view = try await loadJob(invocation, session: session, id: id)
        return try finish(invocation, value: view, text: "\(view.id)\t\(view.status)\tterminal: \(view.terminal)")
    }
}

struct JobsWaitCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "wait", abstract: "等到任务成功或失败。超时和未结束的状态都不是成功。")
    @OptionGroup var globals: GlobalOptions
    @Option var id: String
    @Option(name: .customLong("timeout")) var timeout: String
    var values: [String: String] { ["id": id, "timeout": timeout] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let jobID = try requireIdentifier(id, name: "id")
        guard let seconds = Double(timeout), seconds.isFinite, seconds > 0, seconds <= 86_400 else {
            throw CLIFailure.usage("--timeout 必须是大于 0 且不超过 86400 的秒数。")
        }
        let runtime = try requireRuntime(invocation)
        let hub = try await contentHub(invocation, session: session)
        do {
            let view = try await JobObservation.wait(expectedID: jobID, timeout: seconds, clock: runtime.syncClock) {
                try await hub.job(id: jobID)
            }
            return try finish(invocation, value: view, text: "\(view.id)\t\(view.status)")
        } catch let error as JobWatchError {
            switch error {
            case let .mismatch(expected, actual):
                throw CLIFailure(exitCode: 2, errorCode: "VALIDATION", message: "任务标识不一致。", details: .object(["expected": .string(expected), "actual": .string(actual)]))
            case let .failed(view):
                let failure = CLIFailure(exitCode: 2, errorCode: "VALIDATION", message: view.lastError ?? "任务失败。", details: .null)
                return renderOutcome(json: invocation.json, requestId: invocation.requestId, code: failure.exitCode, data: try jsonValue(view), failure: failure, text: "\(view.id)\t\(view.status)")
            case let .timeout(view):
                let failure = CLIFailure(exitCode: 2, errorCode: "VALIDATION", message: "等待超时，任务尚未结束。", details: .null)
                return renderOutcome(json: invocation.json, requestId: invocation.requestId, code: failure.exitCode, data: try jsonValue(view), failure: failure, text: "\(view.id)\t\(view.status)")
            }
        } catch let error as HubClientError {
            throw mapClientError(error, deploy: false)
        }
    }
}

struct ActivityCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "activity",
        abstract: "读取 sync run 写出的报告。不读取另一个进程的内存，也不是服务端任务列表。",
        subcommands: [ActivityShowCommand.self]
    )
}

struct ActivityShowCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "只读取 sync run 写出的报告，不读取另一个进程的内存。")
    @OptionGroup var globals: GlobalOptions
    @Option(name: .customLong("report-file")) var reportFile: String
    var values: [String: String] { ["report-file": reportFile] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let path = (reportFile as NSString).expandingTildeInPath
        if path.isEmpty || path.contains("\0") { throw CLIFailure.usage("--report-file 的路径无效。") }
        let report: ActivityReport
        do {
            report = try ActivityReportStore.read(URL(fileURLWithPath: path))
        } catch {
            throw activityFailure(error)
        }
        let text = """
        mode \(report.mode)
        rounds \(report.rounds)
        cancelled \(report.cancelled)
        completed \(report.completed)
        skipped \(report.skipped)
        failed \(report.failed)
        pending \(report.pending)
        wrote \(report.wrote)
        exit \(report.exitCode)
        daemonInstalled false
        """
        return try finish(invocation, value: report, text: text)
    }
}

private struct SyncRunEnvelope: Encodable {
    var mode: String
    var rounds: Int
    var cancelled: Bool
    var stopReason: String?
    var daemonInstalled: Bool
    var readsOtherProcessMemory: Bool
    var succeeded: Bool
    var exitCode: Int32
    var completed: Int
    var skipped: Int
    var failed: Int
    var pending: Int
    var wrote: Int
    var items: [SyncLaneItem]
    var itemsTruncated: Bool
    var blockingErrorCode: String?
    var blockingMessage: String?

    init(_ report: SyncScheduleReport) {
        mode = report.mode
        rounds = report.rounds
        cancelled = report.cancelled
        stopReason = report.stopReason
        daemonInstalled = false
        readsOtherProcessMemory = false
        succeeded = report.succeeded
        exitCode = report.exitCode
        completed = report.completed
        skipped = report.skipped
        failed = report.failed
        pending = report.pending
        wrote = report.wrote
        items = report.items
        itemsTruncated = report.itemsTruncated
        blockingErrorCode = report.blockingErrorCode
        blockingMessage = report.blockingMessage
    }
}

private enum SyncSignal {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var source: DispatchSourceSignal?

    static func install(_ cancellation: SyncCancellation) {
        lock.lock()
        defer { lock.unlock() }
        if source != nil { return }
        signal(SIGINT, SIG_IGN)
        let installed = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        installed.setEventHandler { cancellation.cancel() }
        installed.resume()
        source = installed
    }
}

/// Writes one redacted progress line as soon as it is emitted. Live `sync run` uses stderr.
/// The command result does not copy these lines again.
final class FileHandleProgressSink: OperationProgressSink, @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle

    init(handle: FileHandle) { self.handle = handle }

    func emit(_ event: OperationProgress) {
        let line = "\(event.phase)\t\(SyncText.redact(event.message))\n"
        guard let data = line.data(using: .utf8) else { return }
        lock.lock()
        defer { lock.unlock() }
        try? handle.write(contentsOf: data)
    }
}

/// Forwards each event immediately. A live stderr sink is not copied into the final result.
/// Other sinks keep at most `replayLimit` lines so a watch cannot retain every round.
private final class LineProgress: OperationProgressSink, @unchecked Sendable {
    static let replayLimit = 24
    private let lock = NSLock()
    private var lines: [String] = []
    private var emitted = 0
    private let forward: any OperationProgressSink
    private let replayInResult: Bool

    init(forward: any OperationProgressSink) {
        self.forward = forward
        replayInResult = !(forward is FileHandleProgressSink)
    }

    func emit(_ event: OperationProgress) {
        let safe = OperationProgress(phase: event.phase, message: SyncText.redact(event.message))
        lock.lock()
        emitted += 1
        lines.append("\(safe.phase)\t\(safe.message)")
        if lines.count > Self.replayLimit { lines.removeFirst(lines.count - Self.replayLimit) }
        lock.unlock()
        forward.emit(safe)
    }

    func text() -> String {
        lock.lock()
        let count = emitted
        let kept = lines
        lock.unlock()
        if !replayInResult {
            return count == 0 ? "" : "进度 \(count) 条已随阶段写出，结果不再重复。\n"
        }
        var body = kept.joined(separator: "\n")
        if !body.isEmpty { body += "\n" }
        if count > kept.count {
            body += "进度共 \(count) 条，结果保留最近 \(kept.count) 条。\n"
        }
        return body
    }
}

private func syncLanes(_ invocation: Invocation, runtime: CLIRuntime, session: URLSession) -> [SyncLane] {
    [
        githubLane(invocation, runtime: runtime, session: session),
        hostedLane(invocation, session: session),
        externalInstallLane(invocation),
        hubCheckoutLane(invocation, runtime: runtime, session: session),
        externalCheckoutLane(invocation),
        metadataLane(invocation, session: session),
    ]
}

private func githubLane(_ invocation: Invocation, runtime: CLIRuntime, session: URLSession) -> SyncLane {
    SyncLane(id: "github", requiresAccount: true, enabled: {
        guard let settings = try? GitHubSyncSettingsStore.load(from: runtime.paths.githubSyncSettingsFile) else { return true }
        return settings.enabled
    }, interval: {
        guard let settings = try? GitHubSyncSettingsStore.load(from: runtime.paths.githubSyncSettingsFile) else {
            return TimeInterval(SyncIntervals.corruptGitHubMinutes * 60)
        }
        return TimeInterval(max(1, settings.intervalMinutes * 60))
    }, run: { context in
        let settings: GitHubSyncSettings
        do {
            settings = try GitHubSyncSettingsStore.load(from: runtime.paths.githubSyncSettingsFile)
        } catch {
            return [laneFailure("github", exitCode: 2, message: "GitHub 同步设置无法读取，未写入。", errorCode: "VALIDATION")]
        }
        guard settings.enabled else { return [laneSkip("github", "已关闭，未写入。")] }
        let hub: HubAPIClient
        do { hub = try await contentHub(invocation, session: session) } catch {
            let failure = contentFailure(error)
            return [laneFailure("github", exitCode: failure.exitCode, message: failure.message, errorCode: failure.errorCode)]
        }
        let hasToken = await runtime.githubTokens.readToken() != nil
        let continueSync: @Sendable () async -> Bool = { await liveRoundMayContinue(context) }
        let writeGate = operationWriteGate(context: context, home: pluginContext(invocation).home)
        do {
            let items = try await GitHubSkillSyncService.syncAll(hub: hub, importer: runtime.skillImporter,
                idempotencyKey: invocation.idempotencyKey + ":round\(context.round)", hasToken: hasToken,
                shouldContinue: continueSync, writeGate: writeGate)
            return items.map(mapGitHub)
        } catch {
            let failure = contentFailure(error)
            return [laneFailure("github", exitCode: failure.exitCode, message: failure.message, errorCode: failure.errorCode)]
        }
    })
}

private func hostedLane(_ invocation: Invocation, session: URLSession) -> SyncLane {
    SyncLane(id: "hosted", requiresAccount: true, enabled: { true }, interval: { SyncIntervals.hosted }, run: { context in
        let contextPlugin = pluginContext(invocation)
        do {
            let api = try await contentHub(invocation, session: session)
            let identity = try await checkoutIdentity(invocation, api: api, home: contextPlugin.home)
            let records = try await ManagedInstallationStore(directory: contextPlugin.installationDirectory).records(identity: identity)
            let (authorization, trusted) = operationAuthorization(context: context, home: contextPlugin.home)
            let updates = await collectInstallationUpdates(records: records, include: { record in
                switch record.origin {
                case .hubCheckout, .hubRevision: true
                case .externalPlugin: false
                }
            }, claim: context.claim, shouldContinue: { await liveRoundMayContinue(context) },
               context: contextPlugin, api: api, invocation: invocation, authorization: authorization, trusted: trusted,
               maintenanceIdentity: identity)
            if updates.isEmpty { return [laneSkip("hosted", "没有需要同步的项目。")] }
            return updates.map { mapInstallationUpdate("hosted", $0) }
        } catch let failure as CLIFailure {
            return [laneFailure("hosted", exitCode: failure.exitCode, message: failure.message, errorCode: failure.errorCode)]
        } catch {
            let failure = contentFailure(error)
            return [laneFailure("hosted", exitCode: failure.exitCode, message: failure.message, errorCode: failure.errorCode)]
        }
    })
}

private func externalInstallLane(_ invocation: Invocation) -> SyncLane {
    let contentChecks = ExternalContentCheckSchedule()
    return SyncLane(id: "external", requiresAccount: false, enabled: { true }, interval: { SyncIntervals.externalInstall }, run: { context in
        let contextPlugin = pluginContext(invocation)
        let store = ManagedInstallationStore(directory: contextPlugin.installationDirectory)
        let installer = ManagedAssetInstaller(stateDirectory: contextPlugin.installationDirectory)
        let (authorization, trusted) = operationAuthorization(context: context, home: contextPlugin.home)
        let records: [ManagedInstallationRecord]
        do { records = try await store.records() } catch {
            return [laneFailure("external", exitCode: 2, message: "安装台账无法读取，未覆盖。", errorCode: "VALIDATION")]
        }
        var updates: [InstallationUpdateItem] = []
        for record in records where record.automaticUpdates {
            guard case .externalPlugin = record.origin else { continue }
            if await !authorization.allowsWrite() {
                updates.append(InstallationUpdateItem(id: record.id, slug: record.slug, origin: installationOriginName(record.origin), outcome: "failed",
                    receiptPending: false, errorCode: "CANCELLED", message: "已取消，未写入。"))
                break
            }
            guard ExternalSkillUpdateService.mayUpdate(record, trusted: trusted) else { continue }
            if await installer.status(record: record) != .intact {
                updates.append(InstallationUpdateItem(id: record.id, slug: record.slug, origin: installationOriginName(record.origin), outcome: "failed",
                    receiptPending: false, errorCode: "EXTERNAL_WRITE_CONFLICT", message: "本机文件不是完整状态，未覆盖。"))
                continue
            }
            guard context.claim.claim(record.centralEntityKey ?? record.id) else { continue }
            let updated = await ExternalInstallationDispatch.updateExternal(record, context: contextPlugin, trusted: trusted,
                authorization: authorization, contentChecks: contentChecks)
            updates.append(updated)
            if updated.errorCode == "CANCELLED" { break }
        }
        if updates.isEmpty { return [laneSkip("external", "没有需要同步的项目。")] }
        return updates.map { mapInstallationUpdate("external", $0) }
    })
}

private func hubCheckoutLane(_ invocation: Invocation, runtime: CLIRuntime, session: URLSession) -> SyncLane {
    SyncLane(id: "checkouts", requiresAccount: true, enabled: { true }, interval: { SyncIntervals.hubCheckout }, run: { context in
        guard case let .ready(account) = context.accountRead else {
            return [laneFailure("checkouts", exitCode: 3, message: "未登录，未写入。", errorCode: "UNAUTHENTICATED")]
        }
        let hub: HubAPIClient
        do { hub = try await contentHub(invocation, session: session) } catch {
            let failure = contentFailure(error)
            return [laneFailure("checkouts", exitCode: failure.exitCode, message: failure.message, errorCode: failure.errorCode)]
        }
        let continueSync: @Sendable () async -> Bool = { await liveRoundMayContinue(context) }
        let writeGate = operationWriteGate(context: context, home: pluginContext(invocation).home)
        do {
            let report = try await CheckoutSyncService.syncAll(hub: hub, store: runtime.skillCheckouts, accountID: account.accountID,
                serviceURL: account.serviceURL, shouldContinue: continueSync, writeGate: writeGate)
            if report.items.isEmpty { return [laneSkip("checkouts", "没有需要同步的项目。")] }
            return report.items.map(mapCheckout)
        } catch {
            let failure = contentFailure(error)
            return [laneFailure("checkouts", exitCode: failure.exitCode, message: failure.message, errorCode: failure.errorCode)]
        }
    })
}

private func externalCheckoutLane(_ invocation: Invocation) -> SyncLane {
    SyncLane(id: "external-checkouts", requiresAccount: false, enabled: { true }, interval: { SyncIntervals.externalCheckout }, run: { context in
        let contextPlugin = pluginContext(invocation)
        let report = await ExternalInstallationDispatch.syncExternalCheckouts(contextPlugin, shouldContinue: {
            await liveRoundMayContinue(context)
        }, writeGate: operationWriteGate(context: context, home: contextPlugin.home))
        if report.ledgerUnavailable {
            return [laneFailure("external-checkouts", exitCode: 2, message: "安装台账无法读取，未删除检出。", errorCode: "VALIDATION")]
        }
        var items = report.items.map(mapExternalCheckout)
        if !report.removed.isEmpty {
            items.append(SyncLaneItem(lane: "external-checkouts", target: "unused", status: .completed, exitCode: 0, message: "已删除未引用且未修改的检出。", wrote: true))
        }
        for kept in report.keptModified {
            items.append(SyncLaneItem(lane: "external-checkouts", target: kept, status: .skipped, exitCode: 0, message: "已修改的检出已保留。", wrote: false))
        }
        if items.isEmpty { return [laneSkip("external-checkouts", "没有需要同步的项目。")] }
        return items
    })
}

private func metadataLane(_ invocation: Invocation, session: URLSession) -> SyncLane {
    SyncLane(id: "metadata", requiresAccount: true, enabled: { true }, interval: { SyncIntervals.metadata }, run: { context in
        guard case let .ready(account) = context.accountRead else {
            return [laneFailure("metadata", exitCode: 3, message: "未登录，未写入。", errorCode: "UNAUTHENTICATED")]
        }
        let hub: HubAPIClient
        do { hub = try await contentHub(invocation, session: session) } catch {
            let failure = contentFailure(error)
            return [laneFailure("metadata", exitCode: failure.exitCode, message: failure.message, errorCode: failure.errorCode)]
        }
        return await pendingMetadataSyncItems(context: pluginContext(invocation), client: hub, service: account.serviceURL, account: account.accountID, isCurrent: {
            await liveRoundMayContinue(context)
        })
    })
}

/// External cancel during `stillCurrent` must not be treated as permission to write.
func liveRoundMayContinue(_ context: SyncRoundContext) async -> Bool {
    if context.isCancelled() { return false }
    let current = await context.stillCurrent()
    if context.isCancelled() { return false }
    return current
}

func operationAuthorization(context: SyncRoundContext, home: URL) -> (authorization: OperationAuthorization, trusted: TrustedSessionIdentity?) {
    let trusted: TrustedSessionIdentity?
    if case let .ready(account) = context.accountRead,
       let device = try? LocalInstallationStore(directory: StatePaths(home: home).deviceLedgerDirectory)
        .deviceID(serviceURL: account.serviceURL, accountID: account.accountID) {
        trusted = TrustedSessionIdentity(serviceURL: account.serviceURL, accountID: account.accountID, deviceID: device)
    } else {
        trusted = nil
    }
    let access = LocalInstallationAccess()
    access.observeCancellation(context.isCancelled)
    let captured = trusted
    let authorization = OperationAuthorization(
        captured: captured,
        current: {
            if context.isCancelled() { return nil }
            guard await context.stillCurrent() else { return nil }
            if context.isCancelled() || !access.isActive { return nil }
            return captured
        },
        access: access,
        isCancelled: context.isCancelled)
    return (authorization, trusted)
}

func operationWriteGate(context: SyncRoundContext, home: URL) -> @Sendable () -> Bool {
    let authorization = operationAuthorization(context: context, home: home).authorization
    return { authorization.writeGate() }
}

/// Process cancellation for a one-shot command. The default `{ true }` gate is not used on this path.
func processWriteGate() -> @Sendable () -> Bool {
    let authorization = processAuthorization()
    return { authorization.writeGate() }
}

func processAuthorization() -> OperationAuthorization {
    let access = LocalInstallationAccess()
    access.observeCancellation { Task.isCancelled }
    return OperationAuthorization(captured: nil, current: { nil }, access: access, isCancelled: { Task.isCancelled })
}

func commandAuthorization(invocation: Invocation, session: URLSession, identity: ManagedInstallationIdentity) -> OperationAuthorization {
    let trusted = TrustedSessionIdentity(serviceURL: identity.serviceURL, accountID: identity.accountID, deviceID: identity.deviceID)
    let access = LocalInstallationAccess()
    return OperationAuthorization(captured: trusted, current: {
        if Task.isCancelled { return nil }
        guard case let .ready(account) = await readSyncAccount(invocation, session: session) else { return nil }
        if Task.isCancelled || !access.isActive { return nil }
        guard account.accountID == trusted.accountID, account.serviceURL == trusted.serviceURL else { return nil }
        return trusted
    }, access: access, isCancelled: { Task.isCancelled })
}

private func readSyncAccount(_ invocation: Invocation, session: URLSession) async -> SyncAccountRead {
    if invocation.token == nil { return .absent }
    do {
        let hub = try await contentHub(invocation, session: session)
        let me = try await hub.me()
        return .ready(SyncAccount(serviceURL: LocalInstallationStore.normalizeServiceURL(invocation.baseURL.absoluteString), accountID: me.account.id.raw))
    } catch let failure as CLIFailure {
        if failure.exitCode == ProcessExitCode.unauthenticated { return .absent }
        return .unavailable(exitCode: failure.exitCode, message: SyncText.redact(failure.message))
    } catch {
        let failure = contentFailure(error)
        if failure.exitCode == ProcessExitCode.unauthenticated { return .absent }
        return .unavailable(exitCode: failure.exitCode, message: SyncText.redact(failure.message))
    }
}

private func mapGitHub(_ item: GitHubSyncItem) -> SyncLaneItem {
    let exitCode = githubItemExit(item)
    switch item.outcome {
    case "updated":
        return SyncLaneItem(lane: "github", target: item.assetID, status: .completed, exitCode: 0, message: item.message ?? "已更新", wrote: true)
    case "upToDate":
        return SyncLaneItem(lane: "github", target: item.assetID, status: .skipped, exitCode: 0, message: item.message ?? "内容未变化。", wrote: false)
    case "canceled":
        return SyncLaneItem(lane: "github", target: item.assetID, status: .failed, exitCode: exitCode, message: item.message ?? "已取消，未写入。", wrote: false, stopsLaterLanes: true, errorCode: "CANCELLED")
    case "conflict":
        return SyncLaneItem(lane: "github", target: item.assetID, status: .failed, exitCode: 4, message: item.message ?? "版本冲突，未覆盖。", wrote: false, errorCode: "CONFLICT")
    default:
        let code = exitCode == 6 ? "NETWORK" : exitCode == 8 ? "FORBIDDEN" : "VALIDATION"
        return SyncLaneItem(lane: "github", target: item.assetID, status: .failed, exitCode: exitCode, message: item.message ?? "同步未完成。", wrote: false, errorCode: code)
    }
}

private func githubItemExit(_ item: GitHubSyncItem) -> Int32 {
    githubSyncExit([item])
}

private func mapCheckout(_ item: CheckoutSyncItem) -> SyncLaneItem {
    let message = item.message ?? ""
    switch item.status {
    case "written", "removed":
        return SyncLaneItem(lane: "checkouts", target: item.assetID, status: .completed, exitCode: 0, message: message.isEmpty ? "已写入检出。" : message, wrote: true)
    case "stopped" where message.contains("canceled"):
        return SyncLaneItem(lane: "checkouts", target: item.assetID, status: .failed, exitCode: 2, message: message, wrote: false, stopsLaterLanes: true, errorCode: "CANCELLED")
    case "stopped" where message.contains("modified"):
        return SyncLaneItem(lane: "checkouts", target: item.assetID, status: .failed, exitCode: 5, message: message, wrote: false, errorCode: "EXTERNAL_WRITE_CONFLICT")
    case "failed", "stopped":
        return SyncLaneItem(lane: "checkouts", target: item.assetID, status: .failed, exitCode: 2, message: message.isEmpty ? "检出未完成。" : message, wrote: false, errorCode: "VALIDATION")
    default:
        return SyncLaneItem(lane: "checkouts", target: item.assetID, status: .skipped, exitCode: 0, message: message, wrote: false)
    }
}

private func mapExternalCheckout(_ item: ExternalCheckoutSyncItem) -> SyncLaneItem {
    let message = item.message ?? ""
    let target = item.pluginID + "\n" + item.externalID
    switch item.status {
    case "updated":
        return SyncLaneItem(lane: "external-checkouts", target: target, status: .completed, exitCode: 0, message: message.isEmpty ? "已更新检出。" : message, wrote: true)
    case "current", "skipped":
        return SyncLaneItem(lane: "external-checkouts", target: target, status: .skipped, exitCode: 0, message: message.isEmpty ? "已是当前检出。" : message, wrote: false)
    case "stopped" where message.contains("canceled"):
        return SyncLaneItem(lane: "external-checkouts", target: target, status: .failed, exitCode: 2, message: message, wrote: false, stopsLaterLanes: true, errorCode: "CANCELLED")
    default:
        return SyncLaneItem(lane: "external-checkouts", target: target, status: .failed, exitCode: 2, message: message.isEmpty ? "检出未完成。" : message, wrote: false, errorCode: "VALIDATION")
    }
}

private func mapInstallationUpdate(_ lane: String, _ item: InstallationUpdateItem) -> SyncLaneItem {
    if item.errorCode == "CANCELLED" {
        return SyncLaneItem(lane: lane, target: item.id, status: .failed, exitCode: 2, message: item.message ?? "已取消，未写入。", wrote: false, stopsLaterLanes: true, errorCode: "CANCELLED")
    }
    switch item.outcome {
    case "updated":
        return SyncLaneItem(lane: lane, target: item.id, status: .completed, exitCode: 0, message: item.message ?? "已更新", wrote: true,
            followUp: item.receiptPending ? "receipt" : nil)
    case "skipped":
        return SyncLaneItem(lane: lane, target: item.id, status: .skipped, exitCode: 0, message: item.message ?? "已跳过。", wrote: false)
    case "receiptPending":
        // A waiting receipt is not a failed install. `.pending` would block the round even at exit 0.
        return SyncLaneItem(lane: lane, target: item.id, status: .skipped, exitCode: 0, message: item.message ?? "安装已保存，等待确认结果", wrote: false, followUp: "receipt")
    default:
        let exitCode = lane == "hosted" ? hostedExit(item.errorCode) : externalFailureCode(item.errorCode)
        return SyncLaneItem(lane: lane, target: item.id, status: .failed, exitCode: exitCode, message: item.message ?? "更新未完成。", wrote: false, errorCode: item.errorCode ?? "VALIDATION")
    }
}

private func normalizedSyncExit(_ code: Int32) -> Int32 {
    code == 0 ? ProcessExitCode.validation : code
}

private func laneSkip(_ lane: String, _ message: String) -> SyncLaneItem {
    SyncLaneItem(lane: lane, target: "*", status: .skipped, exitCode: 0, message: message, wrote: false)
}

private func laneFailure(_ lane: String, exitCode: Int32, message: String, errorCode: String) -> SyncLaneItem {
    SyncLaneItem(lane: lane, target: "*", status: .failed, exitCode: exitCode, message: message, wrote: false, errorCode: errorCode)
}

private func syncCommandResult(_ invocation: Invocation, progress: LineProgress, report: SyncScheduleReport, data: JSONValue, writeFailure: CLIFailure?) -> CLIResult {
    let blocking = report.items.filter { $0.status == .failed || $0.status == .pending }
    let first = blocking.first
    let worst = blocking.max { lhs, rhs in
        normalizedSyncExit(lhs.exitCode) < normalizedSyncExit(rhs.exitCode)
    }
    let windowExit = worst.map { normalizedSyncExit($0.exitCode) } ?? 0
    let useHistory = report.itemsTruncated && (blocking.isEmpty || windowExit < report.exitCode)
    let syncFailure: CLIFailure? = report.succeeded ? nil : CLIFailure(
        exitCode: report.exitCode,
        errorCode: useHistory ? (report.blockingErrorCode ?? "VALIDATION") : (worst?.errorCode ?? first?.errorCode ?? report.blockingErrorCode ?? "VALIDATION"),
        message: useHistory ? (report.blockingMessage ?? "同步未完成。") : (first?.message ?? report.blockingMessage ?? "同步未完成。"),
        details: .null
    )
    let failure = syncFailure ?? writeFailure
    let code = max(report.exitCode, writeFailure?.exitCode ?? 0)
    let text = report.items.map { "\($0.lane)\t\($0.target)\t\($0.status.rawValue)\t\($0.message)" }.joined(separator: "\n")
    let rendered = renderOutcome(json: invocation.json, requestId: invocation.requestId, code: code, data: data, failure: failure,
        text: text.isEmpty ? "0 items" : text)
    var stderr = progress.text()
    if let writeFailure, syncFailure != nil {
        stderr += "报告没有写入：\(writeFailure.message)\n"
    }
    stderr += rendered.stderr
    return CLIResult(code: rendered.code, stdout: rendered.stdout, stderr: stderr)
}

private func loadJob(_ invocation: Invocation, session: URLSession, id: String) async throws -> JobView {
    let jobID = try requireIdentifier(id, name: "id")
    let hub = try await contentHub(invocation, session: session)
    let job: Job
    do {
        job = try await hub.job(id: jobID)
    } catch let error as HubClientError {
        throw mapClientError(error, deploy: false)
    }
    do {
        return try JobObservation.view(job: job, expectedID: jobID)
    } catch let error as JobWatchError {
        if case let .mismatch(expected, actual) = error {
            throw CLIFailure(exitCode: 2, errorCode: "VALIDATION", message: "任务标识不一致。", details: .object(["expected": .string(expected), "actual": .string(actual)]))
        }
        throw CLIFailure.usage("任务读取未完成。")
    }
}

private func activityFailure(_ error: Error) -> CLIFailure {
    guard let error = error as? ActivityReportError else { return CLIFailure.usage("报告文件无法读取。") }
    switch error {
    case .exists:
        return CLIFailure.usage("报告文件已存在。需要覆盖时使用 --overwrite。")
    case .unsafeLocation:
        return CLIFailure(exitCode: 8, errorCode: "FORBIDDEN", message: "报告路径不安全。", details: .null)
    case .unreadable:
        return CLIFailure.usage("报告文件无法读取。")
    case .corrupt:
        return CLIFailure.usage("报告文件已损坏。")
    case .unknownSchema:
        return CLIFailure.usage("报告版本无法识别。")
    }
}
