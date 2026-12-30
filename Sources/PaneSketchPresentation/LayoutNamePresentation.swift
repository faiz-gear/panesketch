import Foundation
import PaneSketchDomain

enum LayoutNamePresentation {
  static func displayName(
    for layout: LayoutDefinition, editedName: String? = nil, locale: Locale
  ) -> String {
    let currentName = editedName ?? layout.name
    guard currentName == layout.name else { return currentName }

    let preset: LayoutDefinition
    let localizationKey: String
    switch layout.id {
    case LayoutDefinition.developerWorkspace.id:
      preset = .developerWorkspace
      localizationKey = "layout.preset.developer"
    case LayoutPresets.halfAndHalf.id:
      preset = LayoutPresets.halfAndHalf
      localizationKey = "layout.preset.halves"
    case LayoutPresets.thirds.id:
      preset = LayoutPresets.thirds
      localizationKey = "layout.preset.thirds"
    default:
      return currentName
    }
    guard currentName == preset.name else { return currentName }
    return PresentationLocalization.string(localizationKey, locale: locale)
  }
}
