import PaneSketchDomain
import SwiftUI

private func settingsString(_ key: String, locale: Locale) -> String {
  PresentationLocalization.string(key, locale: locale)
}

enum SnapDragModifierSettingsPresentation {
  static func showsRecommendedReset(for modifier: SnapDragModifier) -> Bool {
    modifier != .controlShift
  }

  static func showsCommandShiftConflict(for modifier: SnapDragModifier) -> Bool {
    modifier == .commandShift
  }
}

@MainActor
public struct PaneSketchSettingsView: View {
  @ObservedObject private var model: LayoutEditorModel
  @Environment(\.locale) private var locale
  @State private var snapZoneDrafts: [SnapZoneDraft] = []
  private let initialSnapZoneDrafts: [SnapZoneDraft]?

  public init(model: LayoutEditorModel) {
    self.init(model: model, initialSnapZoneDrafts: nil)
  }

  init(model: LayoutEditorModel, initialSnapZoneDrafts: [SnapZoneDefinition]?) {
    _model = ObservedObject(wrappedValue: model)
    self.initialSnapZoneDrafts = initialSnapZoneDrafts?.map(SnapZoneDraft.init)
  }

  public var body: some View {
    Form {
      Section {
        if model.authorization == .granted {
          Label(
            settingsString("permission.granted", locale: locale),
            systemImage: "checkmark.shield.fill"
          )
          .foregroundStyle(.green)
        } else {
          Text(settingsString("permission.enable.help", locale: locale))
            .fixedSize(horizontal: false, vertical: true)
          HStack {
            Button {
              Task { await model.requestPermission() }
            } label: {
              Text(settingsString("permission.enable", locale: locale))
            }
            .disabled(model.isBusy)
            Button {
              Task { await model.refreshPermission() }
            } label: {
              Text(settingsString("permission.checkAgain", locale: locale))
            }
            .disabled(model.isBusy)
          }
        }
      } header: {
        Text(settingsString("settings.accessibility", locale: locale))
      }

      Section {
        LabeledContent(
          settingsString("settings.previewShortcut", locale: locale), value: "⌘P")
        LabeledContent(
          settingsString("settings.applyShortcut", locale: locale), value: "⌘Return")
        LabeledContent(
          settingsString("settings.undoShortcut", locale: locale), value: "⌥⌘Z")
        Picker(
          settingsString("settings.snapDragModifier", locale: locale),
          selection: Binding(
            get: { model.snapDragModifier },
            set: { modifier in Task { await model.saveSnapDragModifier(modifier) } })
        ) {
          ForEach(SnapDragModifier.allCases, id: \.self) { modifier in
            Text(settingsString(Self.modifierKey(modifier), locale: locale)).tag(modifier)
          }
        }
        .disabled(model.isBusy)
        if SnapDragModifierSettingsPresentation.showsCommandShiftConflict(
          for: model.snapDragModifier)
        {
          Label(
            settingsString("settings.snapDragConflict.commandShift", locale: locale),
            systemImage: "exclamationmark.triangle"
          )
          .foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
        }
        if SnapDragModifierSettingsPresentation.showsRecommendedReset(for: model.snapDragModifier) {
          Button {
            Task { await model.saveSnapDragModifier(.controlShift) }
          } label: {
            Text(settingsString("settings.snapDragResetRecommended", locale: locale))
          }
          .disabled(model.isBusy)
        }
        Text(settingsString("settings.snapDragHelp", locale: locale))
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        if model.isSnapDragKeyboardControlEnabled {
          Button {
            model.disableSnapDragKeyboardControls()
          } label: {
            Text(settingsString("settings.snapKeyboardDisable", locale: locale))
          }
          .disabled(model.isBusy)
        } else {
          Text(settingsString("settings.snapKeyboardExplanation", locale: locale))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
          Button {
            model.enableSnapDragKeyboardControls()
          } label: {
            Text(settingsString("settings.snapKeyboardEnable", locale: locale))
          }
          .disabled(model.isBusy)
          if model.keyboardObservationAuthorization != .granted {
            Button {
              model.openSnapDragKeyboardSettings()
            } label: {
              Text(settingsString("settings.snapKeyboardOpenSettings", locale: locale))
            }
          }
        }
        Button {
          model.togglePaused()
        } label: {
          Label(
            settingsString(model.isPaused ? "menu.resume" : "menu.pause", locale: locale),
            systemImage: model.isPaused ? "play.fill" : "pause.fill")
        }
        .help(
          settingsString(
            PauseControlPresentation.helpKey(isPaused: model.isPaused, isBusy: model.isBusy),
            locale: locale)
        )
        .disabled(model.isBusy)
      } header: {
        Text(settingsString("settings.controls", locale: locale))
      }

      Section {
        if snapZoneDrafts.isEmpty {
          Text(settingsString("settings.snapZones.empty", locale: locale))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        ForEach($snapZoneDrafts) { $draft in
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              TextField(
                settingsString("settings.snapZones.name", locale: locale), text: $draft.name)
              Button(role: .destructive) {
                snapZoneDrafts.removeAll { $0.id == draft.id }
              } label: {
                Image(systemName: "trash")
              }
              .labelStyle(.iconOnly)
              .accessibilityLabel(settingsString("settings.snapZones.remove", locale: locale))
            }
            Picker(
              settingsString("settings.snapZones.display", locale: locale),
              selection: $draft.displayID
            ) {
              if model.topology?.displays.contains(where: { $0.id == draft.displayID }) != true {
                Text(settingsString("settings.snapZones.displayUnavailable", locale: locale))
                  .tag(draft.displayID)
              }
              ForEach(Array((model.topology?.displays ?? []).enumerated()), id: \.element.id) {
                index, display in
                Text(
                  PresentationLocalization.format(
                    "settings.snapZones.displayOption", locale: locale,
                    arguments: [
                      String(index + 1), display.name,
                      String(Int(display.usableFrame.width.rounded())),
                      String(Int(display.usableFrame.height.rounded())),
                    ]
                  )
                )
                .tag(display.id)
                .accessibilityHint(
                  "\(settingsString("settings.snapZones.displayIdentifier", locale: locale)) \(display.id)"
                )
              }
            }
            .disabled(model.topology?.displays.isEmpty != false)
            snapZoneRegionFields(
              "settings.snapZones.trigger", shortNameKey: "settings.snapZones.triggerShort",
              region: $draft.triggerRegion)
            snapZoneRegionFields(
              "settings.snapZones.target", shortNameKey: "settings.snapZones.targetShort",
              region: $draft.targetRegion)
          }
          .padding(.vertical, 5)
        }
        Button {
          let displayID = model.selectedDisplay?.id ?? "unknown-display"
          snapZoneDrafts.append(
            SnapZoneDraft(
              id: UUID().uuidString,
              name: settingsString("settings.snapZones.newName", locale: locale),
              displayID: displayID,
              triggerRegion: Rect2D(x: 0.4, y: 0.4, width: 0.2, height: 0.2),
              targetRegion: Rect2D(x: 0.15, y: 0.1, width: 0.7, height: 0.8)))
        } label: {
          Label(
            settingsString("settings.snapZones.add", locale: locale), systemImage: "plus")
        }
        .disabled(model.selectedDisplay == nil)
        Button {
          Task {
            await model.saveCustomSnapZones(snapZoneDrafts.map(\.definition))
          }
        } label: {
          Text(settingsString("settings.snapZones.save", locale: locale))
        }
        .disabled(model.isBusy)
        if model.statusKey == "status.snapZonesSaved" {
          Label(
            PresentationLocalization.format(
              model.statusKey, locale: locale, arguments: [model.statusDetail]),
            systemImage: "checkmark.circle.fill"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        } else if model.statusKey == "status.configurationError"
          || model.statusKey == "status.snapZonesConflict"
          || model.statusKey == "status.snapZonesInvalidRegion"
          || model.statusKey == "status.snapZonesInvalidDisplay"
          || model.statusKey == "status.snapZonesInvalidName"
          || model.statusKey == "status.snapZonesInvalidCount"
          || model.statusKey == "status.snapZonesInvalidIdentifier"
        {
          Label(
            settingsString(model.statusKey, locale: locale),
            systemImage: "exclamationmark.triangle"
          )
          .font(.caption)
          .foregroundStyle(.orange)
        }
      } header: {
        Text(settingsString("settings.snapZones.title", locale: locale))
      } footer: {
        Text(settingsString("settings.snapZones.help", locale: locale))
      }

      Section {
        Text(settingsString("settings.localOnly", locale: locale))
          .fixedSize(horizontal: false, vertical: true)
        Text(settingsString("settings.updatePrivacy", locale: locale))
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        if model.softwareUpdateAvailable {
          Toggle(
            settingsString("settings.automaticUpdateChecks", locale: locale),
            isOn: Binding(
              get: { model.automaticallyChecksForUpdates },
              set: { model.setAutomaticUpdateChecks($0) }))
          Button {
            model.checkForUpdates()
          } label: {
            Text(settingsString("settings.checkForUpdates", locale: locale))
          }
        } else {
          Text(settingsString("settings.updatesUnavailable", locale: locale))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      } header: {
        Text(settingsString("settings.privacy", locale: locale))
      }
    }
    .formStyle(.grouped)
    .padding(20)
    .frame(minWidth: 500, minHeight: 480)
    .onAppear { snapZoneDrafts = initialSnapZoneDrafts ?? model.snapZones.map(SnapZoneDraft.init) }
    .onChange(of: model.snapZones) { _, zones in
      snapZoneDrafts = zones.map(SnapZoneDraft.init)
    }
    .onChange(of: snapZoneDrafts) { _, _ in
      if snapZoneDrafts.map(\.definition) != model.snapZones {
        model.customSnapZonesDraftDidChange()
      }
    }
  }

  @ViewBuilder
  private func snapZoneRegionFields(
    _ titleKey: String, shortNameKey: String, region: Binding<Rect2D>
  ) -> some View {
    let shortName = settingsString(shortNameKey, locale: locale)
    VStack(alignment: .leading, spacing: 4) {
      Text(settingsString(titleKey, locale: locale)).font(.caption.weight(.semibold))
      HStack(spacing: 7) {
        snapZonePercentField("x", shortName: shortName, keyPath: \.origin.x, region: region)
        snapZonePercentField("y", shortName: shortName, keyPath: \.origin.y, region: region)
        snapZonePercentField("width", shortName: shortName, keyPath: \.size.width, region: region)
        snapZonePercentField("height", shortName: shortName, keyPath: \.size.height, region: region)
      }
    }
  }

  private func snapZonePercentField(
    _ suffix: String, shortName: String, keyPath: WritableKeyPath<Rect2D, Double>,
    region: Binding<Rect2D>
  ) -> some View {
    let percentage = Binding<Double>(
      get: { region.wrappedValue[keyPath: keyPath] * 100 },
      set: { region.wrappedValue[keyPath: keyPath] = $0 / 100 })
    return TextField(
      settingsString("settings.snapZones.field.\(suffix)", locale: locale),
      value: percentage, format: .number.precision(.fractionLength(0...2))
    )
    .textFieldStyle(.roundedBorder)
    .frame(minWidth: 62)
    .accessibilityLabel(
      "\(shortName), \(settingsString("settings.snapZones.field.\(suffix)", locale: locale))"
    )
    .overlay(alignment: .trailing) {
      Text("%")
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.trailing, 7)
        .accessibilityHidden(true)
    }
  }

