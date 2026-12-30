import Darwin
import Foundation
import PaneSketchApplication
import PaneSketchDomain
import PaneSketchInfrastructure

private struct CLIPlanItem: Codable {
  var region: String
  var state: String
  var windowLabel: String?
  var originalDisplayID: String?
  var originalFrame: Rect2D?
  var target: Rect2D
  var reason: String?
  var candidateCount: Int
}

private struct CLIPlan: Codable {
  var layoutID: String
  var displayID: String
  var topologyVersion: UInt64
  var items: [CLIPlanItem]
  var unassignedWindows: [CLIUnassignedWindowItem]
}

private struct CLIUnassignedWindowItem: Codable {
  var windowLabel: String
  var reason: String
}

private struct CLIResultItem: Codable {
  var state: String
  var region: String?
  var reason: String?
  var candidateDisplays: [String]? = nil
  var candidateWindows: [String]? = nil
  var undoRecordIndex: Int? = nil
}

private struct CLIResult: Codable {
  var operationID: UUID?
  var items: [CLIResultItem]
}

private struct CLIConfigurationReport: Codable {
  var schemaVersion: Int
  var layoutCount: Int
  var workspaceCount: Int
  var snapZoneCount: Int
  var undoRecordAvailable: Bool
  var valid: Bool
}

@main
@MainActor
struct PaneSketchCLI {
  private let dependencies: PaneSketchCLIDependencies
  private let io: CLIIO

  init(dependencies: PaneSketchCLIDependencies, io: CLIIO) {
    self.dependencies = dependencies
    self.io = io
  }

  static func main() async {
    let configurationURL = ProcessInfo.processInfo.environment["PANESKETCH_CONFIG_PATH"]
      .map { URL(fileURLWithPath: $0, isDirectory: false) }
    let configuration = FileConfigurationStore(fileURL: configurationURL)
    let catalog = LayoutWorkspaceUseCases(store: configuration)
    let windows = MacAccessibilityWindowAccess()
    let displays = MacDisplayTopologyProvider()
    let commands = WindowCommandService(
      windows: windows, displays: displays, configuration: configuration,
      mutationLock: configuration)
    let dependencies = PaneSketchCLIDependencies(
      catalog: catalog, commands: commands, displays: displays,
      configuration: configuration, permission: windows,
      transferFiles: SafeLayoutTransferFileReader())
    let status = await PaneSketchCLI(dependencies: dependencies, io: .process).run(
      Array(CommandLine.arguments.dropFirst()))
    exit(status)
  }

