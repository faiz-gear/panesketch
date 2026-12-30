# PaneSketch

**绘制布局，用一个快捷键恢复。**

PaneSketch 是面向多窗口工作流的本地优先 macOS 窗口布局编辑器。它把保存的窗口安排转换为可审查的操作计划，先预览影响，再确认目标，逐个移动窗口，读回结果，并保留受保护的撤销路径。

![PaneSketch 布局编辑器](Tests/Fixtures/VisualBaselines/macos-27.2.1-arm64/editor-zh-Hans-light.png)

项目使用 Swift 6、SwiftUI、AppKit 和公开辅助功能 API。仓库包含桌面应用、CLI 辅助程序和受控窗口测试宿主。布局保存在本机，不需要账号，也没有遥测服务。

## 快速开始

### 下载最新版本

- [下载 PaneSketch 1.0.0 RC 1](https://github.com/faiz-gear/panesketch/releases/download/v1.0.0-rc.1/PaneSketch-1.0.0-self-signed-local.dmg)
- [浏览全部 Release](https://github.com/faiz-gear/panesketch/releases)
- [查看发布证据](docs/RELEASE_EVIDENCE.zh-Hans.md)

Release 提供 DMG、应用 ZIP、公开签名证书和 SHA-256 校验文件。本候选版本使用免费、本机生成的自签名证书。macOS 默认不信任该证书。它不是 Apple Developer ID 签名，候选包尚未公证。

### 安装并授予权限

1. 从 Release 页面下载 DMG，将 `PaneSketch.app` 拖到“应用程序”。
2. 在 Finder 中打开应用。自签名证书默认不受信任，第一次启动可能需要使用 Finder 的“打开”。
3. 在“系统设置 → 隐私与安全性 → 辅助功能”中启用 PaneSketch。
4. 选择目标窗口，选择吸附区域，检查预览，然后确认移动。
5. 先保持应用打开，再尝试保存的布局或工作区。第一次移动可以安全撤销。

如果 macOS 报告软件包无法验证，请先检查下载的校验值和软件包来源。项目不建议全局关闭 Gatekeeper。Release 中的公开证书可用于检查签名身份，但不代表获得 Apple 信任。

### 从源码构建

运行 `make self-signed-dmg` 在本机创建临时签名身份、构建候选包并验证软件包。


~~~sh
git clone https://github.com/faiz-gear/panesketch.git
cd panesketch
make bootstrap
make build-release
make self-signed-dmg
~~~

生成的应用和 DMG 位于 `artifacts/release/`。打包前运行本地检查：

~~~sh
make lint
make architecture-check
make test
make integration-test
make presentation-test
make cli-smoke-test
make verify
~~~

`make verify` 会保留 `BLOCKED` 和 `NOT_RUN` 状态，不会把缺失的桌面证据转换成通过。

## 功能概览

### 安全的单窗口移动

PaneSketch 会在改变窗口前创建计划。预览会展示预期影响，确认状态绑定到这份计划。执行时会重新验证目标，只移动一个窗口，读回几何结果，并记录受保护撤销所需的信息。如果用户随后手动移动窗口，撤销会保留这次冲突，不会覆盖新操作。

### 吸附动作和自定义区域

内置动作覆盖常用的左右半屏、三分之一和角落。设置中可以按显示器保存自定义区域，使用显示器可用区百分比表示触发矩形和目标矩形。修饰键拖动选择器只显示预览，鼠标松开后才提交。启用键盘监视后可以用键盘选择标准动作。

### 布局编辑器和工作区

编辑器保存命名布局和工作区，支持纯布局 JSON 导入导出，并明确记录显示器和窗口匹配数据。Tiling 与 Hybrid 策略保存在领域模型中，可以对兼容工作区重新排布。导入布局不会自行执行窗口移动。

### CLI 和自动化

打包应用把 `panesketch` 辅助程序放在 `PaneSketch.app/Contents/Helpers/panesketch`。

~~~sh
PaneSketch.app/Contents/Helpers/panesketch --help
PaneSketch.app/Contents/Helpers/panesketch config check
PaneSketch.app/Contents/Helpers/panesketch layouts list
PaneSketch.app/Contents/Helpers/panesketch layouts export --id <layout-id> --output layout.json
PaneSketch.app/Contents/Helpers/panesketch layouts import --input layout.json
~~~

已注册的 `panesketch://preview/layout/<id>` 和 `panesketch://preview/workspace/<id>` 只打开影响预览，不会直接应用布局。

## 隐私与权限

窗口发现和几何写入使用 macOS 辅助功能权限。核心窗口路径不申请屏幕录制权限。布局和工作区保存在本机。项目没有账号、广告或遥测实现。

窗口行为取决于目标应用的辅助功能实现。PaneSketch 会跳过非标准窗口，在身份存在歧义时要求选择，重新验证计划，读取结果几何，并保留撤销冲突。

## 项目状态

仓库当前是持续验证中的工程候选版本。单元、集成、展示、CLI、架构、格式、打包和快照检查都保存在 `artifacts/`。原生桌面证据与夹具测试分开记录。在当前主机上无法观察的条件会在验收索引中保留为 `BLOCKED` 或 `NOT_RUN`。

当前限制包括：

- 跨应用原生辅助功能行为取决于主机和目标应用。
- App Intents 和 URL 预览发现仍需要打包安装验证。
- 完整多显示器恢复、VoiceOver 审查、长时间性能采集和生产更新源需要专门证据。
- 本地 Release 未公证。Sparkle 已通过应用专用端口接入，但候选版本没有生产更新源或更新密钥。
- 本地验证宿主与用户已有窗口隔离运行。

请查看[验收索引](docs/acceptance-index.csv)了解当前状态和证据路径。

## 仓库导航

- [架构](docs/ARCHITECTURE.md)
- [贡献指南](docs/CONTRIBUTING.md)
- [路线图与证据](docs/ROADMAP.md)
- [发布证据](docs/RELEASE_EVIDENCE.zh-Hans.md)
- [签名](distribution/SIGNING.md)
- [Sparkle 状态](distribution/SPARKLE.md)
- [第三方依赖](docs/DEPENDENCIES.md)
- [产品与验证合同](docs/brief/)

## 参与贡献

先阅读 docs/brief/ 中的合同，再运行所改层的定向测试。领域决策应独立于 AppKit 和 SwiftUI。为新行为添加证据，无法取得的外部观察结果保持 BLOCKED。详细清单见[贡献指南](docs/CONTRIBUTING.md)。

## 许可证

PaneSketch 使用 [MIT 许可证](LICENSE) 发布。

如果 PaneSketch 对你有帮助，欢迎为仓库点 Star，提交可复现的问题，并附上对应验证运行的输出目录。这会帮助后续版本更安全。


PaneSketch 1.0.0 候选版本使用免费、本机生成的自签名证书。macOS 默认不信任该证书。它不是 Apple Developer ID 身份，候选包尚未公证。Gatekeeper、干净安装和升级验证仍未完成。
