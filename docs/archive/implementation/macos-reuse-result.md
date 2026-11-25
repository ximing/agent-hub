> **历史文档，归档于 2026-11-25。** 这不是当前产品要求，也不是续作入口。当前边界见 [产品主线](../../product-core-workflow.md)、[技术方案](../../architecture.md) 和 [开发指南](../../development.md)。正文里的「不落盘」「目录尚未创建」「现在开始实现」「正式部署门禁保持关闭」是编写当时的记录，不要照做。

# macOS 组件复用实施交付

日期：2026-11-24。主Agent负责拆解、Orca Worker调度、接口与文件Owner协调、源码复核和汇总。

本轮工程交付和本机自动集成检查已完成。20个工作包中，18个已有代码或选型结论，其中部分原生及发行验收仍待补；RR-16与RR-17因方案前置条件未满足，保持未实施。不能把本轮结果理解为正式发行或部署能力已开放。

完整状态见[实施台账](macos-reuse-status.md)，检查命令、计数、失败修复链与环境隔离见[最终集成验证](validation/final-integration.md)及[机器可读记录](validation/final-integration.json)。方案与全部64项盘点处置见[实施计划](../plans/macos-reuse-migration-plan.md)。

## 已实现的主要变化

| 领域 | 实际交付 |
|---|---|
| Core与协议复用 | Contract统一canonical与artifact tree V1算法，TS/Swift共享语料；Skill编辑与结构校验以Core为唯一实现；旧本地manifest摘要未静默迁移 |
| 网络 | 保留URLSession和可注入transport；按用途隔离会话，delegate实际接收限额、期限、重定向和取消单终态；模型读取同时使用任务取消和身份检查 |
| 产物 | 新增按精确artifactId与属主查询的下载票据；冻结revision集合、layout与内容摘要校验；同一typed payload验证后消费，不接正式apply |
| 文件 | fd按64KiB增量摘要；只读取消与Backend事务保全语义分开 |
| CLI | 固定ArgumentParser 1.8.2；保留旧机器信封与退出码，899组语法兼容对照通过；修复typed网络错误的CLI映射 |
| 日志 | 系统OSLog与封闭白名单事件；接网络、部署/恢复、CLI技术诊断，独立于Activity、journal和用户诊断导出 |
| diff | 标准库差异计算、后台执行、规模降级、单运行/可替换pending槽、限额LRU；会话变更清理旧结果 |
| 原生交互 | Hub内部使用系统radio/menu/segmented Picker、checkbox Toggle及资产List；保持四栏与业务入口 |
| 公共交互 | 三用途NSOpenPanel服务，实际读取期间访问scope成对释放，共享UI时间入口；搜索和空态经评估保留现封装 |
| 草稿 | 精确UTF8快照、完整保存证明与保存/放弃/取消仲裁；切换资产、新草稿、真实编辑sheet、窗口关闭和Cmd-Q协调；单主Window |
| 凭据 | GUI专属Keychain适配、单GUI写入者epoch/版本条件修改；恢复、登录、退出清理意图与账户模型失效；复制Prompt使用独立reader |
| App与发行工程 | 可导入AppUI、SwiftPM/Xcode薄入口、稳定Debug/Release身份；Xcode Archive/export/验签与显式公证命令，输出不覆盖 |

## 成熟库采用与保留决策

- 采用ArgumentParser **1.8.2**与TOMLDecoder **0.4.5**，均精确锁定。TOML库只负责完整语法/目标值验证；写回使用受控UTF8跨度，不整文件重编码。合法但无法安全定位的形式明确拒绝。
- Yams **6.2.2**完成77份语料与公共API验证后**拒绝生产采用**：alias/tag检查阶段和两份旧有效语料不满足门槛。生产保持唯一Core parser，没有双parser择优回退。证据见[RR-14Y](validation/rr14y.md)。
- 网络、状态、日志和持久化继续复用URLSession、Observation、OSLog、Security及现有FileBackend；没有为凑依赖引入另一套通用框架。

## 最终自动检查

实际环境：macOS15.6、Swift6.2.1、Xcode26.1.1、Node22.22.1、pnpm10.30.3。运行结果如下，不将重复执行的专项累计为额外覆盖。

| 检查 | 最终结果 |
|---|---|
| 五Swift包 | Contract19、FileBackend25、Core148、CLI23、Mac190；共405项，404通过、1项live跳过、0失败 |
| DTO | typecheck/build通过，140项测试通过 |
| Compiler | typecheck/build通过，20项测试通过 |
| Server | typecheck通过；独立临时PostgreSQL16下14个文件64项keyless测试通过，包含17项artifact mock专项 |
| 文档与静态 | tracked diff检查通过，新文本无意外行尾空白/冲突标记；迁移后的源码链接已修复，检查范围内本地链接全部可达 |
| App构建 | SwiftPM App及Xcode Debug/Release未签名构建通过；Release Archive真实包含arm64与x86_64切片、资源及macOS14最低目标 |

没有执行远端CI或S3上传集成。测试未使用真实账户PAT、已有Keychain项、生产数据库/桶或真实用户Agent配置；本次两个临时PG容器均已清理。保留用户未提交修改，没有自动提交或发布。

## 剩余条件与验收

| 项目 | 当前事实与继续条件 |
|---|---|
| 原生交互/G-07 | 开发机锁屏、缺macOS14运行环境；键盘、VoiceOver、深浅色、面板、草稿关闭/退出与单窗口重开须在可操作的开发系统及macOS14完成 |
| Keychain/G-08 | fake/内存专项通过；稳定签名身份下真实授权、拒绝/锁定、跨重启和升级保身份待验 |
| 发行/G-09 | 有效Developer ID Application身份为0；真实unsigned Archive严格验签exit1、Gatekeeper exit3。需要有效证书/私钥、显式Team及公证配置后补签名/export、公证/staple和升级验收；本轮未上传公证 |
| RR-16 Sparkle | 依方案等待RR-15B发行与更新验收条件，不添加未验证更新入口 |
| RR-17 Helper/通知 | 依方案等待发行与真实后台业务能力门禁；正式apply仍关闭，未注册Helper或提供假状态开关 |

本地Archive：`/private/tmp/agent-hub-rr15b-20261124-archive-02/AgentHub.xcarchive`，**不可作为正式发行包**。发行操作与显式参数见[发行工具说明](../../../tools/macos-release/README.md)，本轮证据见[RR-15B](validation/rr15b.md)。

正式`DeploymentCore.apply`仍无条件拒绝；fixture写入、登录成功、服务端begin响应和App构建均不表示客户端正式安装/运行能力认证通过。
