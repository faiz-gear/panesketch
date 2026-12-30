import Foundation

@MainActor
enum LayoutTransferFileImport {
  static func importLayout(from url: URL, into model: LayoutEditorModel) async {
    let didStartAccessing = url.startAccessingSecurityScopedResource()
    defer {
      if didStartAccessing { url.stopAccessingSecurityScopedResource() }
    }
    _ = await model.importLayoutFile(at: url)
  }
}
