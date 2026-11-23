# Agent Hub 设计稿截图报告

- 日期：2026-11-23
- 设计源：`docs/design/macos-app.html`
- 浏览器：本机 Chrome（通过 CSI 操作）
- 统一视口：1440 × 1000 CSS px，deviceScaleFactor = 1
- 截图范围：仅浏览器页面视口，不包含桌面或 Chrome 外框
- 文件格式：WebP
- 稳定性检查：每次截图前等待 `document.fonts.ready` 和当前动画完成；截图时活动动画数均为 0，未打开 Sheet（可见 Sheet 数为 0）。
- 人工检查：四张截图均已逐张 Read，确认非空白、内容清晰且场景正确。

| 场景 | 文件 | 图片尺寸 | 场景检查 |
| --- | --- | --- | --- |
| 资源库 | `01-library-1440x1000.webp` | 1440 × 1000 px | 三栏资源库、Prompt 列表、代码审查助手正文和详细信息可见 |
| Prompt 编辑器 | `02-prompt-editor-1440x1000.webp` | 1440 × 1000 px | Prompt 正文编辑区、变量定义、基础版本与保存新版本操作可见 |
| 版本历史 | `03-version-history-1440x1000.webp` | 1440 × 1000 px | r12 Head、历史版本列表、r11 与 r12 统一差异及版本详情可见 |
| 首次连接 | `04-first-connection-1440x1000.webp` | 1440 × 1000 px | 独立首次连接小窗口、服务地址、账户、密码、钥匙串选项和登录按钮可见 |
