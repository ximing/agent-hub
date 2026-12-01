import AgentHubContract
import AgentHubCore
import Foundation

/// Cross-process driver for outbox and inventory mutations. It calls the public Core APIs and a temporary home only.
@main
struct AgentHubStateProbe {
    static func main() {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            guard let command = arguments.first else {
                throw ProbeError("usage: AgentHubStateProbe <command> --key value")
            }
            let options = parseOptions(Array(arguments.dropFirst()))
            if let ready = options["ready"] {
                try Data("ready\n".utf8).write(to: URL(fileURLWithPath: ready), options: .atomic)
            }
            if let start = options["start"] {
                try waitForFile(URL(fileURLWithPath: start))
            }
            switch command {
            case "outbox-enqueue":
                try enqueue(options)
            case "outbox-drop":
                try drop(options)
            case "outbox-revoke":
                try revoke(options)
            case "outbox-refresh":
                try refreshLoop(options)
            case "checkout-prune":
                try checkoutPrune(options)
            case "checkout-remove-source":
                try checkoutRemoveSource(options)
            case "checkout-install":
                try checkoutInstall(options)
            case "inventory-authorize":
                try authorize(options)
            case "inventory-revoke":
                try revokeRoot(options)
            case "inventory-add-read-root":
                try addReadRoot(options)
            default:
                throw ProbeError("unknown command \(command)")
            }
            let line = "ok pid=\(ProcessInfo.processInfo.processIdentifier)\n"
            FileHandle.standardOutput.write(Data(line.utf8))
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(1)
        }
    }
}

private struct ProbeError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

private func parseOptions(_ arguments: [String]) -> [String: String] {
    var result: [String: String] = [:]
    var index = 0
    while index < arguments.count {
        let token = arguments[index]
        if token.hasPrefix("--"), index + 1 < arguments.count {
            result[String(token.dropFirst(2))] = arguments[index + 1]
            index += 2
        } else {
            index += 1
        }
    }
    return result
}

private func required(_ options: [String: String], _ key: String) throws -> String {
    guard let value = options[key], !value.isEmpty else { throw ProbeError("missing --\(key)") }
    return value
}

private func waitForFile(_ url: URL) throws {
    let deadline = Date().addingTimeInterval(20)
    while !FileManager.default.fileExists(atPath: url.path) {
        if Date() > deadline { throw ProbeError("timed out waiting for \(url.path)") }
        Thread.sleep(forTimeInterval: 0.01)
    }
}

private func repeatCount(_ options: [String: String]) throws -> Int {
    let raw = options["repeat"] ?? options["count"] ?? "1"
    guard let value = Int(raw), value > 0 else { throw ProbeError("repeat must be a positive integer") }
    return value
}

private func homeURL(_ options: [String: String]) throws -> URL {
    URL(fileURLWithPath: try required(options, "home"), isDirectory: true)
}

private func reference(externalID: String) throws -> ExternalReference {
    try ExternalReference(
        pluginId: "example-skills", externalId: externalID, externalName: "sample",
        upstreamVersion: nil, expectedDigest: nil, locatorHints: [:])
}

private func entry(id: String, installationID: String, externalID: String) throws -> ExternalMetadataEntry {
    ExternalMetadataEntry(
        id: id, installationID: installationID, identity: .localOnly,
        serviceURL: "https://example.test", accountID: "11111111-1111-4111-8111-111111111111",
        hubAssetID: nil, slug: "sample", title: "Sample", tags: [], note: "",
        reference: try reference(externalID: externalID))
}

private func enqueue(_ options: [String: String]) throws {
    let home = try homeURL(options)
    let prefix = try required(options, "prefix")
    let count = try repeatCount(options)
    let store = ExternalMetadataOutboxStore(home: home)
    for index in 0..<count {
        let id = "\(prefix)-\(index)"
        try store.enqueue(try entry(id: id, installationID: id, externalID: id))
    }
}

private func drop(_ options: [String: String]) throws {
    let store = ExternalMetadataOutboxStore(home: try homeURL(options))
    let entryID = try required(options, "entry")
    let repeats = try repeatCount(options)
    for _ in 0..<repeats {
        try store.drop(entryID: entryID)
    }
}

private func revoke(_ options: [String: String]) throws {
    let store = ExternalMetadataOutboxStore(home: try homeURL(options))
    let installationID = try required(options, "installation")
    let repeats = try repeatCount(options)
    for _ in 0..<repeats {
        try store.revoke(installationID: installationID)
    }
    if let did = options["did"] {
        guard FileManager.default.createFile(atPath: did, contents: Data("revoked\n".utf8)) else {
            throw ProbeError("could not write \(did)")
        }
    }
}

