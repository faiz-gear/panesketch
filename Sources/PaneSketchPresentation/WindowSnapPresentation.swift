import PaneSketchDomain

enum WindowSnapPresentation {
  static func titleKey(for action: WindowSnapAction) -> String {
    switch action {
    case .leftHalf: return "window.snap.left"
    case .rightHalf: return "window.snap.right"
    case .topLeft: return "window.snap.topLeft"
    case .topRight: return "window.snap.topRight"
    case .bottomLeft: return "window.snap.bottomLeft"
    case .bottomRight: return "window.snap.bottomRight"
    case .leftThird: return "window.snap.leftThird"
    case .centerThird: return "window.snap.centerThird"
    case .rightThird: return "window.snap.rightThird"
    case .topThird: return "window.snap.topThird"
    case .middleThird: return "window.snap.middleThird"
    case .bottomThird: return "window.snap.bottomThird"
    case .center: return "window.snap.center"
    case .fillAvailable: return "window.snap.fill"
    }
  }
}
