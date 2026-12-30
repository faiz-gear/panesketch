# Competitor research (2026-12-27)

Research was performed against the public product/docs pages returned by web search. This compares interaction patterns, not source code, and is not a claim that PaneSketch has implemented these capabilities.

| Product | Observed pattern | Useful lesson for PaneSketch | Source |
|---|---|---|---|
| Rectangle | Keyboard-first move/resize plus edge/corner snap areas and import/export | Keep direct keyboard commands and custom zones discoverable; preserve available work area and per-window safety | https://github.com/rxhanson/Rectangle ; https://rectangleapp.com/ |
| BetterSnapTool | Edge and corner snapping with user-defined layouts and actions | Separate edge hit targets from destination layout and make cancellation explicit | https://folivora.ai/bettersnaptool/ |
| Loop | Directional radial chooser, trigger-key interaction, preview, CLI/URL actions | A directional chooser can lower pointer travel but needs clear focus/cancel behavior and a keyboard equivalent | https://github.com/mrkai77/Loop/blob/develop/README.md |
| Swish | Gesture-first titlebar/window interactions and keyboard alternatives | Make gestures optional and provide equivalent keyboard operations; avoid depending on raw multitouch | https://highlyopinionated.co/swish/ |
| AeroSpace | Tiling tree model, plain-text configuration, CLI-first workflows, own workspace model | Stable split trees and config/CLI ergonomics are useful, while PaneSketch must preserve native Spaces boundaries | https://nikitabobko.github.io/AeroSpace/guide.html ; https://github.com/nikitabobko/AeroSpace |
| BetterTouchTool | Custom trigger zones and independent target rectangles, per-display config, hold-to-select edge UI | Separate trigger bounds from target geometry and make per-display zones explicit | https://docs.folivora.ai/docs/window-snapping/snap-areas/ ; https://www.folivora.ai/features/window-management/ |

AeroSpace's public documentation describes a window-ID technique based on a private API. PaneSketch must not copy that approach because R09 requires public APIs for the core window path. Its plain-text configuration and split-tree workflow remain relevant reference points. https://nikitabobko.github.io/AeroSpace/guide.html

## Interaction comparison to validate in the running app

1. **Pointer-adjacent mini-map**: a small display-layout map opens near the cursor, with hover preview and release commit. Likely reduces movement for multi-display layouts, but has overlap and screen-edge placement risks.
2. **Directional radial chooser**: a centered/anchored wheel selects direction first, then region. It can be quick for halves/quarters, but custom three-way layouts and keyboard focus need additional steps.

| Scheme | Pointer travel | False selection | Cancel and keyboard | Obstruction and range |
|---|---|---|---|---|
| Pointer-adjacent display mini-map | Short movement from the trigger to nearby targets | Low when a neutral area and clear target outline are present | Esc cancels; arrows change target; Return commits | Must reposition near screen edges; can express asymmetric and multi-display layouts |
| Directional radial chooser | Short for common halves and quarters | Sector boundaries may select the adjacent direction | Esc cancels; arrows can select a sector | Compact, but custom asymmetric layouts require more steps |
| Screen-edge zones | Minimal when the pointer is already at an edge | Ordinary drags near edges can trigger unintentionally | Keyboard equivalent is needed; cancellation clears the preview | Low central obstruction, but adjacent display edges and corners need deterministic priority |

The primary candidate is a pointer-adjacent display mini-map, with edge zones as an optional fast path. The mini-map can display real layout proportions and affected windows, matching R02. This is a reasoned selection from task semantics, not an observed usability result. Before declaring it validated, compare the three schemes on left-half snap, top-right quarter, custom 60/20/20 across a second display, cancellation, and keyboard-only completion. Record pointer path length, false selection count, cancel success, task completion and obstruction from a built app.

## API references
- `AXUIElementSetAttributeValue` is a public write API and can return unsupported attribute, invalid element, cannot-complete and illegal-argument outcomes. https://developer.apple.com/documentation/applicationservices/1460434-axuielementsetattributevalue
- `AXIsProcessTrustedWithOptions` reports trust synchronously while any prompt happens asynchronously. https://developer.apple.com/documentation/applicationservices/1459186-axisprocesstrustedwithoptions
- `kAXPositionAttribute` uses global screen coordinates whose origin is at the top left of the menu-bar display. https://developer.apple.com/documentation/applicationservices/kaxpositionattribute
- Apple macOS layout and focus guidance. https://developer.apple.com/design/human-interface-guidelines/designing-for-macos/ ; https://developer.apple.com/design/human-interface-guidelines/focus-and-selection/

API documentation does not establish actual support in a target app. Real window read/write and revocation behavior still require direct probes.
