# Agent Hub 图标

白色圆角底板与蓝色汇聚符号，表达不同 Agent 资产在同一中心组织与分发。采用平面图形设计，去掉渐变、阴影、浮雕与材质质感；中央菱形留白与透明外边距便于小尺寸识别。

- `agenthub-icon.png`：高清主图，保留透明通道。
- `agenthub-icon.prompt.txt`：内置 imagegen 的生成与修改提示词。
- `../../apps/macos/Sources/AgentHubAppUI/Resources/AgentHub.icns`：应用图标，包含 16、32、128、256、512 pt 的 1× / 2× 表示。

原生 Xcode app 通过 `CFBundleIconFile` 使用图标；SwiftPM 开发入口从共享资源 bundle 加载同一份 ICNS。更新主图后，用系统 `sips` 等比缩放生成标准 `.iconset`，再用 `iconutil -c icns` 更新应用资源。
