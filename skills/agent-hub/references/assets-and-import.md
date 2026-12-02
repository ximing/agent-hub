# 云端资产与本地导入

以下命令假定已完成 SKILL.md 的 CLI 检查，服务地址与 PAT 已由环境配置。示例一次只执行与用户目标相关的命令。

## 搜索、详情与元数据

```bash
"$hub_cli" assets search --kind skill --q "代码审查" --json
"$hub_cli" assets search --kind skill --q "代码审查" --cursor "<nextCursor>" --json
"$hub_cli" assets get --id "<asset-id>" --json
"$hub_cli" assets create --kind skill --slug review-helper --title "代码审查助手" --description "审查变更" --tag review --json
"$hub_cli" assets update --id "<asset-id>" --title "新的标题" --json
```

- kind 为 `command|skill|prompt|rule`。slug 用小写字母、数字、连字符；title 是显示名。上面的 create 示例不带正文，只创建资产身份；`assets create --content-file` 也可一次创建资产并发布原生内容 JSON，但都不等于已安装。
- 搜索结果在 `data.items`，下一页用 `data.nextCursor`；为空即结束。保留同样筛选，不把首页当全部结果。
- get 用 UUID，不把 slug、文件路径、外部平台 ID 当 asset ID。检查 `storageMode`：`hosted` 表示 Hub 托管；`externalReference` 只存引用，按其中 pluginId/externalId 走 sources，不上传其正文或创建绑定。
- create 可带 `--source-name` 和 `--source-external-id`，后者依赖前者；这只是来源元数据，不是自动抓取 URL。
- update 支持 slug/title/description、重复 `--tag` 和 `--favorite`，也支持 `--unfavorite`、`--clear-tags`、`--clear-description` 等当前帮助列出的清除选项。提供 tags 会替换标签列表；先 get 后保留用户要留的标签，不要编造 `--favorite false`。
- 用户要修改 Skill 正文时，不能用 assets update 冒充内容更新。已有资产使用 `revisions create`，或通过下方的内容导入流程；应用也有正文编辑入口。

```bash
"$hub_cli" revisions create --asset-id "<asset-id>" --content-file "/absolute/path/to/content.json" --base-revision "<当前 headRevisionId>" --json
```

`revisions create` 必须明确 `--base-revision` 或 `--initial`，正文来源三选一：`--content-file`、`--skill-directory`、`--from-revision`。409 时重新读取 Head 和内容，不自动覆盖更新版本。

## 导入：先看扫描结果，再上传

```bash
"$hub_cli" import scan --root "/absolute/path/to/project" --json
```

`--root` 是发现布局的项目根/home 根，扫描其支持的 Agent 目录，不是任意单个文件，也不是自动递归导入任意 Skill 文件夹。读取 `data.nodes` 的 logicalRoot、relativePath、kind、sha256；节点为 0 就没有发现可导入内容，不能报告上传完成。

`import apply` 会重新扫描并打包该根下发现的普通文件，没有选择某一个扫描节点的参数。上传前确认发现的全部文件都在授权范围；有多个无关 Skill 时不要把整个 home 上传。可在临时目录按相同原生 Agent 目录布局只放授权文件，再 scan 验证；不要移动或修改原件。

需要已存在的 hosted 资产 ID，以及与文件匹配的 Revision content JSON 文件。`--content-file` 不是 SKILL.md 路径，也不是扫描结果信封。Skill content 形状：

```json
{
  "kind": "skill",
  "description": "技能描述",
  "requiredSemantics": {
    "invocation": "userOnly",
    "toolAuthorization": false,
    "subAgent": false,
    "dynamicPreprocess": false
  },
  "optionalExtensions": [],
  "files": [
    {
      "relativePath": "review-helper/SKILL.md",
      "byteLength": 123,
      "digest": "<文件实际字节的 SHA-256，64 位十六进制>",
      "mediaType": "text/markdown",
      "executable": false,
      "text": "<完整 UTF-8 文件内容>"
    }
  ]
}
```

这是字段模板，不能原样提交。路径须匹配扫描后归档使用的 relativePath；逐文件计算真实字节数和摘要，包含 scripts/references 等所需文件。requiredSemantics 按源 Skill 的实际调用方式和功能填写，invocation 为 `userOnly|modelSelectable`；不要为通过编译门抹掉授权、子 agent、动态预处理语义。可选扩展项包含 key/value/source/unresolved，不能忽略未知字段而声称无损。没有可靠内容契约或无法表达源语义时，停止在扫描结果并说明缺项，不凑一个空 JSON。

```bash
"$hub_cli" import apply --root "/absolute/path/to/selected-root" --asset-id "<asset-id>" --content-file "/absolute/path/to/content.json" --json
```

更新已有内容时先 get 当前 `headRevisionId`，用 `--base-revision "<headRevisionId>"`；首次内容提交省略该参数会发送 null。并发冲突时重新读取与比较，不能自动覆盖其他人的内容。

成功返回 uploadId、jobId、jobType、jobStatus、deployed。保留这些信息，报告“已提交上传校验，状态为 …”。可用 `jobs get --id "<jobId>" --json` 读取真实任务，或用 `jobs wait --id "<jobId>" --json` 按当前帮助等待终态；超时和未结束都不是成功。也可用 assets get 核对后续 headRevisionId，但不能只凭旧 head 非空判定本次发布成功。本流程不安装到本机 Agent。
