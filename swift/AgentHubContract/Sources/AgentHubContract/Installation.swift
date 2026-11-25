import Foundation

/// Static server compiler evidence, never a claim about this Mac's Agent runtime.
public struct InstallationNativeSkillTarget: Codable, Equatable, Sendable {
    public let product: PreservedValue<AgentProduct>
    public let scope: PreservedValue<BindingScope>
    public let logicalRoot: PreservedValue<LogicalRoot>
    public let deploymentEnabled: Bool
    public let profileVersion: String
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        product = try container.decodePreserved(AgentProduct.self, forKey: .product, strict: false)
        scope = try container.decodePreserved(BindingScope.self, forKey: .scope, strict: false)
        logicalRoot = try container.decodePreserved(LogicalRoot.self, forKey: .logicalRoot, strict: false)
        deploymentEnabled = try container.decodeRequired(Bool.self, forKey: .deploymentEnabled)
        profileVersion = try container.decodeRequired(String.self, forKey: .profileVersion)
        guard !profileVersion.isEmpty else { throw corrupt("empty installation profile version") }
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(product.raw, forKey: .product)
        try container.encode(scope.raw, forKey: .scope)
        try container.encode(logicalRoot.raw, forKey: .logicalRoot)
        try container.encode(deploymentEnabled, forKey: .deploymentEnabled)
        try container.encode(profileVersion, forKey: .profileVersion)
    }
    enum CodingKeys: String, CodingKey { case product, scope, logicalRoot, deploymentEnabled, profileVersion }
}

public struct InstallationReadiness: Codable, Equatable, Sendable {
    public let protocolVersion: Int
    public let adapterVersion: String
    public let exactRevisionCompile: Bool
    public let nativeSkillEntry: String
    public let nativeSkillTargets: [InstallationNativeSkillTarget]
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try container.decodeRequired(Int.self, forKey: .protocolVersion)
        adapterVersion = try container.decodeRequired(String.self, forKey: .adapterVersion)
        exactRevisionCompile = try container.decodeRequired(Bool.self, forKey: .exactRevisionCompile)
        nativeSkillEntry = try container.decodeRequired(String.self, forKey: .nativeSkillEntry)
        guard !nativeSkillEntry.isEmpty else { throw corrupt("empty native Skill entry") }
        nativeSkillTargets = try container.decodeRequired([InstallationNativeSkillTarget].self, forKey: .nativeSkillTargets)
        guard protocolVersion > 0, protocolVersion <= 9_007_199_254_740_991, !adapterVersion.isEmpty else { throw corrupt("invalid installation readiness") }
    }
    enum CodingKeys: String, CodingKey { case protocolVersion, adapterVersion, exactRevisionCompile, nativeSkillEntry, nativeSkillTargets }
}
