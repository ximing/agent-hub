import Darwin
import Foundation
import TOMLDecoder
import AgentHubContract

public enum InventoryAuthorizationError: Error, Equatable, Sendable {
    case requiresFileURL, overlyBroadRoot, empty
}

/// Explicit authority to READ a limited set of asset directories or exact configuration files.
/// This type has no conversion to DeploymentContext, LogicalRoot, or a FileBackend transaction.
public struct ReadOnlyInventoryAuthorization: Sendable {
    public let roots: [URL]
    fileprivate let aliases: [InventoryAuthorizedRoot]

    public init(roots: [URL]) throws {
        guard !roots.isEmpty else { throw InventoryAuthorizationError.empty }
        var entries: [InventoryAuthorizedRoot] = []
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
        for raw in roots {
            guard raw.isFileURL else { throw InventoryAuthorizationError.requiresFileURL }
            let selected = raw.standardizedFileURL
            guard selected.path != "/", selected.path != home else { throw InventoryAuthorizationError.overlyBroadRoot }
            // Only macOS system aliases are normalized. User-controlled parent links
            // are NOT extra authority: the resolver requires a separate target grant.
            let canonical = inventorySystemCanonicalURL(selected.path)
            entries.append(InventoryAuthorizedRoot(selected: selected, canonical: canonical))
        }
        self.roots = entries.map(\.selected)
        self.aliases = entries.sorted { $0.selected.path.utf8.count > $1.selected.path.utf8.count }
    }

    fileprivate func translated(_ url: URL) -> URL {
        for entry in aliases {
            if inventoryContains(entry.selected.path, url.path) {
                let suffix = String(decoding: url.path.utf8.dropFirst(entry.selected.path.utf8.count), as: UTF8.self)
                return inventoryLexicalURL(entry.canonical.path + suffix)
            }
        }
        return inventoryLexicalURL(url.path)
    }

    fileprivate func permits(_ url: URL) -> Bool {
        aliases.contains { inventoryContains($0.canonical.path, url.path) }
    }
}

private struct InventoryAuthorizedRoot: Sendable {
    let selected: URL
    let canonical: URL
}

public struct InventoryScanBudget: Sendable {
    public var maxNodesPerRoot: Int
    public var maxMetadataBytes: Int
    public var maxTotalMetadataBytes: Int
    public var secondsPerRoot: TimeInterval
    public var maxLinkHops: Int
    public init(maxNodesPerRoot: Int = 10_000, maxMetadataBytes: Int = 1_048_576,
        maxTotalMetadataBytes: Int = 33_554_432, secondsPerRoot: TimeInterval = 10, maxLinkHops: Int = 32) {
        self.maxNodesPerRoot = max(0, maxNodesPerRoot)
        self.maxMetadataBytes = max(0, maxMetadataBytes)
        self.maxTotalMetadataBytes = max(0, maxTotalMetadataBytes)
        self.secondsPerRoot = max(0, secondsPerRoot)
        self.maxLinkHops = max(1, maxLinkHops)
    }
}

public struct LocalAssetInventoryReader: Sendable {
    public var budget: InventoryScanBudget
    var hooks = InventoryReadHooks()
    public init(budget: InventoryScanBudget = InventoryScanBudget()) { self.budget = budget }
    init(budget: InventoryScanBudget = InventoryScanBudget(), hooks: InventoryReadHooks) { self.budget = budget; self.hooks = hooks }

