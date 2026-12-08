# Agent Hub 持久代码签名

App 和 CLI 的 GitHub 发行配置已接入（使用固定自签身份发行），共用仓库中 `certificate.cer` 对应的固定自签身份，分别使用 `com.ximing.agenthub` 与 `com.ximing.agenthub.cli` 标识。签名规则同时约束身份标识和证书指纹，不绑定某一次构建的 cdhash。钥匙串 service/account 名称和 App/CLI 凭据隔离逻辑保持原样。

签名没有 Apple Developer ID 或公证，也不授予新的系统权限。它可以让 macOS 识别跨版本代码身份，但本机真实登录钥匙串的严格测试发现：自签证书仍受按构建 cdhash 记录的 partition 检查影响，不能保证免除每次升级后的授权。要实现这一目标应使用 Apple 颁发的 Developer ID Application 身份；首次打开的 Gatekeeper 检查仍可能要求「仍要打开」。从旧未签名版本迁移时，已有条目可能需要重新授权一次。钥匙串锁定或用户撤销授权仍会影响访问。

## 私钥与 CI

- GitHub repository Secrets：`AGENT_HUB_SIGNING_P12_BASE64`、`AGENT_HUB_SIGNING_P12_PASSWORD`。前者是带口令加密的 PKCS#12 的 Base64；后者是该口令。不要将它们、私钥或含私钥的钥匙串提交到 Git。
- `signing.py setup` 将身份导入 `$RUNNER_TEMP/agenthub-signing/signing.keychain-db`，限制私钥调用者为 codesign，保留原钥匙串搜索列表，不设为默认钥匙串，不添加系统或用户信任根。导入后删除暂存 P12。
- `signing.py cleanup` 在 `always()` 步骤恢复原搜索列表并删除临时钥匙串。缺少 Secret 或证书不匹配时构建失败，不回退到 unsigned。
- App 先由原 Archive 脚本构建，再签完整 App bundle；CLI 在打包前签名。签后验证所有架构、资源封印、证书 pin 与稳定的签名规则；DMG 生成前再次检查 App。签名后不得修改 bundle 内容。
- 公共证书 SHA-256：`579f2d33ee8012a6ce7f3aa01f3fd14a8ceebc2fe15d5513141b438e4a1d3e91`。重新创建同名证书不等于保留身份；轮换证书必须设计迁移，不能只替换 Secrets。

## 自动验收

```sh
python3 -m unittest discover -s tools/code-signing -p 'test_*.py' -v
python3 tools/code-signing/upgrade_test.py --directory "$RUNNER_TEMP/agenthub-signing" \
  --output "$RUNNER_TEMP/agenthub-keychain-upgrade.json"
```

集成验证为 App 与 CLI 各生成两个内容不同的真实 Mach-O 版本，在同一路径替换并用固定身份签名。默认模式向真实登录钥匙串中新建唯一的非秘密测试条目，新版在禁止认证 UI 的条件下读取；同时检查二进制哈希变化、签名规则稳定，并验证同名但签名身份不同的应用无法读取。测试只删除自身创建的唯一条目，不读取任何真实账户内容。`--isolated` 可切换独立临时钥匙串用于诊断，但该测试不等同登录钥匙串验收，不能据此放行发行。它不读取真实账户凭据，也不访问 Hub 服务。两个架构的发行 job 都执行严格的 `--isolated` 正反向验证，并另行记录不阻断发行的真实登录钥匙串测试结果；两类报告分别上传，不能混为免授权通过。

## 2026-12-08 验收边界

- 同一自签证书的两版程序：独立临时钥匙串通过；真实 `login.keychain-db` 在 `SecKeychainSetUserInteractionAllowed(false)` 下新版读取返回 `errSecAuthFailed`（-25293）。
- 仅有稳定 DR 不足以绕过 login keychain 的 partition 检查。不能把普通 SecItem 的 UI 参数当成文件钥匙串已禁止交互的证据。
- 真实登录钥匙串测试会写入 JSON 证据。用户于 2026-12-08 明确接受升级后仍可能授权，已授权按固定自签方式发行；该检查作为非阻断诊断。签名、公开证书 pin、架构、包完整性与独立钥匙串正反向检查仍必须通过。自签 App build45 / CLI 0.3.1 的初次发行已取消，旧 Release 保留。
- 签名备份、导入清理和证书 pin 已具备；后续若有 Developer ID 证书，可更换公开证书 pin 与两个 GitHub Secrets，再验证真实登录钥匙串的升级行为。当前发行不能宣称已解决反复授权。

2026-12-08：按用户接受该限制后的授权，已正式发布 [App 0.2.0 build46](https://github.com/ximing/agent-hub/releases/tag/app-v0.2.0-build46) 与 [CLI 0.3.2](https://github.com/ximing/agent-hub/releases/tag/cli-v0.3.2)。两个架构的强制检查通过；真实登录钥匙串报告作为诊断证据保留。
