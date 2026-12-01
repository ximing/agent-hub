import AgentHubContract
import AgentHubCore
import ArgumentParser
import Foundation

struct DevicesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "devices",
        abstract: "查看或登记当前 Mac 的设备。",
        subcommands: [DevicesListCommand.self, DevicesRegisterCommand.self] as [any ParsableCommand.Type] + CLICommandExtensions.devices
    )
}

struct DeviceListReport: Encodable { var devices: [DeviceRow] }

struct DeviceRow: Encodable {
    var id: String
    var name: String
    var thisMachine: Bool
}

struct DevicesListCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "列出账户设备。只有台账 id 出现在 me.devices 时才标记本机。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let serviceURL = try resolveCLIServiceURL(invocation)
        let token = try await resolvedHubToken(invocation, serviceURL: serviceURL)
        let client = (invocation.runtime?.makeClient ?? CLIRuntime.defaultMakeClient)(serviceURL, token, session)
        let profile: Me
        do { profile = try await client.me() } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
        let ledger = try ledgerIdentity(invocation, serviceURL: serviceURL, accountID: profile.account.id.raw)
        let rows = profile.devices.map { DeviceRow(id: $0.id.raw, name: $0.name, thisMachine: $0.id.raw == ledger) }
        let lines = rows.map { "\($0.id)\t\($0.name)\tthisMachine=\($0.thisMachine)" }
        return try finish(invocation, value: DeviceListReport(devices: rows), text: lines.joined(separator: "\n"))
    }
}

struct DevicesRegisterCommand: CLICommand {
    static let configuration = CommandConfiguration(commandName: "register", abstract: "用已有 PAT 复用或登记本机设备。不签发新的 PAT。")
    @OptionGroup var globals: GlobalOptions
    var values: [String: String] { [:] }
    func execute(_ invocation: Invocation, session: URLSession) async throws -> CLIResult {
        let serviceURL = try resolveCLIServiceURL(invocation)
        let token = try await resolvedHubToken(invocation, serviceURL: serviceURL)
        guard let runtime = invocation.runtime else { throw CLIFailure.usage("CLI runtime is not configured") }
        let client = runtime.makeClient(serviceURL, token, session)
        let profile: Me
        do { profile = try await client.me() } catch let error as HubClientError { throw mapClientError(error, deploy: false) }
        let repository = LocalInstallationRepository(store: LocalInstallationStore(directory: runtime.paths.deviceLedgerDirectory))
        let access = LocalInstallationAccess()
        let resolved = try await DeviceRegistration.resolvedID(
            serviceURL: serviceURL,
            accountID: profile.account.id.raw,
            devices: profile.devices,
            name: AuthenticationDeviceName.current(),
            repository: repository,
            access: access,
            idempotencyKey: invocation.idempotencyKey
        ) { request, key in
            try await client.createDevice(request, idempotencyKey: key)
        }
        let report = ["id": resolved.id, "created": resolved.created ? "true" : "false", "serviceURL": serviceURL.absoluteString]
        let text = "id: \(resolved.id)\ncreated: \(resolved.created)\nserviceURL: \(serviceURL.absoluteString)"
        return try finish(invocation, value: report, text: text)
    }
}

private func ledgerIdentity(_ invocation: Invocation, serviceURL: URL, accountID: String) throws -> String? {
    guard let runtime = invocation.runtime else { return nil }
    return try LocalInstallationStore(directory: runtime.paths.deviceLedgerDirectory)
        .deviceID(serviceURL: serviceURL.absoluteString, accountID: accountID)
}
