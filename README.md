<p align="center">
  <img src="assets/branding/agenthub-icon.png" alt="Agent Hub Icon" width="96" height="96" />
</p>

<h1 align="center">Agent Hub</h1>

<p align="center">
  属于你的多 Mac AI Agent 资产中心：把常用的 Command、Skill、Prompt 和 Rule 管在一起，顺手同步到你使用的每一款编程 CLI。
</p>

<p align="center">
  <strong>简体中文</strong> | <a href="README.en.md">English</a>
</p>

---

## 简介

当你同时在多台 Mac、多个项目里使用 Claude Code、Codex、Grok Build、Antigravity 等 AI 编程工具时，常用的指令、技能包、提示词和项目规则往往散落在不同目录里：格式各不一样、改完一处忘了另一处，换台电脑又得重新配一遍。

**Agent Hub** 把这些零散的资产收拢到一个属于你自己的中心库里。你可以用原生 **macOS 应用** 整理和编辑，也可以通过配套的 **CLI 与管理 Skill** 让 AI 帮你操作，再按**全局**或**指定项目**把内容分发给对应的 CLI 工具。

### 它可以帮你管什么

| 资产类型 | 解决什么问题 | 怎么用 |
| --- | --- | --- |
| **Command** | 把高频工作流沉淀成随时可触发的斜杠指令 | 部署为目标 CLI 的原生命令，只有你主动调用时才触发，不会被模型擅自执行 |
| **Skill** | 整理包含 `SKILL.md`、脚本、参考资料的完整技能包 | 保留全部目录结构与脚本权限，按工具原生方式安装，供 Agent 按需使用 |
| **Prompt** | 收藏、检索和复用常用的提示词模板 | 在应用里直接填写 `{{variable}}` 变量一键复制；也可按需绑定到支持的原生模板入口（如 Codex `/presets`） |
| **Rule** | 针对特定目录或文件类型补充编码规范与约定 | 仅在你访问对应目录/文件时按工具原生规则自动生效，不改写你原有的全局启动指令 |

### 支持的目标 CLI

首版聚焦四款主流 AI 编程 **CLI**：

| 能力 | Claude Code CLI | Codex CLI | Grok Build CLI | Antigravity (`agy`) CLI |
| --- | --- | --- | --- | --- |
| 自定义 `/name` 命令 | 支持（`.claude/commands/*.md`） | 不支持任意命名文件命令 | 支持（`.grok/commands/*.md`） | 独立命令待验证 |
| 主动调用 Prompt 模板 | 原生命令 | 支持 `/presets`（0–9 编号槽） | 原生命令 | 待验证 |
| Skill 技能包 | 支持 | 支持 | 支持 | 支持 |
| 按路径触发的 Rule | 支持（`paths` 条件规则） | 不支持 | 不支持 | 文档支持 `glob`（CLI 待验证） |

各工具的详细能力边界与路径说明见 [四款 CLI 兼容矩阵](docs/compatibility.md)。

---

## 理念

### 1. 写一次、到处用，但不为了“全支持”去硬凑
不同 CLI 工具的能力天生不同。Agent Hub 只把资产放到工具**真正原生支持**的位置，绝不会为了凑齐勾选项，拿 Skill 冒充 Command，或者把条件 Rule 塞进 `CLAUDE.md` / `AGENTS.md` / `GEMINI.md` 变成常驻提示词。某个工具不支持的能力，会坦诚告诉你原因，而不是往项目里塞一堆奇怪的替代文件。

### 2. 多台 Mac 同步，本地依然干干净净
你的所有资产和版本历史都统一托管在自己的云端服务里，换台 Mac 登录就能立刻看到全部内容。本地电脑不需要拖着一份庞大的离线库，只在你指定的目录里放工具实际需要的文件；即使断网，已经装好的资产照常可用。

