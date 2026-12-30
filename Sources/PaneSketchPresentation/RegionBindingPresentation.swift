import PaneSketchDomain

enum RegionBindingAction: Equatable {
  case move
  case swap
}

enum RegionBindingPresentation {
  static func action(
    for destination: RegionID, among bindings: [WindowBinding]
  ) -> RegionBindingAction {
    bindings.contains { $0.regionID == destination } ? .swap : .move
  }
}
