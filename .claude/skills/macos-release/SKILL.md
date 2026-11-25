---
name: macos-release
description: "使用 tools/macos-release/release.py 执行 AgentHub.app 的预检、未签名或签名 Archive、导出、公证与本地/分发校验。在打包、签名、导出、公证或排查 macOS 发行检查时使用。"
---

<!-- progressive-disclosure: claude-skill-mirror of .agents/skills/macos-release/SKILL.md -->
# macOS 发行与校验

使用仓库根路径执行 `tools/macos-release/release.py`（完整细则见 `tools/macos-release/README.md`）。

## 前置约束

- 每次 `--output` 必须是**仓库外、尚不存在的绝对目录**（例如 `/tmp/agenthub-...`）；失败保留证据，重试换新目录，不覆盖旧输出、不提交到仓库。
- 保持 Release 手动签名与空 `apps/macos/XcodeApp/Release.entitlements`，不向仓库写入 Team ID、证书指纹或 notary profile。
- 不把未签名或未公证产物说成已签名、已公证或 `distributable=true`。

## 1. 脚本单测与本地未签名 Archive（`USER_TRUST_READY`）

```bash
python3 -m unittest discover -s tools/macos-release -p 'test_*.py' -v
tools/macos-release/release.py preflight --output /tmp/agenthub-preflight-001
tools/macos-release/release.py archive --unsigned --version 0.1.0 --build 1 \
  --architectures universal --output /tmp/agenthub-archive-001
tools/macos-release/release.py verify --stage local \
  --app /tmp/agenthub-archive-001/AgentHub.xcarchive/Products/Applications/AgentHub.app \
  --output /tmp/agenthub-inspect-001
```

## 2. Developer ID 签名与本地导出（`EXPORTED_NOT_NOTARIZED`）

调用者环境中需预先设置精确 SHA-1 指纹 `AGENT_HUB_RELEASE_IDENTITY` 与 `AGENT_HUB_RELEASE_TEAM`（传环境变量名，不传 `-` 或自动选择器）：

```bash
tools/macos-release/release.py preflight --require-signing \
  --identity-env AGENT_HUB_RELEASE_IDENTITY --team-env AGENT_HUB_RELEASE_TEAM \
  --output /tmp/agenthub-signing-preflight-001
tools/macos-release/release.py archive --signed --version 0.1.0 --build 2 \
  --identity-env AGENT_HUB_RELEASE_IDENTITY --team-env AGENT_HUB_RELEASE_TEAM \
  --output /tmp/agenthub-signed-archive-002
tools/macos-release/release.py export \
  --archive /tmp/agenthub-signed-archive-002/AgentHub.xcarchive \
  --identity-env AGENT_HUB_RELEASE_IDENTITY --team-env AGENT_HUB_RELEASE_TEAM \
  --output /tmp/agenthub-export-002
```

## 3. 公证、Staple 与分发校验（需显式上传授权）

仅在用户明确授权上传到 Apple 且本机钥匙串已预配 `AGENT_HUB_NOTARY_PROFILE` 时执行，不隐式调用上传或改钥匙串：

```bash
tools/macos-release/release.py notary-submit --allow-apple-upload \
  --app /tmp/agenthub-export-002/Export/AgentHub.app \
  --team-env AGENT_HUB_RELEASE_TEAM --profile-env AGENT_HUB_NOTARY_PROFILE \
  --output /tmp/agenthub-notary-002
tools/macos-release/release.py staple \
  --app /tmp/agenthub-export-002/Export/AgentHub.app \
  --team-env AGENT_HUB_RELEASE_TEAM --output /tmp/agenthub-staple-002
tools/macos-release/release.py verify --stage distribution \
  --app /tmp/agenthub-export-002/Export/AgentHub.app \
  --team-env AGENT_HUB_RELEASE_TEAM --output /tmp/agenthub-distribution-check-002
```

仅 `verify --stage distribution` 全项通过时才可报告 `distributable=true`。
