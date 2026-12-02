# 绑定与部署诊断

这组命令操作 Hub 托管资产的云端期望状态。外部引用走 `sources install`；云端托管资产的正式本机安装走 [installations install](hosted-installations.md)。当前 `deploy apply` CLI 入口仍不写 Agent 目录，不要把正式安装入口已经开放误写成 apply 已可落盘。

## 绑定

先 assets get 确认对象与来源。已有目标配置从真实资产/设备资料读取，不能为了造出请求凭空生成 UUID 或 nativeEntry。

```bash
"$hub_cli" bindings add --asset-id "<asset-id>" --scope user --generation 0 --product codex --surface user --native-entry "<实际原生入口>" --selector followLatest --json
"$hub_cli" bindings remove --id "<binding-id>" --json
```

- 新建 generation 为 0；scope/surface 使用 `user|project`。project scope 必须提供 `--project-id`，user scope 不传。project-id 是服务端 UUID，不是本机路径。
- `--selector followLatest` 不带 revision-id；固定版本用 `--selector pinned --revision-id "<revision-id>"`。`--enabled true|false` 是字符串选项。
- product 与 native-entry 必须对应真实支持的原生类型/入口；不要把目录路径当 nativeEntry。参数值无可靠来源时说明缺项，不猜。
- add 成功只表示绑定保存。remove 是解除绑定并保留 tombstone，不是删除本机文件。

## 计划

需要真实 device-id、local-instance-id、target-group-id、local-mapping-generation、root-identity-digest、logical-root、relative-path 和发现的读取者信息。设备与项目映射可分别通过 `devices`、`projects` 的当前子命令查看、登记或创建；参数以本次 CLI 帮助和真实本机映射为准，不生成占位数据去调用。

```bash
"$hub_cli" deploy plan \
  --device-id "<device-id>" \
  --local-instance-id "<local-instance-id>" \
  --target-group-id "<target-group-id>" \
  --local-mapping-generation "<真实 generation>" \
  --root-identity-digest "<真实根身份 SHA-256>" \
  --logical-root "<实际逻辑根>" \
  --relative-path "<根内相对路径>" \
  --expected-kind absent \
  --discovered-readers "<实际读取者，逗号分隔>" --json
```

示例的 absent 只适用于确实不存在的目标。其他值为 file/directory/symlink；不要为了避免冲突谎报 absent。relative-path 不能是绝对路径或含 `..`。不要把本机路径塞进请求；rootIdentityDigest 是根身份摘要，不是随便取一个文件的 sha256。import scan 的摘要不能在未核对布局时套用到其他根。

只有成功信封才保存为本地计划文件；先检查 ok，再将整封 JSON 保存，或保存 data 中的原始计划对象，别把 stderr 拼进 JSON。

```bash
"$hub_cli" deploy apply --plan-file "/absolute/path/to/plan.json" --json
"$hub_cli" deploy status --device-id "<device-id>" --json
```

apply 有 PAT 时会先 begin，可能改变服务端尝试状态；不要把它当只读验证命令。服务端先失败就原样报告其错误。本地拒绝时通常是 PRECONDITION_FAILED，并明确没有写文件；技能编译门开放也不改变此入口缺少正式安装落盘的事实。不能据 begin、plan ID 或绑定成功声称安装完成。

status 返回期望绑定、订阅、项目、profile、artifact 等，不是本机文件校验。STALE_PLAN 应先解决映射/状态变化，再重新计划；EXTERNAL_WRITE_CONFLICT/RECOVERY_REQUIRED 应保留原文件与恢复资料，不能循环 apply。

## 纳管已有中央 Skill 软链

已有软链可以通过 `installations adopt --asset-id <id> --agent <agent> --configuration-root <绝对配置目录>` 纳管；例如 Codex 选择 `~/.codex`，Pi 选择 `~/.pi/agent`，WorkBuddy 的第二套配置可选择 `~/.workbuddy-ai`。需 PAT 与已注册本机设备；只接受与云端完整版本一致、位于已知中央位置的 Skill。当前纳管支持普通 `modelSelectable` Skill，不支持需要工具授权、子 Agent 或动态预处理的包。成功后创建 `hubCheckout` 本机记录，没有服务端部署回执。

`installations check --json` 核验全部台账（异常项非零退出）；`installations update --json` 检查当前账户开启自动更新的 hosted、纳管及外部来源安装，每个共享实体只处理一次；`installations uninstall --id <安装 ID>` 安全移除 `hubCheckout` 或外部来源入口，正式 hosted 安装不在这里卸载。CLI 还可用 `sync run --once` 或 `sync run --watch` 执行同步，watch 退出后停止。应用运行时会自动更新这些记录，应用退出后同样没有常驻更新进程。GitHub 来源的上游检查由应用的 GitHub 同步设置控制，默认开启、每 30 分钟检查。备份清理必须等到真实内容、入口和台账验收通过后执行，不删除归属基线。