  func run(_ arguments: [String]) async -> Int32 {
    guard let command = arguments.first else {
      write(Self.usage, to: .standardError)
      return 2
    }
    if ["--help", "-h", "help"].contains(command) {
      write(Self.usage)
      return 0
    }
    let jsonOutput = arguments.contains("--json")
    let configuration = dependencies.configuration
    let catalog = dependencies.catalog
    let displays = dependencies.displays
    let commands = dependencies.commands

    do {
      switch command {
      case "layouts" where arguments.dropFirst().first == "export":
        guard let id = Self.value(after: "--id", in: arguments),
          let output = Self.value(after: "--output", in: arguments)
        else {
          write(
            String(localized: "cli.error.transferArguments", bundle: .module), to: .standardError)
          return 2
        }
        let data = try await catalog.exportLayout(id: id)
        try data.write(to: URL(fileURLWithPath: output), options: .atomic)
        write(
          String.localizedStringWithFormat(
            String(localized: "cli.layout.exported", bundle: .module), Self.terminalSafe(id),
            Self.terminalSafe(output)))
        return 0

      case "layouts" where arguments.dropFirst().first == "import":
        guard let input = Self.value(after: "--input", in: arguments) else {
          write(
            String(localized: "cli.error.transferArguments", bundle: .module), to: .standardError)
          return 2
        }
        let inputURL = URL(fileURLWithPath: input)
        let data = try await dependencies.transferFiles.readRegularFile(
          at: inputURL, maximumBytes: 1_048_576)
        guard data.count <= 1_048_576 else {
          write(
            String(localized: "cli.error.transferTooLarge", bundle: .module), to: .standardError)
          return 2
        }
        let imported = try await catalog.importLayout(data)
        if jsonOutput {
          writeJSON(["id": imported.id, "name": imported.name] as [String: String])
        } else {
          write(
            String.localizedStringWithFormat(
              String(localized: "cli.layout.imported", bundle: .module),
              Self.terminalSafe(imported.name), Self.terminalSafe(imported.id))
          )
        }
        return 0

      case "layouts" where arguments.dropFirst().first == "list":
        let result = try await catalog.loadCatalog()
        if jsonOutput {
          writeJSON(result.layouts.map { ["id": $0.id, "name": $0.name] })
        } else {
          for layout in result.layouts {
            write("\(Self.terminalSafe(layout.id))\t\(Self.terminalSafe(layout.name))")
          }
        }
        return 0

      case "config" where arguments.dropFirst().first == "check":
        let result = try await catalog.checkConfiguration()
        if jsonOutput {
          writeJSON(
            CLIConfigurationReport(
              schemaVersion: result.schemaVersion, layoutCount: result.layoutCount,
              workspaceCount: result.workspaceCount, snapZoneCount: result.snapZoneCount,
              undoRecordAvailable: result.hasUndoRecord,
              valid: true))
        } else {
          write(
            String.localizedStringWithFormat(
              String(localized: "cli.config.valid", bundle: .module), result.schemaVersion,
              result.layoutCount, result.workspaceCount, result.snapZoneCount))
        }
        return 0

      case "plan" where arguments.dropFirst().first == "preview":
        guard await dependencies.permission.currentState() == .granted else {
          write(String(localized: "cli.error.permission", bundle: .module), to: .standardError)
          return 3
        }
        let catalogValue = try await catalog.loadCatalog()
        let (layout, bindings, requestedDisplayID, mode, workspaceSnapshot) =
          try Self.chooseTarget(arguments, catalog: catalogValue)
        let topology = try await displays.currentTopology(timeout: .seconds(2))
        let display: DisplaySnapshot?
        if let requestedDisplayID {
          display = topology.displays.first(where: { $0.id == requestedDisplayID })
        } else {
          display = topology.displays.first
        }
        guard let display else {
          let key = requestedDisplayID == nil ? "cli.error.display" : "cli.error.displayMissing"
          write(
            String(localized: String.LocalizationValue(key), bundle: .module), to: .standardError)
          return 3
        }
        let plan = try await commands.prepare(
          layout: layout, displayID: display.id, bindings: bindings, mode: mode,
          workspaceSnapshot: workspaceSnapshot)
        guard writePlan(plan, json: jsonOutput) else { return 4 }
        return 0

      case "workspace" where arguments.dropFirst().first == "apply":
        guard let id = Self.value(after: "--id", in: arguments) else {
          write(String(localized: "cli.error.workspaceID", bundle: .module), to: .standardError)
          return 2
        }
        guard await dependencies.permission.currentState() == .granted else {
          write(String(localized: "cli.error.permission", bundle: .module), to: .standardError)
          return 3
        }
        let catalogValue = try await catalog.loadCatalog()
        guard let workspace = catalogValue.workspaces.first(where: { $0.id == id }),
          let layout = catalogValue.layouts.first(where: { $0.id == workspace.layoutID })
        else {
          write(
            String(localized: "cli.error.workspaceMissing", bundle: .module), to: .standardError)
          return 2
        }
        let topology = try await displays.currentTopology(timeout: .seconds(2))
        guard topology.displays.contains(where: { $0.id == workspace.displayID }) else {
          write(String(localized: "cli.error.displayMissing", bundle: .module), to: .standardError)
          return 3
        }
        let plan = try await commands.prepare(
          layout: layout, displayID: workspace.displayID, bindings: workspace.bindings,
          mode: workspace.mode, workspaceSnapshot: workspace)
        if plan.entries.contains(where: { $0.status == .needsSelection }) {
          guard writePlan(plan, json: jsonOutput) else { return 4 }
          write(String(localized: "cli.error.ambiguous", bundle: .module), to: .standardError)
          return 3
        }
        guard arguments.contains("--confirm") else {
          guard writePlan(plan, json: jsonOutput) else { return 4 }
          if !jsonOutput { write(String(localized: "cli.preview.only", bundle: .module)) }
          return 3
        }
        guard io.isTerminal else {
          guard writePlan(plan, json: false, to: .standardError) else { return 4 }
          write(
            String(localized: "cli.error.confirmNeedsTerminal", bundle: .module), to: .standardError
          )
          return 3
        }
        guard writePlan(plan, json: jsonOutput, to: .standardError) else { return 4 }
        write(String(localized: "cli.prompt.confirmWorkspace", bundle: .module), to: .standardError)
        guard let answer = (await io.readLine())?.trimmingCharacters(in: .whitespacesAndNewlines),
          ["y", "yes"].contains(answer.lowercased())
        else {
          write(String(localized: "cli.preview.cancelled", bundle: .module), to: .standardError)
          return 3
        }
        let result = try await commands.commit(plan, confirmed: true)
        writeCommitResult(result, json: jsonOutput)
        return Self.exitCode(for: result)

      case "undo":
        guard await dependencies.permission.currentState() == .granted else {
          write(String(localized: "cli.error.permission", bundle: .module), to: .standardError)
          return 3
        }
        let displayChoices: [WindowRef: String]
        if let displayID = Self.value(after: "--display", in: arguments),
          let record = try await configuration.latestUndoRecord()
        {
          var choices: [WindowRef: String] = [:]
          for entry in record.entries { choices[entry.reference] = displayID }
          displayChoices = choices
        } else {
          displayChoices = [:]
        }
        if arguments.contains("--select-window") {
          write(
            String(localized: "cli.error.windowSelection", bundle: .module), to: .standardError)
          return 2
        }
        let interactive = arguments.contains("--interactive")
        guard !interactive || io.isTerminal else {
          write(
            String(localized: "cli.error.interactiveInput", bundle: .module), to: .standardError)
          return 2
        }
        var resolvedDisplayChoices = displayChoices
        var resolvedWindowChoices: [WindowRef: WindowRef] = [:]
        let confirming: Set<WindowRef>
        if arguments.contains("--confirm-conflicts"),
          let record = try await configuration.latestUndoRecord()
        {
          confirming = Set(record.entries.map(\.reference))
        } else {
          confirming = []
        }
        var result = try await commands.undoLatest(
          confirming: confirming, displayChoices: resolvedDisplayChoices)
        if interactive {
          let maximumInteractions = max(1, result.items.count * 2)
          for _ in 0..<maximumInteractions {
            if let needsWindow = result.items.compactMap({
              item -> (Int, WindowRef, [WindowSnapshot])? in
              if case .needsWindowSelection(let index, let reference, let candidates) = item {
                return (index, reference, candidates)
              }
              return nil
            }).first {
              let (_, reference, candidates) = needsWindow
              guard !Self.hasIndistinguishableCandidates(candidates) else {
                write(
                  String(localized: "cli.error.indistinguishableWindows", bundle: .module),
                  to: .standardError)
                break
              }
              for (index, candidate) in candidates.enumerated() {
                write(
                  "\(index) \(Self.windowCandidateLabel(candidate))",
                  to: .standardError)
              }
              write(
                String(localized: "cli.prompt.windowSelection", bundle: .module),
                to: .standardError)
              guard let answer = await io.readLine(), let selectedIndex = Int(answer),
                candidates.indices.contains(selectedIndex)
              else { break }
              resolvedWindowChoices[reference] = candidates[selectedIndex].reference
              result = try await commands.undoLatest(
                confirming: confirming,
                displayChoices: resolvedDisplayChoices, windowChoices: resolvedWindowChoices,
                recoveryRecord: result.recoveryRecord)
              continue
            }
            if let needsDisplay = result.items.compactMap({
              item -> (WindowRef, [DisplaySnapshot])? in
              if case .needsDisplaySelection(let reference, _, let candidates) = item {
                return (reference, candidates)
              }
              return nil
            }).first {
              let (reference, candidates) = needsDisplay
              for (index, candidate) in candidates.enumerated() {
                write(
                  "\(index) \(Self.terminalSafe(candidate.id)) · \(Self.terminalSafe(candidate.name))",
                  to: .standardError)
              }
              write(
                String(localized: "cli.prompt.displaySelection", bundle: .module),
                to: .standardError)
              guard let answer = await io.readLine(), let selectedIndex = Int(answer),
                candidates.indices.contains(selectedIndex)
              else { break }
              resolvedDisplayChoices[reference] = candidates[selectedIndex].id
              result = try await commands.undoLatest(
                confirming: confirming,
                displayChoices: resolvedDisplayChoices, windowChoices: resolvedWindowChoices,
                recoveryRecord: result.recoveryRecord)
              continue
            }
            break
          }
        }
        let items = result.items.map { item -> CLIResultItem in
          switch item {
          case .restored: return CLIResultItem(state: "restored", region: nil, reason: nil)
          case .notApplied: return CLIResultItem(state: "not-applied", region: nil, reason: nil)
          case .conflict(_, let current):
            return CLIResultItem(
              state: "conflict-preserved", region: nil,
              reason: String.localizedStringWithFormat(
                String(localized: "cli.undo.conflict", bundle: .module),
                Int(current.minX), Int(current.minY), Int(current.width), Int(current.height)))
          case .needsDisplaySelection(_, _, let candidates):
            return CLIResultItem(
              state: "needs-display-selection", region: nil,
              reason: String.localizedStringWithFormat(
                String(localized: "cli.undo.displaySelection", bundle: .module),
                candidates.map(\.id).joined(separator: ", ")),
              candidateDisplays: candidates.map(\.id))
          case .needsWindowSelection(let entryIndex, _, let candidates):
            let descriptions = candidates.enumerated().map { index, candidate in
              "\(index) \(Self.windowCandidateLabel(candidate))"
            }
            return CLIResultItem(
              state: "needs-window-selection", region: nil,
              reason: descriptions.joined(separator: " | "),
              candidateWindows: descriptions, undoRecordIndex: entryIndex)
          case .failed(_, let reason):
            return CLIResultItem(state: "failed", region: nil, reason: reason)
          }
        }
        let output = CLIResult(operationID: nil, items: items)
        if jsonOutput {
          writeJSON(output)
        } else {
          for item in items { write("\(item.state)\(item.reason.map { " · \($0)" } ?? "")") }
        }
        return result.items.contains {
          if case .conflict = $0 { return true }
          if case .failed = $0 { return true }
          if case .needsDisplaySelection = $0 { return true }
          if case .needsWindowSelection = $0 { return true }
          return false
        } ? 4 : 0

      default:
        write(
          String.localizedStringWithFormat(
            String(localized: "cli.error.command", bundle: .module), Self.usage),
          to: .standardError)
        return 2
      }
    } catch CLIArgumentError.targetNotFound {
      write(String(localized: "cli.error.targetMissing", bundle: .module), to: .standardError)
      return 2
    } catch LayoutTransferFileReadError.nonRegularFile {
      write(
        String(localized: "cli.error.importRegularFile", bundle: .module), to: .standardError)
      return 2
    } catch LayoutTransferFileReadError.tooLarge {
      write(
        String(localized: "cli.error.transferTooLarge", bundle: .module), to: .standardError)
      return 2
    } catch LayoutTransferFileReadError.unavailable {
      write(
        String.localizedStringWithFormat(
          String(localized: "cli.error.failure", bundle: .module),
          "layout-transfer-file-unavailable"),
        to: .standardError)
      return 4
    } catch CommandServiceError.planInvalidated {
      write(
        String.localizedStringWithFormat(
          String(localized: "cli.error.failure", bundle: .module),
          Self.errorDescription(CommandServiceError.planInvalidated)),
        to: .standardError)
      return 3
    } catch {
      write(
        String.localizedStringWithFormat(
          String(localized: "cli.error.failure", bundle: .module), Self.errorDescription(error)),
        to: .standardError)
      return 4
    }
  }

