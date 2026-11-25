import AgentHubUI
import SwiftUI

struct SessionControls: View {
    let session: SessionModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if session.isBusy {
                ProgressView(statusTitle).controlSize(.small)
                Button("取消") { session.cancelReads() }
            }
            if !session.authenticated, !session.isBusy {
                Button("重试恢复已保存的会话") { Task { await session.restore() } }
            }
            switch session.persistence {
            case .persisted:
                Text("已保存登录。访问令牌保存在此应用专用的 macOS 钥匙串中。")
            case .notPersisted:
                Text("本次登录可用，尚未保存登录状态。")
                if session.isSavingCredential { ProgressView("正在保存登录…").controlSize(.small) }
                Button("重试保存") { Task { await session.retryCredentialSave() } }
                    .disabled(!session.canRetryCredentialSave)
            case .cleanupIncomplete:
                Text("本地退出已生效，钥匙串清理未完成。残留项不会自动恢复。")
            case .memoryOnly:
                if session.authenticated { Text("本次会话仅在内存中可用；此运行方式未启用凭据持久化。") }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var statusTitle: String {
        switch session.phase {
        case .readingCredential: "正在读取钥匙串…"
        case .validatingMe: "正在验证账户…"
        default: "正在登录…"
        }
    }
}
