# CLI

`agent-hub` 与 macOS App 共用 AgentHubCore 的认证、内容、安装和外部来源流程。CLI 不读取、也不写入 App 的登录。下面的例子只用占位符，不要把令牌、密码或 PAT 写进命令、脚本或文档。

## 登录与本机身份

钥匙串命名空间彼此独立：

| 凭据 | CLI 命名空间 | 与 App 共享 |
| --- | --- | --- |
| Hub 登录 | `com.ximing.agenthub.cli` | 否 |
| GitHub 令牌 | `com.ximing.agenthub.cli.github` | 否 |
| 插件秘密 | `com.agenthub.plugins` | 插件命令自己的存储 |

安装记录和设备台账仍用 Core 的既有目录：`~/Library/Application Support/AgentHub`。CLI 自己的服务地址在同目录的 `cli/config.json`，不含令牌。

```bash
agent-hub auth login --persist --display-name <显示名>
agent-hub auth status
agent-hub devices list
```

密码只来自 `AGENT_HUB_PASSWORD` 或一行 stdin。`auth login` 不带 `--persist` 时仍打印短期会话令牌，并说明它不是设备 PAT，也不会保存。`--persist`、`auth register` 和 `auth oidc-login` 成功时不打印令牌。保存失败不会再签发一次，也不会把未写入的令牌打出来。

之后的新进程按已保存的 PAT 调用资产和安装命令，不需要先打开 App。显式 `--token` 或 `AGENT_HUB_TOKEN` 优先于已保存凭据。换 `--base-url` 或 `AGENT_HUB_BASE_URL` 后，不把前一个服务的 PAT 送过去。

`auth logout` 只删除本机 CLI 登录，不吊销服务端 PAT。`auth revoke-device` 才吊销这台设备的凭据。`auth restore` 用已保存的 PAT 调用 `me`，不注册设备，也不签发新 PAT。

服务端对同一台已登记设备只保留一张 PAT。CLI 再次登录这台设备时，服务端会吊销该设备上一张 PAT，App 里已经保存的那张也会失效。两边的钥匙串命名空间互不读取，所以独立钥匙串消除不了这个限制。持久登录如果没有把新 PAT 写入钥匙串，补偿请求只删除这一次签发的 access token id（`DELETE /api/v1/auth/access-tokens/:id`），不会按设备去删当前凭据，因此不会把另一个进程刚换上的 PAT 一起吊销。

`auth oidc-login` 请求临时浏览器认证会话来接收 `agenthub://oidc/callback`，不把地址交给 `open`。授权码不进入参数。只交换一次。这次会话不依赖共享浏览器 cookie，统一登录中心可能要求重新登录。

服务地址的顺序是 `--base-url`、`AGENT_HUB_BASE_URL`、CLI 配置、`http://127.0.0.1:3040`。`config get`、`config set` 和 `config reset` 只保存地址。

## 仍然保持的旧行为

- `assets create` 不带 `--content-file` 时只创建元数据。
- `deploy apply` 不写 Agent 目录。计划或 begin 成功都不是已安装。
- `import scan` 和 `import apply` 仍是原来的低层流程。
- `installations adopt` 仍只纳管内容与当前云端 Skill 完全一致的中央软链。
- `sources install --replace-selected` 只覆盖本次所选位置的同名真实 Skill 目录，不跟随软链，也不写入自动更新偏好。
- `installations update` 不带 `--detailed` 时，JSON `data` 仍是已更新 slug 的数组。跳过不出现在这个数组里。
- `installations check` 发现异常时，JSON 信封的 `ok` 仍为 true，进程退出码为 5。这不是整体健康。
- `bindings remove` 不带 `--generation` 时仍是原来的删除，不带条件，也不卸载文件。

## 一条不依赖 App 的路径