  private static func chooseTarget(
    _ arguments: [String], catalog: LayoutWorkspaceCatalog
  ) throws -> (
    LayoutDefinition, [WindowBinding], String?, WindowManagementMode, WorkspaceDefinition?
  ) {
    if let workspaceID = Self.value(after: "--workspace", in: arguments) {
      guard let workspace = catalog.workspaces.first(where: { $0.id == workspaceID }),
        let layout = catalog.layouts.first(where: { $0.id == workspace.layoutID })
      else { throw CLIArgumentError.targetNotFound }
      return (layout, workspace.bindings, workspace.displayID, workspace.mode, workspace)
    }
    if let layoutID = Self.value(after: "--layout", in: arguments),
      let layout = catalog.layouts.first(where: { $0.id == layoutID })
    {
      return (layout, [], Self.value(after: "--display", in: arguments), .floating, nil)
    }
    throw CLIArgumentError.targetNotFound
  }

  private static func value(after option: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: option), arguments.indices.contains(index + 1) else {
      return nil
    }
    return arguments[index + 1]
  }

  private static func errorDescription(_ error: Error) -> String {
    if let error = error as? CommandServiceError {
      switch error {
      case .displayNotFound: return "display-not-found"
      case .planInvalidated: return "plan-invalidated"
      case .confirmationRequired: return "confirmation-required"
      case .invalidCandidateSelection: return "invalid-candidate-selection"
      case .duplicateRegionBinding: return "duplicate-region-binding"
      case .duplicateWindowBinding: return "duplicate-window-binding"
      case .busy: return "busy"
      case .timeout: return "timeout"
      case .undoUnavailable: return "undo-unavailable"
      case .undoRecordChanged: return "undo-record-changed"
      case .invalidUndoRecord: return "undo-record-invalid"
      case .invalidTargetFrame: return "invalid-target-frame"
      case .workspaceTopologyChanged: return "workspace-topology-changed"
      case .workspaceTopologyAmbiguous: return "workspace-topology-ambiguous"
      }
    }
    if let error = error as? LayoutTransferError {
      switch error {
      case .tooLarge: return "layout-transfer-too-large"
      case .excessiveNesting: return "layout-transfer-too-deep"
      case .malformed: return "layout-transfer-malformed"
      case .unsupportedVersion(let version):
        return "layout-transfer-version-unsupported-\(version)"
      case .invalidLayout: return "layout-transfer-invalid-layout"
      }
    }
    if let error = error as? ConfigurationStoreError {
      switch error {
      case .fileTooLarge: return "configuration-too-large"
      case .excessiveNesting: return "configuration-too-deep"
      case .unsupportedVersion: return "unsupported-configuration-version"
      case .corruptConfiguration: return "configuration-corrupt"
      case .tooManyLayouts: return "too-many-layouts"
      case .tooManyWorkspaces: return "too-many-workspaces"
      case .tooManySnapZones: return "too-many-snap-zones"
      case .tooManyUndoRecords: return "too-many-undo-records"
      case .invalidLayout: return "configuration-layout-invalid"
      case .undoRecordNotFound: return "undo-record-not-found"
      case .invalidWorkspaceBindings: return "workspace-bindings-invalid"
      case .invalidWorkspaceName: return "workspace-name-invalid"
      case .cannotWrite: return "configuration-write-failed"
      case .configurationLockTimedOut: return "configuration-lock-busy"
      case .windowMutationLockTimedOut: return "window-command-busy"
      }
    }
    if let error = error as? WindowAccessPortError {
      switch error {
      case .permissionNotGranted: return "permission-required"
      case .timeout: return "window-operation-timeout"
      }
    }
    if let error = error as? MacAccessibilityError {
      switch error {
      case .invalidWindowReference: return "window-reference-invalid"
      case .attributeReadFailed: return "window-read-failed"
      case .attributeWriteFailed: return "window-write-failed"
      }
    }
    return "operation-failed"
  }

  private static func hasIndistinguishableCandidates(_ candidates: [WindowSnapshot]) -> Bool {
    for leftIndex in candidates.indices {
      for rightIndex in candidates.indices where rightIndex > leftIndex {
        let left = candidates[leftIndex]
        let right = candidates[rightIndex]
        if windowCandidateLabel(left) == windowCandidateLabel(right) {
          return true
        }
      }
    }
    return false
  }

  private static func terminalSafe(_ value: String) -> String {
    value.unicodeScalars.map { scalar in
      let scalarValue = scalar.value
      let bidirectionalControl =
        (0x202A...0x202E).contains(scalarValue)
        || (0x2066...0x2069).contains(scalarValue)
        || scalarValue == 0x200E || scalarValue == 0x200F
      let category = scalar.properties.generalCategory
      if CharacterSet.controlCharacters.contains(scalar) || bidirectionalControl
        || category == .format || category == .lineSeparator || category == .paragraphSeparator
      {
        return String(format: "\\u{%04X}", scalarValue)
      }
      return String(scalar)
    }.joined()
  }

  private static func windowCandidateLabel(_ candidate: WindowSnapshot) -> String {
    let title =
      candidate.title?.isEmpty == false
      ? candidate.title ?? candidate.reference.bundleIdentifier
      : candidate.reference.bundleIdentifier
    return
      "\(terminalSafe(title)) · \(Int(candidate.frame.minX.rounded())), \(Int(candidate.frame.minY.rounded())) · \(Int(candidate.frame.width.rounded()))×\(Int(candidate.frame.height.rounded()))"
  }

  @discardableResult
  private func writePlan(
    _ plan: WindowPlan, json: Bool, to stream: CLIStream = .standardOutput
  ) -> Bool {
    let items = plan.entries.map { entry in
      CLIPlanItem(
        region: entry.regionID.rawValue, state: entry.status.rawValue,
        windowLabel: Self.planWindowLabel(entry),
        originalDisplayID: entry.originalDisplayID,
        originalFrame: entry.originalFrame, target: entry.targetFrame,
        reason: entry.reasonCode, candidateCount: entry.candidates.count)
    }
    if json {
      writeJSON(
        CLIPlan(
          layoutID: plan.layoutID, displayID: plan.displayID, topologyVersion: plan.topologyVersion,
          items: items,
          unassignedWindows: plan.unassignedWindows.map { notice in
            CLIUnassignedWindowItem(
              windowLabel: Self.unassignedWindowLabel(notice), reason: notice.reasonCode)
          }), to: stream)
    } else {
      write(
        String.localizedStringWithFormat(
          String(localized: "cli.plan.header", bundle: .module), Self.terminalSafe(plan.layoutID),
          Self.terminalSafe(plan.displayID)), to: stream)
      for item in items {
        let frame = item.target
        let window = Self.terminalSafe(
          item.windowLabel ?? String(localized: "cli.plan.noWindow", bundle: .module))
        let origin: String
        if let original = item.originalFrame {
          let display = Self.terminalSafe(
            item.originalDisplayID
              ?? String(localized: "cli.plan.unknownDisplay", bundle: .module))
          origin = String.localizedStringWithFormat(
            String(localized: "cli.plan.origin", bundle: .module), display,
            Int(original.minX.rounded()), Int(original.minY.rounded()),
            Int(original.width.rounded()), Int(original.height.rounded()))
        } else {
          origin = String(localized: "cli.plan.unknownOrigin", bundle: .module)
        }
        let target = String.localizedStringWithFormat(
          String(localized: "cli.plan.target", bundle: .module),
          Int(frame.minX.rounded()), Int(frame.minY.rounded()),
          Int(frame.width.rounded()), Int(frame.height.rounded()))
        let reason =
          item.reason.map {
            String.localizedStringWithFormat(
              String(localized: "cli.reason", bundle: .module), Self.terminalSafe($0))
          } ?? ""
        write(
          String.localizedStringWithFormat(
            String(localized: "cli.plan.item", bundle: .module), Self.terminalSafe(item.region),
            item.state, window, origin, target, reason), to: stream)
      }
      if !plan.unassignedWindows.isEmpty {
        write(String(localized: "cli.plan.leftInPlaceHeader", bundle: .module), to: stream)
        for notice in plan.unassignedWindows {
          write(
            String.localizedStringWithFormat(
              String(localized: "cli.plan.leftInPlaceItem", bundle: .module),
              Self.terminalSafe(Self.unassignedWindowLabel(notice)),
              Self.leftInPlaceReason(notice.reasonCode)), to: stream)
        }
      }
    }
    return true
  }

  private static func planWindowLabel(_ entry: WindowPlanEntry) -> String? {
    guard let reference = entry.reference else { return nil }
    let bundle = reference.bundleIdentifier
    guard let title = entry.windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
      !title.isEmpty
    else { return bundle }
    return "\(title) · \(bundle)"
  }

  private static func unassignedWindowLabel(_ notice: UnassignedWindowNotice) -> String {
    guard let title = notice.windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
      !title.isEmpty
    else { return notice.reference.bundleIdentifier }
    return "\(title) · \(notice.reference.bundleIdentifier)"
  }

  private static func leftInPlaceReason(_ code: String) -> String {
    let key: String
    switch code {
    case "workspace-excluded": key = "cli.plan.reason.excluded"
    case "no-free-region": key = "cli.plan.reason.noFreeRegion"
    case "ambiguous-window-reference": key = "cli.plan.reason.ambiguousReference"
    default: return terminalSafe(code)
    }
    return String(localized: String.LocalizationValue(key), bundle: .module)
  }

  private func writeCommitResult(_ result: CommitResult, json: Bool) {
    let items = result.items.map { item -> CLIResultItem in
      switch item {
      case .succeeded: return CLIResultItem(state: "succeeded", region: nil, reason: nil)
      case .skipped(let region, let reason):
        return CLIResultItem(state: "skipped", region: region.rawValue, reason: reason)
      case .failed(_, let reason, _):
        return CLIResultItem(state: "failed", region: nil, reason: reason)
      case .needsSelection(let region, let candidates):
        return CLIResultItem(
          state: "needs-selection (\(candidates.count))", region: region.rawValue, reason: nil)
      }
    }
    let output = CLIResult(operationID: result.operationID, items: items)
    if json {
      writeJSON(output)
    } else {
      for item in items {
        write(
          "\(Self.terminalSafe(item.region ?? "window"))\t\(item.state)"
            + "\(item.reason.map { " · \(Self.terminalSafe($0))" } ?? "")")
      }
    }
  }

  private static func exitCode(for result: CommitResult) -> Int32 {
    if result.wasInvalidated
      || result.items.contains(where: {
        if case .needsSelection = $0 { return true }
        return false
      })
    {
      return 3
    }
    if result.items.contains(where: {
      if case .failed = $0 { return true }
      return false
    }) {
      return 4
    }
    return result.items.contains(where: {
      if case .succeeded = $0 { return true }
      return false
    }) ? 0 : 3
  }

  private func writeJSON<T: Encodable>(_ value: T, to stream: CLIStream = .standardOutput) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
    do {
      let data = try encoder.encode(value)
      let encoded = String(decoding: data, as: UTF8.self)
      write(Self.escapeJSONFormatControls(encoded), to: stream)
    } catch {
      write("Could not encode JSON output: \(error)", to: .standardError)
    }
  }

  private static func escapeJSONFormatControls(_ json: String) -> String {
    var escaped = String()
    var insideString = false
    var escapedCharacter = false
    for scalar in json.unicodeScalars {
      if insideString {
        if escapedCharacter {
          escaped.unicodeScalars.append(scalar)
          escapedCharacter = false
          continue
        }
        if scalar.value == 0x5C {
          escaped.unicodeScalars.append(scalar)
          escapedCharacter = true
          continue
        }
        if scalar.value == 0x22 {
          escaped.unicodeScalars.append(scalar)
          insideString = false
          continue
        }
      } else if scalar.value == 0x22 {
        escaped.unicodeScalars.append(scalar)
        insideString = true
        continue
      }

      guard insideString else {
        escaped.unicodeScalars.append(scalar)
        continue
      }
      let category = scalar.properties.generalCategory
      let shouldEscape =
        CharacterSet.controlCharacters.contains(scalar)
        || category == .format || category == .lineSeparator || category == .paragraphSeparator
      guard shouldEscape else {
        escaped.unicodeScalars.append(scalar)
        continue
      }
      for codeUnit in scalar.utf16 {
        escaped += String(format: "\\u%04X", Int(codeUnit))
      }
    }
    return escaped
  }

  private func write(_ text: String, to stream: CLIStream = .standardOutput) {
    switch stream {
    case .standardOutput: io.writeOutput(text + "\n")
    case .standardError: io.writeError(text + "\n")
    }
  }

  private static var usage: String { String(localized: "cli.usage", bundle: .module) }
}

private enum CLIArgumentError: Error {
  case targetNotFound
}
