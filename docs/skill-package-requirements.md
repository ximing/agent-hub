# Skill 包创建与预览

状态：需求约束仍有效。文中「现在还没有」的缺口已经过时。实现见 `swift/AgentHubCore/Sources/AgentHubCore/SkillPackage.swift`（`SkillPackageEditor`、`GitHubSkillImporter`）、`apps/macos/Sources/AgentHubAppUI/Screens/SkillPackageEditorView.swift`、`apps/macos/Sources/AgentHubAppUI/Screens/ImportView.swift` 的上传，以及 `packages/compiler/src/yaml.ts` 对 folded YAML（`description: >`）的解析。下文保留当时的需求，不改写成代码说明书。

## 问题

以下描述是写需求时的缺口，保留原文以便对照范围。

PRD 要求 Skill 是多文件包：导入时保留支持文件、相对路径和可执行位，不能收成一个富文本字段。DTO 的 `skill` content 已经是 `files[]`，编译器也会把每个文件发到 `.agents/skills/<slug>/`。

Mac 端现在的新建路径不是这样。`AssetEditorModel.beginNewDraft(.skill)` 只生成一份 `SKILL.md`，编辑器只暴露这一个正文字段，保存时也只回写这个文件的 `text`、`byteLength` 和 `digest`。`scripts/`、`references/` 和其他文件没有入口。

「发现与导入」是另一件事。它用 `NSOpenPanel` 做 `AgentDiscovery` 只读扫描，上传按钮仍是待接，不会把一个技能目录收成资产。这次不要把发现扫描改成 Skill 导入。

`/create-skill` 的产物是一个目录：`SKILL.md`，需要时再加 `scripts/` 和 `references/`。可导入的例子是 <https://github.com/ximing/inwit/blob/master/skills/inwit>。这个路径是技能根，里面有 `SKILL.md`、`scripts/` 和 `references/`。`SKILL.md` 的 `description` 使用 YAML folded scalar（`description: >`）。当前编译器 frontmatter 解析会拒绝这种标量，所以原样导入后无法通过编译。导入必须保留原文，解析器要接受这个子集。

## 目标

创建 Skill 有三种方式，保存前都进入同一份包预览。用户确认后，才用现有的 Asset 与 Revision 接口写入。不新增存储协议，不改 Command、Prompt、Rule。

1. 从当前用户磁盘选择一个文件夹，作为技能根。
2. 粘贴 GitHub 链接，导入该技能根。
3. 在应用里手动建目录，逐个编辑文本文件。

## 不做什么

- 不改 Command、Prompt、Rule 的内容模型。
- 不借本文放宽编译器门禁。正式 Skill 安装走已验证的原生路径；Command、Prompt、Rule 仍然不能靠这次导入写进 Agent 目录。
- 不调用 Inwit 的生产接口。GitHub 导入只读公开的 `api.github.com`，不把 token 写进仓库或资产。
- 不跟随符号链接，不读取符号链接目标。
- 不接收二进制或非 UTF-8 文件。
- 不把发现页的扫描结果说成已导入。
- 不改 DTO 字段。现有 `files[]` 够用。

## 包形状

技能根上必须有路径恰好为 `SKILL.md` 的文件。`docs/SKILL.md` 或 `foo/SKILL.md` 不能充当根。编译器也只认根上的 `SKILL.md`。

其余文件保留相对路径，使用 `/`，拒绝空段、`..`、绝对路径和反斜杠。例子：`scripts/inwit.mjs`、`references/open.md`。

每个文件记录：

| 字段 | 规则 |
|---|---|
| `relativePath` | 相对技能根 |
| `text` | UTF-8 原文，导入时不改写换行或 frontmatter |
| `byteLength` | UTF-8 字节数 |
| `digest` | 原文 UTF-8 的 SHA-256 |
| `mediaType` | `.md` 为 `text/markdown`，`.txt` 为 `text/plain`，`.sh` 为 `text/x-shellscript`，`.py` 为 `text/x-python`，`.js` / `.mjs` 为 `text/javascript`，`.json` 为 `application/json`，其余 UTF-8 为 `text/plain` |
| `executable` | 本机看 POSIX 可执行位；GitHub 看 git mode `100755`。不要因为扩展名是 `.sh` 就猜可执行 |

跳过 `.DS_Store`。不要跳过 `scripts/`、`references/` 或其他普通文件。拒绝符号链接、非 UTF-8、以及含 CR 的文本。含 CR 时指出文件路径，因为编译器 frontmatter 不接受 CR。

限额：最多 200 个文件，单文件最多 1 MiB，包内文本合计最多 8 MiB。超出时拒绝整包，并指出路径或总字节数。

`content.description` 使用解析后的 frontmatter `description`。`requiredSemantics` 继续用现有默认值：`invocation = userOnly`，三个布尔都是 false，`optionalExtensions` 为空。这次不新增语义字段。

frontmatter `name` 必须等于资产 slug。slug 规则是 `^[a-z0-9]+(?:-[a-z0-9]+)*$`。不一致时预览标出错误，保存被拒绝。

## 三种入口

### 本机文件夹

Skill 编辑里提供「从文件夹选择…」。`NSOpenPanel` 只选目录。选中后用 security-scoped 读取，把内容复制进草稿。不写回该目录，不创建书签，不调用 `AgentDiscovery`。

选中的目录本身必须是技能根。如果里面没有根上的 `SKILL.md`，预览显示错误，不创建资产。

### GitHub 链接

