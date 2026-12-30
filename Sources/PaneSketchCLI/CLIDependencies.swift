import Darwin
import Foundation
import PaneSketchApplication
import PaneSketchDomain

struct PaneSketchCLIDependencies: Sendable {
  var catalog: LayoutWorkspaceUseCases
  var commands: WindowCommandService
  var displays: any DisplayTopologyPort
  var configuration: any WindowConfigurationPort
  var permission: any AccessibilityPermissionPort
  var transferFiles: any LayoutTransferFilePort
}

enum CLIStream {
  case standardOutput
  case standardError
}

@MainActor
struct CLIIO {
  var writeOutput: (String) -> Void
  var writeError: (String) -> Void
  var readLine: () async -> String?
  var isTerminal: Bool

  static var process: Self {
    Self(
      writeOutput: { FileHandle.standardOutput.write(Data($0.utf8)) },
      writeError: { FileHandle.standardError.write(Data($0.utf8)) },
      readLine: { Swift.readLine() },
      isTerminal: isatty(STDIN_FILENO) == 1 && isatty(STDERR_FILENO) == 1)
  }
}