```bash
agent-hub auth login --persist --display-name <显示名>
agent-hub assets create --kind skill --slug <slug> --title <标题> --content-file <内容.json>
agent-hub projects create --name <名称>
agent-hub projects map --project-id <项目 ID> --directory <本机目录>
agent-hub bindings add --asset-id <资产 ID> --scope user --generation 0 \
  --product claude --surface user --native-entry native-skill-directory \
  --subscribe-this-device
agent-hub installations install --asset-id <资产 ID> --agent claude --scope global
agent-hub revisions create --asset-id <资产 ID> --content-file <新内容.json> --base-revision <当前版本>
agent-hub installations update --detailed
agent-hub installations check
agent-hub installations review --asset-id <资产 ID> --agent claude --scope global --output <审阅文件>
agent-hub sources install <插件 ID> <外部 ID> --agent claude --scope global --local-only
agent-hub sources revoke-metadata --installation-id <安装 ID>
agent-hub installations uninstall --id <外部安装 ID>
```

`projects map` 的请求体没有本机绝对路径。订阅失败不会再次创建绑定，也不会把文件说成已安装。`installations install` 只有在文件落盘、台账写入并完成本地核验后才给出 `installed: true`。版本冲突不会改写到更新的 Head。

本机文件被修改后，更新不覆盖文件，并以退出码 5 表示未完成。默认 JSON 的 `data` 仍是已成功 slug 的数组。`--detailed` 能看到失败原因。`installations check` 对这项也返回退出码 5。固定版本、已停用的绑定或订阅，以及已经是当前版本，仍是正常跳过。

`installations review` 只写审阅文件。`repair-invocation` 和 `resolve-subscriptions` 没有 `--confirm` 时不上传、不改订阅。确认后如果版本或审阅指纹已经变化，就停止，不覆盖。`repair-invocation --confirm` 会发布修正并继续安装。发布在收尾前失败时，下一次确认继续同一次上传，不会另开上传。

`revisions get`、`revisions diff` 和 `revisions create --from-revision` 只接受返回 id 与资产 id 都与请求一致的版本。发布结果必须属于请求的资产，且返回的版本 id 不能是请求的旧版本。

`installations uninstall` 可以移除 hubCheckout 和外部来源。正式 hosted 安装会在删除文件前拒绝。外部来源也可以用 `sources uninstall`。卸一个入口不删除另一个 owner 的文件。`sources revoke-metadata` 只撤销该安装的元数据同步授权，不删除 Skill 文件，也不要求目录仍在。

## 进程内同步

```bash
agent-hub sync run --once
agent-hub sync run --watch
agent-hub jobs get --id <任务 ID>
agent-hub jobs wait --id <任务 ID> --timeout <秒>
agent-hub activity show --report-file <报告>
```

`--watch` 只在这个进程里重复。进程退出后停止，不安装后台服务。进度在每个阶段写到标准错误，最终标准输出仍是一个 JSON 信封。`watch` 的 `items` 只保留最近 64 条，`rounds` 仍是完整轮数。`itemsTruncated` 为 true 时，更早的条目不在 `items` 里，但 `completed`、`skipped`、`failed`、`pending`、`wrote` 和退出码仍按全部轮次累计。被裁掉的冲突或失败不会让整次运行变成成功。`--once` 不截断这一轮。`jobs wait` 的超时和未结束状态都不是成功。`activity show` 只读命令写出的报告，不读另一个进程的内存。

## 退出码

| 码 | 含义 |
| --- | --- |
| 0 | 成功 |
| 2 | 参数或校验，包括找不到 |
| 3 | 未认证 |
| 4 | 版本冲突或幂等重放 |
| 5 | 本机部署冲突、外部修改或恢复；`installations check` 的异常也用这个码 |
| 6 | 网络 |
| 7 | 不支持、门禁或前提不满足 |
| 8 | 权限 |

一批目标里有未完成项时，整体不是成功。已经完成的项留在结果里。本机已经安装、回执或元数据仍待确认时，`installed` 仍为 true，待确认单独标出。
