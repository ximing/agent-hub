import Darwin
import FileBackend
import Foundation

public enum PluginInstallMode: Sendable { case copy, developmentLink }
public struct PreparedPluginInstall: Sendable {
    public let manifest: PluginManifest
    public let sourceSpec: PluginSourceSpec
    public let resolvedRevision: String?
    public var commitSha: String? { resolvedRevision }
    public let packageDigest: String
    public let replacesExistingPlugin: Bool
    public let executableChanged: Bool
    public let contentPolicyBroadened: Bool
    public let capabilitiesChanged: Bool
    public var requiresTrustReview: Bool { true }
    public let suggestedConfiguration: [String: PluginValue]
    let previousDigest: String?
    let files: [String: PluginPackageFile]
}
struct PluginPackageFile: Sendable { let bytes: Data; let executable: Bool }

/// Preparation never executes plugin code or writes to the managed registry.
/// Calling commitInstall is the caller's explicit trust gate acceptance.
public actor PluginInstaller {
    public let registry: PluginRegistryStore
    private let transport: any BoundedHTTPTransport
    private let resolver: StableBinaryResolver
    private let temporaryDirectory: URL
    private let hooks: PluginInstallerHooks
    public init(registry: PluginRegistryStore, resolver: StableBinaryResolver = .init(),
                transport: any BoundedHTTPTransport = NetworkSessionFactory.makeBoundedTransport(purpose: .artifact),
                temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        self.registry = registry; self.resolver = resolver; self.transport = transport; self.temporaryDirectory = temporaryDirectory
        hooks = PluginInstallerHooks()
    }
    init(registry: PluginRegistryStore, temporaryDirectory: URL, hooks: PluginInstallerHooks) {
        self.registry = registry; resolver = StableBinaryResolver(); transport = NetworkSessionFactory.makeBoundedTransport(purpose: .artifact)
        self.temporaryDirectory = temporaryDirectory; self.hooks = hooks
    }
    public func prepareInstall(source: PluginSourceSpec) async throws -> PreparedPluginInstall {
        let source = try source.validated()
        var revision: String?
        let files: [String: PluginPackageFile]
        switch source {
        case .localDirectory(let url, _): files = try pluginPackageFiles(root: url, sanitizeLocalSource: true)
        case .archive(let url, let digest): files = try await archiveFiles(url: url, digest: digest)
        case .manifest(let url):
            struct DownloadManifest: Decodable { let downloadUrl: URL; let sha256: String }
            let data = try await download(url, limit: PluginManifestValidator.maxBytes)
            guard let descriptor = try? JSONDecoder().decode(DownloadManifest.self, from: data),
                  descriptor.downloadUrl.scheme == "https", descriptor.downloadUrl.user == nil, descriptor.downloadUrl.password == nil,
                  descriptor.sha256.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw pluginFailure("INVALID_SOURCE", "Download manifest must specify an HTTPS archive and SHA-256 digest.") }
            guard case .archive = try PluginSourceSpec.parse(descriptor.downloadUrl.absoluteString) else { throw pluginFailure("INVALID_SOURCE", "Download manifest must point to a supported archive.") }
            files = try await archiveFiles(url: descriptor.downloadUrl, digest: descriptor.sha256)
        case .git(let remote, let path, let ref):
            let stage = try makeTemporaryDirectory()
            defer { try? FileManager.default.removeItem(at: stage) }
            let checkout = stage.appendingPathComponent("checkout")
            var args = ["-c", "core.hooksPath=/dev/null", "-c", "protocol.file.allow=never", "-c", "protocol.ext.allow=never", "clone", "--depth", "1", "--filter=blob:none", "--no-checkout"]
            let exactCommit = ref?.range(of: "^[a-fA-F0-9]{40,64}$", options: .regularExpression) != nil
            if let ref, ref != "HEAD", !exactCommit { args += ["--branch", ref] }
            args += ["--", remote, checkout.path]
            _ = try await git(args, directory: stage, readUserConfig: true)
            if exactCommit, let ref {
                _ = try await git(["-C", checkout.path, "-c", "core.hooksPath=/dev/null", "-c", "protocol.file.allow=never", "-c", "protocol.ext.allow=never", "fetch", "--depth", "1", "--", "origin", ref], directory: stage, readUserConfig: true)
                _ = try await git(["-C", checkout.path, "update-ref", "HEAD", "FETCH_HEAD"], directory: stage)
            }
            if let path { _ = try await git(["-C", checkout.path, "sparse-checkout", "set", "--no-cone", "--", path], directory: stage) }
            _ = try await git(["-C", checkout.path, "-c", "core.hooksPath=/dev/null", "checkout", "--force", "HEAD", "--"], directory: stage)
            let sha = try await git(["-C", checkout.path, "rev-parse", "--verify", "HEAD"], directory: stage)
            let value = String(decoding: sha, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.range(of: "^[a-f0-9]{40,64}$", options: .regularExpression) != nil else { throw pluginFailure("GIT_FAILED", "Git did not return a valid commit identity.") }
            revision = value
            files = try pluginPackageFiles(root: path.map { checkout.appendingPathComponent($0) } ?? checkout)
        }
        guard let manifestFile = files["provider.json"] else { throw pluginFailure("INVALID_MANIFEST", "Plugin root has no provider.json.") }
        let manifest = try PluginManifestValidator.decode(manifestFile.bytes)
        let entry = manifest.executable.hasPrefix("./") ? String(manifest.executable.dropFirst(2)) : manifest.executable
        guard let executable = files[entry], manifest.runtime?.kind == "node" || executable.executable else { throw pluginFailure("INVALID_EXECUTABLE", "Plugin entry point is missing or is not executable.") }
        let existing = try await registry.plugin(id: manifest.id)
        var suggestions: [String: PluginValue] = [:]
        for field in manifest.configSchema where field.type != "secret" {
            if let value = field.defaultValue { suggestions[field.key] = value }
            if field.type == "binaryPath", let name = field.binaryName, let resolved = try? resolver.resolve(name) { suggestions[field.key] = .string(resolved.path) }
        }
        return PreparedPluginInstall(manifest: manifest, sourceSpec: source, resolvedRevision: revision,
            packageDigest: pluginPackageDigest(files), replacesExistingPlugin: existing != nil,
            executableChanged: existing.map { $0.manifest.executable != manifest.executable || $0.manifest.runtime != manifest.runtime } ?? false,
            contentPolicyBroadened: existing?.manifest.contentPolicy == "metadataOnly" && manifest.contentPolicy == "hostedAllowed",
            capabilitiesChanged: existing.map { Set($0.manifest.capabilities) != Set(manifest.capabilities) } ?? false,
            suggestedConfiguration: suggestions, previousDigest: existing?.packageDigest, files: files)
    }
    public func prepareInstall(source: String) async throws -> PreparedPluginInstall { try await prepareInstall(source: PluginSourceSpec.parse(source)) }
    public func checkPluginUpdate(id: String) async throws -> PreparedPluginInstall? {
        guard let record = try await registry.plugin(id: id) else { throw pluginFailure("PLUGIN_NOT_FOUND", "Plugin is not installed.") }
        let prepared = try await prepareInstall(source: record.sourceSpec)
        guard prepared.manifest.id == id else { throw pluginFailure("PLUGIN_ID_CHANGED", "Plugin source now declares a different identity.") }
        return prepared.packageDigest == record.packageDigest ? nil : prepared
    }
    public func applyPluginUpdate(prepared: PreparedPluginInstall, mode: PluginInstallMode = .copy) throws -> PluginRegistration {
        guard prepared.replacesExistingPlugin else { throw pluginFailure("PLUGIN_NOT_FOUND", "Update requires an existing plugin.") }
        return try commitInstall(prepared: prepared, mode: mode)
    }
    public func commitInstall(prepared: PreparedPluginInstall, mode: PluginInstallMode = .copy) throws -> PluginRegistration {
        try Task.checkCancellation()
        let files = PluginRegistryFiles(directory: registry.directory), lock = try files.lock(); defer { lock.release() }
        try recoverPending(files: files)
        var records = try files.load()
        let previous = records.first { $0.id == prepared.manifest.id }
        guard previous?.packageDigest == prepared.previousDigest else { throw pluginFailure("PLUGIN_CONFLICT", "Plugin changed since review; prepare it again.") }
        let root = try files.secureRoot(create: true), backend = try AnchoredRoot.open(url: root.url)
        guard try root.read("plugin-removal.json", limit: 1_048_576) == nil else { throw pluginFailure("PLUGIN_RECOVERY_REQUIRED", "Complete the pending plugin removal before installing plugins.") }
        let name = prepared.manifest.id, destination = root.url.appendingPathComponent(name)
        let exists = try backend.exists(relativePath: name)
        if let previous, previous.developmentDirectory == nil {
            guard exists, try pluginPackageDigest(pluginPackageFiles(root: destination)) == previous.packageDigest else { throw pluginFailure("MODIFIED_PLUGIN", "Managed plugin files changed; they were preserved.") }
        } else if exists { throw pluginFailure("UNOWNED_PLUGIN", "An unowned plugin directory already exists.") }
        let development: URL?
        switch mode {
        case .copy: development = nil
        case .developmentLink:
            guard case .localDirectory(let url, true) = prepared.sourceSpec,
                  try pluginPackageDigest(pluginPackageFiles(root: url, sanitizeLocalSource: true)) == prepared.packageDigest else { throw pluginFailure("INVALID_SOURCE", "Development linking requires an explicitly selected, unchanged local source.") }
            development = url
        }
        // A mode change would need a separate reviewed removal; never silently
        // delete a previously managed directory or take over a local source.
        guard previous == nil || (previous?.developmentDirectory == nil) == (development == nil) else { throw pluginFailure("PLUGIN_MODE_CHANGED", "Remove the plugin before changing its installation mode.") }
        let allowedConfig = Set(prepared.manifest.configSchema.filter { $0.type != "secret" }.map(\.key)).union(["nodePath"])
        let registration = PluginRegistration(manifest: prepared.manifest, sourceSpec: prepared.sourceSpec,
            resolvedRevision: prepared.resolvedRevision, packageDigest: prepared.packageDigest,
            enabled: previous?.enabled ?? true, config: (previous?.config ?? [:]).filter { allowedConfig.contains($0.key) }, developmentDirectory: development)
        if development != nil {
            records.removeAll { $0.id == name }; records.append(registration); try files.save(records); return registration
        }
        let bytes = prepared.files.mapValues(\.bytes)
        var pending: PluginPendingInstall
        if previous != nil {
            let expectation = try backend.snapshotDirectory(relativePath: name)
            let attempt = try backend.stageDirectorySwitch(relativePath: name, replacementFiles: bytes, expected: expectation)
            let journal = try backend.journal(of: attempt.id)
            guard let stage = journal.stagedRelativePath else { throw pluginFailure("PLUGIN_COMMIT_FAILED", "Plugin stage was not created.") }
            try setPackagePermissions(root: root, stage: stage, files: prepared.files)
            pending = PluginPendingInstall(registration: registration, stage: stage, backendAttemptID: attempt.id,
                stagedIdentity: try backend.fileIdentity(relativePath: stage))
        } else {
            let stage = ".plugin-stage-" + UUID().uuidString
            for (path, entry) in prepared.files.sorted(by: { $0.key < $1.key }) { _ = try backend.createFile(relativePath: stage + "/" + path, bytes: entry.bytes) }
            try setPackagePermissions(root: root, stage: stage, files: prepared.files)
            pending = PluginPendingInstall(registration: registration, stage: stage, backendAttemptID: nil,
                stagedIdentity: try backend.fileIdentity(relativePath: stage))
        }
        pending.admitted = true
        try root.write("plugin-pending.json", data: JSONEncoder().encode(pending))
        try hooks.afterAdmission?()
        // The durable admission is the recovery authority after this point.
        try finish(pending: pending, files: files, root: root, backend: backend)
        return registration
    }
    public func recover() async throws {
        let files = PluginRegistryFiles(directory: registry.directory), lock = try files.lock(); defer { lock.release() }
        try recoverPending(files: files)
        let root = try files.secureRoot(create: true)
        if let removal = try pendingRemoval(root: root) { try await finishRemoval(removal, root: root, files: files) }
    }
    public func removePlugin(id: String) async throws {
        guard PluginManifestValidator.validID(id) else { throw pluginFailure("INVALID_PLUGIN_ID", "Invalid plugin identifier.") }
        let files = PluginRegistryFiles(directory: registry.directory), lock = try files.lock(); defer { lock.release() }
        try recoverPending(files: files)
        let root = try files.secureRoot(create: false)
        if let pending = try pendingRemoval(root: root) {
            guard pending.registration.id == id else { throw pluginFailure("PLUGIN_RECOVERY_REQUIRED", "Another plugin removal needs recovery.") }
            try await finishRemoval(pending, root: root, files: files); return
        }
        let records = try files.load()
        guard let record = records.first(where: { $0.id == id }) else { return }
        let backend = try AnchoredRoot.open(url: root.url)
        let pending = PluginPendingRemoval(registration: record, capturedName: ".plugin-removed-" + UUID().uuidString,
            directoryIdentity: record.developmentDirectory == nil ? try backend.fileIdentity(relativePath: id) : nil)
        if record.developmentDirectory == nil {
            guard try pluginPackageDigest(pluginPackageFiles(root: root.url.appendingPathComponent(id))) == record.packageDigest else { throw pluginFailure("MODIFIED_PLUGIN", "Managed plugin files changed; they were preserved.") }
        }
        try root.write("plugin-removal.json", data: JSONEncoder().encode(pending))
        try await finishRemoval(pending, root: root, files: files)
    }
    private func pendingRemoval(root: ManagedDirectory) throws -> PluginPendingRemoval? {
        guard let data = try root.read("plugin-removal.json", limit: 1_048_576) else { return nil }
        guard let removal = try? JSONDecoder().decode(PluginPendingRemoval.self, from: data),
              PluginManifestValidator.validID(removal.registration.id), removal.capturedName.hasPrefix(".plugin-removed-"),
              !removal.capturedName.contains("/"), !removal.capturedName.contains("\0") else { throw pluginFailure("PLUGIN_RECOVERY_REQUIRED", "Plugin removal journal is invalid.") }
        return removal
    }
    private func finishRemoval(_ removal: PluginPendingRemoval, root: ManagedDirectory, files: PluginRegistryFiles) async throws {
        let record = removal.registration, id = record.id
        let backend = try AnchoredRoot.open(url: root.url)
        if record.developmentDirectory == nil {
            if !(try backend.exists(relativePath: removal.capturedName)) {
                guard try pluginPackageDigest(pluginPackageFiles(root: root.url.appendingPathComponent(id))) == record.packageDigest else { throw pluginFailure("MODIFIED_PLUGIN", "Managed plugin files changed; they were preserved.") }
                try root.revalidate()
                guard renameatx_np(root.fd, id, root.fd, removal.capturedName, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0,
                      fsync(root.fd) == 0 else { throw pluginFailure("PLUGIN_REMOVE_FAILED", "Cannot safely capture plugin directory.") }
            }
            guard try backend.fileIdentity(relativePath: removal.capturedName) == removal.directoryIdentity,
                  try pluginPackageDigest(pluginPackageFiles(root: root.url.appendingPathComponent(removal.capturedName))) == record.packageDigest else {
                try root.revalidate()
                _ = renameatx_np(root.fd, removal.capturedName, root.fd, id, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY))
                _ = fsync(root.fd)
                throw pluginFailure("MODIFIED_PLUGIN", "Plugin changed while removing it; recovery files were preserved.")
            }
            guard !(try backend.exists(relativePath: id)) else { throw pluginFailure("PLUGIN_CONFLICT", "Another plugin directory appeared during removal.") }
        }
        try await registry.removeSecrets(id: id)
        var records = try files.load()
        records.removeAll { $0.id == id }; try files.save(records)
        try root.revalidate()
        guard unlinkat(root.fd, "plugin-removal.json", 0) == 0, fsync(root.fd) == 0 else { throw pluginFailure("PLUGIN_RECOVERY_REQUIRED", "Cannot finish plugin removal journal.") }
    }
    private func recoverPending(files: PluginRegistryFiles) throws {
        let root = try files.secureRoot(create: true)
        guard let data = try root.read("plugin-pending.json", limit: 1_048_576) else { return }
        guard let pending = try? JSONDecoder().decode(PluginPendingInstall.self, from: data), pending.admitted,
              PluginManifestValidator.validID(pending.registration.id),
              PluginManifestValidator.validRelative(pending.stage), pending.stagedIdentity.kind == .directory,
              pending.registration.packageDigest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw pluginFailure("PLUGIN_RECOVERY_REQUIRED", "Plugin recovery journal is invalid.") }
        _ = try PluginManifestValidator.validate(pending.registration.manifest)
        _ = try pending.registration.sourceSpec.validated()
        guard pending.registration.developmentDirectory == nil,
              pending.backendAttemptID != nil || (pending.stage.hasPrefix(".plugin-stage-") && !pending.stage.contains("/")) else { throw pluginFailure("PLUGIN_RECOVERY_REQUIRED", "Plugin recovery stage is invalid.") }
        try finish(pending: pending, files: files, root: root, backend: AnchoredRoot.open(url: root.url))
    }
    private func finish(pending: PluginPendingInstall, files: PluginRegistryFiles, root: ManagedDirectory, backend: AnchoredRoot) throws {
        let id = pending.registration.id
        if let attempt = pending.backendAttemptID {
            let journal = try backend.journal(of: attempt)
            guard journal.operation == .switchDirectory, journal.relativePath == id, journal.stagedRelativePath == pending.stage,
                  journal.stagedDevice == pending.stagedIdentity.device, journal.stagedInode == pending.stagedIdentity.inode else { throw pluginFailure("PLUGIN_RECOVERY_REQUIRED", "Plugin journal does not match its reviewed target.") }
            guard case .committed = try backend.commitDirectorySwitch(attempt) else { throw pluginFailure("PLUGIN_RECOVERY_REQUIRED", "Plugin directory switch needs recovery.") }
        } else if !(try backend.exists(relativePath: id)) {
            guard try pluginPackageDigest(pluginPackageFiles(root: root.url.appendingPathComponent(pending.stage))) == pending.registration.packageDigest else { throw pluginFailure("MODIFIED_PLUGIN", "Plugin stage changed; recovery files were preserved.") }
            try root.revalidate()
            guard renameatx_np(root.fd, pending.stage, root.fd, id, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0, fsync(root.fd) == 0 else { throw pluginFailure("PLUGIN_RECOVERY_REQUIRED", "Cannot publish plugin directory.") }
        }
        guard try backend.fileIdentity(relativePath: id) == pending.stagedIdentity,
              try pluginPackageDigest(pluginPackageFiles(root: root.url.appendingPathComponent(id))) == pending.registration.packageDigest else { throw pluginFailure("MODIFIED_PLUGIN", "Plugin files differ from the reviewed package or directory identity.") }
        try hooks.afterDirectoryCommit?()
        var records = try files.load()
        records.removeAll { $0.id == id }; records.append(pending.registration); try files.save(records)
        try root.revalidate()
        guard unlinkat(root.fd, "plugin-pending.json", 0) == 0, fsync(root.fd) == 0 else { throw pluginFailure("PLUGIN_RECOVERY_REQUIRED", "Cannot finish plugin recovery journal.") }
    }
    private func setPackagePermissions(root: ManagedDirectory, stage: String, files: [String: PluginPackageFile]) throws {
        for (path, entry) in files {
            let url = root.url.appendingPathComponent(stage).appendingPathComponent(path)
            let parent = try ManagedDirectory(url: url.deletingLastPathComponent(), create: false)
            let fd = openat(parent.fd, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw pluginFailure("PLUGIN_COMMIT_FAILED", "Cannot secure plugin file.") }
            defer { close(fd) }
            guard fchmod(fd, entry.executable ? 0o700 : 0o600) == 0, fsync(fd) == 0 else { throw pluginFailure("PLUGIN_COMMIT_FAILED", "Cannot preserve plugin executable permissions.") }
        }
        let directory = try ManagedDirectory(url: root.url.appendingPathComponent(stage), create: false)
        guard fchmod(directory.fd, 0o700) == 0 else { throw pluginFailure("PLUGIN_COMMIT_FAILED", "Cannot secure plugin directory.") }
    }
    private func makeTemporaryDirectory() throws -> URL {
        let directory = temporaryDirectory.appendingPathComponent("agent-hub-plugin-prepare-" + UUID().uuidString)
        _ = try ManagedDirectory(url: directory, create: true); return directory
    }
    private func git(_ arguments: [String], directory: URL, readUserConfig: Bool = false) async throws -> Data {
        var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "GIT_TERMINAL_PROMPT": "0"]
        // Fetch may use local credential helpers; checkout must never execute a
        // smudge/process filter selected by an untrusted repository's attributes.
        if !readUserConfig { environment["GIT_CONFIG_GLOBAL"] = "/dev/null"; environment["GIT_CONFIG_NOSYSTEM"] = "1" }
        for key in ["HOME", "USER", "SSH_AUTH_SOCK", "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY"] { environment[key] = ProcessInfo.processInfo.environment[key] }
        let safeArguments = ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"] + arguments
        let result = try await PluginProcess.execute(binary: URL(fileURLWithPath: "/usr/bin/git"), arguments: safeArguments,
            directory: directory, environment: environment, input: Data(), timeout: 120)
        guard result.status == 0 else { throw pluginFailure("GIT_FAILED", "Cannot fetch the plugin repository using local Git credentials.") }
        return result.stdout
    }
    private func download(_ url: URL, limit: Int) async throws -> Data {
        guard url.scheme == "https", url.user == nil, url.password == nil else { throw pluginFailure("INVALID_SOURCE", "Plugin downloads require HTTPS.") }
        let result = try await transport.read(URLRequest(url: url), budget: HTTPReadBudget(maxBytes: limit))
        guard result.response.statusCode == 200 else { throw pluginFailure("DOWNLOAD_FAILED", "Plugin download failed.") }
        return result.data
    }
    private func archiveFiles(url: URL, digest: String?) async throws -> [String: PluginPackageFile] {
        let data = try await download(url, limit: 25_165_824)
        if let digest, ContentDigest.bytes(data) != digest { throw pluginFailure("DIGEST_MISMATCH", "Plugin archive SHA-256 differs from its expected digest.") }
        let stage = try makeTemporaryDirectory(); defer { try? FileManager.default.removeItem(at: stage) }
        let archive = stage.appendingPathComponent("archive")
        try ManagedDirectory(url: stage, create: false).write("archive", data: data)
        let files: [String: PluginPackageFile]
        if url.path.lowercased().hasSuffix(".zip") { files = try await PluginArchive.zip(data, archive: archive, directory: stage) }
        else {
            let expanded = try await PluginProcess.execute(binary: URL(fileURLWithPath: "/usr/bin/gzip"), arguments: ["-dc", "--", archive.path], directory: stage,
                environment: ["PATH": "/usr/bin:/bin"], input: Data(), timeout: 30, stdoutLimit: 25_165_824)
            guard expanded.status == 0 else { throw pluginFailure("INVALID_ARCHIVE", "Plugin gzip archive is invalid.") }
            files = try PluginArchive.tar(expanded.stdout)
        }
        return try PluginArchive.unwrapped(files)
    }
}

