import ArgumentParser

let cliDiscussion = """
使用 agent-hub --version 查看 CLI 版本。
先看本帮助，再用结构化选项。不要把令牌或密码写进参数值以外的文档。
密码没有对应选项；auth login 只读环境变量 AGENT_HUB_PASSWORD。
资产、绑定、计划和状态接口要 PAT（AGENT_HUB_TOKEN 或 --token）。登录会话不是 PAT。
创建、绑定和计划成功都不是已部署。

新建绑定的 generation 传 0。deploy plan 的请求体来自 AgentHubCore，不含本机绝对路径。
deploy apply 读取计划 JSON，或 deploy plan --json 的整封信封。
有 PAT 时 apply 会先调用 begin。技能 profile 可以通过 begin；命令、提示词和规则仍被拒绝。
deploy apply 不写 Agent 目录。sources install 通过 Core 的正式本机安装器落盘。
apply 若拒绝则非 0 退出，error.code 原样保留，不得报告已部署。

plugins install <url-or-path> [--link] [--yes] 先打印信任摘要；非交互安装与更新必须 --yes。
plugins list|config|check|update|remove 管理本机插件。
plugins config <id> --set key=value 保存普通配置；--secret key 的值仅从 stdin 读取。
sources search <plugin-id> [keyword] [--filter key=value] [--page n] 搜索外部来源。
sources preview <plugin-id> <external-id> 拉取、校验并预览本机文件。
sources install <plugin-id> <external-id> --agent <product> --scope global|project [--project dir] [--replace-selected]
  product 可以是 claude、codex、grok、antigravity，以及 cursor、opencode、gemini_cli、github_copilot、openclaw、trae、cline、kimi、pi、qoder、trae_cn、zcode、hermes、workbuddy、deepseek_harness、catpaw。
  默认 --local-only；--sync-metadata 需要 PAT，安装成功后仅同步非敏感引用元数据。
  描述默认留空；--note 明确填写非敏感备注。云端失败时保留本机安装，显示元数据待同步。
  重复 sources install 安全更新同一来源。外部修改或已有同名目录会停止。只有这次命令带上 --replace-selected，才会覆盖该选定位置上的一个真实 Skill 目录；不跟随软链，不影响其他 Skill，后台自动更新也不会使用它。插件移除保留已安装 Skill。

installations adopt --asset-id <id> --agent <product> --configuration-root <dir>
  仅纳管已存在、内容与当前云端 Skill 完全一致的中央软链，保留选定 Agent 原生位置；需要 PAT 和已注册的本机身份。
installations check 核验台账、中央文件和链接；异常项退出 5。
installations update 按中央实体去重更新本账户的已纳管云端检出；本机修改会阻止覆盖。
installations uninstall --id <installation-id> 仅移除一个完整的受管云端检出入口。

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
