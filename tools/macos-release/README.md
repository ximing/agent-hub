# Agent Hub macOS 发行

工程链路使用共享 `AgentHubMac` scheme 与 Xcode 的 `archive` / `-exportArchive`，不组装或重签第三方 bundle。Release 身份固定为 `com.ximing.agenthub` / `AgentHub.app`，Debug 为 `com.ximing.agenthub.dev` / `AgentHubDev.app`，最低 macOS 14.0。仓库默认版本为 0.1.0 (1)，发行调用显式提供数字版本及 build。正式 apply 门禁不受发行工程影响。

在仓库根执行；需要完整 Xcode、其命令行工具及 Python 3.9+。脚本仅使用 Python 标准库和系统工具，不安装依赖、不接受 license、不创建账户、不写钥匙串。每次 `--output` 必须是**仓库外、尚不存在的绝对目录**，失败后保留证据，重试换新目录。不会清理、覆盖旧 Archive 或导出 app；不要把输出目录提交到仓库。

## GitHub Actions 安装包

2026-12-08：固定自签身份已配置，但真实登录钥匙串的严格升级验收失败；build45 的发行已取消。固定自签方案不能承诺升级后免钥匙串授权。用户随后明确接受升级后仍可能需要授权，授权发布固定自签 App/CLI。登录钥匙串检查改为非阻断诊断；签名、架构和安装包校验继续阻断失败发行。已完成发行：App `app-v0.2.0-build46` 与 CLI `cli-v0.3.2`，均提供 arm64 / x86_64 产物。

`.github/workflows/macos-release.yml` 在 `app-vX.Y.Z-buildN` 标签推送时发行；手动输入相同格式的标签仅构建 Actions artifacts，不发布 Release。两个 job 分别在 `macos-15`（Apple Silicon）与 `macos-15-intel` 上使用 `.xcode-version` 指定的 Xcode，运行 App 模型测试、Archive 和实际架构／资源检查，再生成可拖入 Applications 的 DMG。

```sh
git tag app-v0.2.0-build46
git push origin app-v0.2.0-build46
```

Intel hosted VM 的 Metal 驱动会在 SwiftUI `ImageRenderer` 中触发断言，因此该 runner 仅排除 `testEveryAgentDrawsVisibleArtworkInBothThemes` 截图测试；图标资源解析与其余模型测试照常运行，完整截图测试在 arm64 执行。这不等于真实 Intel 图形界面验收。

两种架构全部通过后才发布两个 `AgentHub-X.Y.Z-buildN-macos-{arm64,x86_64}-self-signed.dmg`、`SHA256SUMS` 和双语 `INSTALL.txt`。发布后的版本不覆盖；修复时增加 build。App Release 显式设置 `latest=false`，保持 CLI 安装器依赖的 `releases/latest/download/cli-version.txt` 指向 CLI Release。下载 App 请进入 Releases 的 `app-v` 筛选列表。产物使用固定自签证书签名，未做 Developer ID 签名或 Apple 公证，首次打开可能需要用户信任。流水线不上传 Apple；签名私钥通过 GitHub Secrets 导入临时钥匙串。完整说明见 [持久签名与钥匙串升级验证](../code-signing/README.md)。

## 本地工程检查

```sh
tools/macos-release/release.py preflight --output /tmp/agenthub-preflight-001
tools/macos-release/release.py archive --unsigned --version 0.1.0 --build 1 \
  --architectures universal --output /tmp/agenthub-archive-001
tools/macos-release/release.py verify --stage local \
  --app /tmp/agenthub-archive-001/AgentHub.xcarchive/Products/Applications/AgentHub.app \
  --output /tmp/agenthub-inspect-001
python3 -m unittest discover -s tools/macos-release -p 'test_*.py' -v
```

`preflight` 校验 Debug/Release build settings、Release Archive scheme、薄入口与共享 Commands/Settings 的静态入口，以及有效签名身份的**聚合数量**。它不打开业务界面，不恢复/写用户配置，不调用公证上传；`LOCAL_PREFLIGHT_ONLY` 不表示签名可用。`--require-signing` 另检查调用者显式选择的 Developer ID 身份。

`archive --unsigned` 实际传入 `CODE_SIGNING_ALLOWED=NO`，使用独立 `DerivedData`、`SourcePackages` 与 `AgentHub.xcarchive`。默认请求 `arm64 x86_64`；可显式选单切片，但只根据 `lipo -archs` 实际结果报告架构。Archive 成功后检查实际 Info、每个 Mach-O 切片最低系统、AppUI 两种本地化资源、嵌套可执行代码清单、签名类型与 Gatekeeper 返回值。成功时状态是 `USER_TRUST_READY`：这份应用可以交给用户，由对方在 Finder 或「系统设置 → 隐私与安全性」里打开。`distributable` 仍表示 Gatekeeper 接受，未公证时保持 false。链接器可能生成 ad hoc 签名，它不能用于 Developer ID 导出或公证。本地检查中 codesign/spctl 非零会如实记录于 `inspection.json` / `result.json`，不把这种负证据伪装成公证通过。

所有主要外部命令与原始构建结果保留在输出日志，`configuration.json`、`result.json` 为机器可读证据；失败返回非零并写 `failure.json`。单次发行目录中 `SourcePackages` 使用禁用自动版本解析/更新的 Xcode 选项；缺少锁定依赖或环境失败应由调用者修复后换目录重跑，不修改依赖来绕过门禁。

