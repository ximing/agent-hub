import AgentHubContract
import Foundation

/// The built-in read-only inventory starts from known sources and existing local
/// mappings. Neither login nor a directory picker is a prerequisite for this catalog.
/// No cloud intent, fixture deployment, or debug sandbox becomes an installed asset.
public struct InventoryStartupCatalog: Sendable {
    public let profiles: [LocalAgentProfile]
    public let roots: [InventoryRoot]
    public let projects: [InventoryProject]
    public let managementSources: [InventoryManagementSource]
    public let readRoots: [URL]
    public let issues: [InventoryIssue]
    public let managedInstallations: [ManagedInstallationRecord]

    /// applicationSupport is the AgentHub-owned directory, not its parent.
    /// With an injected home all defaults stay under that home, including in tests.
    public static func make(
        home: URL = URL(fileURLWithPath: NSHomeDirectory()),
        applicationSupport: URL? = nil,
        profiles additionalProfiles: [LocalAgentProfile] = [],
        projects additionalProjects: [InventoryProject] = [],
        checkouts injectedCheckouts: [LocalCheckout]? = nil
    ) -> InventoryStartupCatalog {
        let state = applicationSupport ?? joinedURL(home, "Library/Application Support/AgentHub")
        let mappingFile = state.appendingPathComponent("checkouts.json")
        let manifestFile = state.appendingPathComponent(LocalStateStore.manifestFileName)
        var issues: [InventoryIssue] = []
        var projects: [InventoryProject] = []
        var paths = Set<String>()

        func appendProject(_ project: InventoryProject, source: URL) {
            let directory = project.directory
            guard directory.isFileURL, validProjectPath(directory.path, home: home) else {
                issues.append(InventoryIssue(rootID: inventoryID("startup", source.path), entryURL: source,
                    kind: .metadataInvalid, message: "本机项目映射不是有限的绝对目录；未扫描该定位"))
                return
            }
            guard paths.insert(inventoryID(directory.path)).inserted else { return }
            projects.append(project)
        }

        for project in additionalProjects { appendProject(project, source: mappingFile) }
        let checkouts: [LocalCheckout]
        if let injectedCheckouts { checkouts = injectedCheckouts }
        else {
            do {
                if let data = try InventoryOwnedStateReader.read(mappingFile) {
                    let body: CheckoutEnvelope
                    do { body = try JSONDecoder().decode(CheckoutEnvelope.self, from: data) }
                    catch { throw StartupStateFailure.invalidMapping }
                    guard body.schemaVersion == nil || body.schemaVersion == 1 else { throw StartupStateFailure.unknownSchema }
                    checkouts = body.checkouts
                } else { checkouts = [] }
            } catch {
                checkouts = []
                issues.append(startupIssue(error, file: mappingFile))
            }
        }
        for checkout in checkouts {
            guard !checkout.projectID.isEmpty, !checkout.deviceProjectID.isEmpty, !checkout.localInstanceID.isEmpty,
                  validProjectPath(checkout.directoryPath, home: home) else {
                issues.append(InventoryIssue(rootID: inventoryID("startup", mappingFile.path), entryURL: mappingFile,
                    kind: .metadataInvalid, message: "本机项目映射损坏或目录不是有限绝对路径；其他已知目录仍可读取"))
                continue
            }
            appendProject(InventoryProject(directory: URL(fileURLWithPath: checkout.directoryPath)), source: mappingFile)
        }

        let managedDirectory = state.appendingPathComponent("managed-installations", isDirectory: true)
        let managedInstallations: [ManagedInstallationRecord]
        do { managedInstallations = try ManagedRecordFiles(directory: managedDirectory).load().records }
        catch {
            managedInstallations = []
            issues.append(InventoryIssue(rootID: inventoryID("startup", managedDirectory.path),
                entryURL: managedDirectory.appendingPathComponent(ManagedRecordFiles.fileName), kind: .metadataInvalid,
                message: "本机受管安装记录无法读取；其他已知目录仍可发现"))
        }
        for record in managedInstallations {
            if let directory = record.projectDirectory { appendProject(InventoryProject(directory: directory), source: managedDirectory) }
        }
        let managed = ManagedInventoryFacts.locations(records: managedInstallations, projects: projects)
        var profiles = InventoryCatalog.standard(home: home).profiles
        for profile in additionalProfiles {
            if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile }
            else { profiles.append(profile) }
        }
        for profile in managed.profiles where !profiles.contains(where: { $0.id == profile.id }) { profiles.append(profile) }
        var roots = profiles.flatMap { InventoryCatalog.roots(profile: $0, projects: projects, home: home) }
        for root in managed.roots where !roots.contains(where: { $0.id == root.id }) { roots.append(root) }
        var managementSources: [InventoryManagementSource] = []
        do {
            if let data = try InventoryOwnedStateReader.read(manifestFile) {
                guard let manifest = try? JSONDecoder().decode(InstallManifest.self, from: data),
                      manifest.schemaVersion == InstallManifest.currentSchemaVersion,
                      manifest.entries.allSatisfy({ DecimalString.isValid($0.generation) && $0.ownerGenerations.values.allSatisfy(DecimalString.isValid) }) else {
                    throw StartupStateFailure.invalidManifest
                }
                managementSources.append(InventoryCatalog.managementSource(manifestURL: manifestFile, roots: roots, profiles: profiles))
            }
        } catch { issues.append(startupIssue(error, file: manifestFile)) }
        var readRoots: [URL] = []
        var rootPaths = Set<String>()
        for directory in roots.map(\.directory) + managementSources.map(\.manifestURL) + managed.readRoots {
            if rootPaths.insert(inventoryID(directory.path)).inserted { readRoots.append(directory) }
        }
        return InventoryStartupCatalog(profiles: profiles, roots: roots, projects: projects,
            managementSources: managementSources, readRoots: readRoots, issues: issues, managedInstallations: managedInstallations)
    }
}

private struct CheckoutEnvelope: Decodable {
    var schemaVersion: Int?
    var checkouts: [LocalCheckout]
}

private enum StartupStateFailure: Error { case invalidMapping, unknownSchema, invalidManifest }

private func validProjectPath(_ path: String, home: URL) -> Bool {
    guard path.hasPrefix("/"), !path.contains("\0"), !path.contains("\\") else { return false }
    let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
    return standardized != "/" && standardized != home.standardizedFileURL.path
}

private func startupIssue(_ error: Error, file: URL) -> InventoryIssue {
    if let failure = error as? StartupStateFailure {
        let message: String = switch failure {
        case .invalidMapping: "本机项目映射损坏；标准 Agent 目录仍可读取"
        case .unknownSchema: "本机项目映射版本未知；未猜测其中的目录"
        case .invalidManifest: "自有安装历史清单损坏或版本未知；本机文件发现不受影响"
        }
        return InventoryIssue(rootID: inventoryID("startup", file.path), entryURL: file,
            kind: .metadataInvalid, message: message)
    }
    return InventoryOwnedStateReader.issue(error, file: file)
}
