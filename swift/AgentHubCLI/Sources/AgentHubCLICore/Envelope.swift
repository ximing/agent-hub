import AgentHubContract
import AgentHubCore
import Foundation

public struct CLIResult: Sendable, Equatable {
    public var code: Int32
    public var stdout: String
    public var stderr: String

    public init(code: Int32, stdout: String, stderr: String) {
        self.code = code
        self.stdout = stdout
        self.stderr = stderr
    }
}

private struct ErrorBody: Encodable {
    var code: String
    var message: String
    var details: JSONValue
}

private struct EnvelopeBody: Encodable {
    var ok: Bool
    var data: JSONValue
    var error: ErrorBody?
    var requestId: String

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ok, forKey: .ok)
        try container.encode(data, forKey: .data)
        if let error {
            try container.encode(error, forKey: .error)
        } else {
            try container.encodeNil(forKey: .error)
        }
        try container.encode(requestId, forKey: .requestId)
    }

    enum CodingKeys: String, CodingKey { case ok, data, error, requestId }
}

private struct LooseEnvelope: Decodable {
    var ok: Bool
    var data: JSONValue
}

func renderSuccess(json: Bool, requestId: String, data: JSONValue, text: String) -> CLIResult {
    if json {
        return CLIResult(code: 0, stdout: encodeEnvelope(ok: true, data: data, error: nil, requestId: requestId), stderr: "")
    }
    return CLIResult(code: 0, stdout: text + "\nrequestId: \(requestId)\n", stderr: "")
}

func renderFailure(json: Bool, requestId: String, failure: CLIFailure) -> CLIResult {
    if json {
        let body = ErrorBody(code: failure.errorCode, message: failure.message, details: failure.details)
        return CLIResult(
            code: failure.exitCode,
            stdout: encodeEnvelope(ok: false, data: .null, error: body, requestId: requestId),
            stderr: ""
        )
    }
    return CLIResult(
        code: failure.exitCode,
        stdout: "",
        stderr: "\(failure.errorCode): \(failure.message)\nrequestId: \(requestId)\n"
    )
}

/// Keeps `data` when a batch is only partly finished. `ok` is false when `failure` is set.
/// T6 wiring: the historical failure renderer still nulls `data`; this path is for hosted batches.
func renderOutcome(json: Bool, requestId: String, code: Int32, data: JSONValue, failure: CLIFailure?, text: String) -> CLIResult {
    if json {
        let error = failure.map { ErrorBody(code: $0.errorCode, message: $0.message, details: $0.details) }
        return CLIResult(code: code, stdout: encodeEnvelope(ok: code == 0 && failure == nil, data: data, error: error, requestId: requestId), stderr: "")
    }
    let stderr = failure.map { "\($0.errorCode): \($0.message)\n" } ?? ""
    return CLIResult(code: code, stdout: text + "\nrequestId: \(requestId)\n", stderr: stderr)
}

func renderHelp(code: Int32) -> CLIResult {
    CLIResult(code: code, stdout: cliHelp + "\n", stderr: "")
}

private func encodeEnvelope(ok: Bool, data: JSONValue, error: ErrorBody?, requestId: String) -> String {
    let envelope = EnvelopeBody(ok: ok, data: data, error: error, requestId: requestId)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    guard let encoded = try? encoder.encode(envelope), let text = String(data: encoded, encoding: .utf8) else {
        return "{\"ok\":false,\"data\":null,\"error\":{\"code\":\"VALIDATION\",\"message\":\"could not encode the envelope\",\"details\":null},\"requestId\":\(jsonString(requestId))}\n"
    }
    return text + "\n"
}

func jsonValue<T: Encodable>(_ value: T) throws -> JSONValue {
    let data = try JSONEncoder().encode(value)
    return try JSONDecoder().decode(JSONValue.self, from: data)
}

func loadPlan(from data: Data) throws -> DeploymentPlan {
    if let plan = try? JSONDecoder().decode(DeploymentPlan.self, from: data) {
        return plan
    }
    if let envelope = try? JSONDecoder().decode(LooseEnvelope.self, from: data) {
        guard case .object = envelope.data else {
            throw CLIFailure.usage("plan envelope has no plan in data")
        }
        let inner = try JSONEncoder().encode(envelope.data)
        do {
            return try JSONDecoder().decode(DeploymentPlan.self, from: inner)
        } catch {
            throw CLIFailure.usage("plan envelope data is not a deployment plan")
        }
    }
    throw CLIFailure.usage("plan file is not a deployment plan")
}

func readPlanFile(_ path: String) throws -> Data {
    if path.isEmpty || path.contains("\0") { throw CLIFailure.usage("plan file path is invalid") }
    let url = URL(fileURLWithPath: path)
    do {
        return try Data(contentsOf: url)
    } catch let error as NSError {
        if isPermission(error) {
            throw CLIFailure.localPermission("cannot read plan file: permission denied")
        }
        if error.domain == NSCocoaErrorDomain && (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError) {
            throw CLIFailure.usage("plan file not found")
        }
        throw CLIFailure.usage("cannot read plan file")
    }
}

private func isPermission(_ error: NSError) -> Bool {
    if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError { return true }
    if error.domain == NSPOSIXErrorDomain && (error.code == 1 || error.code == 13) { return true }
    if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError { return isPermission(underlying) }
    return false
}

private func jsonString(_ value: String) -> String {
    let data = try? JSONEncoder().encode(value)
    return data.flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
}