/// Refreshes one captured authorization until `--stop`. After revocation is visible, a later refresh must not write consent back.
private func refreshLoop(_ options: [String: String]) throws {
    let store = ExternalMetadataOutboxStore(home: try homeURL(options))
    let installationID = try required(options, "installation")
    let stop = URL(fileURLWithPath: try required(options, "stop"), isDirectory: false)
    let seen = options["seen"].map { URL(fileURLWithPath: $0, isDirectory: false) }
    let initial = try store.load()
    guard let consent = initial.consents[installationID],
          let existing = initial.entries.first(where: { $0.installationID == installationID }) else {
        throw ProbeError("missing consent to refresh")
    }
    let expected = ExternalMetadataAuthorization(installationID: installationID, serviceURL: consent.serviceURL,
        accountID: consent.accountID, generation: consent.generation)
    if let armed = options["armed"] {
        guard FileManager.default.createFile(atPath: armed, contents: Data("armed\n".utf8)) else {
            throw ProbeError("could not write \(armed)")
        }
    }
    let deadline = Date().addingTimeInterval(20)
    var observed = false
    while !FileManager.default.fileExists(atPath: stop.path) {
        if Date() > deadline { throw ProbeError("refresh stop timed out") }
        let before = try store.load()
        let revokedMarker = before.revokedGenerations[installationID] ?? 0
        let sawRevocation = revokedMarker >= consent.generation || (before.consents[installationID] == nil && revokedMarker > 0)
        _ = try store.refresh(existing, expected: expected)
        if sawRevocation {
            observed = true
            let after = try store.load()
            if after.consents[installationID] != nil { throw ProbeError("refresh resurrected consent") }
            if let seen, !FileManager.default.fileExists(atPath: seen.path) {
                guard FileManager.default.createFile(atPath: seen.path, contents: Data("seen\n".utf8)) else {
                    throw ProbeError("could not write \(seen.path)")
                }
            }
        }
        Thread.sleep(forTimeInterval: 0.005)
    }
    if !observed { throw ProbeError("refresh never observed revocation") }
}

private func checkoutPrune(_ options: [String: String]) throws {
    let home = try homeURL(options)
    let state = URL(fileURLWithPath: try required(options, "state"), isDirectory: true)
    let readFile = URL(fileURLWithPath: try required(options, "read"), isDirectory: false)
    let goFile = URL(fileURLWithPath: try required(options, "go"), isDirectory: false)
    let store = LocalExternalSkillCheckoutStore(home: home)
    let signal = ProbeSignal()
    let box = PruneBox()
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        box.report = await ExternalCheckoutSync.coordinatedPrune(installationDirectory: state, store: store, afterRead: {
            if !FileManager.default.createFile(atPath: readFile.path, contents: Data("read\n".utf8)) {
                signal.message = "read signal failed"
                return
            }
            let deadline = Date().addingTimeInterval(20)
            while !FileManager.default.fileExists(atPath: goFile.path) {
                if Date() > deadline {
                    signal.message = "go timed out"
                    return
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
        })
        semaphore.signal()
    }
    if semaphore.wait(timeout: .now() + 25) == .timedOut { throw ProbeError("prune timed out") }
    if let message = signal.message { throw ProbeError(message) }
    if box.report?.ledgerUnavailable == true { throw ProbeError("ledger unavailable") }
}

/// Same locked read-then-delete the CLI uninstall tail uses, with a barrier between the two.
private func checkoutRemoveSource(_ options: [String: String]) throws {
    let home = try homeURL(options)
    let state = URL(fileURLWithPath: try required(options, "state"), isDirectory: true)
    let pluginID = options["plugin"] ?? "example-skills"
    let externalID = try required(options, "external")
    let readFile = URL(fileURLWithPath: try required(options, "read"), isDirectory: false)
    let goFile = URL(fileURLWithPath: try required(options, "go"), isDirectory: false)
    let store = LocalExternalSkillCheckoutStore(home: home)
    let signal = ProbeSignal()
    let box = PruneBox()
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        box.report = await ExternalCheckoutSync.coordinatedRemoveIfUnused(installationDirectory: state, store: store,
            pluginID: pluginID, externalID: externalID, afterRead: {
                if !FileManager.default.createFile(atPath: readFile.path, contents: Data("read\n".utf8)) {
                    signal.message = "read signal failed"
                    return
                }
                let deadline = Date().addingTimeInterval(20)
                while !FileManager.default.fileExists(atPath: goFile.path) {
                    if Date() > deadline {
                        signal.message = "go timed out"
                        return
                    }
                    Thread.sleep(forTimeInterval: 0.01)
                }
            })
        semaphore.signal()
    }
    if semaphore.wait(timeout: .now() + 25) == .timedOut { throw ProbeError("remove timed out") }
    if let message = signal.message { throw ProbeError(message) }
    if box.report?.ledgerUnavailable == true { throw ProbeError("ledger unavailable") }
}