### 3. 只管你交给它的，绝不乱动你原有的
你亲手写的代码规范、手工改过的配置永远优先。后台自动更新不会静默覆盖你修改过的文件，也不会擅自接管现有的项目说明文件；如果发现本地文件有改动，会停下来让你决定如何处理。只有在 CLI 使用 `sources install --replace-selected`，或在 macOS 安装表单打开「覆盖选定目录中已有的 Skill」时，才会替换各选定位置的同名真实 Skill 目录。不想再同步某项资产时，解绑即可干净恢复原状。

### 4. 你能自己点，也能让 Agent 帮你管
喜欢图形界面时，打开原生 macOS 应用即可搜索、编辑、填参复制和分配项目；习惯留在终端或对话里时，把内置的管理 Skill 交给你的 Agent，它就能通过命令行帮你检索、创建和整理资产——两边看到的是同一套数据。

---

## 怎么用

> [!NOTE]
> **当前阶段提示**：
> - 资产管理、版本历史、Prompt 填参复制、项目绑定与部署计划预览可用。
> - macOS 应用可以把已验证的原生 Skill 安装到选定 Agent 的全局或项目位置，并在应用运行期间按安装记录自动更新。正文在 `~/.agent-hub/skills/<稳定资产键>/`，Agent 入口是指向它的目录软链。默认不接管没有归属的同名文件，也不覆盖你在外部改过的目标。安装表单里的「覆盖选定目录中已有的 Skill」默认关闭；打开后只替换各选定位置的同名真实 Skill 目录，不用于自动更新。CLI 对应 `sources install --replace-selected`。
> - Command、Prompt、Rule 的编译门仍然关闭。不带已校验载荷的 `agent-hub deploy apply` 会返回 `PRECONDITION_FAILED`，不会改本机 Agent 目录。
> - 本地构建的 macOS 应用尚未公证。首次打开时请在 Finder 中按住 Control 点击应用并选择「打开」，或在「系统设置 → 隐私与安全性」中点击「仍要打开」。

### 第一步：启动你的个人服务端

使用现成的 Docker 镜像与 [`docker-compose.prod.yml`](docker-compose.prod.yml)，连接你的 PostgreSQL 数据库与私有 S3 存储即可部署：

```bash
cp .env.production.example .env
# 编辑 .env，填入你的 PostgreSQL 与 S3 配置
docker compose -f docker-compose.prod.yml pull
docker compose -f docker-compose.prod.yml up -d
```

服务会自动完成数据库初始化并启动 API 与后台任务。首次部署后初始化个人账户即可登录，具体步骤见 [运行说明](docs/running.md)。

### 第二步：在 macOS 应用里管理资产

