# RR-15B：Xcode 发行工程与本地 Archive

日期：2026-11-24（Asia/Shanghai）。Run：`run_beaf6b836a2f`。Task：`task_d36b5a732e93`。

结论：**CODE_DONE / EXTERNAL_PENDING**。Xcode 发行配置、显式 preflight/Archive/export/验签/未来公证命令已交付，Release unsigned Archive 实际构建并完成产物静态检查。有效 Developer ID Application 身份为 **0**，没有正式签名/导出、公证、Gatekeeper 通过或升级保身份的实证，不能将 RR-15B/G-09 标为全通过。RR-16 Sparkle 与 RR-17 Helper 的准入条件仍未满足；正式 apply 门禁不变。

## 修改边界和工程差距

读取了 `docs/architecture.md` §11/12、迁移计划 RR-15A/B 与 G-09、`validation/rr15a.md`。开始时 `AgentHubMac` 已共享且 ArchiveAction 为 Release，薄入口已消费 AppUI；差距是 Release 仍为 Automatic signing，未显式抑制调试 entitlement 注入，无发行参数/产物门禁和正式导出/验签入口，Release 也尚未实际 Archive。

实际修改/新增：

- `apps/macos/AgentHub.xcodeproj/project.pbxproj`：Release Manual signing，仓库默认 identity 为空，安全时间戳、禁止基础调试 entitlement 注入、显式空 entitlement 文件、`ONLY_ACTIVE_ARCH=NO`、`ARCHS=arm64 x86_64`、`SKIP_INSTALL=NO`。
- `apps/macos/XcodeApp/Release.entitlements`：空字典；不加入 get-task-allow、disable-library-validation、Keychain 共享组、沙盒/全盘访问等业务未要求的权限。
- `tools/macos-release/release.py`：Python 标准库驱动系统 Xcode/codesign/notarytool/stapler/spctl；无新增依赖。
- `tools/macos-release/test_release.py`：8 项轻量命令/路径/签名门禁回归。
- `tools/macos-release/README.md`：可执行流程、显式凭据环境引用、嵌套签名顺序、外部待验项。
- 本验证记录。

共享 scheme 与 Info.plist 已满足要求，保持原样；Debug 身份 `com.ximing.agenthub.dev` / `AgentHubDev.app`、Release `com.ximing.agenthub` / `AgentHub.app`、默认版本 `0.1.0` build `1`、macOS 14.0 下限均保持。没有修改 AppUI/UI/Core/Contract/CLI/FileBackend/生产 Server、CI、依赖 manifest/锁或总台账，没有 commit/reset/revert/全仓 format。项目内已有 `project.xcworkspace/xcshareddata/swiftpm/Package.resolved` 的 mtime 在检查前后均为 `2026-11-24 00:14:40`，早于本任务构建，保留其并行工作区内容。

## 可执行入口和门禁

从仓库根执行：

```sh
tools/macos-release/release.py preflight --output /tmp/agent-hub-rr15b-20261124-preflight-01
tools/macos-release/release.py archive --unsigned --version 0.1.0 --build 1 \
  --architectures universal --output /tmp/agent-hub-rr15b-20261124-archive-02
tools/macos-release/release.py verify --stage local \
  --app /tmp/agent-hub-rr15b-20261124-archive-02/AgentHub.xcarchive/Products/Applications/AgentHub.app \
  --output /tmp/agent-hub-rr15b-20261124-final-inspect-01
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tools/macos-release -p 'test_*.py' -v
plutil -lint apps/macos/AgentHub.xcodeproj/project.pbxproj apps/macos/XcodeApp/Release.entitlements
```

上述输出目录已存在，复跑必须换新目录；脚本拒绝复用已有目录，避免覆盖发行产物。Archive 实际调用形状如下，精确 argv 留在对应 `archive.log` 首行：

```sh
xcodebuild -project /Users/ximing/project/mygithub/agent-hub/apps/macos/AgentHub.xcodeproj \
  -scheme AgentHubMac -disableAutomaticPackageResolution -skipPackageUpdates \
  -clonedSourcePackagesDirPath /tmp/agent-hub-rr15b-20261124-archive-02/SourcePackages \
  -configuration Release -destination generic/platform=macOS \
  -derivedDataPath /tmp/agent-hub-rr15b-20261124-archive-02/DerivedData \
  -archivePath /tmp/agent-hub-rr15b-20261124-archive-02/AgentHub.xcarchive \
  MARKETING_VERSION=0.1.0 CURRENT_PROJECT_VERSION=1 'ARCHS=arm64 x86_64' \
  ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO archive
```