接受这些形式，忽略 query 和 fragment，`http` 按 `https` 处理，主机只允许 `github.com` 和 `www.github.com`：

- `https://github.com/ximing/inwit/blob/master/skills/inwit`
- `https://github.com/ximing/inwit/tree/master/skills/inwit`
- `https://github.com/ximing/inwit/blob/master/skills/inwit/SKILL.md`
- 末尾多一个斜杠

`blob` 和 `tree` 都表示后面是 ref 加路径。路径以 `/SKILL.md` 结尾时，技能根是它的父目录。否则整个路径就是技能根。ref 只取一个路径段，所以 `master` 可以，带斜杠的分支名这次不支持。仓库名末尾的 `.git` 去掉。

拉取使用公开 GitHub API，不带 token：

1. `GET /repos/{owner}/{repo}/git/trees/{ref}?recursive=1`
2. 只留 `path` 落在技能根之下的 blob。
3. mode `100644` 是普通文件，`100755` 是可执行文件。`120000` 符号链接直接拒绝。
4. 每个 blob 用 raw 地址取文本：`https://raw.githubusercontent.com/{owner}/{repo}/{ref}/{path}`

私有仓库、404、截断的 tree 或网络失败要显示原因。不能改成空包，也不能假装已经导入。

### 手动创建

默认草稿只有根上的 `SKILL.md`。模板对齐 `/create-skill`，不要再写死 `disable-model-invocation: true`：

```markdown
---
name: <slug>
description: "<description>"
---

Describe when and how to use this Skill.
```

description 为空时用 title，title 也为空时用 `Agent Hub Skill`。description 里的换行折成空格，引号和反斜杠按双引号 YAML 转义。用户改 slug 或描述时，如果正文仍是这份模板，同步 `name` 和 `description`。用户改过正文后不再覆盖。

用户可以添加文本文件、编辑任一文件、删除根以外的文件、切换可执行位。删除 `SKILL.md` 被拒绝。新增路径使用上面的相对路径规则。

## 预览

Prompt 现在的预览只是等宽原文。Skill 预览要同时给出：

- 目录树：相对路径、字节数、可执行标记。
- 选中文件的原文，可选中复制。
- 根 `SKILL.md` 的解析结果：`name`、`description`、可选的 `disable-model-invocation`，以及 frontmatter 之后的正文。
- 校验问题：缺根 `SKILL.md`、YAML 不合法、`name` 与 slug 不一致、description 为空、超限、符号链接、非 UTF-8、含 CR。

三种入口在用户按下保存之前都先看到这份预览。预览不是资产，也不是部署。

folded `>` 和 literal `|` 要解析成字符串再显示。`>` 把连续的非空续行用一个空格接起来；空行保留为换行。`|` 保留换行。续行必须比键更深地缩进。`>-` 和 `|-` 去掉结尾换行。解析失败时仍显示原文，并列出错误。

## 保存

确认后走现有 `createAsset` 与 `createRevision`。`files` 包含草稿里的全部文件，每个文件都更新 `text`、`byteLength`、`digest`、`mediaType` 和 `executable`。不能只更新 `SKILL.md`。

已有 Skill 打开后也用同一棵文件树编辑和预览。保存仍是追加不可变 Revision。409 时保留整包草稿。

## 编译器

`packages/compiler/src/yaml.ts` 要接受 Skill 实际会用到的 block scalar，同时保持现有单行字符串、布尔、列表和拒绝坏 YAML 的测试。

至少接受 inwit 这份 frontmatter：`name` 是 `inwit`，`description` 是 folded scalar，解析后的 description 非空，并且包含 “Operate the Inwit learning app over HTTP”。不要为了通过编译去改写用户的 `SKILL.md`。

## 模块边界

| 模块 | 可以改 | 不能改 |
|---|---|---|
| Core 导入 | `swift/AgentHubCore/Sources/AgentHubCore/SkillPackage.swift` 和对应测试 | macOS 界面、编译器、`MainView.swift`、`AssetLibraryView.swift`、`docs/design/**` |
| Mac 界面 | `apps/macos` 里的 Skill 编辑、预览和对应测试 | `SkillPackage.swift` 的公开签名、`MainView.swift`、`AssetLibraryView.swift`、`docs/design/**` |
| Frontmatter | `packages/compiler/src/yaml.ts` 和编译器测试 | Swift 与 macOS 文件 |

公开签名以 `SkillPackage.swift` 为准。实现可以替换抛错的函数体，不能改结构体字段、枚举 case 和函数名。界面测试用注入的 importer，不要为了单测访问网络或真实 Home。

## 验收

- 手动新建默认只有 `SKILL.md`，模板不含 `disable-model-invocation`。
- 保存多文件草稿时，请求里的 `files` 含 `SKILL.md` 和 `scripts/run.sh`，digest 按各自原文计算，可执行位被保留。
- 本机目录读取保留相对路径和可执行位，拒绝符号链接、非 UTF-8 和缺 `SKILL.md`。
- 上面三条 GitHub URL 都解析到 owner `ximing`、repo `inwit`、ref `master`、directory `skills/inwit`。
- 用假的 tree 和 blob 文本导入时，得到 `SKILL.md`、`scripts/` 和 `references/`，不发网络。
- 预览能指出 `name` 与 slug 不一致，并且保存不会发出请求。
- 编译器解析 folded description 成功；原有坏 YAML 用例仍然失败且不产出文件。
- `swift test --package-path swift/AgentHubCore`、`swift test --package-path apps/macos`、`pnpm --filter @agent-hub/compiler test` 通过。
