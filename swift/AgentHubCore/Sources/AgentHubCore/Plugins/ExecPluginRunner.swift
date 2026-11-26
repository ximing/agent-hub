import Darwin
import Foundation

/// Caches verified Node runtime versions per executable path so repeated searches
/// do not spawn an extra `node --version` subprocess on every request.
private actor VerifiedNodeRuntimeCache {
    static let shared = VerifiedNodeRuntimeCache()
    private var versions: [String: String] = [:]

    func version(for path: String) -> String? { versions[path] }
    func store(_ version: String, for path: String) { versions[path] = version }
}

/// One process per request. No shell, ambient credentials, or profile-dependent PATH.
public struct ExecPluginRunner: Sendable {
    public let root: URL
    public let manifest: PluginManifest
    public let resolver: StableBinaryResolver
    private let environment: [String: String]
    private let temporaryDirectory: URL
    public init(root: URL, manifest: PluginManifest, resolver: StableBinaryResolver = .init(),
                environment: [String: String] = ProcessInfo.processInfo.environment,
                temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        self.root = root; self.manifest = manifest; self.resolver = resolver
        self.environment = environment; self.temporaryDirectory = temporaryDirectory
    }
    public func run(action: String, payload: [String: PluginValue] = [:], config: [String: PluginValue] = [:],
                    secrets: [String: String] = [:], timeout: TimeInterval? = nil) async throws -> [String: PluginValue] {
        let checked = try PluginManifestValidator.validate(manifest, root: root)
        guard checked.capabilities.contains(action) else { throw pluginFailure("UNSUPPORTED_ACTION", "Plugin does not support this action.") }
        let secretValues = Array(secrets.values).filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        var stage: URL?
        do {
            var config = config
            var payload = payload
            if action == "fetch" {
                let directory = temporaryDirectory.appendingPathComponent("agent-hub-plugin-stage-" + UUID().uuidString)
                _ = try ManagedDirectory(url: directory, create: true)
                guard chmod(directory.path, 0o700) == 0 else { throw pluginFailure("STAGING_FAILED", "Cannot secure plugin staging directory.") }
                stage = directory
                payload["stagingDir"] = .string(directory.path)
            }
            var directories: [String] = []
            for field in checked.configSchema where field.type == "binaryPath" {
                if let path = config[field.key]?.stringValue {
                    let resolved = try resolver.resolve(field.binaryName ?? URL(fileURLWithPath: path).lastPathComponent, configuredPath: path)
                    directories.append(URL(fileURLWithPath: resolved.path).deletingLastPathComponent().path)
                    config[field.key] = .string(resolved.path)
                }
            }
            let executable = root.appendingPathComponent(checked.executable).standardizedFileURL
            let binary: URL, arguments: [String]
            if checked.runtime?.kind == "node" {
                let node = try resolver.resolve("node", configuredPath: config["nodePath"]?.stringValue)
                config["nodePath"] = .string(node.path)
                binary = URL(fileURLWithPath: node.path); arguments = [executable.path]
                directories.append(binary.deletingLastPathComponent().path)
                if let minimum = checked.runtime?.minVersion {
                    let version: String
                    if let cached = await VerifiedNodeRuntimeCache.shared.version(for: binary.path) {
                        version = cached
                    } else {
                        let result = try await PluginProcess.execute(binary: binary, arguments: ["--version"], directory: root,
                            environment: controlledEnvironment(directories), input: Data(), timeout: 5, stdoutLimit: 1024)
                        let detected = String(decoding: result.stdout, as: UTF8.self)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .trimmingCharacters(in: CharacterSet(charactersIn: "v"))
                        guard result.status == 0,
                              detected.range(of: "^[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression) != nil else {
                            throw pluginFailure("RUNTIME_VERSION", "Plugin runtime is older than the required version.")
                        }
                        await VerifiedNodeRuntimeCache.shared.store(detected, for: binary.path)
                        version = detected
                    }
                    guard version.compare(minimum, options: .numeric) != .orderedAscending else {
                        throw pluginFailure("RUNTIME_VERSION", "Plugin runtime is older than the required version.")
                    }
                }
            } else { binary = executable; arguments = [] }
            let input = PluginValue.object(["protocolVersion": .number(1), "action": .string(action),
                "payload": .object(payload), "config": .object(config), "secrets": .object(secrets.mapValues(PluginValue.string))])
            let bytes = try JSONEncoder().encode(input)
            guard bytes.count <= 1_048_576 else { throw pluginFailure("INVALID_REQUEST", "Plugin request is too large.") }
            let timeouts: [String: TimeInterval] = ["healthcheck": 10, "search": 20, "fetch": 90, "checkUpdates": 30]
            let duration = timeout ?? (timeouts[action] ?? 20)
            let result = try await PluginProcess.execute(binary: binary, arguments: arguments, directory: root,
                environment: controlledEnvironment(directories), input: bytes, timeout: duration)
            guard result.status == 0 else {
                let stderr = Self.redact(String(decoding: result.stderr, as: UTF8.self), secrets: secretValues)
                throw pluginFailure("PLUGIN_EXIT", "Plugin exited unsuccessfully. " + String(stderr.prefix(2048)))
            }
            struct Response: Decodable { let ok: Bool; let data: [String: PluginValue]?; let error: PluginError? }
            guard let response = try? JSONDecoder().decode(Response.self, from: result.stdout) else { throw pluginFailure("INVALID_RESPONSE", "Plugin must return one JSON response object.") }
            guard response.ok else {
                guard let error = response.error else { throw pluginFailure("INVALID_RESPONSE", "Plugin returned an invalid error response.") }
                throw PluginError(code: Self.redact(error.code, secrets: secretValues),
                    message: String(Self.redact(error.message, secrets: secretValues).prefix(4096)), retryable: error.retryable)
            }
            guard var data = response.data else { throw pluginFailure("INVALID_RESPONSE", "Plugin response has no data object.") }
            if let stage {
                guard let path = data["skillDir"]?.stringValue, path.hasPrefix("/"), !path.contains("\0") else { throw pluginFailure("UNSAFE_SKILL_DIR", "Plugin skill directory must be inside its staging directory.") }
                let directory = URL(fileURLWithPath: path).standardizedFileURL
                let canonicalStage = managedCanonicalURL(stage)
                guard managedCanonicalURL(directory).path.hasPrefix(canonicalStage.path + "/") else { throw pluginFailure("UNSAFE_SKILL_DIR", "Plugin skill directory escaped its staging directory.") }
                do { _ = try ManagedDirectory(url: directory, create: false) }
                catch { throw pluginFailure("UNSAFE_SKILL_DIR", "Plugin skill directory contains a link or is not a real staging directory.") }
                data["_stagingDir"] = PluginValue.string(stage.path)
            }
            return data
        } catch {
            if let stage { try? FileManager.default.removeItem(at: stage) }
            if let error = error as? PluginError {
                throw PluginError(code: Self.redact(error.code, secrets: secretValues), message: Self.redact(error.message, secrets: secretValues), retryable: error.retryable)
            }
            if error is CancellationError { throw CancellationError() }
            throw pluginFailure("PLUGIN_FAILED", "Plugin execution failed.")
        }
    }
    private func controlledEnvironment(_ directories: [String]) -> [String: String] {
        var result: [String: String] = ["LANG": "en_US.UTF-8"]
        for key in ["HOME", "USER", "TMPDIR", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy"] { result[key] = environment[key] }
        var paths = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        for path in directories where !paths.contains(path) { paths.append(path) }
        result["PATH"] = paths.joined(separator: ":")
        return result
    }
    public static func redact(_ text: String, secrets: [String]) -> String {
        secrets.filter { !$0.isEmpty }.sorted { $0.count > $1.count }.reduce(text) { $0.replacingOccurrences(of: $1, with: "[REDACTED]") }
    }
}

struct PluginProcessResult: Sendable { let stdout: Data; let stderr: Data; let status: Int32 }

private final class ProcessCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func cancel() { lock.lock(); value = true; lock.unlock() }
}

