import ArgumentParser

let cliDiscussion = """
先看本帮助，再用结构化选项。不要把令牌或密码写进参数值以外的文档。
密码没有对应选项；auth login 只读环境变量 AGENT_HUB_PASSWORD。
资产、绑定、计划和状态接口要 PAT（AGENT_HUB_TOKEN 或 --token）。登录会话不是 PAT。
创建、绑定和计划成功都不是已部署。

新建绑定的 generation 传 0。deploy plan 的请求体来自 AgentHubCore，不含本机绝对路径。
deploy apply 读取计划 JSON，或 deploy plan --json 的整封信封。
有 PAT 时 apply 会先调用 begin；编译门关闭时 begin 被拒绝。
无论 begin 是否被调用，本机产品入口都不会在门关闭时落盘。
门关闭时 apply 非 0 退出，error.code 为 PRECONDITION_FAILED，不得报告已部署。

退出码:
  0 成功
  2 参数或校验（VALIDATION、NOT_FOUND）
  3 未认证（缺少 PAT，或 UNAUTHENTICATED）
  4 版本冲突（CONFLICT、IDEMPOTENCY_REPLAY）
  5 部署冲突（STALE_PLAN、TARGET_PATH_CONFLICT、EXTERNAL_WRITE_CONFLICT、ROOT_IDENTITY_CHANGED、RECOVERY_REQUIRED）
  6 网络（传输失败；error.code 为 NETWORK）
  7 不支持或编译门拒绝（UNSUPPORTED、PRECONDITION_FAILED、PENDING_COMPILATION 等）
  8 本地权限或 FORBIDDEN
"""

var cliHelp: String {
    let leaves = RootCommand.configuration.subcommands.flatMap { $0.configuration.subcommands }
    // Render all leaves because legacy -h/--help always shows the full reference.
    // Root help's automatic `help <subcommand>` suggestion would advertise a
    // spelling the legacy interface does not accept.
    return (["用法:\n  \(RootCommand.usageString())\n\n\(cliDiscussion)"] + leaves.map {
        RootCommand.helpMessage(for: $0, columns: 100)
    }).joined(separator: "\n\n")
}
