import ArgumentParser

let cliDiscussion = """
使用 agent-hub --version 查看 CLI 版本。
先看本帮助，再用结构化选项。不要把令牌或密码写进参数值以外的文档。
密码没有对应选项；auth login 只读环境变量 AGENT_HUB_PASSWORD。不带 --persist 时仍打印短期会话令牌，并说明它不是设备 PAT。auth register 也可从 stdin 读一行密码。
auth login --persist、auth register 和 auth oidc-login 会登记或复用本机设备、签发设备 PAT，并保存到 CLI 自己的钥匙串。这不会读取或写入 App 的登录。
auth oidc-login 请求临时浏览器认证会话。它不依赖共享浏览器 cookie，统一登录中心可能要求重新登录。
auth status、auth restore、auth logout 和 auth revoke-device 管理这份 CLI 登录。devices list 与 devices register 查看或登记当前设备。
config get、config set 和 config reset 只保存服务地址。业务命令按 --base-url、AGENT_HUB_BASE_URL、配置文件、默认地址的顺序选择服务，并按该地址读取已保存凭据。
资产、绑定、计划和状态接口要 PAT（AGENT_HUB_TOKEN 或 --token）。不带 --persist 的登录会话不是 PAT。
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
plugins enable <id> 与 plugins disable <id> 启停插件。禁用后不能搜索、拉取或检查更新；已安装的 Skill 保留。
sources install <plugin-id> <external-id> --agent <product> [--agent <product>] --scope global|project [--project dir] [--automatic-updates true|false] [--replace-selected]
  product 可以是 claude、codex、grok、antigravity，以及 cursor、opencode、gemini_cli、github_copilot、openclaw、trae、cline、kimi、pi、qoder、trae_cn、zcode、hermes、workbuddy、deepseek_harness、catpaw。
  共用同一目录的 Agent 只写一次。--replace-selected 只能指向一个真实目录；多个不同目录会拒绝，不会写入其中任何一个。
  默认 --local-only；--sync-metadata 需要 PAT，安装成功后仅同步非敏感引用元数据。省略 --automatic-updates 时为 true。
  描述默认留空；--note 明确填写非敏感备注。云端失败时保留本机安装，显示元数据待同步。重试用 sources sync-metadata --installation-id 或 --pending，不会重新安装。
  sources revoke-metadata --installation-id <id> 撤销该安装的元数据同步授权。不要求 Skill 目录仍在，不删除本机文件。
  重复 sources install 安全更新同一来源。外部修改或已有同名目录会停止。只有这次命令带上 --replace-selected，才会覆盖该选定位置上的一个真实 Skill 目录；不跟随软链，不影响其他 Skill，后台自动更新也不会使用它。插件移除保留已安装 Skill。
sources checkout <plugin-id> <external-id> 把文件留在本机检出目录。sources path --plugin <id> --external <id> 打印该路径。源文件不随元数据上传。
sources check-updates、sources update、sources configure --id --automatic-updates 和 sources uninstall --id 管理外部安装。插件缺失或禁用会标明跳过，不会说成已是最新。

installations adopt --asset-id <id> --agent <product> --configuration-root <dir>
  仅纳管已存在、内容与当前云端 Skill 完全一致的中央软链，保留选定 Agent 原生位置；需要 PAT 和已注册的本机身份。
installations check 核验台账、中央文件和链接。异常项的 JSON 信封仍是 ok 为 true，进程退出码为 5；这不是整体健康。
installations update 按来源检查自动更新，每个中央实体只更新一次。默认 JSON data 仍是已更新 slug 的数组。--detailed 才返回逐项对象，包含失败和 receipt pending；有失败时退出码不为 0。本机修改会阻止覆盖。已开启自动更新的外部来源也在这里更新；进程退出后不会继续。
installations check-updates 只报告是否有新版本，不安装。
installations uninstall --id 移除一个 hubCheckout 入口，或按来源卸载外部安装。正式 hosted 安装不在这里删除。外部来源也可使用 sources uninstall。
checkouts sync --source external 只同步外部 marketplace 检出，不要求登录，也不读取 Agent 的自动更新开关。已修改的检出不会被删除。

assets get --include-head 只在资产与 Head 属于彼此时返回正文。assets update 省略的字段保持不变；--clear-description、--clear-tags、--unfavorite 和 --clear-source 才会清空。收藏不会改写正文。
assets create --content-file 先保存资产再发布版本。版本失败时返回资产 id 和重试方式，不会再创建另一个资产。revisions create 必须同时给出一种正文来源，以及 --base-revision 或 --initial。409 不会改写到更新的 Head。
revisions get、revisions diff 和 revisions create --from-revision 只接受返回的版本 id 与资产 id 都与请求一致的结果。发布结果必须属于请求的资产，返回的版本 id 也不能是请求的旧版本。revisions list 只取一页，并拒绝不属于该资产的条目。revisions diff 对 unknown 或没有可读正文的版本返回不支持。prompts render 只做字面替换，不执行变量值；缺少必填变量时不输出部分结果。--raw 与 --json 互斥。
import skill 和 import github 会发布内容。github link 和 github unlink 只改来源，不发布版本。github token-set 只从 stdin 读取，写入 CLI 自己的 GitHub 钥匙串，不读取 App 的令牌。
github sync、github settings 和 checkouts sync 只在本次进程内执行，不安装后台服务。内容未变化不会新建版本。检出目录只有在资产列表完整结束后才会删除多余项。

projects list 只取一页。projects map 先写服务端关系，再把目录记在本机；请求体没有绝对路径。本地没记下时退出 5，服务端结果在 error.details。projects mappings 只读本机记录。
devices profile-put 默认 runtimeVerified 为 false，成功也不表示这条命令运行过 Agent。devices profiles 打印服务端原值。devices desired-state 只是读取，不是部署或安装。
bindings add --subscribe-this-device 在创建成功后订阅；订阅失败不会再次创建。bindings remove --generation 按该代条件删除；不带 generation 的旧调用保持不变。解绑和退订都不卸载文件。
inventory scan/list/show 只读已授权根。profiles 和 projects 只登记位置，roots authorize 才授权。profiles set-version 修改已有配置的版本并保留原授权；重复 add 不会改版本。history remove 和 roots revoke --directory 按已记住的路径撤销，路径消失或暂时不可访问也可以，并且不跟随软链。扫描不上传、不纳管、不改被扫描目录。未知 profile 会拒绝。盘点配置不读取 App 的授权。

sync run --once 按当前开关跑一轮 GitHub、hosted 安装、外部安装、检出和元数据。sync run --watch 在这个进程里按各自间隔重复，退出后停止，不安装后台服务。watch 的详情只保留最近的条目，更早的失败仍计入退出码。
jobs get --id 读取一个任务。jobs wait --id --timeout 等到成功或失败；等待超时和未结束的状态都不是成功。未知状态会原样保留。
activity show --report-file 只读取 sync run 写出的报告。它不读取另一个进程的内存记录。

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
