import AgentHubAppUI

/// Unbundled SwiftPM development entry point; use the Xcode app for bundle identity.
@main
enum AgentHubDevelopmentMain {
    @MainActor
    static func main() {
        AgentHubApplication.main()
    }
}
