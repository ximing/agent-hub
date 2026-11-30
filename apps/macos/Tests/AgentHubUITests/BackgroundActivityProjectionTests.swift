import AgentHubCore
import Foundation
import Testing
@testable import AgentHubUI

@MainActor
struct BackgroundActivityProjectionTests {
    @Test func projectionUsesRealStagesQueuesSourcesAndBecomesEmptyWhenIdle() async throws {
        let app = try await makeModelTestApp(fake: FakeHub())
        #expect(app.backgroundActivitySnapshot.items.isEmpty)

        app.installations.phase = .downloading
        app.installations.status = "正在下载并校验安装包"
        var snapshot = app.backgroundActivitySnapshot
        #expect(snapshot.count == 1)
        #expect(snapshot.primary?.stage == .downloading)
        #expect(snapshot.primary?.detail == "正在下载并校验安装包")

        app.installations.phase = .idle
        app.installations.waitingStatus = "另一个安装任务正在执行"
        app.updateExternalSourceActivity(id: "source-search", activity: .init(
            id: "source-search", title: "Example", detail: "正在搜索 Skill", stage: .checking
        ))
        snapshot = app.backgroundActivitySnapshot
        #expect(snapshot.count == 2)
        #expect(snapshot.primary?.id == "source-search")
        #expect(snapshot.items.last?.stage == .waiting)

        app.updateExternalSourceActivity(id: "source-search", activity: nil)
        app.installations.waitingStatus = nil
        #expect(app.backgroundActivitySnapshot.items.isEmpty)
    }

    @Test func checkingProjectionNeverReusesACompletedInstallationStatus() async throws {
        let app = try await makeModelTestApp(fake: FakeHub())
        app.installations.phase = .installed
        app.installations.status = "已安装到 Claude"
        app.installations.isChecking = true

        let snapshot = app.backgroundActivitySnapshot
        #expect(snapshot.primary?.stage == .checking)
        #expect(snapshot.primary?.detail == "正在检查本机安装记录和云端更新")
        #expect(snapshot.primary?.detail.contains("已安装") == false)
    }
}