版本限定数字 `major.minor.patch`（上限 `9999.99.99`，无前导零）；build 是最多 9 位正整数。产物目录必须是仓库外的新绝对路径，拒绝 `..`、已有目录/文件/断链 symlink；命令失败保留证据，禁止清理后重用。所有外部命令以 argv 调用，没有 shell eval。

签名参数只通过 `--identity-env` / `--team-env` 引用调用者自己的环境，identity 必须是确切 Developer ID Application certificate fingerprint，拒绝通用选择器和 ad hoc。`export` 对输入 Archive 先做 Developer ID/Team/runtime/时间戳/资源封印/严格验签，再调用 `xcodebuild -exportArchive`，ExportOptions 使用 `developer-id`、`destination=export` 和 manual signing；没有 provisioning 自动更新或上传。缺少身份引用已实际拒绝，未调用真实导出。

上传只存在于单独 `notary-submit --allow-apple-upload` 子命令，需调用者预先配置 notarytool profile 环境引用并另获上传授权；本轮没有执行。`staple` 是显式原位附加 ticket；`verify --stage distribution` 要求 Developer ID、期望 Team、严格资源验签、stapler validate 和 Gatekeeper 全通过，才会报告 `distributable=true`。本轮所有真实产物均为 `false`。

## 实际构建与产物结果

主机：arm64 / macOS 15.6 (`24G84`)；Xcode 26.1.1 (`17B100`)，macOS SDK 26.1。没有 macOS 14 实机或 Intel 原生运行证据。

最终 unsigned Archive 绝对路径：

`/private/tmp/agent-hub-rr15b-20261124-archive-02/AgentHub.xcarchive`

App：

`/private/tmp/agent-hub-rr15b-20261124-archive-02/AgentHub.xcarchive/Products/Applications/AgentHub.app`

| 检查 | 实际结果 / 证据 |
|---|---|
| Debug/Release configuration | 两配置 `-showBuildSettings -json` 均退出 0；Debug 为 dev 身份，Release 为正式身份，版本 0.1.0 (1)，最低 14.0；`/private/tmp/agent-hub-rr15b-20261124-preflight-01/{Debug,Release}-settings.log` 与 `configuration.json` |
| 共享 scheme / Commands 入口 | ArchiveAction=Release；薄入口 `import AgentHubAppUI` 并调用 `AgentHubApplication.main()`；共享 App 中仍有 `HubCommands` 注册、`Commands` 实现及 `Settings`；只是源码静态检查，不代表菜单点击验收 |
| Release Archive | 最终脚本退出 0，`UNSIGNED_LOCAL_VALIDATION_ONLY`；Xcode `ARCHIVE SUCCEEDED`；`/private/tmp/agent-hub-rr15b-20261124-archive-02/archive.log` |
| Archive 类型 | ArchiveVersion=2，ApplicationPath=`Applications/AgentHub.app`；不是仅装入任意 products 的通用 Archive |
| 真实 Info | `com.ximing.agenthub` / `AgentHub` executable，0.1.0 (1)，`APPL`，`LSMinimumSystemVersion=14.0` |
| 真实架构切片 | `lipo -archs`=`x86_64 arm64`；本轮确实构建 universal executable，不根据设置推断 |
| 每切片最低系统 | `otool -l` 两份 LC_BUILD_VERSION 均为 `minos 14.0`；`macho-load-commands.log` |
| 资源 | `Contents/Resources/AgentHubMac_AgentHubAppUI.bundle/Contents/Resources/{en,zh-Hans}.lproj/AgentHubAppUI.strings` 均存在，plutil 读取 `appTitle=Agent Hub` |
| 嵌套可执行代码 | 扫描实际 Mach-O magic，仅 `Contents/MacOS/AgentHub`；本地 packages 静态链接，没有 Helper/Sparkle/额外 dylib/framework |
| 有效签名身份（聚合） | 有效 codesigning identities=**2**，其中 Developer ID Application=**0**；不输出身份姓名、fingerprint、序列号或私钥 |
| codesign 类型 | 主 executable 为 `adhoc,linker-signed`，app 的 Info 未绑定、Sealed Resources=none、Team 未设置；不是 Developer ID |
| 严格验签 | `codesign --verify --strict --deep --all-architectures --verbose=2` 退出 **1**：`code object is not signed at all`（bundle 无有效签名/资源封印）；`/private/tmp/agent-hub-rr15b-20261124-final-inspect-01/codesign-verify.log` |
| Gatekeeper | `spctl --assess --type execute --verbose=4` 退出 **3**，`rejected`、`source=no usable signature`；`gatekeeper-assess.log` |
| Release runtime/entitlements | settings 中 hardened runtime=YES、不注入基础 entitlement、Release entitlement 字典为空；unsigned executable 自身 runtime/time stamp/seal 均为 false，不能把工程配置当作已签名实证 |
| 发行门禁负验 | `verify --stage signed` 对真实 ad hoc app 退出 **1**，`Developer ID required; found adhoc`；`/private/tmp/agent-hub-rr15b-20261124-signed-rejection-01/failure.json`；仅使用临时假 Team 环境值抵达签名分类门禁，未配置真实身份 |
| 不自动选身份 | 对真实 Archive 执行不含 identity 引用的 `export` 退出 **1**：`explicit --identity-env is required`；`/private/tmp/agent-hub-rr15b-20261124-export-rejection-01/failure.json` |
| 不覆盖 | 对已存在的 `archive-01` 输出目录重跑命令立即退出 **1**：`output already exists; choose a new directory`，旧产物保留 |
| 专用轻量验证 | 8 tests 通过：已有路径/断链/仓库内与相对路径、非法版本、上传显式门禁、禁止自动 identity、unsigned/adhoc/Developer ID 分类及封印/runtime/时间戳/Team/权限门禁；合成签名输出测试不代替真实 Developer ID 验收 |
| plist 语法 | project.pbxproj 和 Release.entitlements 均 `plutil -lint` OK |

