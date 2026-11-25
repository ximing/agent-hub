import Foundation

public struct StableBinaryResolution: Equatable, Sendable {
    public let path: String
    public let warning: String?
    public let stableAlternative: String?
}

public struct StableBinaryResolver: Sendable {
    public let home: URL
    private let systemDirectories: [URL]
    public init(home: URL = URL(fileURLWithPath: NSHomeDirectory()),
                systemDirectories: [URL] = [URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin"), URL(fileURLWithPath: "/usr/bin"), URL(fileURLWithPath: "/bin")]) {
        self.home = home; self.systemDirectories = systemDirectories
    }
    static func validBinaryName(_ name: String) -> Bool {
        name.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) != nil
    }
    public func resolve(_ name: String, configuredPath: String? = nil) throws -> StableBinaryResolution {
        guard Self.validBinaryName(name) else { throw pluginFailure("BINARY_NOT_FOUND", "Invalid binary name.") }
        let paths = candidates(name)
        if let configuredPath {
            guard configuredPath.hasPrefix("/"), !configuredPath.contains("\0"), FileManager.default.isExecutableFile(atPath: configuredPath) else { throw pluginFailure("BINARY_NOT_FOUND", "Configured binary is not executable.") }
            let temporary = configuredPath.contains("/fnm_multishells/")
            let alternative = temporary ? paths.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })?.path : nil
            return StableBinaryResolution(path: alternative ?? configuredPath,
                warning: temporary ? "This fnm session path may expire; select a stable alias path." : nil, stableAlternative: alternative)
        }
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { throw pluginFailure("BINARY_NOT_FOUND", "Required binary \(name) was not found in stable locations.") }
        return StableBinaryResolution(path: path.path, warning: nil, stableAlternative: nil)
    }
    public func candidates(_ name: String) -> [URL] {
        guard Self.validBinaryName(name) else { return [] }
        let versions = home.appendingPathComponent(".nvm/versions/node")
        let nodeVersions = ((try? FileManager.default.contentsOfDirectory(atPath: versions.path)) ?? [])
            .filter { $0.hasPrefix("v") && !$0.contains("/") }.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        var paths = [".local/share/fnm/aliases/default/bin", ".nvm/current/bin"].map { home.appendingPathComponent($0) }
        paths += nodeVersions.map { versions.appendingPathComponent($0).appendingPathComponent("bin") }
        paths += [".volta/bin", ".asdf/shims", ".local/share/mise/shims"].map { home.appendingPathComponent($0) }
        paths += systemDirectories.filter { !["/usr/bin", "/bin"].contains($0.path) }
        paths += [home.appendingPathComponent(".local/bin")]
        paths += systemDirectories.filter { ["/usr/bin", "/bin"].contains($0.path) }
        return paths.map { $0.appendingPathComponent(name) }
    }
}
