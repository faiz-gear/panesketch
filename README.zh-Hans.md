# PaneSketch

**Draw your layout. Restore it in a keystroke.**

PaneSketch 是面向开发者和多窗口用户的 macOS 本地布局编辑器与工作区原型。项目目标为 macOS 14 或更新版本，使用 Swift 6、SwiftUI、AppKit 和公开辅助功能 API，采用 MIT 许可证。

当前代码可构建菜单栏应用、命令行程序和受控窗口测试宿主。布局几何、窗口匹配、预览计划、读回校验、受保护撤销、版本化本地存储、纯布局 JSON 导入导出、安全 URL 预览入口，以及英文和简体中文资源均有自动化测试。部分 v1.0 合同功能和所有真实桌面发布门槛尚未完成。本仓库目前不能称为已完整验证的 v1.0 正式版。

应用批量计划前，编辑器会要求单独确认，确认状态绑定到当前计划。替换或作废计划会清除确认状态。这是明确的用户确认步骤，不代表系统能证明用户已阅读每条影响记录。

## 构建与检查

本地检查包括 make bootstrap、make lint、make architecture-check、make build-debug、make build-release、make test、make integration-test、make presentation-test 和 make cli-smoke-test。日志与 JSON 结果写入 artifacts/<run-id>/。make verify 会在任何必需结果失败、受阻或尚未运行时返回非零状态。完整合同位于 docs/brief/，证据链接见 docs/acceptance-index.csv。

本地 PaneSketch 1.0.0 候选版本可通过 make app-bundle 和 make dmg 打包到 artifacts/release/。这些软件包尚未签名、公证，也没有通过 Gatekeeper、干净安装或升级验证。

外部发布证据的输入格式和信任边界见[简体中文说明](docs/RELEASE_EVIDENCE.zh-Hans.md)和[英文说明](docs/RELEASE_EVIDENCE.md)。JSON 结构和哈希无法证明报告中的现实操作确实发生。

布局检查器提供原生导入和导出面板，使用只含布局的 JSON。打包应用把 CLI 辅助程序放在 PaneSketch.app/Contents/Helpers/panesketch。开发时可将 PANESKETCH_CONFIG_PATH 指向临时文件，再运行 scripts/panesketch --help 进行隔离命令行测试。包装脚本首次运行会执行 Release 构建。

## 隐私与权限

窗口发现和几何写入需要辅助功能权限。核心窗口路径不申请屏幕录制权限。布局和工作区保存在本机。没有账号、广告或遥测实现。应用支持 PANESKETCH_CONFIG_PATH 以便隔离开发配置。

窗口行为取决于目标应用的辅助功能实现。PaneSketch 会跳过非标准窗口，在身份存在歧义时要求用户选择，重新验证操作计划，独立读取结果几何，并保留撤销冲突以避免覆盖用户之后的手动移动。

## 吸附手势与自定义区域

设置中可以按显示器保存自定义吸附区。每个区域分别设置触发矩形与目标矩形，坐标以显示器可用区域的百分比表示。同一显示器上的重叠触发区会被拒绝。按配置修饰键拖动标题栏时，指针旁的选择器只预览自定义目标，不会在拖动过程中写入窗口。松开鼠标后，它会进入与标准吸附动作相同的单窗计划、读回和撤销路径。明确启用键盘监视后，可以使用方向键选择标准吸附动作。

本地状态机、持久化、命令和模型测试覆盖了这条路径。实际辅助功能授权、不同第三方应用的标题栏分类、指针监视和实体多屏交互仍需在隔离原生 E2E 环境验证。

## 当前限制

CLI 支持纯布局 JSON 导入导出，并在配置检查中报告自定义吸附区数量。已注册的 panesketch://preview/layout/<id> 和 panesketch://preview/workspace/<id> 仅打开影响预览，URL 无法直接应用布局。App Intents 已实现并通过测试，可从已保存的布局或工作区打开预览。打包安装后的快捷指令发现和执行仍需通过 V06 原生验证。自定义触发区和指针旁修饰键拖动选择器已在本地实现，真实手势路径尚未验证。Tiling 和 Hybrid 已有本地策略与自动重排实现，但完整模式行为和硬件证据仍未闭合。Sparkle 2.11.0 已经接入应用专用端口。当本地包缺少有效 HTTPS feed 或 EdDSA 公钥时，设置会显示更新不可用。当前本地包没有更新端点或密钥，也没有运行测试更新链。可信多屏恢复和部分自动化合同仍未完成。原生 UI 任务自动化和截图、VoiceOver 与辅助功能设置验证、隔离的 E01–E12 跨应用测试、最低 macOS 版本测试、规定的性能套件，以及签名和公证分发仍待完成。本项目没有使用实时用户桌面作为 E2E 测试环境。

## 开发资料

- 架构：docs/ARCHITECTURE.md
- 贡献指南：docs/CONTRIBUTING.md
- 路线图与证据：docs/ROADMAP.md
- 签名与公证：distribution/SIGNING.md
- Sparkle 状态：distribution/SPARKLE.md
- 第三方依赖：docs/DEPENDENCIES.md
- 产品合同与验证合同：docs/brief/
