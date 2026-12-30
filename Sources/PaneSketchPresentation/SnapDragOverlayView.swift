import SwiftUI
import PaneSketchApplication
import PaneSketchDomain

@MainActor
public struct SnapDragOverlayView: View {
  @Environment(\.locale) private var locale
  public var preview: SnapDragPreview
  public var keyboardControlsEnabled: Bool

  public init(preview: SnapDragPreview, keyboardControlsEnabled: Bool) {
    self.preview = preview
    self.keyboardControlsEnabled = keyboardControlsEnabled
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(PresentationLocalization.string("snap.drag.title", locale: locale))
        .font(.headline)
        .lineLimit(1)
      Text(targetDescription)
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(2)
      Text(
        selectedTargetDescription
      )
      .font(.subheadline.weight(.semibold))
      .lineLimit(1)
      displayMap
        .frame(height: 74)
      Text(
        PresentationLocalization.string(
          keyboardControlsEnabled ? "snap.drag.keyboard" : "snap.drag.release", locale: locale)
      )
      .font(.caption)
      .foregroundStyle(.primary.opacity(0.74))
      .lineLimit(2)
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(12)
    .frame(width: 252, height: 220, alignment: .topLeading)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
    }
    .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      Text(
        PresentationLocalization.format(
          "snap.drag.accessibilityLabel", locale: locale,
          arguments: [
            targetWindowLabel,
            selectedDisplayName,
          ]))
    )
    .accessibilityValue(
      Text(
        selectedTargetDescription)
    )
    .accessibilityHint(
      Text(
        PresentationLocalization.string(
          keyboardControlsEnabled ? "snap.drag.keyboardHint" : "snap.drag.pointerHint",
          locale: locale)))
  }

  private var displayMap: some View {
    GeometryReader { proxy in
      let frames = preview.displays.map { $0.fullFrame ?? $0.usableFrame }
      let minX = frames.map { $0.minX }.min() ?? 0
      let minY = frames.map { $0.minY }.min() ?? 0
      let maxX = frames.map { $0.maxX }.max() ?? 1
      let maxY = frames.map { $0.maxY }.max() ?? 1
      let layoutWidth = max(1, maxX - minX)
      let layoutHeight = max(1, maxY - minY)
      let scale = min(
        (Double(proxy.size.width) - 8) / layoutWidth,
        (Double(proxy.size.height) - 8) / layoutHeight)

      ZStack(alignment: .topLeading) {
        ForEach(preview.displays, id: \.id) { display in
          let frame = display.fullFrame ?? display.usableFrame
          let isSelectedDisplay = display.id == preview.displayID
          RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(isSelectedDisplay ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.06))
            .overlay {
              RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(
                  isSelectedDisplay ? Color.accentColor.opacity(0.75) : Color.primary.opacity(0.16),
                  lineWidth: isSelectedDisplay ? 1.5 : 1)
            }
            .overlay {
              if isSelectedDisplay {
                ZStack {
                  if let trigger = preview.customTriggerFrame {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                      .strokeBorder(
                        Color.primary.opacity(0.8),
                        style: StrokeStyle(lineWidth: 1.25, dash: [3, 2])
                      )
                      .frame(
                        width: max(2, trigger.width * scale), height: max(2, trigger.height * scale)
                      )
                      .position(
                        x: CGFloat((trigger.minX + trigger.width / 2 - frame.minX) * scale),
                        y: CGFloat((trigger.minY + trigger.height / 2 - frame.minY) * scale))
                  }
                  if let target = selectedTargetFrame {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                      .fill(Color.accentColor.opacity(0.45))
                      .overlay {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                          .strokeBorder(Color.accentColor, lineWidth: 1)
                      }
                      .frame(
                        width: max(2, target.width * scale), height: max(2, target.height * scale)
                      )
                      .position(
                        x: CGFloat((target.minX + target.width / 2 - frame.minX) * scale),
                        y: CGFloat((target.minY + target.height / 2 - frame.minY) * scale))
                  }
                }
              }
            }
            .frame(
              width: CGFloat(max(4, frame.width * scale)),
              height: CGFloat(max(4, frame.height * scale))
            )
            .position(
              x: CGFloat((frame.minX - minX + frame.width / 2) * scale + 4),
              y: CGFloat((frame.minY - minY + frame.height / 2) * scale + 4))
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
      // Keep the drawing itself quiet, while exposing one concise map summary to
      // VoiceOver. The parent overlay already describes the window and display.
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(displayMapAccessibilityLabel))
    }
  }

  private var targetWindowLabel: String {
    preview.window.title?.isEmpty == false
      ? preview.window.title ?? preview.window.reference.bundleIdentifier
      : preview.window.reference.bundleIdentifier
  }

  private var selectedDisplayName: String {
    preview.displays.first(where: { $0.id == preview.displayID })?.name ?? preview.displayID
  }

  private var targetDescription: String {
    PresentationLocalization.format(
      "snap.drag.windowOnDisplay", locale: locale,
      arguments: [targetWindowLabel, selectedDisplayName])
  }

  private var selectedTargetDescription: String {
    if let name = preview.customZoneName, !name.isEmpty { return name }
    return preview.action.map {
      PresentationLocalization.string(WindowSnapPresentation.titleKey(for: $0), locale: locale)
    } ?? PresentationLocalization.string("snap.selector.noSelection", locale: locale)
  }

  private var displayMapAccessibilityLabel: String {
    PresentationLocalization.format(
      "snap.drag.mapAccessibilityLabel", locale: locale,
      arguments: [selectedDisplayName, selectedTargetDescription])
  }

  private var selectedTargetFrame: Rect2D? {
    if let customTargetFrame = preview.customTargetFrame { return customTargetFrame }
    guard let action = preview.action else { return nil }
    return try? action.target(in: preview.displayBounds)
  }
}