struct PluginInstallerHooks: Sendable {
    var afterAdmission: (@Sendable () throws -> Void)? = nil
    var afterDirectoryCommit: (@Sendable () throws -> Void)? = nil
}

private struct PluginPendingInstall: Codable {
    let registration: PluginRegistration
    let stage: String
    let backendAttemptID: String?
    let stagedIdentity: FileIdentity
    var admitted = false
}
private struct PluginPendingRemoval: Codable {
    let registration: PluginRegistration
    let capturedName: String
    let directoryIdentity: FileIdentity?
}

func pluginPackageDigest(_ files: [String: PluginPackageFile]) -> String {
    ContentDigest.text(files.keys.sorted().map { path in
        let entry = files[path]!
        return "\(path)\n\(entry.executable ? "x" : "-")\n\(ContentDigest.bytes(entry.bytes))\n"
    }.joined())
}

/// Snapshot source bytes through no-follow descriptors; installer state and
/// package permissions are never inferred from a mutable URL after review.
func pluginPackageFiles(root: URL, sanitizeLocalSource: Bool = false) throws -> [String: PluginPackageFile] {
    let root = try ManagedDirectory(url: root, create: false)
    var files: [String: PluginPackageFile] = [:], total = 0, nodes = 0
    func walk(_ directory: ManagedDirectory, prefix: String, depth: Int) throws {
        guard depth < 20 else { throw pluginFailure("PACKAGE_LIMIT", "Plugin directory is too deep.") }
        let copy = dup(directory.fd)
        guard copy >= 0, let stream = fdopendir(copy) else { if copy >= 0 { close(copy) }; throw pluginFailure("PACKAGE_IO", "Cannot read plugin directory.") }
        defer { closedir(stream) }
        rewinddir(stream)
        while let entry = readdir(stream) {
            try Task.checkCancellation()
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) } }
            if [".", "..", ".git", ".DS_Store"].contains(name) { continue }
            nodes += 1
            guard nodes <= 1000 else { throw pluginFailure("PACKAGE_LIMIT", "Plugin has too many filesystem entries.") }
            let path = prefix.isEmpty ? name : prefix + "/" + name
            guard PluginManifestValidator.validRelative(path), !path.split(separator: "/").contains(".filebackend") else { throw pluginFailure("UNSAFE_PACKAGE", "Plugin contains an unsafe path.") }
            var stamp = stat()
            guard fstatat(directory.fd, name, &stamp, AT_SYMLINK_NOFOLLOW) == 0 else { throw pluginFailure("PACKAGE_IO", "Cannot inspect plugin file.") }
            switch posixKind(stamp.st_mode) {
            case "directory": try walk(ManagedDirectory(url: directory.url.appendingPathComponent(name), create: false), prefix: path, depth: depth + 1)
            case "file":
                guard files.count < 500, stamp.st_size <= 2_097_152, stamp.st_nlink == 1,
                      let bytes = try directory.read(name, limit: 2_097_152) else { throw pluginFailure("PACKAGE_LIMIT", "Plugin file exceeds its limit or is hard-linked.") }
                total += bytes.count
                guard total <= 20_971_520 else { throw pluginFailure("PACKAGE_LIMIT", "Plugin package exceeds 20 MiB.") }
                files[path] = PluginPackageFile(bytes: bytes, executable: stamp.st_mode & 0o111 != 0)
            case "symlink" where sanitizeLocalSource && path.split(separator: "/").contains("node_modules"): continue
            default: throw pluginFailure("UNSAFE_PACKAGE", "Plugin contains a link or unsupported filesystem entry.")
            }
        }
        try directory.revalidate()
    }
    try walk(root, prefix: "", depth: 0)
    guard !files.isEmpty else { throw pluginFailure("INVALID_PACKAGE", "Plugin package is empty.") }
    return files
}
