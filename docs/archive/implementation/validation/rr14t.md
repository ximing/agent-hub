# RR-14T：TOMLDecoder 0.4.5 隔离验证与受控 preset 编辑

- Run：`run_beaf6b836a2f`；Task：`task_d242d602d458`；Dispatch：`ctx_eeda6cea416c`。
- 实施日期：2026-11-23 至 2026-11-24，Asia/Shanghai。
- 选型结论：**采用固定 0.4.5 作完整语法/目标值验证，已实际接入 Core 的唯一受控 preset 编辑实现**。库不承担定位或写回；合法但超出定位子集的输入明确拒绝。
- 依据：architecture §6、migration plan RR-14T / G-04、research format audit F-04。正式 apply 门禁仍关闭。

## 固定来源、隔离门槛与许可

先调用 Context7 `resolve_library_id(libraryName: "dduan TOMLDecoder", ...)`，结果为 `Error searching libraries: TypeError: fetch failed`，未使用记忆推测 API。随后读取官方固定 tag 的 [README](https://github.com/dduan/TOMLDecoder/blob/0.4.5/README.md)、[manifest](https://github.com/dduan/TOMLDecoder/blob/0.4.5/Package.swift)、[TOMLTable.swift](https://github.com/dduan/TOMLDecoder/blob/0.4.5/Sources/TOMLDecoder/TOMLTable.swift)、[DeserializingTOML.md](https://github.com/dduan/TOMLDecoder/blob/0.4.5/Sources/TOMLDecoder/TOMLDecoder.docc/DeserializingTOML.md) 和 [MIT 许可证](https://github.com/dduan/TOMLDecoder/blob/0.4.5/LICENSE.md)。`git ls-remote` 与真实 SPM 解析均确定：

```text
version: 0.4.5
revision: a2bbd2796fe3064e107de18cb56031052c4fa899
```

上游实现 TOML 1.1.0，基础 manifest 使用 tools 6.0；默认无外部包依赖。当前环境的 `TOMLDECODER_BENCHMARKS / TOMLDECODER_DOCS / TOMLDECODER_FORMATTING / SPI_GENERATE_DOCS` 全部未设置，没有引入其可选开发工具依赖。未升级候选版本，也未试用其他 TOML 库。

关键发现：`TOMLTable(source:)` 只建立结构还不够，叶子值存在延迟校验；隔离用例证明 `unmanaged = 01` 可以先建立 table，但 `Dictionary<String, Any>(root)` 会抛错。生产适配器每次先建立 root，再调用官方递归字典转换强制校验全部叶子，包括未托管的嵌套数组/inline table，最后逐级读取 `tui → presets → slot` 的两键。字典仅用于验证，从不 encode/serialize。

隔离包 [tools/reuse-poc/toml](../../../../tools/reuse-poc/toml) 在接入前真实编译运行通过 3 项 XCTest：14 份合法、26 份非法 JSON 语料，加非法 UTF-8 和延迟校验专用断言。合法语料覆盖 table、根 dotted、父 table 相对 dotted、literal/basic 字符串、CRLF、无末尾换行、Unicode 原始/转义值、多行伪目标、quoted key、inline、嵌套数组与各标量类型；非法语料覆盖重复键/表/混合定义、inline 重定义、未知 escape、Unicode surrogate/越界、控制字符、非法其他区数值/日期和语法缺失。合法而不支持定位的形式仍由库验证合法，然后由 Core 拒绝编辑。

## 文件、接口与 Owner

| 文件 | 本任务改动 |
| --- | --- |
| `tools/reuse-poc/toml/Package.swift`、`Package.resolved`、README、Tests 与 JSON fixtures | 独立 macOS 14 POC，固定依赖、可重复正反语料 |
| `swift/AgentHubCore/Package.swift`、`Package.resolved` | 仅 Core 生产 target 加 TOMLDecoder 0.4.5 |
| `swift/AgentHubCore/Sources/AgentHubCore/PresetEditor.swift` | 保留 snapshot/update/restore/quote 调用形状；委托唯一 planner，完整转义 TOML 禁止的原始控制字符 |
| `swift/AgentHubCore/Sources/AgentHubCore/TomlSyntaxValidating.swift` | 全量语法和目标字符串类型/值检查；无 writer |
| `swift/AgentHubCore/Sources/AgentHubCore/PresetPatchPlanner.swift` | 受限源定位、精确 UTF-8 patch、输出全量验证和字节比较 |
| `swift/AgentHubCore/Tests/AgentHubCoreTests/PresetEditorTests.swift` | 13 项专用测试，含四种 table/dotted 位置、缺键、restore、允许区外独立字节 oracle |
| `swift/AgentHubCore/Tests/AgentHubCoreTests/DeploymentCoreTests.swift` | 经协调者授权修正一处 fixture，新增非法 TOML/UTF-8 update 与 restore 不写盘/恢复材料保留回归 |
| `swift/AgentHubCore/Sources/AgentHubCore/DeploymentCore.swift` | 经协调者追加授权，只改 upsertPreset/restorePreset 两处严格 UTF-8 解码和失败返回 |
| `swift/AgentHubCLI/Package.resolved`、`apps/macos/Package.resolved` | 必要消费锁同步；保留所有既有 pins |

没有新增公共 API 或暴露第三方类型。内部 `PresetSnapshot` 与 `OwnershipBaseline` 字段/存储 schema 不变；tableExisted 按目标 table 的真实语义存在性记录，包括 bare dotted 创建的隐式 table。恢复以 baseline 的两键原 presence/value 为准，可以补回用户随后删除的原键；不恢复整文件。未修改 SkillPackage/YAML、网络、Artifact、Contract、FileBackend、UI/AppUI、CLI 业务、CI 或总台账；保留其他 Owner 的并行修改。DeploymentCore 中 RR08 的 OSLog 等改动完整保留。

四份本次涉及的 lock 均固定上述 TOMLDecoder revision。CLI 原有 `swift-argument-parser` **1.8.2 / `6a52f3251125d74daf04fcbd5e6f08a75d074382`** 未变；macOS/Core/POC 原先没有其他远程 pins，未删减依赖记录。

## 实际支持集与明确拒绝

slot 只允许 `0...9`；路径段支持 ASCII bare key，点号两侧可有空格或 tab，header 后可有 comment。支持以下四种常用位置，已有两键、缺任一键、缺两键均有语料：

```toml
[tui.presets.4]
input = 'old'
label = "old"
```

```toml
tui.presets.4.input = 'old'
tui.presets.4.label = "old"
```

```toml
[tui]
presets.4.input = 'old'
presets.4.label = "old"
```

```toml
[tui.presets]
4.input = 'old'
4.label = "old"
```

已有空目标 table 可插入两键；只有目标 table 的其他 bare dotted 键也可插入两键；目标 table 不存在时新增独立 table。非托管的**单行** array/inline table、其他 table、comment、basic/literal 字符串可保留。

定位器有意在整个文档层拒绝 quoted key、任何多行字符串/跨行 composite 以及 array-of-tables。目标藏在 inline table、目标值不是字符串、namespace 与 table 冲突，或不存在可证明的 header/dotted 插入位置时也拒绝。quoted/dotted key 中的 quoted 段不支持；合法 UTF-8 字符串值不受 bare-key ASCII 限制。只有深层子表而没有可用目标 header/同 context dotted assignment 的隐式目标，不承诺可编辑。它没有实现多行/quoted-key 的第二套 TOML parser。

完整 parser 先决定语法是否有效；定位器只识别已验证单行语句的 key/header 与字面 token 边界。字符串内的 `# / = / [header]` 不参与定位；三引号一出现即拒绝，发生在 comment 中则不误判。测试包含多行字符串中的假 header/key、quoted/dotted/inline 隐藏目标，均拒绝后无旧 parser fallback。

## 允许区证明与恢复

调用顺序是：严格 UTF-8 输入 → 全量 parse/强制叶子校验 → 支持子集定位 → 内存 patch → 输出全量 parse/强制叶子校验 → 两目标值/存在性验证 → 沿用原调用者的 preimage/门禁/FileBackend 流程。

| 动作 | 唯一允许跨度（原文 half-open UTF-8 offset） | 允许区外处理 |
| --- | --- | --- |
| 替换已有值 | 从值的起始引号到结束引号，只有 value token | key、缩进、`=` 两侧空白、行尾空白、comment、换行全部复制原 bytes |
| 新增缺键 | header/同 context dotted 语句之后的空跨度插入；必要 separator 与新键是明确 replacement | 原有任何字节都不删除 |
| 目标不存在 | EOF 空跨度插入 separator、目标 header 和必要键 | 原文完整保留；不额外整理段落 |
| baseline 原键不存在 | 删除该 key 起点至 value token 终点的必要 assignment tokens | 保留行首/行尾空白、inline comment、换行；不删除整行 |
| 删除自建空 table | 仅删除 bracketed header token，且没有其他键/子表 | header comment、区内 comment、空白、换行仍在；其他键/子表出现则保留 table |

应用函数要求跨度有序、无重叠、合法 UTF-8 边界，只从原 bytes 复制非允许区间；测试另用独立双 offset oracle 验证每段不变，并以精确期望原文验证两值跨度和恢复后的 comment。CRLF、末尾无 LF、原始 NFD/NFC/emoji bytes 都有覆盖。目标请求与 parse 后字符串使用 `.utf8.elementsEqual`；专用测试证明 Swift `String ==` 对 NFC/NFD 相等时，该检查仍区分两者。低控制字符、DEL、引号、反斜线、换行等经合法 TOML escape 输出并重新 parse。失败不返回可发布的编辑结果。

## 两项协调者授权修正

1. 既有 `testPresetBaselineSurvivesTransactionReap` 的 initial 没有末尾 LF，后来直接追加 `later = ...` 形成 `enabled = falselater = ...`。旧 writer 自动补 LF 掩盖了 fixture 的非法拼接；新版按要求保留原字节而正确拒绝。协调者核查后授权测试在模拟追加新 key 时显式补 LF，保留初始 no-final-newline，并新增其仍无末尾 LF 的断言；原 baseline/reap/restore 断言全部保留。
2. 在此前 Core 141 项通过后，新增真实 fixture 证明 `String(decoding:as:)` 把未托管 comment 中 `0xFF` 修复为 replacement character，导致 full parse 看不到原始非法 UTF-8、错误 filesApplied、文件/inode 改变并创建 baseline。红测 `/tmp/rr14t-invalid-utf8.log` 是 1 项、5 失败断言。协调者明确追加授权仅两处解码：改为 `String(data:encoding:.utf8)`，nil 即既有 PRECONDITION_FAILED，upsert 不创建 baseline、restore 不消费 baseline，不改变 gate/journal/FileBackend/OSLog。新增回归包含 `0xFF` 和 overlong UTF-8，对 upsert/restore 都核对 config bytes/inode、baseline/preimage/pending bytes 和拒绝前既有 backend 文件；修正 TOML 后同一 baseline 仍可成功恢复。apply 原有 attempt journal 可记录拒绝，与恢复材料不变分开断言。

## 实际命令与结果

主机为 macOS 15.6 (24G84)、Apple Swift **6.2.1**、arm64；所有 Swift 编译命令显式 `-Xswiftc -target -Xswiftc arm64-apple-macosx14.0`，包平台 `.macOS(.v14)`，scratch 相互独立避免并发锁。

```sh
git ls-remote https://github.com/dduan/TOMLDecoder.git refs/tags/0.4.5 'refs/tags/0.4.5^{}'
git clone --depth 1 --branch 0.4.5 https://github.com/dduan/TOMLDecoder.git /tmp/rr14t-tomldecoder-0.4.5
swift test --package-path tools/reuse-poc/toml --scratch-path /tmp/rr14t-poc-build -Xswiftc -target -Xswiftc arm64-apple-macosx14.0
swift test --package-path swift/AgentHubCore --scratch-path /tmp/rr14t-core-build -Xswiftc -target -Xswiftc arm64-apple-macosx14.0
swift test --package-path swift/AgentHubCLI --scratch-path /tmp/rr14t-cli-resolve -Xswiftc -target -Xswiftc arm64-apple-macosx14.0
swift build --package-path apps/macos --scratch-path /tmp/rr14t-app-resolve --target AgentHubUI -Xswiftc -target -Xswiftc arm64-apple-macosx14.0
swift package --package-path swift/AgentHubCLI --scratch-path /tmp/rr14t-cli-resolve resolve
swift package --package-path apps/macos --scratch-path /tmp/rr14t-app-resolve resolve
xcrun vtool -show-build /tmp/rr14t-poc-build/arm64-apple-macosx/debug/TOMLValidationPOCPackageTests.xctest/Contents/MacOS/TOMLValidationPOCPackageTests
```

| 检查 | 最终结果 | 证据 |
| --- | --- | --- |
| 固定 tag 与依赖解析 | 0.4.5 / 精确 revision，所有 resolve exit 0 | 四份 Package.resolved |
| 隔离 POC | 3 tests，0 failures；14 valid + 26 invalid | `/tmp/rr14t-poc-test.log`、保留的 JSON corpus |
| Core 全量（含修复后 UTF-8） | **148 tests，0 failures / skip**；含 13 Preset、21 Deployment、并行新增的 6 Credential | `/tmp/rr14t-core-final.log` |
| CLI 全量消费回归 | 23 tests，0 failures；含既有 ArgumentParser 对照 | `/tmp/rr14t-cli-final.log` |
| AgentHubUI 消费 target | build exit 0 | `/tmp/rr14t-ui-build.log` |
| POC Mach-O deployment | `LC_BUILD_VERSION minos 14.0 / sdk 26.1` | 实际 vtool 输出 |

定向中间运行使用上述 Core 命令分别附加 `--filter DeploymentCoreTests`、`--filter PresetEditorTests`、`--filter DeploymentCoreTests.testInvalidUTF8PresetDoesNotWriteBeforeSyntaxValidation`。最终 `git diff --check` 按本 Owner 的 tracked 文件通过；新文件另行核对无行尾空白，所有锁的版本/revision 断言通过。

中间非零结果均保留原因，不以旧绿替代最终结果：POC 初次 3 项中 1 项因 JSON 引号 fixture 写错失败，修正后两次 3/3；Core 首次 Deployment 19 项中 1 项 5 断言失败是上述无 LF fixture；新 Preset 12 项中 1 项 6 断言失败因测试错误要求新增键插入后 comment 与下行仍相邻，改为独立原 bytes oracle 后 12/12。新增恢复材料用例先遇 Swift 6 async 中不可直接枚举 Foundation enumerator，移到同步 helper；随后 140 项中 1 项 4 断言失败，因为 fixture 在模拟用户原地改写前捕获 staging/publish（与 live 文件 hard link），改为每次用户编辑完成后、拒绝调用前捕获，仍逐文件完整核对。此后 141/141。再新增 UTF-8 红测复现并修生产缺口；最终 Core 一次编译被并行 RR13 `CredentialStoreTests.swift:79` async autoclosure 中间态阻断，已报告协调者、由该唯一 Owner 修复，本任务未越权改其测试，之后重跑最终全量。

## 限制、回退与释放

macOS 14 deployment target 和实际 Mach-O minos 14 不等于 macOS 14 实机验证；所有运行发生在 macOS 15.6。本轮未做性能压测、完整上游 compliance suite 或 fuzz；不承诺上述拒绝形式可编辑。未连接真实服务、未读取/改写真实用户配置；部署回归只操作临时 fixture home/project。正式 apply 仍保持原 closed gate，fixture filesApplied 不代表正式能力开放。

若后续回退，应把 PresetEditor/两个内部适配文件/Core 依赖与相应锁作为一组源码变更审查，保持一个运行时实现；不保留失败后回退旧宽松 parser 的路径。UTF-8 严格输入检查应保留，避免再次修复后写回原始非法字节。

本任务最终全量已通过，无剩余失败检查；所有 Owner（包括 Core Package.swift/Package.resolved 及必要消费锁、追加授权的两处 DeploymentCore 边界）已释放，YAML Owner 可再按协调者决定接管依赖锁。本任务不更新总台账。
