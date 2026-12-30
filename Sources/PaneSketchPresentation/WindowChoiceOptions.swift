import Foundation
import PaneSketchDomain

struct WindowChoiceOption: Hashable, Sendable, Identifiable {
  var reference: WindowRef
  var label: String

  var id: WindowRef { reference }
}

enum WindowChoiceOptions {
  static func selectable(
    candidates: [WindowRef], among snapshots: [WindowSnapshot]
  ) -> [WindowChoiceOption] {
    let options = candidates.compactMap { reference -> WindowChoiceOption? in
      guard let snapshot = snapshots.first(where: { $0.reference == reference }) else { return nil }
      let title = displaySafe(
        snapshot.title?.isEmpty == false
          ? snapshot.title ?? reference.bundleIdentifier
          : reference.bundleIdentifier)
      let frame = snapshot.frame
      let frameDescription =
        "\(Int(frame.minX.rounded())), \(Int(frame.minY.rounded())) · \(Int(frame.width.rounded()))×\(Int(frame.height.rounded()))"
      let label =
        "\(title) · \(displaySafe(reference.bundleIdentifier)) · \(frameDescription)"
      return WindowChoiceOption(reference: reference, label: label)
    }
    let counts = Dictionary(grouping: options, by: \.label).mapValues(\.count)
    return options.filter { counts[$0.label] == 1 }
  }

  static func displayLabel(
    for reference: WindowRef, among snapshots: [WindowSnapshot]
  ) -> String {
    guard let snapshot = snapshots.first(where: { $0.reference == reference }) else {
      return displaySafe(reference.bundleIdentifier)
    }
    let title =
      snapshot.title?.isEmpty == false
      ? snapshot.title ?? reference.bundleIdentifier
      : reference.bundleIdentifier
    return "\(displaySafe(title)) · \(displaySafe(reference.bundleIdentifier))"
  }

  static func frameDescription(_ frame: Rect2D) -> String {
    "\(Int(frame.minX.rounded())), \(Int(frame.minY.rounded())) · \(Int(frame.width.rounded()))×\(Int(frame.height.rounded()))"
  }

  static func planReasonDescription(_ code: String?, locale: Locale) -> String? {
    guard let code, let key = reasonLocalizationKey(code) else { return nil }
    return PresentationLocalization.string(key, locale: locale)
  }

  static func operationReasonDescription(_ reason: String, locale: Locale) -> String {
    reason.split(separator: ";", omittingEmptySubsequences: false).map { component in
      let code = String(component)
      guard let key = reasonLocalizationKey(code) else {
        return PresentationLocalization.format(
          "operation.reason.unknown", locale: locale, arguments: [displaySafe(code)])
      }
      return PresentationLocalization.string(key, locale: locale)
    }.joined(separator: " · ")
  }

  private static func reasonLocalizationKey(_ code: String) -> String? {
    switch code {
    case "unbound-region": return "plan.reason.unbound"
    case "window-disappeared": return "plan.reason.disappeared"
    case "window-not-visible": return "plan.reason.notVisible"
    case "window-not-adjustable": return "plan.reason.notAdjustable"
    case "no-window-match": return "plan.reason.noMatch"
    case "excluded": return "plan.reason.excluded"
    case "ambiguous-match": return "plan.reason.ambiguous"
    case "ambiguous-window-reference": return "plan.reason.ambiguousReference"
    case "no-free-region": return "plan.reason.noFreeRegion"
    case "workspace-excluded": return "plan.reason.excluded"
    case "manual-window-occupies-target": return "plan.reason.manualWindowOccupiesTarget"
    case "already-at-target": return "plan.reason.alreadyAtTarget"
    case "skipped": return "operation.reason.skipped"
    case "cancelled": return "operation.reason.cancelled"
    case "invalid-plan-entry": return "operation.reason.invalidPlan"
    case "plan-invalidated": return "operation.reason.planInvalidated"
    case "undo-journal-entry-missing": return "operation.reason.undoEntryMissing"
    case "undo-journal-update-failed": return "operation.reason.undoJournalFailed"
    case "readback-unavailable", "readback-window-operation-failed":
      return "operation.reason.readbackUnavailable"
    case "readback-mismatch": return "operation.reason.readbackMismatch"
    case "window-unavailable": return "operation.reason.windowUnavailable"
    case "undo-readback-mismatch": return "operation.reason.undoReadbackMismatch"
    case "display-not-found": return "operation.reason.displayUnavailable"
    case "confirmation-required": return "operation.reason.confirmationRequired"
    case "invalid-candidate-selection": return "operation.reason.invalidSelection"
    case "duplicate-region-binding": return "operation.reason.duplicateRegion"
    case "duplicate-window-binding": return "operation.reason.duplicateWindow"
    case "busy": return "operation.reason.busy"
    case "timeout": return "operation.reason.timeout"
    case "undo-unavailable": return "operation.reason.undoUnavailable"
    case "undo-record-changed": return "operation.reason.undoChanged"
    case "undo-record-invalid": return "operation.reason.undoInvalid"
    case "window-operation-failed": return "operation.reason.windowFailed"
    default: return nil
    }
  }

  static func displaySafe(_ value: String) -> String {
    let bidiControlScalars: Set<UInt32> = [
      0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
      0x2066, 0x2067, 0x2068, 0x2069,
    ]
    return value.unicodeScalars.map { scalar in
      if CharacterSet.controlCharacters.contains(scalar)
        || bidiControlScalars.contains(scalar.value)
      {
        return String(format: "\\u{%04X}", scalar.value)
      }
      return String(scalar)
    }.joined()
  }
}