private func checkoutInstall(_ options: [String: String]) throws {
    let home = try homeURL(options)
    let state = URL(fileURLWithPath: try required(options, "state"), isDirectory: true)
    let source = URL(fileURLWithPath: try required(options, "source"), isDirectory: true)
    let externalID = try required(options, "external")
    let blocked = URL(fileURLWithPath: try required(options, "blocked"), isDirectory: false)
    let installer = LocalExternalSkillInstaller(stateDirectory: state)
    let request = LocalExternalSkillInstallRequest(
        identity: .localOnly, pluginID: "example-skills", externalID: externalID, externalName: externalID,
        title: externalID, sourceDirectory: source,
        authorization: try ManagedInstallationAuthorization(home: home, product: .claude))
    let deadline = Date().addingTimeInterval(20)
    var installed = false
    while Date() < deadline {
        do {
            _ = try awaitApply(installer, request)
            installed = true
            break
        } catch let error as ManagedInstallationError where error == .busy {
            if !FileManager.default.fileExists(atPath: blocked.path) {
                guard FileManager.default.createFile(atPath: blocked.path, contents: Data("busy\n".utf8)) else {
                    throw ProbeError("could not write \(blocked.path)")
                }
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }
    guard installed else { throw ProbeError("install stayed busy") }
    let package = try ExternalSkillPackageReader.read(url: source)
    let files = package.files.map {
        LocalExternalSkillCheckoutFile(relativePath: $0.relativePath, data: $0.data, executable: $0.executable)
    }
    if let message = ExternalCheckoutSync.remember(
        store: LocalExternalSkillCheckoutStore(home: home), pluginID: "example-skills", externalID: externalID,
        slug: package.suggestedSlug, files: files, installationDirectory: state) {
        throw ProbeError(message)
    }
}

private func awaitApply(_ installer: LocalExternalSkillInstaller, _ request: LocalExternalSkillInstallRequest) throws -> ManagedInstallationRecord {
    let box = ApplyBox()
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        do { box.record = try await installer.apply(request) }
        catch { box.error = error }
        semaphore.signal()
    }
    if semaphore.wait(timeout: .now() + 25) == .timedOut { throw ProbeError("apply timed out") }
    if let error = box.error { throw error }
    guard let record = box.record else { throw ProbeError("apply returned no record") }
    return record
}

private final class ProbeSignal: @unchecked Sendable {
    var message: String?
}

private final class PruneBox: @unchecked Sendable {
    var report: ExternalCheckoutSyncReport?
}

private final class ApplyBox: @unchecked Sendable {
    var record: ManagedInstallationRecord?
    var error: Error?
}

private func inventoryStore(_ options: [String: String]) throws -> (InventoryConfigurationStore, URL) {
    let home = try homeURL(options)
    let file = URL(fileURLWithPath: try required(options, "file"), isDirectory: false)
    return (InventoryConfigurationStore(file: file), home)
}

private func authorize(_ options: [String: String]) throws {
    let (store, home) = try inventoryStore(options)
    let root = try required(options, "root")
    let repeats = try repeatCount(options)
    for _ in 0..<repeats {
        try store.mutate(home: home) { state in
            var ids = state.authorizedRootIDs
            ids.insert(root)
            InventoryConfigurationEditor.authorize(&state, rootIDs: ids)
        }
    }
}

private func revokeRoot(_ options: [String: String]) throws {
    let (store, home) = try inventoryStore(options)
    let root = try required(options, "root")
    let repeats = try repeatCount(options)
    for _ in 0..<repeats {
        try store.mutate(home: home) { state in
            var ids = state.authorizedRootIDs
            ids.remove(root)
            InventoryConfigurationEditor.authorize(&state, rootIDs: ids)
        }
    }
}

private func addReadRoot(_ options: [String: String]) throws {
    let (store, home) = try inventoryStore(options)
    let directory = URL(fileURLWithPath: try required(options, "directory"), isDirectory: true)
    let repeats = try repeatCount(options)
    for _ in 0..<repeats {
        try store.mutate(home: home) { state in
            InventoryConfigurationEditor.addReadRoot(&state, directory: directory)
        }
    }
}
