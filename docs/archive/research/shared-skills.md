# Skill 共用目录与简化方案

> 本文是 2026-11-22 的发现调研。现行产品安装以 `~/.agent-hub/skills/<稳定资产键>/` 为唯一受管实体，各 Agent 入口是指向它的目录软链。下文把 `.agents/skills` 当成唯一实体、或把各客户端目录当成独立副本的布局，已被该设计取代；这里只保留当时的客户端发现记录。

核查日期：2026-11-22。仅讨论真正的 Skill，不改变 Command 与 Rules 的类型边界。结论来自官方文档与已克隆源码，以下新布局尚未实机验收。

## 1. 默认发现能力

| CLI | 项目 `.agents/skills` | 全局 `~/.agents/skills` | 说明 |
|---|---|---|---|
| Codex | 支持 | 支持 | 推荐目录；无需同时写 `.codex/skills` |
| Grok Build | 支持 | 支持 | 已查源码中 `.agents` 始终加入发现，不依赖 Claude compatibility 开关；无需同时写 `.grok/skills` |
| Claude Code | 不是已确认的默认发现入口 | 不是已确认的默认发现入口 | 原生入口仍为 `.claude/skills`；官方支持其中单个 Skill 目录为软链接 |
| Antigravity CLI | 支持 | 未列为默认全局来源 | 默认全局为 `~/.gemini/config/skills`；可通过全局 `skills.json` 显式引用其他目录 |

证据：[Codex 专项与固定源码](codex.md)、[Grok collect_skill_config_dirs](https://github.com/xai-org/grok-build/blob/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8/crates/codegen/xai-grok-agent/src/prompt/skills.rs#L179)、[Claude 官方目录与软链接](https://code.claude.com/docs/en/skills#choose-where-skills-load)、[Antigravity CLI 目录](https://antigravity.google/docs/skills/#cli-skill-locations)、[Antigravity manifest](https://antigravity.google/docs/customization-discovery/#discovery-manifests)。

因此不必维护 `.codex/.grok/.claude` 三份内容，但“仅放 `.agents/skills`，四端零配置读取”不成立。

## 2. 通用 Skill 的默认开发布局

适用于用户希望同一个 Skill 对所有兼容客户端可见的场景。正文和资源每个作用域只落一份。

项目级：

```text
<project>/.agents/skills/ah-review/SKILL.md    # 唯一实体包
<project>/.claude/skills/ah-review            # -> ../../.agents/skills/ah-review
```

Codex、Grok、Antigravity 直接发现实体包；Claude 经原生 Skill 目录中的逐 Skill 相对软链接发现。只链接单个 Skill，不接管整个 `.claude/skills` 目录。

全局级：

```text
~/.agents/skills/ah-review/SKILL.md           # 唯一实体包
~/.claude/skills/ah-review                   # -> ../../.agents/skills/ah-review
~/.gemini/config/skills.json                # 显式引用实体包
```

Antigravity 的 manifest 可添加以下 entry；这是待合并的片段，不能覆盖用户整个文件：

```json
{
  "entries": [
    { "path": "/Users/<actual-user>/.agents/skills/ah-review" }
  ]
}
```

使用本机解析后的绝对路径，不能写 `~`；每台 Mac 自己生成。逐 Skill entry 避免把该目录中未选择的其他 Skill 一并引入 Antigravity。Claude 配置目录有重定向时，应从实际源目录计算链接目标，而不是固定套用示例。

这是厂商原生 Skill 发现能力的组合，无需额外本地内容仓库。S3/服务端仍保存权威 revision，本地实体包是必要安装产物；下载暂存可清理。

## 3. 能简化什么，仍需保留什么

- 统一一个 Skill 包模型：`SKILL.md`、脚本、引用和资源；通用 Skill 一次校验/下载/安装，不做四份正文转换。
- 本机仅保留少量入口适配：直接发现、Claude 逐包软链接、Antigravity 全局 manifest entry。
- 共用只适合内容与调用语义兼容的 Skill。`allowed-tools`、`context: fork`、动态命令、调用 policy 等扩展并不四端等价；不能仅因同名字段可解析就承诺一致。
- `.agents/skills` 是共享可见目录。不能承诺“只勾选 Codex，Grok/Antigravity 就读不到”。管理面应展示实际读取者；需要严格客户端隔离时，另选经过验证的入口，不能仍用共享目录宣称隔离。
- 每包直接置于 `skills/<slug>/SKILL.md`，避免用额外分类层级依赖各端不同扫描深度；标签留在服务端。
- 检查 `.codex/.grok/.claude/.gemini` 中既有同名技能，避免遮蔽和重复；各端优先级不能统一成“项目覆盖全局”。

## 4. 对现有技术方案的增量

本轮修正将此布局纳入通用 Skill 的开发基线；具体版本通过 POC 后才能开放。Swift 协议只增加两个严格限定操作：创建/删除指向已管理 Skill 实体包的软链接，以及合并/撤销工具拥有的 Antigravity manifest entry。不能开放任意软链接或任意 JSON 修改。跨 owner 更新、generation、baseline、调用语义与竞争处理统一遵循 [部署协议](../../deployment-protocol.md)。

软链接由客户端本地生成，不来自下载包。所有权清单分别记录实体包、链接与 entry；可独立移除的受管入口先移除，最后一个有效 owner 撤销后才考虑清理实体包。Codex/Grok/项目 Antigravity 直接扫描实体包，没有逐客户端可删除入口；解绑时保留其他 owner 的包并显示“已解绑，仍通过共享目录可见”。旧会话可能保留已加载正文，入口删除不等于即时卸载。

建议以共享模式作为通用 Skill 的首选；客户端专用 Skill 单独报告兼容限制。若目标版本无法通过软链接/manifest 验收，可明确选择原生目录实体副本；中央资产仍只有一份，但本地内容不再单份。

共用前以全部 effectiveReaders 校验 requiredSemantics；只写 OpenAI policy 等无法约束其他读取者的情况直接报 CROSS_READER_SEMANTIC_GAP。原生副本是重新选择、重新规划并验收的布局，不是失败后静默回退。

## 5. 必须补做的运行验收

1. 四 CLI 项目/全局实际发现，包括根目录与子目录启动。
2. Claude 软链接 Skill 的首次发现、资源相对路径、更新、删除和 worktree。
3. Antigravity manifest 合并、已有 exclude/优先级、单 Skill entry、路径迁移与 reload。
4. Grok 同时发现 `.agents` 和 Claude 软链接时的 canonical 去重；既有实体副本冲突。
5. 多绑定撤销、崩溃恢复、手工修改链接/manifest、拒绝覆盖非托管入口。
6. Skill 自身元数据与工具依赖的四端语义，不把目录发现成功当作完整兼容。
