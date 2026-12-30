#!/usr/bin/env python3
from __future__ import annotations


def expected_snapshot_names() -> set[str]:
    return {
        *(f"editor-{locale}-{scheme}.png" for locale in ("en", "zh-Hans")
          for scheme in ("light", "dark")),
        *(f"editor-narrow-{locale}-{scheme}.png" for locale in ("en", "zh-Hans")
          for scheme in ("light", "dark")),
        *(f"editor-multidisplay-{locale}-{scheme}.png"
          for locale in ("en", "zh-Hans") for scheme in ("light", "dark")),
        *(f"editor-multidisplay-narrow-{locale}-{scheme}.png"
          for locale in ("en", "zh-Hans") for scheme in ("light", "dark")),
        *(f"plan-review-{locale}-light.png" for locale in ("en", "zh-Hans")),
        *(f"plan-review-confirmed-{locale}-light.png"
          for locale in ("en", "zh-Hans")),
        *(f"settings-{locale}-{scheme}.png" for locale in ("en", "zh-Hans")
          for scheme in ("light", "dark")),
        *(f"settings-updates-unconfigured-{locale}-{scheme}.png"
          for locale in ("en", "zh-Hans") for scheme in ("light", "dark")),
        *(f"settings-updates-configured-{locale}-{scheme}.png"
          for locale in ("en", "zh-Hans") for scheme in ("light", "dark")),
        *(f"workspace-mode-{locale}-light.png" for locale in ("en", "zh-Hans")),
        *(f"auto-reflow-waiting-{locale}-light.png" for locale in ("en", "zh-Hans")),
        *(f"auto-reflow-waiting-narrow-{locale}-light.png"
          for locale in ("en", "zh-Hans")),
        *(f"auto-reflow-active-{locale}-light.png" for locale in ("en", "zh-Hans")),
        *(f"auto-reflow-active-narrow-{locale}-light.png"
          for locale in ("en", "zh-Hans")),
        *(f"auto-reflow-paused-{locale}-light.png" for locale in ("en", "zh-Hans")),
        *(f"auto-reflow-paused-narrow-{locale}-light.png"
          for locale in ("en", "zh-Hans")),
        *(f"snap-selector-{locale}-light.png" for locale in ("en", "zh-Hans")),
        *(f"snap-selector-selected-left-third-{locale}-light.png"
          for locale in ("en", "zh-Hans")),
        *(f"snap-drag-preview-{locale}-{scheme}.png"
          for locale in ("en", "zh-Hans") for scheme in ("light", "dark")),
        *(f"snap-drag-preview-keyboard-enabled-{locale}-{scheme}.png"
          for locale in ("en", "zh-Hans") for scheme in ("light", "dark")),
        *(f"snap-drag-custom-zone-{locale}-{scheme}.png"
          for locale in ("en", "zh-Hans") for scheme in ("light", "dark")),
        *(f"settings-keyboard-enabled-{locale}-light.png"
          for locale in ("en", "zh-Hans")),
        *(f"settings-disconnected-display-{locale}-light.png"
          for locale in ("en", "zh-Hans")),
        *(f"settings-invalid-zone-{locale}-light.png"
          for locale in ("en", "zh-Hans")),
        *(f"settings-save-error-{locale}-light.png"
          for locale in ("en", "zh-Hans")),
        *(f"workspace-no-displays-{locale}-light.png"
          for locale in ("en", "zh-Hans")),
        *(f"workspace-no-displays-narrow-{locale}-light.png"
          for locale in ("en", "zh-Hans")),
        "editor-permission-required-en.png",
        "editor-permission-required-zh-Hans.png",
    }