1. 从 [GitHub Releases](https://github.com/ximing/agent-hub/releases?q=app-v) 下载 App：M 系列选 `arm64`，Intel 选 `x86_64`，要求 macOS 14+。打开 DMG，把 `AgentHub.app` 拖到 Applications。首次打开如被拦截，在「系统设置 → 隐私与安全性」点「仍要打开」；当前安装包未做 Developer ID 签名或公证。源码运行见 [开发指南](docs/development.md)。
2. 在设置中填写你的服务地址并登录，登录凭据会自动安全保存在系统 Keychain 中。
3. 开始日常使用：
   - **整理资产**：新建、搜索、收藏和编辑四类资产，支持导入本地或 GitHub 上的多文件 Skill 包，每次保存都会留存版本历史。
   - **快捷用 Prompt**：选中任意 Prompt，填写表单变量后一键复制。
   - **分配到项目或全局**：添加本机项目目录，自由决定某条资产绑定到哪款 CLI、固定在某个版本还是跟随最新，并预览生成位置与影响范围。

### 第三步：用 CLI 或管理 Skill 让 Agent 协助管理

**一条命令安装 CLI**（macOS 14+，支持 Apple Silicon 和 Intel，无需 Swift、Xcode 或 Git）：

```bash
curl -fsSL https://github.com/ximing/agent-hub/releases/latest/download/install-cli.sh | bash
```

脚本自动选择架构，从 GitHub Release 下载已编译的二进制，校验 SHA-256 和版本号后安装。重复运行同一条命令即可更新到最新稳定版，不跟随 `main` 源码提交。首次发布 `cli-v0.1.0` 前，下载链接暂不可用。

安装后可直接运行 `~/.local/bin/agent-hub --version`。若要直接输入 `agent-hub`，在当前终端执行下面一行，并把它加入 `~/.zshrc`：

```bash
export PATH="$HOME/.local/bin:$PATH"
agent-hub --version
agent-hub --help
```

指定版本安装（也可用于明确回退）：

```bash
curl -fsSL https://github.com/ximing/agent-hub/releases/latest/download/install-cli.sh | bash -s -- --release 0.1.0
```

默认命令路径为 `~/.local/bin/agent-hub`，版本记录和旧二进制保存在 `~/.local/share/agent-hub/cli`。可通过 `AGENT_HUB_CLI_BIN_DIR` 和 `AGENT_HUB_CLI_STATE_DIR` 指定绝对路径；使用管道安装时，将变量 `export` 后再运行安装命令。

已克隆仓库或安装完整管理 Skill 时，也可以运行脚本：

```bash
# 仅检查：0 已最新（或本机版本更高），10 未安装或需要更新，其他非零为失败
bash skills/agent-hub/scripts/install-cli.sh --check
# 缺失则安装，有新版则更新；不会自动降级
bash skills/agent-hub/scripts/install-cli.sh --ensure
```

网络、校验或启动验证失败会保留旧 CLI；脚本不会覆盖非本脚本管理的同名命令。旧源码安装可以迁移到 Release 版本，旧二进制仍保留。

安装管理 Skill 时请保留整个 `skills/agent-hub/` 目录（包括 `scripts/`）；Skill 每次调用前会检查 CLI，缺失时安装，有新版时先更新再执行任务。

**Windows 暂不支持**：当前 CLI/Core 依赖 Darwin、macOS Keychain 和 macOS 文件系统接口，不能直接编译成 Windows `.exe`，WSL 也不能运行这些 macOS 二进制。移植需要增加 Windows 平台实现；本发布流程目前只生成 macOS 产物。

CLI 使用独立的 `cli-vX.Y.Z` 版本标签；维护者发布步骤见 [CLI 发行说明](tools/cli-release/README.md)。

将内置的 [`skills/agent-hub/SKILL.md`](skills/agent-hub/SKILL.md) 交给你的 AI Agent，或在终端里直接使用 `agent-hub` 命令：

```bash
# 配置你的个人访问令牌（请通过环境变量传入，不要写进 Skill 或代码仓库）
export AGENT_HUB_TOKEN="<your-pat>"

# 查看帮助
agent-hub --help

# 检索已有资产（加 --json 可供脚本或 Agent 解析）
agent-hub assets search --kind skill --q review --json

# 新建一条资产
agent-hub assets create --kind prompt --slug ah-review --title "Code Review" --json

# 创建绑定并生成部署计划
agent-hub bindings add ... --generation 0 --json
agent-hub deploy plan ... --json > plan.json

# 执行部署（这条命令没有已校验载荷，会返回 PRECONDITION_FAILED）
agent-hub deploy apply --plan-file plan.json --json
```

完整的命令约定见 [`skills/agent-hub/SKILL.md`](skills/agent-hub/SKILL.md)。

---

## 开发与更多文档

如果你想从源码运行、了解架构与目录结构、运行测试或参与构建打包，请移步独立的开发者文档：

- **[开发指南 (`docs/development.md`)](docs/development.md)** — 系统架构、仓库结构、本地开发环境、测试命令、Docker 构建与 macOS 打包发布

其他参考文档：

- [产品需求 (PRD)](docs/prd.md)
- [四款 CLI 兼容矩阵](docs/compatibility.md)
- [技术架构方案](docs/architecture.md)
- [部署协议](docs/deployment-protocol.md)
- [运行与运维说明](docs/running.md)
- [macOS 发行手册](tools/macos-release/README.md)
- [文档总览](docs/README.md)
