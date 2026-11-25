# RR-14Y Yams 6.2.2 受限 Skill frontmatter 验证

结论：**拒绝生产采用**。选型 POC 已完成；未替换生产 parser、未新增生产 `SkillHeadDecoding.swift`、未添加生产 Yams 依赖。Core `SkillPackage.swift` 保持唯一 parser，UI 继续直接委托 Core，未恢复 UI fallback，也没有失败后换 parser 取较宽松成功的路径。RR-14Y 的隔离包/语料/报告 Owner 在本报告完成后释放，无后续写入计划；Core manifest/lock 与生产消费锁始终属于 RR-14T，本任务没有修改或申请其所有权。

## 依据、固定版本与环境

先读取架构 §6、迁移计划 RR-14Y/G-04、格式盘点 F-05 和 RR-02 验证报告。仓库根未发现 `.codegraph/`，因此按项目规则跳过 CodeGraph。Context7 `resolve_library_id(libraryName: Yams, query: public Parser/Node/events/limits)` 实际返回 `Error searching libraries: TypeError: fetch failed`，没有取得 library ID，不伪造文档查询成功。

随后只查官方固定标签 [README](https://github.com/jpsim/Yams/blob/6.2.2/README.md)、[Package.swift](https://github.com/jpsim/Yams/blob/6.2.2/Package.swift) 及源码，并克隆 `--depth 1 --branch 6.2.2`。实际 revision 为 `a27b21e0c81c5bf42049b897a62aaf387e80f279`，与 [POC lock](../../../../tools/reuse-poc/yaml/Package.resolved) 一致。没有改用其他 Yams 版本；README 安装例子仍写 `from: 6.2.1`，本 POC 明确使用 `exact: 6.2.2`。

- 本机：macOS 15.6 (24G84), arm64；Apple Swift 6.2.1 (`swiftlang-6.2.1.4.8`)。
- 独立包声明 macOS 14；`xcrun vtool -show-build .../yaml-shadow` 实测 `minos 14.0`, SDK 26.1。**目标 14 不等于 macOS 14 实机验证**；没有 macOS 14 实机结果。
- SwiftPM manifest tools 5.7，唯一公开 library product 为 Yams，内部 target 依赖 CYaml，无远程依赖。Yams 与 libYAML 均 MIT，依据固定 [README License](https://github.com/jpsim/Yams/blob/6.2.2/README.md#license) 和 [MIT 许可文本](https://github.com/jpsim/Yams/blob/6.2.2/LICENSE)。没有复制第三方源码进仓库或生产二进制新增许可交付。
- POC 为读取真实 Core parser 而依赖本地 Core，因此自己的 lock 还包含 Core 已采用的 TOMLDecoder 0.4.5；这不是本任务增加生产 TOML/Yams 依赖。所有 scratch 在 `/tmp/rr14y/`，只使用本地 fixtures、临时目录、URLProtocol fake 与 FakeHub，不访问真实服务、用户 Agent 目录或凭据。

## 当前唯一 parser 的方言与保留边界

后续修复（2026-11-25）：Core 与 TypeScript compiler 的 plain 字符串现已支持以 Unicode 字母或数字开头，后续包含字母、组合标记、数字、标点、符号和 ASCII 空格；仍拒绝原有 YAML 结构符号、控制字符和行分隔符。回归语料位于 `tests/fixtures/skill-frontmatter/plain-scalars.json`。下表及 POC 证据保留选型时的 ASCII 限制记录，不代表修复后的字符集；Yams 拒绝采用的结论不变。

外层按原字符串寻找开头 `---\n` 及第一个 `\n---\n`，也支持末尾 `\n---`；返回未经重编码的 body。对**整份 markdown** 检查 CR/NUL，失败仍按原 split 返回 body。文件 UTF-8、路径、1 MiB/8 MiB/200 文件、name/slug、description 非空及 disable-model-invocation 的业务检查仍留原调用层；本 POC 没有把 head parser 变成这些限额/业务检查的替代品。

| 项目 | 现有行为 / 本次明确保留的方言策略 |
|---|---|
| 根与键 | 逐行顶层 mapping；键为 ASCII 字母开头、后续 ASCII 字母/数字/`_`/`-`，只接受未引号键；冒号后有值时必须空格。大小写不同是不同键 |
| duplicate | 所有键（含未知键）重复拒绝。引号/转义拼写和非 ASCII/Unicode 规范等价键先因键方言非法拒绝，不会变成可接受的两个键；未来适配若放宽键，必须先按解码后的字符串定义重复/Unicode碰撞，不得靠字典覆盖 |
| 标量 | 仅精确小写 `true/false` 是 bool；`null/~ /yes/no/on/off` 的对应六种精确文本拒绝；大写 `TRUE`、数字、日期目前是字符串，不能用默认 YAML resolver 改类型 |
| 字符串 | 双引号支持 `\\`, `\"`, `\n`, `\t`, `\r`，单引号支持 doubled quote；plain 限定原有 ASCII 字符集。字符串内容中的 `#`, `&`, `*` 等允许出现在引号内，不能用全局符号扫描判禁用语法 |
| block | 仅 `>`, `>-`, `|`, `|-`；既有折叠、缩进与 chomp 语义保持；不能用通用 YAML 的另一种合法语义悄然重解释旧有效输入 |
| 未知字段 | 允许受限标量、无值键和两空格 `- ` 字符串列表，忽略其业务值；嵌套 mapping/任意 sequence/复杂 key 不放开 |
| 业务字段 | name/description 必须字符串，description 空白报错；disable-model-invocation 必须 bool。parser 可输出缺失字段，缺少 name/slug 对照等仍由现有业务/UI 决定 |
| 其他语法 | 注释、空行、flow 容器、显式 tag（包括标准 tag）、anchor、alias、merge、多文档均不新增接受；候选需可靠识别后拒绝，不能依赖扫描几个字符 |
| 深度与字节 | 旧受限结构不开放递归容器。新候选必须在可控构造阶段限制深度/节点/alias，不能只在整树生成后检查；现有文件/包限额不放宽 |

本次**没有推出新的生产接受方言**。上表把旧规则与候选准入要求显式化；POC 中 Yams 接受的新增通用语法全部只是观察记录，不是产品支持声明。

## 实测公共 API 与不可满足点

读取及调用了固定版本的 `Yams.compose(yaml:_::_::_:)`、`Parser(yaml:resolver:constructor:encoding:)` / `singleRoot()`、`Node.mapping/scalar/sequence/alias/anchor/mark`、`Node.Scalar.style/tag/string`、`Tag.rawValue`。明确传 `.utf8`，避免默认编码被环境变量影响。

1. **alias 在公开检查前已经解引用。** [Parser.swift:301–345](https://github.com/jpsim/Yams/blob/6.2.2/Sources/Yams/Parser.swift#L301-L345) 的私有 `loadNode/loadAlias` 在 `singleRoot()` 返回之前将 alias 替换成 anchor 引用的 Node。实测 `name: &a inwit; description: *a` 的第二个值是 scalar，`.alias == nil`，mark 与原 anchor 值相同，alias 使用位置已经丢失。保留 Parser 可看到 anchor，却仍然只能在解引用后拒绝，达不到本任务要求；没有使用 `YAMLDecoder` 的 dealias strategy 假装解析期预算。
2. **compose 返回后连未使用 anchor 都可能消失。** [Node.Scalar](https://github.com/jpsim/Yams/blob/6.2.2/Sources/Yams/Node.Scalar.swift#L29-L32) 及 mapping/sequence 的 anchor 是 weak；Parser 私有 anchor 表持有强引用。实测保留 Parser 生命周期时 `.anchor.rawValue == a`，释放后是 nil；直接 compose 的未使用 anchor 同样 nil。不是声称 6.2.2 没有 anchor 属性，而是其生命周期和检查阶段不满足本任务。
3. **mapping key 的显式 tag 来源丢失。** [重复检查](https://github.com/jpsim/Yams/blob/6.2.2/Sources/Yams/Parser.swift#L375-L407) 哈希 key，触发 [Scalar.hash / resolvedTag](https://github.com/jpsim/Yams/blob/6.2.2/Sources/Yams/Node.Scalar.swift#L103-L111)，进而 [Tag.resolved](https://github.com/jpsim/Yams/blob/6.2.2/Sources/Yams/Tag.swift#L60-L67) 将 implicit tag 改为已解析 tag。实测 `name: one` 与 `!!str name: one` 的 key string/style/tag/mark 均相同，无法再可靠拒绝显式 tag；value 的显式 tag 仍能观察到，因此没有泛称所有 tag 信息都消失。
4. **递归资源预算缺少公开解析期接缝。** Swift 公共 Parser 只有整树 `nextRoot/singleRoot`，Event/parse/load* 是 private，[源码](https://github.com/jpsim/Yams/blob/6.2.2/Sources/Yams/Parser.swift#L259-L418) 未提供每实例 depth/node/alias 预算。CYaml 源码确有全局 `MAX_NESTING_LEVEL = 1000` / `yaml_set_max_nest_level`，受控 1100 层实际抛 nesting error，所以不能说库“完全无限深”；但它不是可配置的 Yams Swift 每次解析策略，也不能阻止先解引用 alias。没有直接依赖未公开为 product 的内部 CYaml target、改私有源码或修改全局 C 变量来绕过选型门槛。
5. **compatibility 本身也未通过。** 旧有效 `description: Hello  ` 尾随两空格被 Yams 去掉；`>\n  alpha\n    code\n  beta` 旧值是 `alpha   code beta\n`，Yams 为 `alpha\n  code\nbeta\n`。为保留这些语义继续复制旧 lexer/block parser，无法实现本次“交出通用语法”的目的。

`singleRoot()` 可以可靠拒绝多文档；Node 可以区分根 scalar/sequence/mapping 和复杂 key；字节 admission 可以在调用前做；这几项是通过能力。默认 resolver 的数字/日期/YAML1.1 bool 可改策略，但这些可解决点不能抵消上述 alias/tag 检查阶段缺口。不继续编写 YAML lexer、不试验失败 fallback，直接得出拒绝结论。

## 语料与比较结果

[固定语料](../../../../tools/reuse-poc/yaml/Tests/SkillYAMLPOCTests/fixtures.json)、[逐项矩阵](../../../../tools/reuse-poc/yaml/evidence/comparison.json)、[原始观察](../../../../tools/reuse-poc/yaml/evidence/observations.json) 共有 **77** 项：24 旧有效、48 旧无效 head、5 外层 delimiter/control。所有现有 Core 接受/拒绝预期和 77 项 body UTF-8 字节预期通过；包括中文、emoji、NFC/NFD 同时出现、末尾无 LF、多空行、正文中的 delimiter、CR/NUL 失败后的原 body。

| 组别 | 数量 | 实际结果 |
|---|---:|---|
| 旧有效字段一致 | 22 | plain/两类引号/有限转义/布尔/四种 block chomp/段落/未知列表/数字日期及 Unicode 正文等一致 |
| 旧有效字段变化 | 2 | plain trailing space、folded more-indented，见上文反例；未满足旧有效全量一致门槛 |
| 旧无效，Yams 语法接受 | 37 | 包括 anchor/alias/merge/tag、quoted key、flow/container、类型不符、comments/blank lines、Unicode escape/keys、禁用标量等；这是裸语法接受，不等于实现过合格受限 adapter |
| 两者拒绝 | 11 | 5 种 duplicate（原样/引号/转义/Unicode规范等价/重复 Name）、多文档、undefined alias、冒号空格错误、两类引号未闭合、坏缩进 |
| 外层 | 5 | 缺 opening/未 closed、head CR/body CR/body NUL；不向 Yams 传整份文件，也不对控制字符继续解析 |

multi-document head 直接作为 API probe 验证；放入 SKILL markdown 后原外层 split 在第一个 `\n---\n` 就关闭，body 因而从第二文档内容开始。语料显式记录这份 body，未为了测试改变外层 delimiter 语义。候选 head 观察会补上被 split 移除的 delimiter 前 LF，以便 block scalar 获得正确行末；即使这样仍有上述 2 处字段差异。不存在候选完整生产 adapter，因此没有将 22 个字段投影一致宣称成迁移成功。

### 受控资源用例

六项分别在独立子进程运行；有 10 秒 watchdog、256 MiB 采样 RSS stop condition，输入最大约 1 MiB，未触发 watchdog/进程 OOM，六项进程均 exit 0。RSS 采样会漏掉峰值，不能称为硬内存配额或完整性能证明；不以这些 modest 用例证明任意 hostile 输入安全。

| 用例 | 输入 head 字节 | 实际结果 |
|---|---:|---|
| 128 层 flow sequence | 267 | 整树 compose 成功；说明语法深度已超过 Skill 受限结构后才可供调用方检查 |
| 1100 层 flow sequence | 2211 | CYaml nesting error，可控失败；不是声称任意深度都成功 |
| 512 个 scalar alias | 2069 | compose 成功，已解引用；没有逐 alias 拒绝回调 |
| 8 层四分支 alias DAG | 240 | compose 成功；只观察根，未递归展开输出/构造 Any 或做无界遍历 |
| head 1 MiB | 1048576 | byte admission 后 compose 成功；只输出字段字节数，避免输出 1 MiB 字符串 |
| head 1 MiB + 1 | 1048577 | 调 Yams 前拒绝 |

该 head byte gate 只是可行性上界，生产仍必须计算**完整文件**字节，含 delimiter/body；本 POC 没有把“1 MiB head”定义成新生产额度。现有 Core 回归实际覆盖完整文件 1 MiB、包 8 MiB、200 文件及 UTF-8 多字节边界。

## 实际执行、失败与最终回归

[POC 7 项日志](../../../../tools/reuse-poc/yaml/evidence/poc-test.txt)、[Core 专项日志](../../../../tools/reuse-poc/yaml/evidence/core-skill-test.txt)、[UI 专项日志](../../../../tools/reuse-poc/yaml/evidence/ui-skill-test.txt) 保留最终结果，[先前失败摘录](../../../../tools/reuse-poc/yaml/evidence/failure-excerpts.txt) 保留构建/fixture/网络失败。独立 scratch、命令如下（从仓库根）：

```sh
swift test --package-path tools/reuse-poc/yaml --scratch-path /tmp/rr14y/poc-build --disable-automatic-resolution
python3 tools/reuse-poc/yaml/compare.py --binary /tmp/rr14y/poc-build/arm64-apple-macosx/debug/yaml-shadow --output /tmp/rr14y/comparison-final
env AGENT_HUB_LIVE=0 swift test --package-path swift/AgentHubCore --scratch-path /tmp/rr14y/core-build --disable-automatic-resolution --filter 'SkillPackageTests|BoundedHTTPTransportTests'
env AGENT_HUB_LIVE=0 swift test --package-path apps/macos --scratch-path /tmp/rr14y/ui-build --disable-automatic-resolution --filter 'SkillPackageEditingTests|SkillPackageEditorDraftTests|TypedAssetCreationTests|AssetEditorModelTests'
```

| 验证命令族 | 实际次数 | 失败与最终结果 |
|---|---:|---|
| POC `swift test` | 6 | 首次 Mark 不 conform Equatable，编译失败；改比较 line/column。第2次 12 assertions：11 个预期抛错被嵌套 XCTUnwrap 误记录，另 1 个 multi-document body 期望错误；第3次仅 body 期望 1 失败。纠正 harness 后第4–6次均 7/7、0失败；没有把这些 harness 错误作为拒绝库的证据 |
| compare.py | 3 | 每次 1 次77语料观察进程 + 6次资源子进程，共21子进程；全部 exit0、legacy/body mismatch0。首轮资源输出过长，改为只输出字段长度，最终版本与证据已保留 |
| 原 Core 专项 | 3 | 首次整个 test target 被并行 RR14T 的 DeploymentCoreTests:399 异步 DirectoryEnumerator 编译错误阻塞（初始 filter 中 GitHubSourceBoundedTests 名称也不匹配实际类）；Owner 修复后用真实 `BoundedHTTPTransportTests` filter，两次均 34/34（SkillPackage16 + BoundedHTTP18）、0失败 |
| 原 UI 专项 | 3 | 首次 Models:1489 在 stored properties 初始化完前读取 observable editor，编译失败；报协调者后 RR13 Owner 修复。两次重跑均19/19、0失败，含中文错误顺序、失败草稿/选择/正文保留和无保存副作用 |
| 额外原样复制测试 harness | 2 | 首轮远端 TOML 缓存更新 HTTP2 失败且原包已恢复，主动停止该冗余尝试；加 SwiftPM 官方 `--skip-update` 后重跑34/34、0失败，源码 [SHA-256](../../../../tools/reuse-poc/yaml/evidence/existing-core-source-hashes.json) 与 [日志](../../../../tools/reuse-poc/yaml/evidence/existing-core-test.txt) 保留。不用此结果掩盖原包曾构建失败 |

首次 POC 命令未带 `--disable-automatic-resolution`，只写自己的 root lock；后续使用已固定 lock。Core/UI 命令均禁自动解析，没有替 RR14T 更新生产锁。没有执行全五包完整套件、真实服务器或 macOS14实机验收；本任务无生产修改，完成的是专项拒绝选型，而非整轮集成验收。原回归阻塞均由对应 Owner 修复后重跑，没有越权编辑这些文件，也没有遗留的本任务测试失败。

## 文件与交接

本任务仅新增 `tools/reuse-poc/yaml/` 下独立 manifest/lock、77项 fixture、公共 API probes、比较/受控子进程脚本、可选原样复制回归脚本、证据及说明，以及本报告。没有修改 Core SkillPackage（含 RR03 网络 source）、生产 manifest/lock、网络/Artifact/Deployment/Contract/FileBackend/UI/AppUI/CLI/CI 或总台账；用户和并行修改均保留，未 reset/revert/commit/全仓 format。

RR-14Y 结论与证据已就绪，Owner 释放。若以后重评，需库提供在解引用及 key tag resolution 前的可靠公开事件/预算接缝，或单独审议其他候选；本次不留下待启用的生产 adapter、双解析择优或生产依赖协调请求。
