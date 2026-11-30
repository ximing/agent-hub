import AgentHubContract
import AgentHubCore
@testable import AgentHubUI
import Foundation
import XCTest

private actor StepProbe {
    private(set) var steps: [Int] = []
    func sleep(_ seconds: Int) async throws {
        steps.append(seconds)
        throw CancellationError()
    }
}

/// Serves scripted interval values across wait steps and records the requested
/// step lengths, all without real time.
private final class WaitProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var script: [Int]
    private var steps: [Int] = []

    init(_ script: [Int]) { self.script = script }

    func nextInterval() -> Int {
        lock.withLock {
            let value = script[0]
            if script.count > 1 { script.removeFirst() }
            return value
        }
    }

    func record(_ step: Int) { lock.withLock { steps.append(step) } }
    var recordedSteps: [Int] { lock.withLock { steps } }
}

@MainActor
private func runWait(_ script: [Int]) async throws -> [Int] {
    let probe = WaitProbe(script)
    try await BackgroundCheckWaits.wait(
        intervalSeconds: { probe.nextInterval() },
        sleep: { probe.record($0) }
    )
    return probe.recordedSteps
}

@MainActor
final class BackgroundCheckSettingsTests: XCTestCase {
    private func makeSuite() -> (UserDefaults, String) {
        let name = "BackgroundCheckSettingsTests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    func testDefaultsAndPersistenceRoundTrip() throws {
        let (suite, name) = makeSuite()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let settings = BackgroundCheckSettings(defaults: suite)
        XCTAssertEqual(settings.cloudInstallationSeconds, 30)
        XCTAssertEqual(settings.externalSourceSeconds, 60)

        settings.setInterval(seconds: 300, for: .cloudInstallations)
        settings.setInterval(seconds: 3600, for: .externalSources)
        XCTAssertEqual(settings.cloudInstallationSeconds, 300)
        XCTAssertEqual(settings.externalSourceSeconds, 3600)

        let reloaded = BackgroundCheckSettings(defaults: suite)
        XCTAssertEqual(reloaded.cloudInstallationSeconds, 300)
        XCTAssertEqual(reloaded.externalSourceSeconds, 3600)
    }

    func testCorruptAndUnsupportedStoredValuesFallBackToDefaults() throws {
        let (suite, name) = makeSuite()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        suite.set("corrupt", forKey: HubLocalPreferences.cloudInstallationCheckSeconds)
        suite.set(45, forKey: HubLocalPreferences.externalSourceCheckSeconds)
        let settings = BackgroundCheckSettings(defaults: suite)
        XCTAssertEqual(settings.cloudInstallationSeconds, 30)
        XCTAssertEqual(settings.externalSourceSeconds, 60)

        settings.setInterval(seconds: 45, for: .cloudInstallations)
        XCTAssertEqual(settings.cloudInstallationSeconds, 30, "A value outside the offered options must be ignored")
    }

    func testWaitRunsInStepsWithoutRealTime() async throws {
        let steps = try await runWait([30])
        XCTAssertEqual(steps, [10, 10, 10])
    }

    func testReducedIntervalTakesEffectMidWaitAndIncreasedIntervalDoesNotExtend() async throws {
        // 60s wait underway; reducing to 15s caps the remaining wait at 15s
        // (10s already elapsed in the first step, then 10+5 with step clamping).
        let reduced = try await runWait([60, 15])
        XCTAssertEqual(reduced, [10, 10, 5], "The remaining wait must be capped at the reduced interval")
        XCTAssertEqual(reduced.dropFirst().reduce(0, +), 15)

        let extended = try await runWait([30, 3600])
        XCTAssertEqual(extended, [10, 10, 10], "An increased interval must not extend a started wait")
    }

    func testWaitStopsOnCancellationWithoutFurtherSteps() async throws {
        let probe = StepProbe()
        do {
            try await BackgroundCheckWaits.wait(intervalSeconds: { 300 }, sleep: { try await probe.sleep($0) })
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let steps = await probe.steps
        XCTAssertEqual(steps, [10])
    }

    func testAutomaticLoopUsesStepWaitAndCancellationEndsItWithoutDuplicateRounds() async throws {
        let (suite, name) = makeSuite()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let settings = BackgroundCheckSettings(defaults: suite)
        settings.setInterval(seconds: 300, for: .cloudInstallations)
        let probe = StepProbe()
        // Signed-out session and injected wait: checkForUpdates returns before any
        // server work, the loop reaches its configured wait, and the probe's thrown
        // cancellation ends it before a second round or a parallel copy can start.
        let session = SessionModel(runtime: RuntimeDependencies(sleep: { try await probe.sleep(Int($0.components.seconds)) }),
            makeClient: { _ in FakeHub() })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("check-loop-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = InstallationModel(session: session, stateDirectory: root.appendingPathComponent("state"),
            homeDirectory: home, checks: settings)

        await model.runAutomaticUpdates()

        let steps = await probe.steps
        XCTAssertEqual(steps, [10], "The loop must wait through the shared step-based helper, not the fixed 30-second sleep")
        XCTAssertEqual(model.automaticCheckIntervalSeconds, 300)
        settings.setInterval(seconds: 60, for: .cloudInstallations)
        XCTAssertEqual(model.automaticCheckIntervalSeconds, 60, "Runtime edits must be visible to the running loop without a restart")
    }

    func testExternalAutomaticLoopEndsOnCancellationWithoutDuplicateRounds() async throws {
        let (suite, name) = makeSuite()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let settings = BackgroundCheckSettings(defaults: suite)
        settings.setInterval(seconds: 300, for: .externalSources)
        let store = ManagedInstallationStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("external-loop-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let coordinator = ExternalInstallationCoordinator(
            services: .init(installer: .init(stateDirectory: store.directory), store: store),
            checkSettings: settings)
        XCTAssertEqual(coordinator.automaticCheckIntervalSeconds, 300)
        let probe = StepProbe()
        coordinator.checkSleep = { try await probe.sleep($0) }

        let registry = PluginRegistryStore(directory: store.directory.appendingPathComponent("registry"), credentials: InMemoryCredentialStore())
        var pluginServices = PluginManagementServices(registry: registry, installer: PluginInstaller(registry: registry))
        pluginServices.list = { [] }
        let plugins = PluginManagementModel(services: pluginServices)
        await plugins.refresh()

        await coordinator.runAutomaticUpdates(plugins: plugins)
        let calls = await probe.steps.count
        XCTAssertEqual(calls, 1, "Cancellation must end the loop before a second round or a parallel copy can start")
    }

    func testManualCheckWhileSignedOutReportsNothingAsSuccess() async throws {
        let fake = FakeHub()
        let (suite, name) = makeSuite()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let settings = BackgroundCheckSettings(defaults: suite)
        let session = SessionModel(makeClient: { _ in fake })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("manual-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = InstallationModel(session: session, stateDirectory: root.appendingPathComponent("state"),
            homeDirectory: root.appendingPathComponent("home"), checks: settings)

        await model.checkForUpdates(reportSuccess: true)

        XCTAssertNil(model.successStatus, "An unauthenticated manual check must not report a result")
        XCTAssertNil(model.waitingStatus)
    }
}