## 签名 Archive 与本地导出

调用者在自己的环境中配置 `AGENT_HUB_RELEASE_IDENTITY` 为**确切的 Developer ID Application 证书 SHA-1 fingerprint**，`AGENT_HUB_RELEASE_TEAM` 为对应 Team ID；下面参数传的是环境变量名称。不能使用 `-`、`Apple Development` 或 `Developer ID Application` 自动选择器。脚本不会从多个身份中任选一个，也不读取/导出私钥。当前机器有效 Developer ID Application 身份为 0 时，这一段保持外部待验。

```sh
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

Release 工程为 Manual signing，无仓库 Team/默认身份，`ENABLE_HARDENED_RUNTIME=YES`、`CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO`、空的 `Release.entitlements` 和安全时间戳。没有 get-task-allow、disable-library-validation、App Sandbox、Keychain 共享组、全盘访问等额外权限。Direct Xcode Archive 也需显式配置同样的身份与 Team，不能把默认的未配置状态当作发行成功。

导出先验签 Archive，再生成输出目录专用的 ExportOptions：`method=developer-id`、`destination=export`、`signingStyle=manual`、显式 identity/team、禁止自动版本管理。只运行本地 `xcodebuild -exportArchive`，不传 provisioning 更新/上传选项。导出后再次检查 Developer ID、期望 Team、hardened runtime、时间戳、资源封印、`codesign --verify --strict --deep` 和空业务权限；Gatekeeper 在未公证时可能拒绝，`EXPORTED_NOT_NOTARIZED` 仍不代表可发行。

签名选择及 Team/公证 profile 不写入源码；系统 Archive/export 日志与输出 ExportOptions 可能含本机身份资料，保存在仓库外，只分享去标识后的检查摘要。

## 嵌套代码和资源

当前所有本地 Swift packages 静态链接，只有 `Contents/MacOS/AgentHub` 是 Mach-O；`AgentHubMac_AgentHubAppUI.bundle` 是普通资源 bundle，不给资源 bundle 凭空加签名。Xcode 完成资源复制、最终 executable link 后签主 app，封印 Info 与所有资源。`--deep` 仅用于**验证**，没有手动 `codesign --deep` 签名或 `--force` 覆盖现有发行 app。

若以后添加 framework、XPC、Helper 或 Sparkle，当前检查会因新增 Mach-O 而拒绝发行，必须先更新审核后的代码清单及 Xcode Embed/Code Sign On Copy phases。顺序是最内层 framework/dylib → 各嵌套可执行 bundle（其内依赖先签）→ 主 app 最后签，分别严格验证，再验证最外层资源封印；签完后不能改嵌套内容。RR-16 / RR-17 不因当前工程完成而满足条件，也不在此添加占位组件。

## 公证、staple 和最终验证（本轮未执行上传）

下面是**未来取得独立上传授权后**才能执行的显式子命令。调用者需自行准备 Apple Developer Program 对应账户/公证资格，并在自己的钥匙串中预先配置 notarytool profile，把 profile 名称放进 `AGENT_HUB_NOTARY_PROFILE`；脚本不保存密码、创建 profile 或改钥匙串。build/preflight/archive/export/verify 从不隐式调用 `notarytool submit`。

```sh
# 需要上传授权；会把指定 app 的 ZIP 发到 Apple，并等待 Accepted。
tools/macos-release/release.py notary-submit --allow-apple-upload \
  --app /tmp/agenthub-export-002/Export/AgentHub.app \
  --team-env AGENT_HUB_RELEASE_TEAM --profile-env AGENT_HUB_NOTARY_PROFILE \
  --output /tmp/agenthub-notary-002
# Accepted 后显式将 ticket 附加到同一份导出 app；这一步会原位添加 ticket。
tools/macos-release/release.py staple \
  --app /tmp/agenthub-export-002/Export/AgentHub.app \
  --team-env AGENT_HUB_RELEASE_TEAM --output /tmp/agenthub-staple-002
tools/macos-release/release.py verify --stage distribution \
  --app /tmp/agenthub-export-002/Export/AgentHub.app \
  --team-env AGENT_HUB_RELEASE_TEAM --output /tmp/agenthub-distribution-check-002
```

只有 Developer ID 验签、对应 Team、`stapler validate`、`spctl --assess --type execute` 全通过的 `distribution` 阶段才报告 `distributable=true`。这条标志只表示 Gatekeeper 接受。未公证的 `USER_TRUST_READY` 应用仍然可以交付，由用户自己信任后打开。公证 Accepted、Archive 成功、签名验证通过都不能单独把 `distributable` 改成 true。上传失败/拒绝保留 JSON/日志；不自动重传、改签、覆盖旧 app 或发布 appcast。

仍需真实验收：两版 Developer ID Release 同 Team/稳定 designated requirement 与 bundle ID 下升级保身份、RR-13 凭据重启/隔离、Finder/Commands/Settings 交互、macOS 14 原生运行及真实 Intel 运行。交叉编译出 x86_64 切片不等于 Intel 运行通过。锁屏时等待原生验收条件，不尝试解锁。G-09 完整验收还包括 RR-16 更新签名、RR-17 Helper/注册真实状态、并发锁和恢复，这些不由本发行脚本放行。