完整机器可读产物检查在 `/private/tmp/agent-hub-rr15b-20261124-archive-02/result.json`；最终脚本版本另对同一产物复核，结果在 `/private/tmp/agent-hub-rr15b-20261124-final-inspect-01/result.json`。

本轮真实 Archive 构建共 **2 次**，均 Xcode 成功。首轮输出 `/private/tmp/agent-hub-rr15b-20261124-archive-01/` 后检查脚本退出 1：Xcode 的 `.strings` 实际是 OpenStep 文本，Python plistlib 不能直接读取，错误 `Invalid file`；已改用系统 `plutil -convert xml1 -o -`（只读转换），在新独立目录完整重跑成功。两次构建均只有 AppIntents 提示 `Metadata extraction skipped. No AppIntents.framework dependency found.`，没有将它当作构建失败或跳过其他检查。

## 嵌套代码顺序与外部待验

当前资源 bundle 无可执行代码，不为其添加无意义的签名；Xcode 在复制资源/完成 executable link 后最终签主 app，并封印 Info/资源。`--deep` 只用于验证，没有用 `codesign --deep` 或 `--force` 手工重签发行 app。将来嵌套代码的顺序必须是最内层 framework/dylib → 各嵌套 executable bundle（其依赖先签）→ 主 app 最后签，再逐层严格验签及最外资源封印；现脚本发现新增 Mach-O 会拒绝发行，待 RR-16/RR-17 更新工程嵌入签名清单后才能放行。

未完成、不得记通过的条件：

1. 有效 Developer ID Application 证书及对应私钥在调用者本机可用、显式 identity/Team；本机 Developer ID 数量为 0，不能用其他两个开发签名身份替代。真实 signed Archive、developer-id export、严格资源验签/runtime/时间戳与稳定 Team 待验。
2. 调用者对应的 Apple 公证资格、预先配置的 notarytool profile 和**单独上传授权**；未读取任何秘密/私钥或检查 profile 内凭据。未 submit，未获 Accepted，未 staple，Gatekeeper 仍实际拒绝。
3. 同 Team/稳定 bundle ID/designated requirement 下两版真实 Release 的升级保身份，及 RR-13 Keychain 重启/隔离原生验收。
4. macOS 14 原生运行、Finder/Commands/Settings 交互、Intel 运行。RR-15A 的锁屏未验项仍无新增原生证据；本轮未启动 GUI、解锁、登录或写真实配置。
5. RR-16 Sparkle 更新签名/升级场景及 RR-17 Helper/注册真实状态、并发锁/journal 恢复仍有独立前置与业务门禁，当前工程不满足它们的完成条件。

发行 owner 释放以上文件；后续按外部条件补验。未改总台账，由主 Agent 记录 **CODE_DONE / EXTERNAL_PENDING**，不可将本轮工程交付写成 G-09 全通过。
