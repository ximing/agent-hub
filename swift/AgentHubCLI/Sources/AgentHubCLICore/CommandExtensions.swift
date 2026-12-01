import ArgumentParser

/// Empty slots in the existing ArgumentParser tree. Later tasks append command types here.
/// Leaving a slot empty does not add help text or a successful command.
enum CLICommandExtensions {
    static let root: [any ParsableCommand.Type] = [
        DevicesCommand.self, ConfigCommand.self,
        RevisionsCommand.self, PromptsCommand.self, GitHubCommand.self, CheckoutsCommand.self,
        ProjectsCommand.self, InventoryCommand.self,
        SyncCommand.self, JobsCommand.self, ActivityCommand.self,
    ]
    static let auth: [any ParsableCommand.Type] = [
        AuthRegisterCommand.self, AuthOidcStatusCommand.self, AuthOidcLoginCommand.self,
        AuthStatusCommand.self, AuthRestoreCommand.self, AuthLogoutCommand.self, AuthRevokeDeviceCommand.self,
    ]
    static let assets: [any ParsableCommand.Type] = []
    static let bindings: [any ParsableCommand.Type] = [
        BindingsListCommand.self, BindingsGetCommand.self, BindingsUpdateCommand.self,
        BindingsRemoveTargetCommand.self, BindingsSubscribeCommand.self, BindingsUnsubscribeCommand.self,
    ]
    static let devices: [any ParsableCommand.Type] = [
        DevicesProfilesCommand.self, DevicesProfilePutCommand.self, DevicesDesiredStateCommand.self,
    ]
    static let imports: [any ParsableCommand.Type] = [ImportSkillCommand.self, ImportGitHubCommand.self]
    static let installations: [any ParsableCommand.Type] = [
        InstallHostedCommand.self, ListInstallationsCommand.self, GetInstallationCommand.self, ConfigureInstallationCommand.self,
        ReviewInvocationCommand.self, RepairInvocationCommand.self, ResolveSubscriptionsCommand.self,
        CheckInstallationUpdatesCommand.self,
    ]
    static let plugins: [any ParsableCommand.Type] = []
    static let sources: [any ParsableCommand.Type] = []
}
