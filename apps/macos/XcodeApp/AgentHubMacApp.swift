import AgentHubAppUI

/// Native bundle entry point. Scenes, commands and settings live in the package.
@main
enum AgentHubMacMain {
    @MainActor
    static func main() {
        AgentHubApplication.main()
    }
}