    /// Runs blocking filesystem reads off the UI executor. Cancellation returns coverage;
    /// it never silently converts an interrupted scan into an empty complete inventory.
    public func scan(profiles: [LocalAgentProfile], roots: [InventoryRoot], authorization: ReadOnlyInventoryAuthorization,
        generation: UInt64 = 0, previous: LocalInventorySnapshot? = nil, managementSources: [InventoryManagementSource] = [],
        onProgress: (@Sendable (InventoryScanProgress) -> Void)? = nil) async -> LocalInventorySnapshot {
        let budget = budget
        let hooks = hooks
        let task = Task.detached(priority: .utility) {
            var worker = InventoryScanWorker(profiles: profiles, roots: roots, authorization: authorization,
                generation: generation, previous: previous, budget: budget, managementSources: managementSources,
                onProgress: onProgress, hooks: hooks)
            return worker.run()
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
}

/// Internal deterministic test seam. Production does not inject callbacks or execute files.
struct InventoryReadHooks: Sendable {
    var directoryDidList: (@Sendable (URL) -> Void)? = nil
    var beforeMetadataRead: (@Sendable (URL) -> Void)? = nil
    var afterMetadataChunkRead: (@Sendable () -> Void)? = nil
}

/// Exact app-owned state reads share the scanner's no-follow, bounded primitive.
/// They do not enumerate Application Support or extend authority through links.
enum InventoryOwnedStateReader {
    static func read(_ url: URL, maxBytes: Int = 1_048_576) throws -> Data? {
        let authorization = try ReadOnlyInventoryAuthorization(roots: [url])
        let fs = InventoryFileSystem(authorization: authorization, maxLinkHops: 32,
            deadline: ProcessInfo.processInfo.systemUptime + 10)
        do { return try fs.bytes(fs.open(url), limit: maxBytes) }
        catch let failure as InventoryReadFailure where failure.kind == .missing { return nil }
    }
    static func issue(_ error: Error, file: URL) -> InventoryIssue {
        let failure = readFailure(error)
        return InventoryIssue(rootID: inventoryID("startup", file.path), entryURL: file,
            kind: failure.kind, message: failure.message)
    }
}

private struct InventoryReadFailure: Error {
    let kind: InventoryIssueKind
    let message: String
    let incomplete: Bool
    let linkTarget: String?
    let entryIdentity: String?
    init(_ kind: InventoryIssueKind, _ message: String, incomplete: Bool = true, linkTarget: String? = nil, entryIdentity: String? = nil) {
        self.kind = kind; self.message = message; self.incomplete = incomplete
        self.linkTarget = linkTarget; self.entryIdentity = entryIdentity
    }
    static func system(_ code: Int32) -> Self {
        switch code {
        case ENOENT, ENOTDIR: Self(.missing, "位置不存在", incomplete: false)
        case EACCES, EPERM: Self(.permissionDenied, "没有读取此位置的权限")
        case ELOOP: Self(.linkCycle, "链接循环或扫描期间链接发生变化")
        default: Self(.io, "文件系统读取失败（errno \(code)）")
        }
    }
}

/// An owned descriptor. Every component is opened relative to a pinned parent and O_NOFOLLOW.
private final class InventoryNode {
    let fd: Int32
    let url: URL
    let info: stat
    let linkTarget: String?
    let entryIdentity: String
    init(fd: Int32, url: URL, info: stat, linkTarget: String?, entryIdentity: String) {
        self.fd = fd; self.url = url; self.info = info; self.linkTarget = linkTarget
        self.entryIdentity = entryIdentity
    }
    deinit { Darwin.close(fd) }
    var kind: String { posixKind(info.st_mode) }
    var identity: String { "\(info.st_dev):\(info.st_ino):\(info.st_mode & S_IFMT)" }
}

private struct InventoryFileSystem {
    let authorization: ReadOnlyInventoryAuthorization
    let maxLinkHops: Int
    var deadline: TimeInterval? = nil

    func open(_ requested: URL) throws -> InventoryNode {
        var path = authorization.translated(requested)
        guard authorization.permits(path) else { throw InventoryReadFailure(.unauthorized, "目标不在已授权的只读范围内") }
        var links = Set<String>()
        var firstLink: String?
        var entranceIdentity: String?
        var hops = 0
        resolve: while true {
            try checkInventoryReadBudget(deadline: deadline)
            let components = path.pathComponents.filter { $0 != "/" }
            var parent = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard parent >= 0 else { throw InventoryReadFailure.system(errno) }
            defer { Darwin.close(parent) }
            var current = URL(fileURLWithPath: "/", isDirectory: true)
            for (index, component) in components.enumerated() {
                try checkInventoryReadBudget(deadline: deadline)
                current.appendPathComponent(component)
                var before = stat()
                guard fstatat(parent, component, &before, AT_SYMLINK_NOFOLLOW) == 0 else {
                    let failure = InventoryReadFailure.system(errno)
                    if firstLink != nil && failure.kind == .missing { throw InventoryReadFailure(.brokenLink, "链接的目标不存在", incomplete: false, linkTarget: firstLink, entryIdentity: entranceIdentity) }
                    throw failure
                }
                if posixKind(before.st_mode) == "symlink" {
                    hops += 1
                    guard hops <= maxLinkHops, links.insert(inventoryID(current.path)).inserted else {
                        throw InventoryReadFailure(.linkCycle, "链接循环或跳数超过限制", incomplete: false, linkTarget: firstLink, entryIdentity: entranceIdentity)
                    }
                    var bytes = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
                    let count = bytes.withUnsafeMutableBufferPointer { readlinkat(parent, component, $0.baseAddress, $0.count - 1) }
                    guard count >= 0 else { throw InventoryReadFailure.system(errno) }
                    guard count < Int(PATH_MAX), let target = String(bytes: bytes.prefix(count).map { UInt8(bitPattern: $0) }, encoding: .utf8) else {
                        throw InventoryReadFailure(.io, "链接目标无法安全解析")
                    }
                    if firstLink == nil {
                        firstLink = target
                        entranceIdentity = "\(before.st_dev):\(before.st_ino):\(before.st_mode & S_IFMT)"
                    }
                    let targetURL = target.hasPrefix("/") ? URL(fileURLWithPath: target)
                        : current.deletingLastPathComponent().appendingPathComponent(target)
                    var redirected = inventoryLexicalURL(targetURL.path)
                    for tail in components.dropFirst(index + 1) { redirected.appendPathComponent(tail) }
                    path = authorization.translated(redirected)
                    guard authorization.permits(path) else { throw InventoryReadFailure(.unauthorized, "链接目标待授权；未读取目标内容", linkTarget: firstLink, entryIdentity: entranceIdentity) }
                    continue resolve
                }
                let isLast = index == components.count - 1
                let kind = posixKind(before.st_mode)
                guard kind == "directory" || (isLast && kind == "file") else {
                    throw InventoryReadFailure(.unsupportedNode, "跳过非常规文件；不读取设备、管道或 socket", incomplete: false)
                }
                let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (kind == "directory" ? O_DIRECTORY : 0)
                let next = openat(parent, component, flags)
                guard next >= 0 else { throw InventoryReadFailure.system(errno) }
                var actual = stat()
                guard fstat(next, &actual) == 0 else { Darwin.close(next); throw InventoryReadFailure.system(errno) }
                guard inventorySameObject(before, actual), posixKind(actual.st_mode) == kind else {
                    Darwin.close(next); throw InventoryReadFailure(.changedDuringScan, "扫描期间文件对象发生变化")
                }
                if isLast { return InventoryNode(fd: next, url: path, info: actual, linkTarget: firstLink,
                    entryIdentity: entranceIdentity ?? "\(actual.st_dev):\(actual.st_ino):\(actual.st_mode & S_IFMT)") }
                Darwin.close(parent)
                parent = next
            }
            throw InventoryReadFailure(.unauthorized, "不允许扫描整个文件系统")
        }
    }

    func names(_ node: InventoryNode, limit: Int, deadline: TimeInterval) throws -> [String] {
        guard node.kind == "directory" else { return [] }
        let duplicate = dup(node.fd)
        guard duplicate >= 0 else { throw InventoryReadFailure.system(errno) }
        guard let directory = fdopendir(duplicate) else { Darwin.close(duplicate); throw InventoryReadFailure.system(errno) }
        defer { closedir(directory) }
        var result: [String] = []
        // dup shares the directory offset, so explicitly rewind on every enumeration.
        rewinddir(directory)
        while true {
            try checkInventoryReadBudget(deadline: deadline)
            errno = 0
            guard let entry = readdir(directory) else {
                if errno != 0 { throw InventoryReadFailure.system(errno) }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { result.append(name) }
            guard result.count <= max(0, limit), ProcessInfo.processInfo.systemUptime < deadline else {
                throw InventoryReadFailure(.limitReached, "列举目录超过条目或时间预算")
            }
        }
        return result.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    func bytes(_ node: InventoryNode, limit: Int, afterChunkRead: (@Sendable () -> Void)? = nil) throws -> Data {
        guard node.kind == "file" else { throw InventoryReadFailure(.unsupportedNode, "元数据不是普通文件", incomplete: false) }
        guard node.info.st_size <= limit else { throw InventoryReadFailure(.limitReached, "元数据大小超过只读扫描预算") }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            try checkInventoryReadBudget(deadline: deadline)
            let count = buffer.withUnsafeMutableBytes { Darwin.read(node.fd, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                throw InventoryReadFailure.system(errno)
            }
            if count > 0 { afterChunkRead?() }
            try checkInventoryReadBudget(deadline: deadline)
            if count == 0 { break }
            guard result.count + count <= limit else { throw InventoryReadFailure(.limitReached, "元数据大小超过只读扫描预算") }
            result.append(buffer, count: count)
        }
        var after = stat()
        guard fstat(node.fd, &after) == 0 else { throw InventoryReadFailure.system(errno) }
        guard inventorySameContent(node.info, after) else { throw InventoryReadFailure(.changedDuringScan, "读取期间元数据发生变化") }
        return result
    }
}

private struct InventoryScanWorker {
    let profiles: [LocalAgentProfile]
    let roots: [InventoryRoot]
    let authorization: ReadOnlyInventoryAuthorization
    let generation: UInt64
    let previous: LocalInventorySnapshot?
    let budget: InventoryScanBudget
    let managementSources: [InventoryManagementSource]
    let onProgress: (@Sendable (InventoryScanProgress) -> Void)?
    let hooks: InventoryReadHooks
    private var assets: [String: LocalAsset] = [:]
    private var instances: [String: InstalledAssetInstance] = [:]
    private var exposures: [String: AssetExposure] = [:]
    private var physicalInstances: [String: String] = [:]
    private var results: [RootScanResult] = []
    private var totalBytes = 0
    private var nodes = 0
    private var deadline: TimeInterval = 0
    private var issues: [InventoryIssue] = []
    private var observed: Set<String> = []
    private var managementRecords: [InventoryManagementRecord] = []
    private var grokDeclarations: [String: GrokInventoryDeclaration] = [:]
    private var fs: InventoryFileSystem { InventoryFileSystem(authorization: authorization, maxLinkHops: budget.maxLinkHops, deadline: deadline) }

    init(profiles: [LocalAgentProfile], roots: [InventoryRoot], authorization: ReadOnlyInventoryAuthorization,
        generation: UInt64, previous: LocalInventorySnapshot?, budget: InventoryScanBudget, managementSources: [InventoryManagementSource],
        onProgress: (@Sendable (InventoryScanProgress) -> Void)?, hooks: InventoryReadHooks) {
        self.profiles = profiles; self.roots = roots; self.authorization = authorization
        self.generation = generation; self.previous = previous; self.budget = budget
        self.managementSources = managementSources
        self.onProgress = onProgress; self.hooks = hooks
    }

    mutating func run() -> LocalInventorySnapshot {
        for root in roots {
            nodes = 0; issues = []; observed = []
            let started = Date()
            progress(rootID: root.id, phase: .started)
            deadline = ProcessInfo.processInfo.systemUptime + budget.secondsPerRoot
            var coverage = InventoryCoverage.complete
            do {
                try checkpoint()
                switch root.format {
                case .skills: try skills(root: root, entry: root.directory, depth: 0, visited: [])
                case .commands, .rules: try markdown(root: root, entry: root.directory, depth: 0, visited: [])
                case .codexPresets: try presets(root: root)
                case .antigravityManifest: try manifest(root: root)
                case .grokConfiguration: try grokConfiguration(root: root)
                }
            } catch {
                let failure = readFailure(error)
                record(failure, root: root, entry: root.directory)
            }
            coverage = coverageForRoot(root)
            results.append(RootScanResult(rootID: root.id, scanGeneration: generation, startedAt: started,
                finishedAt: Date(), coverage: coverage, observedInstanceIDs: observed.sorted(), issues: issues))
            progress(rootID: root.id, phase: .finished, coverage: coverage)
        }
        annotateGrokDeclarations()
        readManagementSources()
        retainUnconfirmed()
        return LocalInventorySnapshot(generation: generation, profiles: profiles, roots: results,
            assets: assets.values.sorted { $0.id < $1.id }, instances: instances.values.sorted { $0.id < $1.id },
            exposures: exposures.values.sorted { $0.id < $1.id }, managementRecords: managementRecords)
    }

    func progress(rootID: String, phase: InventoryScanPhase, coverage: InventoryCoverage? = nil) {
        onProgress?(InventoryScanProgress(generation: generation, rootID: rootID, phase: phase,
            completed: results.count, total: roots.count + managementSources.count, coverage: coverage))
    }

    func coverageForRoot(_ root: InventoryRoot) -> InventoryCoverage {
        if issues.contains(where: { $0.kind == .canceled }) { return .canceled }
        if issues.contains(where: { $0.kind == .limitReached }) { return .limitReached }
        if issues.contains(where: { $0.entryURL == root.directory && ($0.kind == .permissionDenied || $0.kind == .unauthorized) }) { return .denied }
        return issues.contains(where: \.makesIncomplete) ? .partial : .complete
    }

    mutating func checkpoint() throws {
        try checkInventoryCancellation()
        nodes += 1
        guard nodes <= budget.maxNodesPerRoot, ProcessInfo.processInfo.systemUptime < deadline else {
            throw InventoryReadFailure(.limitReached, "扫描已达到条目或时间预算；结果不完整")
        }
    }

    mutating func metadata(_ url: URL) throws -> (InventoryNode, String) {
        try checkpoint()
        hooks.beforeMetadataRead?(url)
        let file = try fs.open(url)
        let remaining = budget.maxTotalMetadataBytes - totalBytes
        let data = try fs.bytes(file, limit: min(budget.maxMetadataBytes, max(0, remaining)), afterChunkRead: hooks.afterMetadataChunkRead)
        totalBytes += data.count
        guard let text = String(data: data, encoding: .utf8) else {
            throw InventoryReadFailure(.metadataInvalid, "元数据不是 UTF-8 文本", incomplete: false)
        }
        return (file, text)
    }

    mutating func skills(root: InventoryRoot, entry: URL, depth: Int, visited: Set<String>) throws {
        try checkpoint()
        let directory: InventoryNode
        do { directory = try fs.open(entry) }
        catch {
            var failure = readFailure(error)
            if depth > 0 && failure.kind == .missing { failure = InventoryReadFailure(.changedDuringScan, "刚列出的资产入口在打开前消失") }
            if depth > 0 { unresolved(root: root, entry: entry, failure: failure) }
            throw failure
        }
        guard directory.kind == "directory" else { return }
        guard !visited.contains(directory.identity) else {
            unresolved(root: root, entry: entry, failure: InventoryReadFailure(.linkCycle, "目录入口形成循环", incomplete: false)); return
        }
        let names = try fs.names(directory, limit: budget.maxNodesPerRoot - nodes, deadline: deadline)
        hooks.directoryDidList?(entry)
        if names.contains("SKILL.md") {
            // Once a package is found, scripts/references and nested examples are package contents.
            let metadataURL = entry.appendingPathComponent("SKILL.md")
            do {
                let (_, text) = try metadata(metadataURL)
                let parsed = SkillFrontmatterParser.parse(text)
                try checkInventoryReadBudget(deadline: deadline)
                var messages = parsed.issues
                if parsed.name?.isEmpty != false { messages.append("缺少 Skill 名称") }
                if parsed.description?.isEmpty != false { messages.append("缺少 Skill 说明") }
                try verifyDirectory(directory, entry: entry)
                add(root: root, entry: entry, node: directory, kind: .skill, name: parsed.name ?? entry.lastPathComponent,
                    summary: parsed.description ?? "", metadataIssues: messages)
                packageFiles(root: root, entry: entry, node: directory)
                if !messages.isEmpty { record(InventoryReadFailure(.metadataInvalid, "Skill 元数据无法完整识别；保留包记录", incomplete: false), root: root, entry: metadataURL) }
            } catch {
                var failure = readFailure(error)
                if failure.kind == .missing { failure = InventoryReadFailure(.changedDuringScan, "刚列出的 Skill 元数据在打开前消失") }
                if failure.kind == .metadataInvalid {
                    add(root: root, entry: entry, node: directory, kind: .skill, name: entry.lastPathComponent, summary: "", metadataIssues: [failure.message])
                    packageFiles(root: root, entry: entry, node: directory)
                    record(failure, root: root, entry: metadataURL)
                } else { unresolved(root: root, entry: entry, failure: failure) }
            }
            return
        }
        // A bounded namespace traversal covers managers' nested skill folders and .system.
        // It never enters package contents and does not recurse through a whole Agent home.
        guard depth < 5 else {
            if !names.isEmpty { throw InventoryReadFailure(.limitReached, "Skill 命名空间超过扫描深度预算") }
            return
        }
        var nextVisited = visited; nextVisited.insert(directory.identity)
        for name in names where name != ".git" && name != ".filebackend" && name != ".agenthub" && !isManagedStageDirectory(name) {
            do { try skills(root: root, entry: entry.appendingPathComponent(name), depth: depth + 1, visited: nextVisited) }
            catch {
                let failure = readFailure(error)
                if failure.kind == .canceled || failure.kind == .limitReached { throw failure }
                record(failure, root: root, entry: entry.appendingPathComponent(name))
            }
        }
        try verifyDirectory(directory, entry: entry)
    }

    mutating func markdown(root: InventoryRoot, entry: URL, depth: Int, visited: Set<String>) throws {
        try checkpoint()
        let node: InventoryNode
        do { node = try fs.open(entry) }
        catch {
            var failure = readFailure(error)
            if depth > 0 && failure.kind == .missing { failure = InventoryReadFailure(.changedDuringScan, "刚列出的原生入口在打开前消失") }
            if depth > 0 { unresolved(root: root, entry: entry, failure: failure) }
            throw failure
        }
        if node.kind == "directory" {
            guard !visited.contains(node.identity) else { throw InventoryReadFailure(.linkCycle, "目录入口形成循环", incomplete: false) }
            guard depth < 8 else { throw InventoryReadFailure(.limitReached, "原生入口目录超过扫描深度预算") }
            var next = visited; next.insert(node.identity)
            let names = try fs.names(node, limit: budget.maxNodesPerRoot - nodes, deadline: deadline)
            hooks.directoryDidList?(entry)
            for name in names where name != ".git" {
                do { try markdown(root: root, entry: entry.appendingPathComponent(name), depth: depth + 1, visited: next) }
                catch {
                    let failure = readFailure(error)
                    if failure.kind == .canceled || failure.kind == .limitReached { throw failure }
                    record(failure, root: root, entry: entry.appendingPathComponent(name))
                }
            }
            try verifyDirectory(node, entry: entry)
        } else if entry.pathExtension.lowercased() == "md" && !["AGENTS.md", "CLAUDE.md", "GEMINI.md"].contains(entry.lastPathComponent) {
            do {
                let (current, text) = try metadata(entry)
                guard current.identity == node.identity else { throw InventoryReadFailure(.changedDuringScan, "原生入口在元数据读取前被替换") }
                let parsed = text.hasPrefix("---\n") ? SkillFrontmatterParser.parse(text) : nil
                try checkInventoryReadBudget(deadline: deadline)
                if root.format == .rules {
                    let product = profiles.first { $0.id == root.profileID }?.product
                    guard inventoryNativeRule(text, product: product) else {
                        unresolved(root: root, entry: entry, failure: InventoryReadFailure(.metadataInvalid, "未识别为原生条件 Rule；不把普通 Markdown 或启动指令计作资产", incomplete: false), visibility: .unknown)
                        return
                    }
                }
                if root.format == .commands, profiles.first(where: { $0.id == root.profileID })?.product == .grok, depth > 1 {
                    unresolved(root: root, entry: entry, failure: InventoryReadFailure(.metadataInvalid, "Grok 已查命令入口是平铺目录；嵌套候选的读取规则未确认", incomplete: false), visibility: .unknown)
                    return
                }
                add(root: root, entry: entry, node: node, kind: root.format == .rules ? .rule : .command,
                    name: parsed?.name ?? entry.deletingPathExtension().lastPathComponent,
                    summary: parsed?.description ?? "", metadataIssues: parsed?.issues ?? [])
            } catch {
                var failure = readFailure(error)
                if failure.kind == .missing { failure = InventoryReadFailure(.changedDuringScan, "原生入口在元数据读取前消失") }
                unresolved(root: root, entry: entry, failure: failure)
            }
        }
    }

    mutating func packageFiles(root: InventoryRoot, entry: URL, node: InventoryNode) {
        let key = inventoryID(node.identity, "", LocalAssetKind.skill.rawValue)
        guard let id = physicalInstances[key], var instance = instances[id], !instance.packageFilesComplete else { return }
        var names: [String] = []
        var complete = true
        do { try collectPackageNames(node: node, relative: "", visited: [], depth: 0, into: &names) }
        catch {
            complete = false
            record(readFailure(error), root: root, entry: entry)
        }
        instance.packageFiles = names
        instance.packageFilesComplete = complete
        instances[id] = instance
    }

    mutating func collectPackageNames(node: InventoryNode, relative: String, visited: Set<String>, depth: Int, into output: inout [String]) throws {
        try checkpoint()
        guard depth < 16, !visited.contains(node.identity) else { throw InventoryReadFailure(.limitReached, "包内文件清单超过深度或循环预算") }
        var next = visited; next.insert(node.identity)
        for name in try fs.names(node, limit: budget.maxNodesPerRoot - nodes, deadline: deadline) where name != ".git" {
            try checkpoint()
            var info = stat()
            guard fstatat(node.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { throw InventoryReadFailure(.changedDuringScan, "刚列出的包内文件已消失") }
                throw InventoryReadFailure.system(errno)
            }
            let path = relative.isEmpty ? name : relative + "/" + name
            switch posixKind(info.st_mode) {
            case "directory":
                output.append(path + "/")
                let child = try fs.open(node.url.appendingPathComponent(name))
                guard inventorySameObject(info, child.info) else { throw InventoryReadFailure(.changedDuringScan, "列举期间包内目录被替换") }
                try collectPackageNames(node: child, relative: path, visited: next, depth: depth + 1, into: &output)
            case "file": output.append(path)
            case "symlink": output.append(path + " [软链接；未遍历]")
            default: output.append(path + " [非常规文件；未读取]")
            }
        }
        try verifyDirectory(node, entry: node.url)
    }

    func verifyDirectory(_ node: InventoryNode, entry: URL) throws {
        let current: InventoryNode
        do { current = try fs.open(entry) }
        catch {
            let failure = readFailure(error)
            if failure.kind == .missing { throw InventoryReadFailure(.changedDuringScan, "已打开的目录在扫描期间消失") }
            throw failure
        }
        guard inventorySameContent(node.info, current.info) else {
            throw InventoryReadFailure(.changedDuringScan, "扫描期间目录对象或内容发生变化；结果不完整")
        }
    }

    mutating func presets(root: InventoryRoot) throws {
        let (node, text) = try metadata(root.directory)
        do {
            let table = try TOMLTable(source: text)
            let object = try Dictionary<String, Any>(table)
            try checkInventoryReadBudget(deadline: deadline)
            guard let tui = object["tui"] as? [String: Any], let presets = tui["presets"] as? [String: Any] else { return }
            for (slot, raw) in presets.sorted(by: { $0.key < $1.key }) {
                try checkpoint()
                guard let number = Int(slot), (0...9).contains(number), let preset = raw as? [String: Any],
                    preset["input"] is String, preset["label"] == nil || preset["label"] is String else {
                    record(InventoryReadFailure(.metadataInvalid, "无法识别 tui.presets 配置槽", incomplete: false), root: root, entry: root.directory)
                    continue
                }
                let label = (preset["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Preset \(slot)"
                add(root: root, entry: root.directory, node: node, kind: .prompt, name: label, summary: "原生模板配置槽 tui.presets.\(slot)", metadataIssues: [], slot: "tui.presets.\(slot)")
            }
        } catch let failure as InventoryReadFailure {
            throw failure
        } catch {
            record(InventoryReadFailure(.metadataInvalid, "TOML 配置损坏；未将整个配置文件视作资产", incomplete: true), root: root, entry: root.directory)
        }
    }

    mutating func manifest(root: InventoryRoot) throws {
        let (_, text) = try metadata(root.directory)
        guard let data = text.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = object["entries"] as? [[String: Any]] else {
            throw InventoryReadFailure(.metadataInvalid, "skills.json 格式损坏；其他目录仍可扫描")
        }
        try checkInventoryReadBudget(deadline: deadline)
        for (index, entry) in entries.enumerated() {
            try checkpoint()
            guard let path = entry["path"] as? String, !path.isEmpty else {
                record(InventoryReadFailure(.metadataInvalid, "skills.json 存在无法识别的入口", incomplete: false), root: root, entry: root.directory)
                continue
            }
            let target = path.hasPrefix("/") ? URL(fileURLWithPath: path)
                : root.directory.deletingLastPathComponent().appendingPathComponent(path)
            let before = Set(exposures.keys)
            do { try skills(root: root, entry: target.standardizedFileURL, depth: 1, visited: []) }
            catch { record(readFailure(error), root: root, entry: target) }
            for id in Set(exposures.keys).subtracting(before) {
                guard var exposure = exposures.removeValue(forKey: id) else { continue }
                exposure.id = inventoryID(root.id, root.directory.path, "entries.\(index).path", exposure.entryURL.path)
                exposure.entryURL = root.directory
                exposure.slot = "entries[\(index)].path"
                exposure.linkTarget = path
                exposure.ruleEvidence = root.ruleEvidence
                exposures[exposure.id] = exposure
            }
        }
    }

    mutating func grokConfiguration(root: InventoryRoot) throws {
        let (_, text) = try metadata(root.directory)
        let object: [String: Any]
        do { object = try Dictionary<String, Any>(TOMLTable(source: text)) }
        catch { throw InventoryReadFailure(.metadataInvalid, "Grok 配置损坏；无法确认兼容开关与额外入口") }
        try checkInventoryReadBudget(deadline: deadline)
        let skillSettings = object["skills"] as? [String: Any] ?? [:]
        let compat = object["compat"] as? [String: Any] ?? [:]
        let claude = (compat["claude"] as? [String: Any])?["skills"] as? Bool
        let cursor = (compat["cursor"] as? [String: Any])?["skills"] as? Bool
        let paths = skillSettings["paths"] as? [String] ?? []
        let ignore = skillSettings["ignore"] as? [String] ?? []
        let disabled = skillSettings["disabled"] as? [String] ?? []
        grokDeclarations[root.profileID] = GrokInventoryDeclaration(claude: claude, cursor: cursor,
            ignored: ignore, disabled: disabled)
        for path in paths {
            try checkpoint()
            let target: URL
            if path.hasPrefix("~/") { target = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(String(path.dropFirst(2))) }
            else if path.hasPrefix("/") { target = URL(fileURLWithPath: path) }
            else {
                record(InventoryReadFailure(.metadataInvalid, "skills.paths 含相对路径；没有可信运行上下文，未猜测其目标", incomplete: false), root: root, entry: root.directory)
                continue
            }
            let before = Set(exposures.keys)
            do {
                try skills(root: root, entry: target.lastPathComponent == "SKILL.md" ? target.deletingLastPathComponent() : target, depth: 1, visited: [])
            } catch { record(readFailure(error), root: root, entry: target) }
            for id in Set(exposures.keys).subtracting(before) {
                guard var exposure = exposures[id] else { continue }
                exposure.ruleEvidence = "Grok config.toml skills.paths 显式引用；未执行 Agent，运行覆盖未知"
                exposure.visibility = exposure.instanceID == nil ? .unresolved : .unknown
                exposure.slot = "skills.paths"
                exposures[id] = exposure
            }
        }
    }

    mutating func annotateGrokDeclarations() {
        for (id, var exposure) in exposures {
            guard let declaration = grokDeclarations[exposure.profileID] else { continue }
            if exposure.entryURL.pathComponents.contains(".claude") {
                exposure.ruleEvidence += "; 本机 compat.claude.skills=\(declaration.claude.map(String.init) ?? "未设置")；环境/远端覆盖未知"
                if exposure.instanceID != nil { exposure.visibility = .unknown }
            }
            if exposure.entryURL.pathComponents.contains(".cursor") {
                exposure.ruleEvidence += "; 本机 compat.cursor.skills=\(declaration.cursor.map(String.init) ?? "未设置")；环境/远端覆盖未知"
                if exposure.instanceID != nil { exposure.visibility = .unknown }
            }
            if let instanceID = exposure.instanceID, let instance = instances[instanceID], let asset = assets[instance.assetID] {
                if declaration.disabled.contains(asset.name) {
                    exposure.ruleEvidence += "; 本机 skills.disabled 声明禁用；运行配置覆盖未确认"
                    exposure.visibility = .unknown
                }
                if declaration.ignored.contains(where: { path in
                    let expanded = path.hasPrefix("~/") ? NSHomeDirectory() + "/" + path.dropFirst(2) : path
                    return expanded.hasPrefix("/") && inventoryContains(inventoryLexicalURL(String(expanded)).path, instance.entityURL.path)
                }) {
                    exposure.ruleEvidence += "; 本机 skills.ignore 声明排除；运行配置覆盖未确认"
                    exposure.visibility = .unknown
                }
            }
            exposures[id] = exposure
        }
    }

    mutating func readManagementSources() {
        for source in managementSources {
            let started = Date()
            let root = InventoryRoot(id: inventoryID("management", source.manifestURL.path), profileID: "history", directory: source.manifestURL, format: .skills)
            progress(rootID: root.id, phase: .started)
            issues = []; observed = []; nodes = 0
            deadline = ProcessInfo.processInfo.systemUptime + budget.secondsPerRoot
            do {
                let (_, text) = try metadata(source.manifestURL)
                guard let manifest = try? JSONDecoder().decode(InstallManifest.self, from: Data(text.utf8)),
                      manifest.schemaVersion == InstallManifest.currentSchemaVersion,
                      manifest.entries.allSatisfy({ DecimalString.isValid($0.generation) && $0.ownerGenerations.values.allSatisfy(DecimalString.isValid) }) else {
                    throw InventoryReadFailure(.metadataInvalid, "安装历史清单损坏；本机文件发现不受影响")
                }
                try checkInventoryReadBudget(deadline: deadline)
                for record in manifest.entries {
                    try checkpoint()
                    guard let location = source.locations[record.logicalRoot], !unsafeRelative(record.relativePath) else {
                        self.record(InventoryReadFailure(.metadataInvalid, "安装历史包含未识别或不安全定位；未打开该路径", incomplete: false), root: root, entry: source.manifestURL)
                        managementRecords.append(InventoryManagementRecord(
                            id: inventoryID(root.id, record.logicalRoot, record.relativePath), entryURL: source.manifestURL,
                            instanceID: nil, state: .unconfirmed,
                            message: "历史定位待确认：\(String(record.logicalRoot.prefix(100)))/\(String(record.relativePath.prefix(300)))；未打开未解析路径"))
                        continue
                    }
                    let isPreset = record.logicalRoot == "codexUserPresetSlot" || record.logicalRoot == "codexProjectPresetSlot"
                    let entry = isPreset ? location.appendingPathComponent("config.toml") : joinedURL(location, record.relativePath)
                    let translated = authorization.translated(entry)
                    guard authorization.permits(translated) else {
                        self.record(InventoryReadFailure(.unauthorized, "安装历史引用的位置尚未授权；未读取文件"), root: root, entry: entry)
                        continue
                    }
                    let resolvedNode = try? fs.open(entry)
                    let resolvedPath = resolvedNode?.url.path ?? translated.path
                    let match = instances.values.first { instance in
                        if isPreset { return instance.entityURL.path == resolvedPath && instance.slot == "tui.presets.\(record.relativePath)" }
                        return inventoryContains(instance.entityURL.path, resolvedPath) || instance.physicalIdentity == resolvedNode?.identity
                    }
                    let status: InventoryHistoryState
                    if let match {
                        var annotated = match
                        annotated.source = "存在历史管理记录／归属未验证"
                        instances[match.id] = annotated
                        status = .unverified
                    } else {
                        do { _ = try fs.open(entry); status = .unverified }
                        catch {
                            let failure = readFailure(error)
                            status = failure.kind == .missing || failure.kind == .brokenLink ? .missing : .unconfirmed
                            if status == .unconfirmed { self.record(failure, root: root, entry: entry) }
                        }
                    }
                    managementRecords.append(InventoryManagementRecord(id: inventoryID(root.id, record.logicalRoot, record.relativePath),
                        entryURL: entry, instanceID: match?.id, state: status,
                        message: status == .missing ? "记录存在，文件缺失；不计已安装" : "历史清单不含服务/账户/设备归属；不建立云端所有权"))
                }
            } catch { record(readFailure(error), root: root, entry: source.manifestURL) }
            results.append(RootScanResult(rootID: root.id, scanGeneration: generation, startedAt: started, finishedAt: Date(),
                coverage: coverageForRoot(root),
                observedInstanceIDs: [], issues: issues))
            progress(rootID: root.id, phase: .finished, coverage: results.last?.coverage)
        }
    }

    mutating func add(root: InventoryRoot, entry: URL, node: InventoryNode, kind: LocalAssetKind, name: String,
        summary: String, metadataIssues: [String], slot: String? = nil) {
        let physicalKey = inventoryID(node.identity, slot ?? "", kind.rawValue)
        // Sharing needs positive filesystem identity in this scan. Names and digests never merge.
        let id = physicalInstances[physicalKey] ?? inventoryID("instance", node.url.path, slot ?? "", kind.rawValue)
        physicalInstances[physicalKey] = id
        let assetID = inventoryID("asset", id)
        if var instance = instances[id] {
            if !instance.rootIDs.contains(root.id) { instance.rootIDs.append(root.id) }
            instances[id] = instance
        } else {
            instances[id] = InstalledAssetInstance(id: id, assetID: assetID, entityURL: node.url, slot: slot,
                rootIDs: [root.id], source: "本机发现／未纳管", state: metadataIssues.isEmpty ? .present : .metadataInvalid,
                physicalIdentity: node.identity, metadataIssues: metadataIssues)
            assets[assetID] = LocalAsset(id: assetID, name: name, kind: kind, summary: summary, instanceIDs: [id])
        }
        observed.insert(id)
        let exposureID = inventoryID(root.id, entry.path, slot ?? "")
        exposures[exposureID] = AssetExposure(id: exposureID, profileID: root.profileID, instanceID: id,
            rootID: root.id, scope: root.scope, entryURL: entry, resolvedURL: node.url,
            linkTarget: node.linkTarget, visibility: root.readerVerified && metadataIssues.isEmpty ? .discoverable : .unknown,
            ruleEvidence: root.ruleEvidence, slot: slot, entryPhysicalIdentity: node.entryIdentity)
    }

    mutating func unresolved(root: InventoryRoot, entry: URL, failure: InventoryReadFailure, visibility: AssetVisibility = .unresolved) {
        let id = inventoryID(root.id, entry.path, "")
        exposures[id] = AssetExposure(id: id, profileID: root.profileID, instanceID: nil, rootID: root.id,
            scope: root.scope, entryURL: entry, linkTarget: failure.linkTarget, visibility: visibility,
            ruleEvidence: root.ruleEvidence, entryPhysicalIdentity: failure.entryIdentity)
        record(failure, root: root, entry: entry)
    }

    mutating func record(_ failure: InventoryReadFailure, root: InventoryRoot, entry: URL) {
        let issue = InventoryIssue(rootID: root.id, entryURL: entry, kind: failure.kind, message: failure.message, makesIncomplete: failure.incomplete)
        if !issues.contains(where: { $0.id == issue.id }) { issues.append(issue) }
    }

    mutating func retainUnconfirmed() {
        guard let previous else { return }
        let incompleteRoots = Set(results.filter { $0.coverage != .complete }.map(\.rootID))
        let activeProfiles = Set(profiles.map(\.id))
        for oldExposure in previous.exposures where incompleteRoots.contains(oldExposure.rootID) && activeProfiles.contains(oldExposure.profileID) {
            if let current = exposures[oldExposure.id], current.instanceID != nil { continue }
            var exposure = exposures[oldExposure.id] ?? oldExposure
            exposure.instanceID = oldExposure.instanceID
            if exposure.resolvedURL == nil { exposure.resolvedURL = oldExposure.resolvedURL }
            exposure.stale = true
            exposures[exposure.id] = exposure
            guard let instanceID = exposure.instanceID, instances[instanceID] == nil,
                  var instance = previous.instances.first(where: { $0.id == instanceID }),
                  let asset = previous.assets.first(where: { $0.id == instance.assetID }) else { continue }
            instance.state = .stale
            instance.runtimeVerified = false
            instances[instance.id] = instance
            assets[asset.id] = asset
        }
    }
}

private struct GrokInventoryDeclaration {
    let claude: Bool?
    let cursor: Bool?
    let ignored: [String]
    let disabled: [String]
}

private func checkInventoryCancellation() throws {
    if Task.isCancelled { throw InventoryReadFailure(.canceled, "扫描已取消；保留未重新确认的位置") }
}

/// Cooperative elapsed-time checks surround syscalls and parsers. A filesystem
/// syscall already blocked in the kernel cannot be interrupted by Swift cancellation.
private func checkInventoryReadBudget(deadline: TimeInterval?) throws {
    try checkInventoryCancellation()
    if let deadline, ProcessInfo.processInfo.systemUptime >= deadline {
        throw InventoryReadFailure(.limitReached, "读取达到时间预算；结果不完整")
    }
}

private func readFailure(_ error: Error) -> InventoryReadFailure {
    (error as? InventoryReadFailure) ?? InventoryReadFailure(.io, "只读扫描无法完成")
}

private func inventoryContains(_ root: String, _ path: String) -> Bool {
    let lhs = Array(root.utf8), rhs = Array(path.utf8)
    return lhs == rhs || (rhs.starts(with: lhs) && rhs.count > lhs.count && rhs[lhs.count] == 47)
}

private func inventorySameObject(_ a: stat, _ b: stat) -> Bool {
    a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_mode & S_IFMT == b.st_mode & S_IFMT
}

private func inventorySameContent(_ a: stat, _ b: stat) -> Bool {
    inventorySameObject(a, b) && a.st_size == b.st_size
        && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec
        && a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
}

/// Foundation's standardizedFileURL rewrites /private/var back to the symlink /var.
/// Keep POSIX canonical spelling for the no-follow descriptor traversal instead.
private func inventorySystemCanonicalURL(_ path: String) -> URL {
    let lexical = inventoryLexicalURL(path)
    for alias in ["/var", "/tmp", "/etc"] where inventoryContains(alias, lexical.path) {
        guard let pointer = realpath(alias, nil) else { continue }
        let resolved = String(cString: pointer)
        free(pointer)
        guard resolved == "/private" + alias else { continue }
        return inventoryLexicalURL(resolved + String(lexical.path.dropFirst(alias.count)))
    }
    return lexical
}

private func inventoryLexicalURL(_ path: String) -> URL {
    var components: [String] = []
    for component in path.split(separator: "/") {
        if component == "." { continue }
        if component == ".." { if !components.isEmpty { components.removeLast() }; continue }
        components.append(String(component))
    }
    return URL(fileURLWithPath: "/" + components.joined(separator: "/"))
}

/// Recognize only the documented conditional frontmatter shape. This is deliberately
/// conservative; unsupported YAML forms stay visible as unresolved candidates.
private func inventoryNativeRule(_ markdown: String, product: LocalAgentProduct?) -> Bool {
    guard markdown.hasPrefix("---\n"), let end = markdown.dropFirst(4).range(of: "\n---") else { return false }
    let head = String(markdown.dropFirst(4)[..<end.lowerBound])
    let lines = head.components(separatedBy: "\n")
    func nonemptyPatterns(_ key: String) -> Bool {
        for (index, line) in lines.enumerated() where line.hasPrefix(key + ":") {
            let value = String(line.dropFirst(key.count + 1)).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("["), value.hasSuffix("]") {
                return !value.dropFirst().dropLast().trimmingCharacters(in: .whitespaces).isEmpty
            }
            if !value.isEmpty { return false }
            return lines.dropFirst(index + 1).prefix(while: { $0.hasPrefix(" ") }).contains {
                let item = $0.trimmingCharacters(in: .whitespaces)
                return item.hasPrefix("- ") && !item.dropFirst(2).trimmingCharacters(in: .whitespaces).isEmpty
            }
        }
        return false
    }
    switch product {
    case .claude: return nonemptyPatterns("paths")
    case .antigravity:
        let glob = lines.contains { line in
            let value = line.trimmingCharacters(in: .whitespaces)
            return value == "trigger: glob" || value == "trigger: 'glob'" || value == "trigger: \"glob\""
        }
        return glob && nonemptyPatterns("globs")
    default: return false
    }
}

/// Reserved staging names are unpublished transaction data, never installations.
private func isManagedStageDirectory(_ name: String) -> Bool {
    let prefix = ".agenthub-stage-"
    guard name.hasPrefix(prefix) else { return false }
    let suffix = String(name.dropFirst(prefix.count))
    return suffix.utf8.count == 36 && UUID(uuidString: suffix) != nil
}
