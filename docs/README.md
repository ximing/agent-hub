# Agent Hub 文档

现行文档按代码里的实际行为阅读。调研、阶段计划、任务台账和验证记录在 [归档](archive/README.md)，其中包含 2026-11-25 当天的安装、凭据和发布记录，不按「该日之前」排除。归档正文里的旧限制不是当前要求。

## 现行

- [产品主线：云端资产库、安装、自动更新](product-core-workflow.md)
- [产品需求 PRD](prd.md)
- [技术方案](architecture.md)
- [部署协议](deployment-protocol.md)
- [四端兼容矩阵](compatibility.md)
- [开发指南](development.md)（[English](development.en.md)）
- [运行说明](running.md)
- [CLI](cli.md)
- [macOS 登录凭据与本机资产／Agent 需求](macos-credentials-global-agents-requirements.md)
- [Skill 包创建与预览](skill-package-requirements.md)
- [外部技能源插件与仅元数据同步方案](skill-source-plugins.md)
- [原生基础控件](design/native-controls.md)、[界面几何稿](design/macos-app.html)

和代码对齐的安装边界：

- `deploymentEnabled` 只放行 runtimeVerified 的原生 Skill。四端 Skill 当前开启；Command、Prompt、Rule 关闭。
- macOS 正式安装使用 `DeploymentCore.apply(request:)` / `ManagedAssetInstaller`。成功必须有真实文件和本机安装记录。
- 无载荷的 `DeploymentCore.apply(plan:context:)` 和 CLI `deploy apply` 返回 `PRECONDITION_FAILED`，不写 Agent 目录。
- 外部修改、无归属同名文件、账户／设备／安装归属、锁和恢复仍然生效。
- Sparkle（RR-16）和 Helper／通知（RR-17）没有实现。界面自动点击、真实 Agent 运行、macOS 14 与签名公证没有在本文中记为通过。

分层验收和发行记录放在 [归档的实现验证](archive/implementation/validation/)。

## 按模块

| 模块 | 现行文档 |
| --- | --- |
| 产品 | [主线](product-core-workflow.md)、[PRD](prd.md)、[凭据与本机视角](macos-credentials-global-agents-requirements.md)、[Skill 包](skill-package-requirements.md) |
| 客户端 | [CLI](cli.md)、[原生控件](design/native-controls.md)、[几何稿](design/macos-app.html)、[开发指南](development.md) |
| 服务端与部署 | [架构](architecture.md)、[部署协议](deployment-protocol.md)、[运行说明](running.md) |
| 兼容与编译 | [兼容矩阵](compatibility.md)、[部署协议](deployment-protocol.md) |
| 开发与发行 | [开发指南](development.md)、[English](development.en.md)、[发行手册](../tools/macos-release/README.md) |

## 归档

按类型分目录，明细在 [归档索引](archive/README.md)。这些文件保留证据，不作为现行入口。

| 类型 | 位置 |
| --- | --- |
| 阶段计划与任务台账 | [archive/plans](archive/plans/) |
| 调研 | [archive/research](archive/research/) |
| 评审 | [archive/reviews](archive/reviews/) |
| 实现与分层验收 | [archive/implementation](archive/implementation/) |
| 探针与界面对照 | [archive/validation](archive/validation/) |
