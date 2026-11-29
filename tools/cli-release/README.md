# Agent Hub CLI 发行

CLI 使用独立的 SemVer 稳定版本 `X.Y.Z`（每段最多六位），标签为 `cli-vX.Y.Z`，不复用服务端镜像的 `v*` 标签。版本唯一来源是 [`Version.swift`](../../swift/AgentHubCLI/Sources/AgentHubCLICore/Version.swift)，`agent-hub --version` 从这里返回版本。

## 发布

1. 修改 `Version.swift` 的版本号，完成 CLI 与发行脚本测试后提交。
2. 将提交推到 GitHub，再创建并推送对应标签，例如首次发行：

   ```bash
   git tag cli-v0.1.0
   git push origin cli-v0.1.0
   ```

3. [`cli-release.yml`](../../.github/workflows/cli-release.yml) 在 `macos-15`（arm64）和 `macos-15-intel`（x86_64）分别选择 `.xcode-version` 指定的 Xcode，检查标签与版本一致、运行测试、构建并验证 release 二进制。
4. 两种架构均成功后，发布 job 才创建草稿、上传完整资产并公开 Release。上传失败保留草稿，重新运行可继续。已公开版本不可覆盖，需要提升版本号后发新标签。

Actions 的手动 `workflow_dispatch` 只构建并上传 Actions artifacts，不发布 Release。可先手动跑通两种架构，再正式推送标签。首次 Release 发布前 README 的一键下载安装地址不可用。

资产列表（以 `0.1.0` 为例）：

- `agent-hub-0.1.0-macos-arm64.tar.gz`
- `agent-hub-0.1.0-macos-x86_64.tar.gz`
- `SHA256SUMS`：以上压缩包、安装脚本和版本文件的 SHA-256。
- `cli-version.txt`：稳定版本号。
- `install-cli.sh`：与版本一同发布的安装器。

仓库的 GitHub **Latest Release** 用于 CLI 更新通道，其他发行流程不要抢占该标记。补发较低版本不会替换已有更高 CLI 版本的 Latest 标记；发布 job 串行执行，避免不同版本竞争该标记。预发布标签不通过版本校验，不进入稳定更新通道。

当前产物为本机编译的 CLI，不执行 Developer ID 签名或公证；SHA-256 是下载完整性校验，不是 Apple 公证。最低系统为 macOS 14，Actions 上验证的是 macOS 15。Windows 和 Linux 尚无产物。

## 安装与更新

```bash
curl -fsSL https://github.com/ximing/agent-hub/releases/latest/download/install-cli.sh | bash
```

无需 Swift、Xcode、Git 或管理员权限。安装器使用 macOS 自带的 Bash、curl、tar、shasum 等工具。先读稳定版本号，随后从对应 `cli-vX.Y.Z` 的固定 URL 下载，避免检查与下载之间 Latest 改变导致混用产物。只有压缩包校验、二进制 `--version` 和 `--help` 验证都成功才切换命令链接。

重复执行同一命令可升级；`--check` 只检查（0 已最新或更高，10 需安装/更新，其他非零为失败）；`--release X.Y.Z` 可指定版本或明确降级。版本不被永久固定，下次 `--ensure` 仍会检查稳定新版。旧源码安装记录可自动迁移，旧二进制保留。

## 本地验证

```bash
python3 -m unittest discover -s tools/cli-install -p 'test_*.py' -v
python3 -m unittest discover -s tools/cli-release -p 'test_*.py' -v
swift test --package-path swift/AgentHubCLI
python3 tools/cli-release/release.py version --tag cli-v0.1.0
python3 tools/cli-release/release.py build --arch "$(uname -m)" --output /tmp/agent-hub-cli-release
```

`build` 要求本机架构与产物一致，并检查架构、版本、启动和动态库依赖。`manifest --output <目录>` 只接受同一版本的两种架构压缩包，再生成安装器、版本文件与校验清单。测试下载使用临时目录中的本地 Release 夹具，不会安装到用户真实目录或发布线上版本。
