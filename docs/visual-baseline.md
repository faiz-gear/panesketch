# Visual snapshot baselines / 视觉快照基线

PaneSketch keeps source-controlled PNG baselines under `Tests/Fixtures/VisualBaselines/`. Each directory is scoped to a specific macOS version and CPU architecture. The current baseline covers macOS 27.2.1 on arm64. It contains 76 English and Simplified Chinese snapshots across light and dark appearance, narrow layouts, multiple displays, recovery states, settings and snap selection.

Run `make snapshot-preflight` to render and validate the offscreen snapshot set. Run `make snapshot-baseline` to render the set again and compare every PNG byte-for-byte with the matching source-controlled baseline. A mismatch fails the check. The command never updates a baseline automatically.

The baseline test is sensitive to rendering changes. Before accepting a replacement, review every changed image, keep the current and proposed files, record the reason for the change, update the baseline manifest, then run `make lint`, `make test`, `make snapshot-preflight`, `make snapshot-baseline` and `make verify`. Missing OS and architecture baselines remain `NOT_RUN`. Production confirmation uses the native SwiftUI `.alert`. Offscreen snapshots do not imitate its appearance. Its bilingual strings are checked, while alert layout and VoiceOver remain for native UI acceptance. An offscreen match is local visual regression evidence and does not establish V06 completion.

PaneSketch 将 PNG 基线保存在 `Tests/Fixtures/VisualBaselines/`，每个目录对应明确的 macOS 版本和 CPU 架构。当前基线覆盖 macOS 27.2.1 arm64，共 76 张英文与简体中文截图，包含浅色和深色外观、窄窗口、多显示器、恢复状态、设置和吸附选择。

运行 `make snapshot-preflight` 可生成并校验离屏快照。运行 `make snapshot-baseline` 会再次渲染所有场景，并将每张 PNG 与对应源码基线逐字节比较。出现差异时检查失败，命令不会自动改写基线。

更新基线前，先审阅每一张变化图，保留当前图与候选图，记录变更原因，再更新基线清单。随后运行 `make lint`、`make test`、`make snapshot-preflight`、`make snapshot-baseline` 和 `make verify`。缺少对应系统版本和架构的基线时，状态保持 `NOT_RUN`。生产确认提示使用 SwiftUI 原生 `.alert`，离屏快照不模拟该弹窗外观。测试会检查英中文案，弹窗布局与 VoiceOver 仍待原生 UI 验收。离屏视觉一致只提供本地回归证据，不能证明 V06 已完成。
