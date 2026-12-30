# Independent review round 02 · 2026-12-28

This record names review scope and follow-up. The reviewers read source or offscreen images only. None launched PaneSketch, interacted with the main user desktop, ran native Shortcuts, or represented a mock as real AX verification.

## Architecture

- A stale preview after an invalid workspace URL was identified and cleared. Cold-start URL handling now waits on the shared startup task.
- A batch plan could previously leave its impact summary below the viewport while Apply stayed in a fixed header. Apply now follows the summary, the header's Review plan button scrolls to it, and Command-Return belongs to the gated Apply control.
- The review acknowledgement is stored by LayoutEditorModel, matched to the current plan identity, reset when a plan is replaced or invalidated, and checked again by applyPreview(). A model regression verifies unacknowledged apply performs no additional window writes.
- Domain, Application, Presentation, Infrastructure and command entry paths remain within the documented dependency direction in the static architecture probe.
- Remaining product scope includes R02 modifier-drag and pointer-adjacent release-to-commit behavior, R05 trusted multi-display restoration, and R06 automatic Tiling / Hybrid reflow.

## Code quality and safety

- URL identifiers are parsed as encoded path segments and rejected if malformed. App Intents expose only known layout/workspace IDs and request preview URLs.
- Intent wording now says a preview request was sent and tells the user to check PaneSketch. URL handoff is not presented as proof that a preview rendered.
- The release checks verify the local DMG, its checksum and manifest, read-only mounted contents, App bundle identity, the Applications link and App Intents metadata. Current packaging reuses the shared tree fingerprint implementation.
- A busy URL request regression verifies a false result, clear status and zero window writes while discovery is suspended.
- System discovery and Shortcuts execution remain untested in an installed native app.

## Verification and evidence

- Coverage on the latest full unit / property / mutation run exceeded the contract thresholds: Domain 97.63%, Application 92.27%, first-party production 80.83%. Later changes require a fresh run before these historical values are reused.
- The verification runner now records source identity, Git status, duration, command, artifact digests, symlink identity and executable modes, and preserves timeout output. A self-test checks content, mode and symlink changes.
- The acceptance index is being expanded to individual I01–I08, E01–E12 and B01–B08 records. The final rows must be regenerated from one stable full verification run.
- V05, native V06, V07 and the complete V08 matrix remain open. Offscreen snapshots are useful visual evidence only.

## UI and visual review

- The snap-area toolbar action now has a visible localized label and a window-region icon. The inspector uses flat headings and dividers instead of repeated card backgrounds.
- The 880 × 560 offscreen render exposed overlap. A scrollable canvas/result region and fixed action row were added. At 880 × 680, the English and Simplified Chinese renders no longer show that overlap.
- Undo is icon-only at the narrow size with localized help and an accessibility label.
- Review plan navigates to the impact summary. A localized acknowledgement precedes Apply and includes a pause-state disabled condition. Both locale snapshots show the full review flow at the taller size.
- Review did not test a real NSWindow, focus-ring navigation, scrolling affordance, VoiceOver, native menu-bar behavior or accessibility preference combinations. Those remain V06 NOT_RUN.
