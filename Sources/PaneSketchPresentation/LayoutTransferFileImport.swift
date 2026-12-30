import Foundation

@MainActor
enum LayoutTransferFileImport {
  static func importLayout(from url: URL, into model: LayoutEditorModel) async {
    _ = await model.importLayoutFile(at: url)
  }
}