  private static func modifierKey(_ modifier: SnapDragModifier) -> String {
    switch modifier {
    case .controlShift: "settings.snapModifier.controlShift"
    case .controlOption: "settings.snapModifier.controlOption"
    case .commandShift: "settings.snapModifier.commandShift"
    case .commandOption: "settings.snapModifier.commandOption"
    case .commandControl: "settings.snapModifier.commandControl"
    }
  }
}

private struct SnapZoneDraft: Equatable, Identifiable {
  var id: String
  var name: String
  var displayID: String
  var triggerRegion: Rect2D
  var targetRegion: Rect2D

  init(
    id: String, name: String, displayID: String, triggerRegion: Rect2D, targetRegion: Rect2D
  ) {
    self.id = id
    self.name = name
    self.displayID = displayID
    self.triggerRegion = triggerRegion
    self.targetRegion = targetRegion
  }

  init(_ definition: SnapZoneDefinition) {
    self.init(
      id: definition.id, name: definition.name, displayID: definition.displayID,
      triggerRegion: definition.triggerRegion, targetRegion: definition.targetRegion)
  }

  var definition: SnapZoneDefinition {
    SnapZoneDefinition(
      id: id, name: name, displayID: displayID, triggerRegion: triggerRegion,
      targetRegion: targetRegion)
  }
}
