import Foundation

public enum PaneSketchExternalCommand: Equatable, Sendable {
  case previewLayout(String)
  case previewWorkspace(String)

  /// Returns the exact safe URL that the GUI preview handler accepts.
  public var previewURL: URL? {
    let kind: String
    let identifier: String
    switch self {
    case .previewLayout(let value):
      kind = "layout"
      identifier = value
    case .previewWorkspace(let value):
      kind = "workspace"
      identifier = value
    }
    guard PaneSketchExternalCommandParser.isSafeIdentifier(identifier) else { return nil }
    var components = URLComponents()
    components.scheme = "panesketch"
    components.host = "preview"
    components.percentEncodedPath =
      "/\(kind)/\(PaneSketchExternalCommandParser.encodePathSegment(identifier))"
    guard let url = components.url,
      (try? PaneSketchExternalCommandParser.parse(url)) == self
    else { return nil }
    return url
  }
}

public enum PaneSketchExternalCommandError: Error, Equatable, Sendable {
  case unsupportedURL
}

/// Parses the deliberately small, non-mutating URL surface exposed by PaneSketch.
public enum PaneSketchExternalCommandParser {
  public static func isSafeIdentifier(_ identifier: String) -> Bool {
    guard !identifier.isEmpty, identifier.count <= 128, identifier != ".", identifier != "..",
      !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return false }
    let pathComponents = identifier.split(whereSeparator: { $0 == "/" || $0 == "\\" })
    return identifier.unicodeScalars.allSatisfy { scalar in
      switch scalar.properties.generalCategory {
      case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned:
        return false
      default:
        return true
      }
    } && pathComponents.allSatisfy { $0 != "." && $0 != ".." }
  }

  public static func parse(_ url: URL) throws -> PaneSketchExternalCommand {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme?.lowercased() == "panesketch",
      components.host?.lowercased() == "preview",
      components.user == nil, components.password == nil, components.port == nil,
      components.query == nil, components.fragment == nil
    else { throw PaneSketchExternalCommandError.unsupportedURL }

    let encodedPath = components.percentEncodedPath
    guard encodedPath.hasPrefix("/") else {
      throw PaneSketchExternalCommandError.unsupportedURL
    }
    let encodedSegments = encodedPath.dropFirst().split(
      separator: "/", omittingEmptySubsequences: false)
    guard encodedSegments.count == 2, encodedSegments.allSatisfy({ !$0.isEmpty }) else {
      throw PaneSketchExternalCommandError.unsupportedURL
    }
    let path = encodedSegments.compactMap { String($0).removingPercentEncoding }
    guard path.count == 2, let identifier = path.last, isSafeIdentifier(identifier)
    else { throw PaneSketchExternalCommandError.unsupportedURL }

    switch path[0] {
    case "layout": return .previewLayout(identifier)
    case "workspace": return .previewWorkspace(identifier)
    default: throw PaneSketchExternalCommandError.unsupportedURL
    }
  }

  fileprivate static func encodePathSegment(_ value: String) -> String {
    value.utf8.map { byte in
      switch byte {
      case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E:
        return String(UnicodeScalar(byte))
      default:
        return String(format: "%%%02X", Int(byte))
      }
    }.joined()
  }
}