enum PluginProcess {
    /// Runs process lifecycle and nonblocking pipe I/O on a dedicated background
    /// DispatchQueue using POSIX `poll()`, never occupying `@MainActor` or Swift's
    /// cooperative thread pool.
    static func execute(binary: URL, arguments: [String], directory: URL, environment: [String: String],
                        input: Data, timeout: TimeInterval, stdoutLimit: Int = 4_194_304,
                        stderrLimit: Int = 262_144) async throws -> PluginProcessResult {
        try Task.checkCancellation()
        let cancelled = ProcessCancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = Result {
                        try runBlockingOnBackgroundQueue(
                            binary: binary,
                            arguments: arguments,
                            directory: directory,
                            environment: environment,
                            input: input,
                            timeout: timeout,
                            stdoutLimit: stdoutLimit,
                            stderrLimit: stderrLimit,
                            cancelled: cancelled
                        )
                    }
                    continuation.resume(with: result)
                }
            }
        } onCancel: {
            cancelled.cancel()
        }
    }

    private static func runBlockingOnBackgroundQueue(
        binary: URL,
        arguments: [String],
        directory: URL,
        environment: [String: String],
        input: Data,
        timeout: TimeInterval,
        stdoutLimit: Int,
        stderrLimit: Int,
        cancelled: ProcessCancellationFlag
    ) throws -> PluginProcessResult {
        if cancelled.isCancelled { throw CancellationError() }
        let process = Process(), stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.executableURL = binary; process.arguments = arguments; process.currentDirectoryURL = directory
        process.environment = environment; process.standardInput = stdin; process.standardOutput = stdout; process.standardError = stderr
        do { try process.run() } catch { throw pluginFailure("BINARY_NOT_FOUND", "Cannot start the plugin executable.") }
        let pid = process.processIdentifier
        let ownedGroup = getpgid(pid) == pid ? pid : nil
        try? stdin.fileHandleForReading.close(); try? stdout.fileHandleForWriting.close(); try? stderr.fileHandleForWriting.close()
        let writeFD = stdin.fileHandleForWriting.fileDescriptor
        let outFD = stdout.fileHandleForReading.fileDescriptor
        let errFD = stderr.fileHandleForReading.fileDescriptor
        for fd in [writeFD, outFD, errFD] { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) }
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        var inputClosed = false
        defer {
            if !inputClosed { try? stdin.fileHandleForWriting.close() }
            try? stdout.fileHandleForReading.close(); try? stderr.fileHandleForReading.close()
        }
        var output = Data(), errors = Data(), offset = 0, outEOF = false, errEOF = false
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: .seconds(max(0.01, timeout)))

        func drain(_ fd: Int32, into data: inout Data, limit: Int) throws -> Bool {
            var buffer = [UInt8](repeating: 0, count: 16_384)
            for _ in 0..<32 {
                let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if count == 0 { return true }
                if count < 0 {
                    if errno == EAGAIN || errno == EWOULDBLOCK { return false }
                    if errno == EINTR { continue }
                    throw pluginFailure("PLUGIN_IO", "Cannot read plugin output.")
                }
                guard data.count + count <= limit else { throw pluginFailure("PLUGIN_OUTPUT_TOO_LARGE", "Plugin output exceeded its limit.") }
                data.append(buffer, count: count)
            }
            return false
        }

        do {
            while true {
                if cancelled.isCancelled { throw CancellationError() }
                guard clock.now < deadline else { throw pluginFailure("PLUGIN_TIMEOUT", "Plugin request timed out.") }
                if !outEOF { outEOF = try drain(outFD, into: &output, limit: stdoutLimit) }
                if !errEOF { errEOF = try drain(errFD, into: &errors, limit: stderrLimit) }
                if !inputClosed {
                    if offset < input.count {
                        let count = input.withUnsafeBytes { Darwin.write(writeFD, $0.baseAddress!.advanced(by: offset), min(16_384, input.count - offset)) }
                        if count > 0 { offset += count }
                        else if count < 0 && errno != EAGAIN && errno != EINTR { throw pluginFailure("PLUGIN_IO", "Plugin closed its input early.") }
                    }
                    if offset == input.count { try stdin.fileHandleForWriting.close(); inputClosed = true }
                }
                if !process.isRunning && outEOF && errEOF { break }

                var fds: [pollfd] = []
                if !outEOF { fds.append(pollfd(fd: outFD, events: Int16(POLLIN), revents: 0)) }
                if !errEOF { fds.append(pollfd(fd: errFD, events: Int16(POLLIN), revents: 0)) }
                if !inputClosed && offset < input.count { fds.append(pollfd(fd: writeFD, events: Int16(POLLOUT), revents: 0)) }
                if fds.isEmpty {
                    usleep(10_000)
                } else {
                    _ = fds.withUnsafeMutableBufferPointer { Darwin.poll($0.baseAddress, nfds_t($0.count), 50) }
                }
            }
            return PluginProcessResult(stdout: output, stderr: errors, status: process.terminationStatus)
        } catch {
            let signalTarget = ownedGroup.map { -$0 } ?? pid
            func groupIsRunning() -> Bool { ownedGroup != nil && kill(signalTarget, 0) == 0 }
            if process.isRunning || groupIsRunning() {
                _ = kill(signalTarget, SIGTERM)
                let grace = clock.now.advanced(by: .seconds(2))
                while (process.isRunning || groupIsRunning()) && clock.now < grace { usleep(10_000) }
                if process.isRunning || groupIsRunning() {
                    _ = kill(signalTarget, SIGKILL)
                    let killedDeadline = clock.now.advanced(by: .seconds(1))
                    while process.isRunning && clock.now < killedDeadline { usleep(10_000) }
                }
            }
            throw error
        }
    }
}
