---
trigger: model_decision
description: "swift/AgentHubCore。与 swift/AgentHubCore/AGENTS.md 相同；那份文件已在上下文中时不要再读这一份。"
---

<!-- progressive-disclosure: generated from swift/AgentHubCore/AGENTS.md -->

# swift/AgentHubCore

## 这个目录负责什么

- macOS GUI 与 `agent-hub` CLI 共用的核心库：API 客户端、Keychain 凭据、本地发现与盘点、Skill 包解析/归档、计划校验、产物下载、正式安装与本机状态存储。

## 约束

- 保持无 UI 依赖：不得引入 `SwiftUI` 或 `AppKit`，只依赖 `AgentHubContract`、`FileBackend` 与精确锁定的 `TOMLDecoder`（`0.4.5`），遵守 Swift 6 严格并发（`Sendable`）。
- 授权根目录下的文件读写与校验必须经过 `FileBackend`（`AnchoredRoot` 与 OS 跨进程文件锁）；Swift `actor` 无法互斥并发的 GUI 与 CLI 进程。私有状态目录保持 `0700`、文件 `0600`。
- 严格区分首次纳管基线（`OwnershipBaseline`）与短期恢复副本：基线不得被后续更新覆盖或被清缓存删掉，直到最后一个 owner 安全撤销；默认安装和后台更新遇外部修改或竞争即停止并保留恢复材料。显式 `replaceSelectedDirectory` 只覆盖调用方各选定位置的同名真实目录，不改变这条默认规则。
- 所有 HTTP 访问经 `NetworkSessionFactory` 创建独立 ephemeral 会话（禁用磁盘 `URLCache`、Cookie 与跨源凭据透传）；错误文案和日志不泄露令牌、资产正文或预签名 URL。
- 认证凭据经 `KeychainCredentialStore` 存取，不以明文写入清单或配置 JSON。
