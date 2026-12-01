import Foundation

/// Agents selected together, collapsed to one install per skill directory.
public struct InstallationAgentDestination: Equatable, Sendable, Identifiable {
    public let rootURL: URL
    public let logicalRoot: String
    public var products: [LocalAgentProduct]
    public var id: String { rootURL.standardizedFileURL.path }
    public var installProduct: LocalAgentProduct? { products.first }
    public var sharesAgentsSkills: Bool {
        logicalRoot == "agentsUserSkills" || logicalRoot == "agentsProjectSkills"
    }

    public init(rootURL: URL, logicalRoot: String, products: [LocalAgentProduct]) {
        self.rootURL = rootURL
        self.logicalRoot = logicalRoot
        self.products = products
    }
}

public enum InstallationAgentSelection {
    /// Stable `LocalAgentProduct.allCases` order. Agents that resolve to the same directory form one group.
    public static func destinations(products: [LocalAgentProduct], home: URL, projectDirectory: URL?) throws -> [InstallationAgentDestination] {
        let ordered = LocalAgentProduct.allCases.filter { products.contains($0) }
        var groups: [InstallationAgentDestination] = []
        var indexByPath: [String: Int] = [:]
        for product in ordered {
            let authorization = try ManagedInstallationAuthorization(home: home, product: product, projectDirectory: projectDirectory)
            let path = authorization.rootURL.standardizedFileURL.path
            if let index = indexByPath[path] {
                groups[index].products.append(product)
            } else {
                indexByPath[path] = groups.count
                groups.append(InstallationAgentDestination(rootURL: authorization.rootURL, logicalRoot: authorization.logicalRoot, products: [product]))
            }
        }
        return groups
    }

    public static func successStatus(for destinations: [InstallationAgentDestination]) -> String {
        let names = destinations.flatMap { $0.products.map(\.displayName) }
        guard !names.isEmpty else { return "已安装" }
        let message = "已安装到 \(names.joined(separator: "、"))"
        let shared = destinations.filter { $0.products.count > 1 }
        guard !shared.isEmpty else { return message }
        let clauses = shared.map { $0.products.map(\.displayName).joined(separator: "、") + " 共用同一目录" }
        return message + "。" + clauses.joined(separator: "；")
    }

    public static func coveredNames(destinations: [InstallationAgentDestination], completed: [LocalAgentProduct]) -> [String] {
        destinations.filter { destination in
            guard let product = destination.installProduct else { return false }
            return completed.contains(product)
        }.flatMap { $0.products.map(\.displayName) }
    }

    public static func partialFailureMessage(destinations: [InstallationAgentDestination], completed: [LocalAgentProduct],
                                              failed: LocalAgentProduct, underlying: String) -> String {
        let done = coveredNames(destinations: destinations, completed: completed)
        let failedNames = destinations.first { $0.installProduct == failed }?.products.map(\.displayName) ?? [failed.displayName]
        guard !done.isEmpty else { return underlying }
        return "已安装到 \(done.joined(separator: "、"))。\(failedNames.joined(separator: "、")) 未安装：\(underlying)"
    }
}

public struct InstallationLegacySubscriptionConflict: Identifiable, Equatable, Sendable, Codable {
    public let bindingID: String
    public let products: [String]
    public var id: String { bindingID }

    public init(bindingID: String, products: [String]) {
        self.bindingID = bindingID
        self.products = products
    }
}
