import Foundation
import PaneSketchDomain

public enum CommandServiceError: Error, Equatable, Sendable {
  case displayNotFound
  case planInvalidated
  case confirmationRequired
  case invalidCandidateSelection(RegionID, WindowRef)
  case duplicateRegionBinding(RegionID)
  case duplicateWindowBinding(WindowRef)
  case busy
  case timeout
  case undoUnavailable
  case undoRecordChanged
  case invalidUndoRecord
  case invalidTargetFrame
  case workspaceTopologyChanged
  case workspaceTopologyAmbiguous
}

public enum CommitItemResult: Equatable, Sendable {
  case succeeded(WindowRef, actual: Rect2D)
  case skipped(RegionID, reason: String)
  case failed(WindowRef, reason: String, actual: Rect2D?)
  case needsSelection(RegionID, [WindowRef])
}

public struct CommitResult: Sendable {
  public var operationID: UUID
  public var items: [CommitItemResult]
  public var undoRecord: UndoRecord?
  public var wasInvalidated: Bool

  public init(
    operationID: UUID, items: [CommitItemResult], undoRecord: UndoRecord?,
    wasInvalidated: Bool = false
  ) {
    self.operationID = operationID
    self.items = items
    self.undoRecord = undoRecord
    self.wasInvalidated = wasInvalidated
  }
}

public enum UndoItemResult: Equatable, Sendable {
  case restored(WindowRef)
  case notApplied(WindowRef)
  case conflict(WindowRef, current: Rect2D)
  case needsWindowSelection(entryIndex: Int, reference: WindowRef, candidates: [WindowSnapshot])
  case needsDisplaySelection(WindowRef, originalFrame: Rect2D, candidates: [DisplaySnapshot])
  case failed(WindowRef, reason: String)
}

public struct UndoResult: Sendable {
  public var items: [UndoItemResult]
  public var recoveryRecord: UndoRecord?

  public init(items: [UndoItemResult], recoveryRecord: UndoRecord? = nil) {
    self.items = items
    self.recoveryRecord = recoveryRecord
  }
}

public actor WindowCommandService {
  private let windows: any WindowAccessPort
  private let displays: any DisplayTopologyPort
  private let configuration: any WindowConfigurationPort
  private let mutationLock: any WindowMutationLockPort
  private let timeout: Duration
  private let gate = AsyncCommandGate(maximumWaiters: 64)

  public init(
    windows: any WindowAccessPort,
    displays: any DisplayTopologyPort,
    configuration: any WindowConfigurationPort,
    mutationLock: any WindowMutationLockPort,
    timeout: Duration = .milliseconds(600)
  ) {
    self.windows = windows
    self.displays = displays
    self.configuration = configuration
    self.mutationLock = mutationLock
    self.timeout = timeout
  }

  /// Resolves a saved workspace display against the current topology. A shape match is a
  /// conservative guard and never establishes physical identity by itself. Legacy workspaces
  /// without a saved shape retain their opaque display identifier for explicit manual preview.
  public static func resolveWorkspaceDisplayID(
    _ workspace: WorkspaceDefinition, in topology: DisplayTopology
  ) throws -> String {
    guard let savedShape = workspace.displayTopologyShape else { return workspace.displayID }
    switch savedShape.match(current: topology) {
    case .uniqueMatch(let mappings):
      let targetMappings = mappings.filter { $0.savedDisplayID == workspace.displayID }
      guard targetMappings.count == 1, let mapping = targetMappings.first else {
        throw CommandServiceError.workspaceTopologyChanged
      }
      return mapping.currentDisplayID
    case .ambiguous:
      throw CommandServiceError.workspaceTopologyAmbiguous
    case .unknown:
      throw CommandServiceError.workspaceTopologyChanged
    }
  }

  /// Rebuilds a plan from live topology and windows. Candidate selections are references the user
  /// chose from an earlier needsSelection result. They are accepted only if they still satisfy the
  /// binding rule in the fresh enumeration.
  public func prepare(
    layout: LayoutDefinition, displayID: String, bindings: [WindowBinding],
    selections: [RegionID: WindowRef] = [:],
    mode: WindowManagementMode = .floating,
    workspaceSnapshot: WorkspaceDefinition? = nil, exclusionRules: [WindowMatchRule] = [],
    additionalExclusionRules: [WindowMatchRule] = [], workspaceDisplayChoice: String? = nil,
    workspaceDisplayChoiceTopologyVersion: UInt64? = nil
  ) async throws -> WindowPlan {
    let topology = try await displays.currentTopology(timeout: timeout)
    if let workspaceDisplayChoice {
      guard workspaceSnapshot != nil, workspaceDisplayChoice == displayID,
        workspaceDisplayChoiceTopologyVersion == topology.version,
        topology.displays.contains(where: { $0.id == workspaceDisplayChoice })
      else { throw CommandServiceError.planInvalidated }
    } else if workspaceDisplayChoiceTopologyVersion != nil {
      throw CommandServiceError.planInvalidated
    }
    if let workspaceSnapshot {
      if workspaceDisplayChoice == nil {
        guard try Self.resolveWorkspaceDisplayID(workspaceSnapshot, in: topology) == displayID
        else {
          throw CommandServiceError.planInvalidated
        }
      }
    }
    let validatedWorkspace = try await validateWorkspaceForPlan(
      workspaceSnapshot, layout: layout, displayID: displayID, bindings: bindings, mode: mode,
      workspaceDisplayChoice: workspaceDisplayChoice)
    guard let display = topology.displays.first(where: { $0.id == displayID }) else {
      throw CommandServiceError.displayNotFound
    }
    let snapshots = try await windows.listWindows(timeout: timeout)
    let ambiguousReferences = Self.ambiguousReferences(in: snapshots)
    let uniqueSnapshots = Self.uniqueSnapshots(snapshots, excluding: ambiguousReferences)
    let effectiveExclusionRules =
      (validatedWorkspace?.exclusionRules ?? exclusionRules) + additionalExclusionRules
    let allExclusionRules =
      effectiveExclusionRules + bindings.filter { $0.rule.isExcluded }.map(\.rule)
    let transientlyExcludedWindows = uniqueSnapshots.filter { window in
      window.isStandardWindow && window.isVisible
        && additionalExclusionRules.contains {
          $0.isExcluded && $0.matchesIgnoringExclusion(window)
        }
    }
    let managedReferences = Set(
      WorkspaceModePolicy.managedWindows(
        mode: mode, windows: uniqueSnapshots, bindings: bindings,
        exclusionRules: effectiveExclusionRules
      )
      .map(\.reference))
    let resolved = try LayoutResolver.resolve(layout, in: display.usableFrame)
    var effectiveBindings = bindings
    var unassignedWindows: [UnassignedWindowNotice] = []
    if mode == .tiling {
      let positiveBindings = bindings.filter { !$0.rule.isExcluded }
      let activePositiveBindings = positiveBindings.filter { binding in
        let matching = uniqueSnapshots.filter(binding.rule.matchesIgnoringExclusion)
        return matching.isEmpty
          || matching.contains { !Self.isWorkspaceExcluded($0, by: allExclusionRules) }
      }
      effectiveBindings = activePositiveBindings
      let occupiedRegions = Set(activePositiveBindings.map(\.regionID)).union(
        resolved.filter { region in
          transientlyExcludedWindows.contains {
            Self.intersectionArea(region.frame, $0.frame) > 0
          }
        }.map(\.id))
      let reservedWindows = Set(
        activePositiveBindings.flatMap { binding in
          uniqueSnapshots.filter(binding.rule.matchesIgnoringExclusion)
            .filter { !Self.isWorkspaceExcluded($0, by: allExclusionRules) }
            .map(\.reference)
        })
      let windowsOnDisplay = uniqueSnapshots.filter { window in
        display.usableFrame.contains(
          Point2D(
            x: window.frame.minX + window.frame.width / 2,
            y: window.frame.minY + window.frame.height / 2))
      }
      let excludedWindows = windowsOnDisplay.filter { window in
        window.isStandardWindow && window.isVisible
          && Self.isWorkspaceExcluded(window, by: allExclusionRules)
      }
      let tilingCandidates = WorkspaceModePolicy.managedWindows(
        mode: mode, windows: windowsOnDisplay, bindings: bindings,
        exclusionRules: effectiveExclusionRules
      ).filter { window in
        window.isMovable && window.isResizable && !window.isFullScreen
          && window.frame.isFiniteAndValid && window.frame.width > 0 && window.frame.height > 0
      }
      let assignments = TilingAssignmentPlanner.assign(
        regions: resolved, windows: tilingCandidates,
        reservedRegions: occupiedRegions, reservedWindows: reservedWindows)
      let assignedReferences = Set(assignments.map(\.windowReference))
      let ambiguousWindows = Self.ambiguousReferenceNotices(
        in: snapshots, on: display.usableFrame, ambiguousReferences: ambiguousReferences)
      unassignedWindows =
        ambiguousWindows
        + excludedWindows.map { window in
          UnassignedWindowNotice(
            reference: window.reference, reasonCode: "workspace-excluded",
            windowRole: window.role, windowTitle: window.title)
        }
        + tilingCandidates.filter { window in
          !reservedWindows.contains(window.reference)
            && !assignedReferences.contains(window.reference)
        }.map { window in
          UnassignedWindowNotice(
            reference: window.reference, reasonCode: "no-free-region",
            windowRole: window.role, windowTitle: window.title)
        }
      unassignedWindows.sort(by: Self.unassignedWindowNoticeIsLess)
      effectiveBindings += assignments.map { assignment in
        WindowBinding(
          regionID: assignment.regionID,
          rule: WindowMatchRule(explicitReference: assignment.windowReference))
      }
    }
    var bindingMap: [RegionID: WindowMatchRule] = [:]
    for binding in effectiveBindings {
      guard bindingMap[binding.regionID] == nil else {
        throw CommandServiceError.duplicateRegionBinding(binding.regionID)
      }
      bindingMap[binding.regionID] = binding.rule
    }

    var entries = try resolved.map { region -> WindowPlanEntry in
      guard let rule = bindingMap[region.id] else {
        return WindowPlanEntry(
          regionID: region.id, reference: nil, originalFrame: nil, targetFrame: region.frame,
          status: .skipped, reasonCode: "unbound-region")
      }
      let matchingSnapshots = uniqueSnapshots.filter(rule.matchesIgnoringExclusion)
      let unexcludedMatches = matchingSnapshots.filter {
        !Self.isWorkspaceExcluded($0, by: allExclusionRules)
      }
      let hasAmbiguousMatch = snapshots.contains { snapshot in
        ambiguousReferences.contains(snapshot.reference)
          && rule.matchesIgnoringExclusion(snapshot)
          && !Self.isWorkspaceExcluded(snapshot, by: allExclusionRules)
      }
      if !rule.isExcluded && unexcludedMatches.isEmpty && hasAmbiguousMatch {
        return WindowPlanEntry(
          regionID: region.id, reference: rule.explicitReference, originalFrame: nil,
          targetFrame: region.frame, status: .skipped,
          reasonCode: "ambiguous-window-reference")
      }
      if !rule.isExcluded && !matchingSnapshots.isEmpty && unexcludedMatches.isEmpty {
        let onlyExcluded = matchingSnapshots.count == 1 ? matchingSnapshots.first : nil
        return WindowPlanEntry(
          regionID: region.id, reference: onlyExcluded?.reference,
          originalFrame: onlyExcluded?.frame, targetFrame: region.frame, status: .skipped,
          reasonCode: "workspace-excluded", windowRole: onlyExcluded?.role,
          windowTitle: onlyExcluded?.title)
      }
      let match = WindowMatcher.match(rule, among: unexcludedMatches)
      let resolvedMatch: WindowMatchResult
      if let selected = selections[region.id] {
        switch match {
        case .selected(let reference) where reference == selected:
          resolvedMatch = .selected(selected)
        case .needsSelection(let candidates) where candidates.contains(selected):
          resolvedMatch = .selected(selected)
        default:
          throw CommandServiceError.invalidCandidateSelection(region.id, selected)
        }
      } else {
        resolvedMatch = match
      }

      switch resolvedMatch {
      case .selected(let reference):
        guard let snapshot = uniqueSnapshots.first(where: { $0.reference == reference }) else {
          return WindowPlanEntry(
            regionID: region.id, reference: nil, originalFrame: nil, targetFrame: region.frame,
            status: .skipped, reasonCode: "window-disappeared")
        }
        guard snapshot.isVisible else {
          return WindowPlanEntry(
            regionID: region.id, reference: reference, originalFrame: snapshot.frame,
            targetFrame: region.frame, status: .skipped, reasonCode: "window-not-visible")
        }
        if Self.isWorkspaceExcluded(snapshot, by: allExclusionRules) {
          return WindowPlanEntry(
            regionID: region.id, reference: reference, originalFrame: snapshot.frame,
            targetFrame: region.frame, status: .skipped, reasonCode: "workspace-excluded",
            windowRole: snapshot.role, windowTitle: snapshot.title)
        }
        if mode != .floating && !managedReferences.contains(reference) {
          let sourceDisplay = Self.sourceDisplay(for: snapshot.frame, in: topology.displays)
          return WindowPlanEntry(
            regionID: region.id, reference: reference, originalFrame: snapshot.frame,
            targetFrame: region.frame, status: .skipped, reasonCode: "mode-excluded",
            originalDisplayID: sourceDisplay?.id,
            originalDisplayUsableFrame: sourceDisplay?.usableFrame,
            windowRole: snapshot.role, windowTitle: snapshot.title)
        }
        guard snapshot.isResizable, snapshot.isMovable, !snapshot.isFullScreen else {
          return WindowPlanEntry(
            regionID: region.id, reference: reference, originalFrame: snapshot.frame,
            targetFrame: region.frame, status: .skipped, reasonCode: "window-not-adjustable")
        }
        if snapshot.frame.approximatelyEquals(region.frame, tolerance: 1) {
          return WindowPlanEntry(
            regionID: region.id, reference: reference, originalFrame: snapshot.frame,
            targetFrame: region.frame, status: .skipped, reasonCode: "already-at-target",
            windowRole: snapshot.role, windowTitle: snapshot.title)
        }
        let originalDisplay = Self.sourceDisplay(for: snapshot.frame, in: topology.displays)
        return WindowPlanEntry(
          regionID: region.id, reference: reference, originalFrame: snapshot.frame,
          targetFrame: region.frame, status: .pending, originalDisplayID: originalDisplay?.id,
          originalDisplayUsableFrame: originalDisplay?.usableFrame,
          windowRole: snapshot.role, windowTitle: snapshot.title)
      case .needsSelection(let candidates):
        return WindowPlanEntry(
          regionID: region.id, reference: nil, originalFrame: nil, targetFrame: region.frame,
          status: .needsSelection, reasonCode: "ambiguous-match", candidates: candidates)
      case .notFound:
        return WindowPlanEntry(
          regionID: region.id, reference: nil, originalFrame: nil, targetFrame: region.frame,
          status: .skipped, reasonCode: "no-window-match")
      case .excluded:
        return WindowPlanEntry(
          regionID: region.id, reference: nil, originalFrame: nil, targetFrame: region.frame,
          status: .skipped, reasonCode: "excluded")
      }
    }

    for index in entries.indices where entries[index].status == .pending {
      let targetFrame = entries[index].targetFrame
      if transientlyExcludedWindows.contains(where: {
        Self.intersectionArea(targetFrame, $0.frame) > 0
      }) {
        entries[index].status = .skipped
        entries[index].reasonCode = "manual-window-occupies-target"
      }
    }

    var references: Set<WindowRef> = []
    for entry in entries where entry.status == .pending {
      guard let reference = entry.reference else { continue }
      guard references.insert(reference).inserted else {
        throw CommandServiceError.duplicateWindowBinding(reference)
      }
    }
    return WindowPlan(
      layoutID: layout.id, displayID: displayID, topologyVersion: topology.version,
      entries: entries, displayUsableFrame: display.usableFrame,
      unassignedWindows: unassignedWindows,
      workspaceSnapshot: validatedWorkspace,
      layoutSnapshot: validatedWorkspace == nil ? nil : layout,
      automaticReflowEligible: workspaceDisplayChoice == nil
        && validatedWorkspace?.displayTopologyShape != nil
        && validatedWorkspace?.automaticReflowEnabled == true
    )
  }

  private func validateWorkspaceForPlan(
    _ snapshot: WorkspaceDefinition?, layout: LayoutDefinition, displayID: String,
    bindings: [WindowBinding], mode: WindowManagementMode, workspaceDisplayChoice: String?
  ) async throws -> WorkspaceDefinition? {
    guard let snapshot else { return nil }
    guard snapshot.layoutID == layout.id,
      (snapshot.displayID == displayID || snapshot.displayTopologyShape != nil
        || workspaceDisplayChoice == displayID),
      sameBindings(snapshot.bindings, bindings), snapshot.mode == mode,
      let storedWorkspace = try await configuration.allWorkspaces().first(where: {
        $0.id == snapshot.id
      }), sameWorkspaceInputs(storedWorkspace, snapshot),
      let storedLayout = try await configuration.allLayouts().first(where: {
        $0.id == snapshot.layoutID
      }), storedLayout == layout
    else { throw CommandServiceError.planInvalidated }
    return snapshot
  }

  private func validateWorkspaceSnapshot(for plan: WindowPlan) async throws {
    guard let snapshot = plan.workspaceSnapshot else { return }
    guard let layoutSnapshot = plan.layoutSnapshot,
      let storedWorkspace = try await configuration.allWorkspaces().first(where: {
        $0.id == snapshot.id
      }), sameWorkspaceInputs(storedWorkspace, snapshot),
      let storedLayout = try await configuration.allLayouts().first(where: {
        $0.id == snapshot.layoutID
      }), storedLayout == layoutSnapshot
    else { throw CommandServiceError.planInvalidated }
  }

  private func sameWorkspaceInputs(
    _ lhs: WorkspaceDefinition, _ rhs: WorkspaceDefinition
  ) -> Bool {
    lhs.id == rhs.id && lhs.layoutID == rhs.layoutID && lhs.displayID == rhs.displayID
      && lhs.displayTopologyShape == rhs.displayTopologyShape
      && sameBindings(lhs.bindings, rhs.bindings) && lhs.exclusionRules == rhs.exclusionRules
      && lhs.mode == rhs.mode
      && lhs.automaticReflowEnabled == rhs.automaticReflowEnabled
  }

  private func sameBindings(_ lhs: [WindowBinding], _ rhs: [WindowBinding]) -> Bool {
    let sortedLeft = lhs.sorted { $0.regionID.rawValue < $1.regionID.rawValue }
    let sortedRight = rhs.sorted { $0.regionID.rawValue < $1.regionID.rawValue }
    return sortedLeft == sortedRight
  }

  public func commit(_ plan: WindowPlan, confirmed: Bool) async throws -> CommitResult {
    try await mutationLock.withWindowMutationLock(timeout: timeout) { [self] in
      try await gate.withLock { [self] in
        let actionable = plan.entries.filter { $0.status == .pending }
        guard Self.hasUniqueActionableReferences(actionable),
          actionable.allSatisfy({ $0.reference != nil && $0.originalFrame != nil })
        else { throw CommandServiceError.planInvalidated }
        if actionable.count > 1 && !confirmed { throw CommandServiceError.confirmationRequired }
        try await validateWorkspaceSnapshot(for: plan)
        let commitDisplay = try await validateTopology(for: plan)
        guard
          plan.displayUsableFrame?.approximatelyEquals(
            commitDisplay.usableFrame, tolerance: 1) == true,
          actionable.allSatisfy({
            Self.isValidTargetFrame($0.targetFrame, within: commitDisplay.usableFrame)
          })
        else { throw CommandServiceError.planInvalidated }
        try await validateOriginalFrames(actionable)

        var results = plan.entries.compactMap { entry -> CommitItemResult? in
          if entry.status == .needsSelection {
            return .needsSelection(entry.regionID, entry.candidates)
          }
          if entry.status == .skipped {
            return .skipped(entry.regionID, reason: entry.reasonCode ?? "skipped")
          }
          return nil
        }
        guard !actionable.isEmpty else {
          return CommitResult(operationID: plan.id, items: results, undoRecord: nil)
        }

        var record = UndoRecord(
          operationID: plan.id,
          entries: actionable.compactMap { entry in
            guard let reference = entry.reference, let before = entry.originalFrame else {
              return nil
            }
            return UndoEntry(
              reference: reference, before: before, expectedAfter: entry.targetFrame,
              verification: .planned, displayID: entry.originalDisplayID,
              displayUsableFrame: entry.originalDisplayUsableFrame,
              windowRole: entry.windowRole, windowTitle: entry.windowTitle)
          })
        guard !record.entries.isEmpty else {
          return CommitResult(operationID: plan.id, items: results, undoRecord: nil)
        }
        try await configuration.saveUndoRecord(record)

        var wasInvalidated = false
        for (index, entry) in actionable.enumerated() {
          if Task.isCancelled {
            Self.removeJournalEntries(for: actionable[index...], from: &record)
            await persistUndoRecord(record, for: entry.reference, actual: nil, results: &results)
            Self.appendSkippedEntries(actionable[index...], reason: "cancelled", to: &results)
            break
          }
          guard let reference = entry.reference, let originalFrame = entry.originalFrame else {
            results.append(.skipped(entry.regionID, reason: "invalid-plan-entry"))
            continue
          }
          do {
            try Task.checkCancellation()
            try await validateTopology(for: plan)
            guard let current = try await windows.readWindow(reference, timeout: timeout),
              current.reference == reference, current.isStandardWindow, current.isVisible,
              current.isMovable,
              current.isResizable, !current.isFullScreen,
              current.frame.approximatelyEquals(originalFrame, tolerance: 1)
            else {
              wasInvalidated = true
              results.append(.skipped(entry.regionID, reason: "plan-invalidated"))
              Self.removeJournalEntries(for: actionable[index...], from: &record)
              await persistUndoRecord(
                record, for: reference, actual: nil, results: &results)
              Self.appendInvalidatedEntries(actionable.dropFirst(index + 1), to: &results)
              break
            }

            guard let journalIndex = record.entries.firstIndex(where: { $0.reference == reference })
            else {
              results.append(
                .failed(reference, reason: "undo-journal-entry-missing", actual: current.frame))
              Self.appendInvalidatedEntries(actionable.dropFirst(index + 1), to: &results)
              break
            }
            record.entries[journalIndex].verification = .pending
            do {
              try await configuration.updateUndoRecord(record)
            } catch {
              results.append(
                .failed(reference, reason: "undo-journal-update-failed", actual: current.frame))
              Self.appendInvalidatedEntries(actionable.dropFirst(index + 1), to: &results)
              break
            }
            try await windows.writeFrame(entry.targetFrame, to: reference, timeout: timeout)
            guard let readBack = try await windows.readWindow(reference, timeout: timeout) else {
              results.append(.failed(reference, reason: "readback-unavailable", actual: nil))
              if let journalIndex = record.entries.firstIndex(where: { $0.reference == reference })
              {
                record.entries[journalIndex].verification = .unknown
                await persistUndoRecord(
                  record, for: reference, actual: nil, results: &results)
              }
              Self.removeJournalEntries(for: actionable.dropFirst(index + 1), from: &record)
              await persistUndoRecord(
                record, for: reference, actual: nil, results: &results)
              Self.appendInvalidatedEntries(actionable.dropFirst(index + 1), to: &results)
              break
            }
            if let journalIndex = record.entries.firstIndex(where: { $0.reference == reference }) {
              if readBack.frame.approximatelyEquals(originalFrame, tolerance: 0.1) {
                record.entries.remove(at: journalIndex)
              } else {
                record.entries[journalIndex].expectedAfter = readBack.frame
                record.entries[journalIndex].verification = .confirmed
              }
              do {
                try await configuration.updateUndoRecord(record)
              } catch {
                results.append(
                  .failed(reference, reason: "undo-journal-update-failed", actual: readBack.frame))
                Self.appendInvalidatedEntries(actionable.dropFirst(index + 1), to: &results)
                break
              }
            }
            if readBack.frame.approximatelyEquals(entry.targetFrame, tolerance: 1) {
              results.append(.succeeded(reference, actual: readBack.frame))
            } else {
              results.append(
                .failed(reference, reason: "readback-mismatch", actual: readBack.frame))
            }
            if Task.isCancelled {
              Self.removeJournalEntries(for: actionable.dropFirst(index + 1), from: &record)
              await persistUndoRecord(
                record, for: reference, actual: readBack.frame, results: &results)
              Self.appendSkippedEntries(
                actionable.dropFirst(index + 1), reason: "cancelled", to: &results)
              break
            }
          } catch {
            if let serviceError = error as? CommandServiceError, serviceError == .planInvalidated {
              wasInvalidated = true
              results.append(.skipped(entry.regionID, reason: "plan-invalidated"))
              Self.removeJournalEntries(for: actionable[index...], from: &record)
              await persistUndoRecord(
                record, for: reference, actual: nil, results: &results)
              Self.appendInvalidatedEntries(actionable.dropFirst(index + 1), to: &results)
              break
            }

            let reason = Self.errorCode(error)
            var actual: Rect2D?
            do {
              if let readBack = try await windows.readWindow(reference, timeout: timeout) {
                actual = readBack.frame
                if readBack.frame.approximatelyEquals(originalFrame, tolerance: 0.1) {
                  record.entries.removeAll { $0.reference == reference }
                } else {
                  if let journalIndex = record.entries.firstIndex(where: {
                    $0.reference == reference
                  }
                  ) {
                    record.entries[journalIndex].expectedAfter = readBack.frame
                    record.entries[journalIndex].verification = .confirmed
                  }
                }
                do {
                  try await configuration.updateUndoRecord(record)
                } catch {
                  results.append(
                    .failed(reference, reason: "undo-journal-update-failed", actual: actual))
                  Self.appendInvalidatedEntries(actionable.dropFirst(index + 1), to: &results)
                  break
                }
              } else {
                if let journalIndex = record.entries.firstIndex(where: { $0.reference == reference }
                ) {
                  record.entries[journalIndex].verification = .unknown
                  await persistUndoRecord(
                    record, for: reference, actual: nil, results: &results)
                }
                results.append(
                  .failed(reference, reason: reason + ";readback-unavailable", actual: nil))
                Self.appendInvalidatedEntries(actionable.dropFirst(index + 1), to: &results)
                break
              }
            } catch {
              if let journalIndex = record.entries.firstIndex(where: { $0.reference == reference })
              {
                record.entries[journalIndex].verification = .unknown
                await persistUndoRecord(
                  record, for: reference, actual: nil, results: &results)
              }
              results.append(
                .failed(
                  reference, reason: reason + ";readback-" + Self.errorCode(error), actual: nil)
              )
              Self.appendInvalidatedEntries(actionable.dropFirst(index + 1), to: &results)
              break
            }
            results.append(.failed(reference, reason: reason, actual: actual))
            if error is CancellationError {
              Self.removeJournalEntries(for: actionable.dropFirst(index + 1), from: &record)
              await persistUndoRecord(
                record, for: reference, actual: actual, results: &results)
              Self.appendSkippedEntries(
                actionable.dropFirst(index + 1), reason: "cancelled", to: &results)
              break
            }
          }
        }

        if record.entries.isEmpty {
          try await configuration.discardUndoRecord(record.id)
          return CommitResult(
            operationID: plan.id, items: results, undoRecord: nil, wasInvalidated: wasInvalidated)
        }
        return CommitResult(
          operationID: plan.id, items: results, undoRecord: record, wasInvalidated: wasInvalidated)
      }
    }
  }

  /// Creates a one-window plan for keyboard and menu snap actions. The plan contains only the
  /// explicitly selected standard window, so other bindings and windows cannot be affected.
  public func prepareSingleWindow(
    _ reference: WindowRef, action: WindowSnapAction, displayID: String,
    expectedTopologyVersion: UInt64? = nil
  ) async throws -> WindowPlan {
    let topology = try await displays.currentTopology(timeout: timeout)
    if let expectedTopologyVersion, topology.version != expectedTopologyVersion {
      throw CommandServiceError.planInvalidated
    }
    guard let display = topology.displays.first(where: { $0.id == displayID }) else {
      throw CommandServiceError.displayNotFound
    }
    return try await makeSingleWindowPlan(
      reference, targetFrame: action.target(in: display.usableFrame), display: display,
      topology: topology, layoutID: "single-window-\(action.rawValue)")
  }

  /// Creates a one-window plan for a validated custom snap target. The target must remain within
  /// the current usable display frame and is committed through the same readback and undo path.
  public func prepareSingleWindowTarget(
    _ reference: WindowRef, targetFrame: Rect2D, displayID: String,
    expectedTopologyVersion: UInt64? = nil
  ) async throws -> WindowPlan {
    let topology = try await displays.currentTopology(timeout: timeout)
    if let expectedTopologyVersion, topology.version != expectedTopologyVersion {
      throw CommandServiceError.planInvalidated
    }
    guard let display = topology.displays.first(where: { $0.id == displayID }) else {
      throw CommandServiceError.displayNotFound
    }
    guard Self.isContained(targetFrame, in: display.usableFrame) else {
      throw CommandServiceError.invalidTargetFrame
    }
    return try await makeSingleWindowPlan(
      reference, targetFrame: targetFrame, display: display, topology: topology,
      layoutID: "single-window-custom")
  }

  private func makeSingleWindowPlan(
    _ reference: WindowRef, targetFrame: Rect2D, display: DisplaySnapshot,
    topology: DisplayTopology, layoutID: String
  ) async throws -> WindowPlan {
    let snapshots = try await windows.listWindows(timeout: timeout)
    let ambiguousReferences = Self.ambiguousReferences(in: snapshots)
    guard !ambiguousReferences.contains(reference),
      let snapshot = snapshots.first(where: { $0.reference == reference }),
      snapshot.isStandardWindow
    else { throw CommandServiceError.planInvalidated }
    let entry: WindowPlanEntry
    if !snapshot.isVisible {
      entry = WindowPlanEntry(
        regionID: RegionID("window"), reference: reference, originalFrame: snapshot.frame,
        targetFrame: targetFrame, status: .skipped, reasonCode: "window-not-visible")
    } else if !snapshot.isMovable || !snapshot.isResizable || snapshot.isFullScreen {
      entry = WindowPlanEntry(
        regionID: RegionID("window"), reference: reference, originalFrame: snapshot.frame,
        targetFrame: targetFrame, status: .skipped, reasonCode: "window-not-adjustable")
    } else {
      let sourceDisplay = Self.sourceDisplay(for: snapshot.frame, in: topology.displays)
      entry = WindowPlanEntry(
        regionID: RegionID("window"), reference: reference, originalFrame: snapshot.frame,
        targetFrame: targetFrame, status: .pending, originalDisplayID: sourceDisplay?.id,
        originalDisplayUsableFrame: sourceDisplay?.usableFrame,
        windowRole: snapshot.role, windowTitle: snapshot.title)
    }
    return WindowPlan(
      layoutID: layoutID, displayID: display.id,
      topologyVersion: topology.version, entries: [entry], displayUsableFrame: display.usableFrame)
  }

  private static func isContained(_ target: Rect2D, in bounds: Rect2D) -> Bool {
    target.isFiniteAndValid && target.width > 0 && target.height > 0
      && bounds.isFiniteAndValid && target.minX >= bounds.minX && target.minY >= bounds.minY
      && target.maxX <= bounds.maxX && target.maxY <= bounds.maxY
  }

  /// Restores all recorded changes. A caller can explicitly authorize overwriting later user moves
  /// for selected references. Without that confirmation, changed windows are left untouched.
  public func undoLatest(
    confirming: Set<WindowRef> = [], displayChoices: [WindowRef: String] = [:],
    windowChoices: [WindowRef: WindowRef] = [:],
    windowChoiceIndices: [Int: Int] = [:],
    recoveryRecord: UndoRecord? = nil
  ) async throws -> UndoResult {
    try await mutationLock.withWindowMutationLock(timeout: timeout) { [self] in
      try await gate.withLock { [self] in
        var record: UndoRecord
        if let recoveryRecord {
          guard let latest = try await configuration.latestUndoRecord(),
            latest.id == recoveryRecord.id, latest.operationID == recoveryRecord.operationID
          else { throw CommandServiceError.undoRecordChanged }
          // The persisted journal is authoritative. The continuation is only an identity check,
          // since another process may have advanced this same journal while selection was pending.
          record = latest
        } else if let persisted = try await configuration.latestUndoRecord() {
          record = persisted
        } else {
          throw CommandServiceError.undoUnavailable
        }
        guard Set(record.entries.map(\.reference)).count == record.entries.count else {
          throw CommandServiceError.invalidUndoRecord
        }
        var resolvedDisplayChoices = displayChoices
        var resolvedConfirming = confirming
        var results: [UndoItemResult] = []
        let entriesToRestore = record.entries
        var resolvedEntries: [Int: UndoEntry] = [:]
        var resolvedWindows: [Int: WindowSnapshot] = [:]
        var candidatesByEntry: [Int: [WindowSnapshot]] = [:]
        var preflightResults: [Int: UndoItemResult] = [:]
        var entriesNeedingEnumeration: [Int] = []

        for (entryIndex, entry) in entriesToRestore.enumerated() {
          if Task.isCancelled { break }
          do {
            if let current = try await windows.readWindow(entry.reference, timeout: timeout) {
              resolvedEntries[entryIndex] = entry
              resolvedWindows[entryIndex] = current
            } else {
              entriesNeedingEnumeration.append(entryIndex)
            }
          } catch {
            preflightResults[entryIndex] = .failed(entry.reference, reason: Self.errorCode(error))
          }
        }

        if !entriesNeedingEnumeration.isEmpty && !Task.isCancelled {
          do {
            let enumerated = try await windows.listWindows(timeout: timeout)
            for entryIndex in entriesNeedingEnumeration {
              let originalEntry = entriesToRestore[entryIndex]
              let candidates = Self.undoCandidates(for: originalEntry, among: enumerated)
              candidatesByEntry[entryIndex] = candidates
              let indexedChoice = windowChoiceIndices[entryIndex].flatMap { index in
                candidates.indices.contains(index) ? candidates[index].reference : nil
              }
              let selectedReference = windowChoices[originalEntry.reference] ?? indexedChoice
              guard let selectedReference,
                let selected = candidates.first(where: { $0.reference == selectedReference })
              else {
                if candidates.isEmpty {
                  preflightResults[entryIndex] = .failed(
                    originalEntry.reference, reason: "window-unavailable")
                } else {
                  preflightResults[entryIndex] = .needsWindowSelection(
                    entryIndex: entryIndex, reference: originalEntry.reference,
                    candidates: candidates)
                }
                continue
              }
              var reboundEntry = originalEntry
              reboundEntry.reference = selected.reference
              resolvedEntries[entryIndex] = reboundEntry
              resolvedWindows[entryIndex] = selected
              if let choice = resolvedDisplayChoices.removeValue(forKey: originalEntry.reference) {
                resolvedDisplayChoices[selected.reference] = choice
              }
              if resolvedConfirming.remove(originalEntry.reference) != nil {
                resolvedConfirming.insert(selected.reference)
              }
            }
          } catch {
            for entryIndex in entriesNeedingEnumeration {
              preflightResults[entryIndex] = .failed(
                entriesToRestore[entryIndex].reference, reason: Self.errorCode(error))
            }
          }
        }

        let resolvedGroups = Dictionary(grouping: resolvedEntries.keys) {
          resolvedEntries[$0]?.reference
        }
        for indices in resolvedGroups.values where indices.count > 1 {
          for entryIndex in indices
          where
            resolvedEntries[entryIndex]?.reference != entriesToRestore[entryIndex].reference
          {
            let originalReference = entriesToRestore[entryIndex].reference
            preflightResults[entryIndex] = .needsWindowSelection(
              entryIndex: entryIndex, reference: originalReference,
              candidates: candidatesByEntry[entryIndex] ?? [])
            resolvedEntries.removeValue(forKey: entryIndex)
            resolvedWindows.removeValue(forKey: entryIndex)
          }
        }

        for (entryIndex, originalEntry) in entriesToRestore.enumerated() {
          if Task.isCancelled { break }
          if let preflightResult = preflightResults[entryIndex] {
            results.append(preflightResult)
            continue
          }
          guard var entry = resolvedEntries[entryIndex],
            let currentWindow = resolvedWindows[entryIndex]
          else { continue }
          var restoreFrame = entry.before
          do {
            if entry.reference != originalEntry.reference {
              guard
                let journalIndex = record.entries.firstIndex(where: {
                  $0.reference == originalEntry.reference
                })
              else {
                results.append(
                  .failed(originalEntry.reference, reason: "undo-journal-entry-missing"))
                continue
              }
              record.entries[journalIndex] = entry
              try await persistUndoProgress(record)
            }
            let topology = try await displays.currentTopology(timeout: timeout)
            guard
              let destination = Self.undoDestination(
                for: entry, topology: topology,
                selectedDisplayID: resolvedDisplayChoices[entry.reference])
            else {
              results.append(
                .needsDisplaySelection(
                  entry.reference, originalFrame: entry.before, candidates: topology.displays))
              continue
            }
            restoreFrame = destination.frame
            let current = currentWindow
            if current.frame.approximatelyEquals(restoreFrame, tolerance: 1) {
              if entry.verification == .planned && entry.undoTargetFrame == nil {
                results.append(.notApplied(entry.reference))
              } else {
                results.append(.restored(entry.reference))
              }
              record.entries.removeAll { $0.reference == entry.reference }
              try await persistUndoProgress(record)
              continue
            }

            let matchesExpected =
              entry.verification != .planned
              && current.frame.approximatelyEquals(
                entry.expectedAfter ?? entry.before, tolerance: 1)
            guard
              matchesExpected || Self.matchesInterruptedUndo(current.frame, entry: entry)
                || resolvedConfirming.contains(entry.reference)
            else {
              results.append(.conflict(entry.reference, current: current.frame))
              continue
            }

            let preWriteTopology = try await displays.currentTopology(timeout: timeout)
            guard
              let preWriteDestination = Self.undoDestination(
                for: entry, topology: preWriteTopology,
                selectedDisplayID: resolvedDisplayChoices[entry.reference])
            else {
              results.append(
                .needsDisplaySelection(
                  entry.reference, originalFrame: entry.before,
                  candidates: preWriteTopology.displays)
              )
              continue
            }
            restoreFrame = preWriteDestination.frame
            guard
              let preWriteWindow = try await windows.readWindow(entry.reference, timeout: timeout)
            else {
              results.append(.failed(entry.reference, reason: "window-unavailable"))
              continue
            }
            if preWriteWindow.frame.approximatelyEquals(restoreFrame, tolerance: 1) {
              results.append(
                entry.verification == .planned && entry.undoTargetFrame == nil
                  ? .notApplied(entry.reference) : .restored(entry.reference))
              record.entries.removeAll { $0.reference == entry.reference }
              try await persistUndoProgress(record)
              continue
            }
            let stillMatchesExpected =
              entry.verification != .planned
              && preWriteWindow.frame.approximatelyEquals(
                entry.expectedAfter ?? entry.before, tolerance: 1)
            guard
              stillMatchesExpected
                || Self.matchesInterruptedUndo(preWriteWindow.frame, entry: entry)
                || resolvedConfirming.contains(entry.reference)
            else {
              results.append(.conflict(entry.reference, current: preWriteWindow.frame))
              continue
            }
            entry.undoTargetFrame = restoreFrame
            guard
              let journalIndex = record.entries.firstIndex(where: {
                $0.reference == entry.reference
              })
            else {
              results.append(.failed(entry.reference, reason: "undo-journal-entry-missing"))
              continue
            }
            record.entries[journalIndex] = entry
            try await persistUndoProgress(record)
            try await windows.writeFrame(restoreFrame, to: entry.reference, timeout: timeout)
            guard let readBack = try await windows.readWindow(entry.reference, timeout: timeout),
              readBack.frame.approximatelyEquals(restoreFrame, tolerance: 1)
            else {
              let actual = try await windows.readWindow(entry.reference, timeout: timeout)
              if let actual,
                let index = record.entries.firstIndex(where: { $0.reference == entry.reference })
              {
                record.entries[index].expectedAfter = actual.frame
                record.entries[index].verification = .confirmed
                try await persistUndoProgress(record)
              }
              results.append(.failed(entry.reference, reason: "undo-readback-mismatch"))
              continue
            }
            results.append(.restored(entry.reference))
            record.entries.removeAll { $0.reference == entry.reference }
            try await persistUndoProgress(record)
          } catch {
            let reason = Self.errorCode(error)
            do {
              if let readBack = try await windows.readWindow(entry.reference, timeout: timeout) {
                if readBack.frame.approximatelyEquals(restoreFrame, tolerance: 1) {
                  record.entries.removeAll { $0.reference == entry.reference }
                } else if let index = record.entries.firstIndex(where: {
                  $0.reference == entry.reference
                }) {
                  record.entries[index].expectedAfter = readBack.frame
                  record.entries[index].verification = .confirmed
                }
                do {
                  try await persistUndoProgress(record)
                } catch {
                  results.append(
                    .failed(
                      entry.reference, reason: reason + ";undo-journal-update-failed"))
                  continue
                }
              }
            } catch {
              results.append(
                .failed(
                  entry.reference, reason: reason + ";undo-readback-" + Self.errorCode(error)))
              continue
            }
            results.append(.failed(entry.reference, reason: reason))
          }
        }
        if record.entries.isEmpty { try await configuration.markUndoRecordConsumed(record.id) }
        return UndoResult(items: results, recoveryRecord: record.entries.isEmpty ? nil : record)
      }
    }
  }

  private static func undoCandidates(
    for entry: UndoEntry, among enumerated: [WindowSnapshot]
  ) -> [WindowSnapshot] {
    let ambiguousReferences = Self.ambiguousReferences(in: enumerated)
    let uniqueEnumerated = Self.uniqueSnapshots(
      enumerated, excluding: ambiguousReferences)
    let sameApplicationWindows = uniqueEnumerated.filter { snapshot in
      snapshot.reference.bundleIdentifier == entry.reference.bundleIdentifier
        && snapshot.isStandardWindow
    }
    let sameRoleWindows = sameApplicationWindows.filter { snapshot in
      entry.windowRole == nil || snapshot.role == entry.windowRole
    }
    // Process-local AX references cannot survive a CLI restart. Title and geometry rank
    // candidates, but the user still has to choose before any restore write.
    let identityMatches = sameRoleWindows.isEmpty ? sameApplicationWindows : sameRoleWindows
    let expectedFrame = entry.expectedAfter ?? entry.before
    return identityMatches.sorted { lhs, rhs in
      let lhsMatchesTitle = entry.windowTitle == lhs.title
      let rhsMatchesTitle = entry.windowTitle == rhs.title
      if lhsMatchesTitle != rhsMatchesTitle { return lhsMatchesTitle }
      let lhsMatchesExpected = lhs.frame.approximatelyEquals(expectedFrame, tolerance: 1)
      let rhsMatchesExpected = rhs.frame.approximatelyEquals(expectedFrame, tolerance: 1)
      if lhsMatchesExpected != rhsMatchesExpected { return lhsMatchesExpected }
      if lhs.frame.minY != rhs.frame.minY { return lhs.frame.minY < rhs.frame.minY }
      if lhs.frame.minX != rhs.frame.minX { return lhs.frame.minX < rhs.frame.minX }
      if lhs.frame.width != rhs.frame.width { return lhs.frame.width < rhs.frame.width }
      if lhs.frame.height != rhs.frame.height { return lhs.frame.height < rhs.frame.height }
      return lhs.reference.description < rhs.reference.description
    }
  }

  @discardableResult
  private func validateTopology(for plan: WindowPlan) async throws -> DisplaySnapshot {
    let topology = try await displays.currentTopology(timeout: timeout)
    guard topology.version == plan.topologyVersion,
      let display = topology.displays.first(where: { $0.id == plan.displayID })
    else {
      throw CommandServiceError.planInvalidated
    }
    return display
  }

  private nonisolated static func isValidTargetFrame(_ frame: Rect2D, within bounds: Rect2D)
    -> Bool
  {
    guard frame.isFiniteAndValid, frame.width > 0, frame.height > 0,
      bounds.isFiniteAndValid, bounds.width > 0, bounds.height > 0
    else { return false }
    let tolerance = 0.000_001
    return frame.minX >= bounds.minX - tolerance && frame.minY >= bounds.minY - tolerance
      && frame.maxX <= bounds.maxX + tolerance && frame.maxY <= bounds.maxY + tolerance
  }

  private func validateOriginalFrames(_ entries: [WindowPlanEntry]) async throws {
    for entry in entries {
      guard let reference = entry.reference, let originalFrame = entry.originalFrame,
        let current = try await windows.readWindow(reference, timeout: timeout),
        current.reference == reference, current.isStandardWindow, current.isVisible,
        current.isMovable, current.isResizable,
        !current.isFullScreen, current.frame.approximatelyEquals(originalFrame, tolerance: 1)
      else { throw CommandServiceError.planInvalidated }
    }
  }

  private nonisolated static func undoDestination(
    for entry: UndoEntry, topology: DisplayTopology, selectedDisplayID: String?
  ) -> (frame: Rect2D, displayID: String?)? {
    if let originalID = entry.displayID,
      let originalDisplay = topology.displays.first(where: { $0.id == originalID })
    {
      let frame =
        frame(entry.before, fitsIn: [originalDisplay.usableFrame])
        ? entry.before
        : restorationFrame(
          entry.before, from: entry.displayUsableFrame, in: originalDisplay.usableFrame)
      return (frame, originalDisplay.id)
    }
    if entry.displayID == nil,
      frame(entry.before, fitsIn: topology.displays.map(\.usableFrame))
    {
      return (entry.before, nil)
    }
    guard let selectedDisplayID,
      let selectedDisplay = topology.displays.first(where: { $0.id == selectedDisplayID })
    else { return nil }
    return (
      restorationFrame(
        entry.before, from: entry.displayUsableFrame, in: selectedDisplay.usableFrame),
      selectedDisplay.id
    )
  }

  private nonisolated static func matchesInterruptedUndo(
    _ current: Rect2D, entry: UndoEntry
  ) -> Bool {
    guard let undoTarget = entry.undoTargetFrame, let expected = entry.expectedAfter else {
      return false
    }
    if current.approximatelyEquals(undoTarget, tolerance: 1)
      || current.approximatelyEquals(expected, tolerance: 1)
    {
      return true
    }
    let positionMatches =
      abs(current.minX - undoTarget.minX) <= 1 && abs(current.minY - undoTarget.minY) <= 1
    let sizeMatches =
      abs(current.width - expected.width) <= 1 && abs(current.height - expected.height) <= 1
    return positionMatches && sizeMatches
  }

  private nonisolated static func frame(_ frame: Rect2D, fitsIn bounds: [Rect2D]) -> Bool {
    bounds.contains { bound in
      frame.minX >= bound.minX - 1 && frame.minY >= bound.minY - 1
        && frame.maxX <= bound.maxX + 1 && frame.maxY <= bound.maxY + 1
    }
  }

  private nonisolated static func sourceDisplay(
    for frame: Rect2D, in displays: [DisplaySnapshot]
  ) -> DisplaySnapshot? {
    let center = Point2D(x: frame.minX + frame.width / 2, y: frame.minY + frame.height / 2)
    let containing = displays.filter { $0.usableFrame.contains(center) }
    if containing.count == 1 { return containing[0] }
    guard containing.isEmpty else { return nil }
    let ranked =
      displays
      .map { display in (display, Self.intersectionArea(frame, display.usableFrame)) }
      .filter { $0.1 > 0 }
      .sorted {
        if $0.1 == $1.1 { return $0.0.id < $1.0.id }
        return $0.1 > $1.1
      }
    guard let best = ranked.first else { return nil }
    if ranked.dropFirst().first?.1 == best.1 { return nil }
    return best.0
  }

  private nonisolated static func isWorkspaceExcluded(
    _ window: WindowSnapshot, by rules: [WindowMatchRule]
  ) -> Bool {
    rules.contains { $0.matchesIgnoringExclusion(window) }
  }

  private nonisolated static func ambiguousReferences(in snapshots: [WindowSnapshot])
    -> Set<WindowRef>
  {
    Set(
      Dictionary(grouping: snapshots, by: \.reference).compactMap { reference, matches in
        matches.count > 1 ? reference : nil
      })
  }

  private nonisolated static func hasUniqueActionableReferences(
    _ entries: [WindowPlanEntry]
  ) -> Bool {
    let references = entries.compactMap(\.reference)
    return references.count == entries.count && Set(references).count == references.count
  }

  private nonisolated static func uniqueSnapshots(
    _ snapshots: [WindowSnapshot], excluding ambiguousReferences: Set<WindowRef>
  ) -> [WindowSnapshot] {
    snapshots.filter { !ambiguousReferences.contains($0.reference) }
  }

  private nonisolated static func ambiguousReferenceNotices(
    in snapshots: [WindowSnapshot], on displayFrame: Rect2D,
    ambiguousReferences: Set<WindowRef>
  ) -> [UnassignedWindowNotice] {
    let grouped = Dictionary(grouping: snapshots, by: \.reference)
    return ambiguousReferences.compactMap { reference in
      guard let candidates = grouped[reference],
        candidates.contains(where: { snapshot in
          snapshot.isStandardWindow && snapshot.isVisible
            && displayFrame.contains(
              Point2D(
                x: snapshot.frame.minX + snapshot.frame.width / 2,
                y: snapshot.frame.minY + snapshot.frame.height / 2))
        })
      else { return nil }
      return UnassignedWindowNotice(
        reference: reference, reasonCode: "ambiguous-window-reference")
    }
  }

  private nonisolated static func unassignedWindowNoticeIsLess(
    _ lhs: UnassignedWindowNotice, _ rhs: UnassignedWindowNotice
  ) -> Bool {
    let left = lhs.reference
    let right = rhs.reference
    if left.bundleIdentifier != right.bundleIdentifier {
      return left.bundleIdentifier < right.bundleIdentifier
    }
    if left.processSession != right.processSession {
      return left.processSession < right.processSession
    }
    return left.windowToken < right.windowToken
  }

  private nonisolated static func intersectionArea(_ lhs: Rect2D, _ rhs: Rect2D) -> Double {
    let width = max(0, min(lhs.maxX, rhs.maxX) - max(lhs.minX, rhs.minX))
    let height = max(0, min(lhs.maxY, rhs.maxY) - max(lhs.minY, rhs.minY))
    return width * height
  }

  private nonisolated static func restorationFrame(
    _ original: Rect2D, from source: Rect2D?, in destination: Rect2D
  ) -> Rect2D {
    let width = min(original.width, destination.width)
    let height = min(original.height, destination.height)
    let xProgress: Double
    let yProgress: Double
    if let source, source.width > 0, source.height > 0 {
      xProgress = min(
        max((original.minX - source.minX) / max(1, source.width - original.width), 0), 1)
      yProgress = min(
        max((original.minY - source.minY) / max(1, source.height - original.height), 0), 1)
    } else {
      xProgress = 0.5
      yProgress = 0.5
    }
    return Rect2D(
      x: destination.minX + xProgress * max(0, destination.width - width),
      y: destination.minY + yProgress * max(0, destination.height - height), width: width,
      height: height)
  }

  private nonisolated static func appendInvalidatedEntries(
    _ entries: ArraySlice<WindowPlanEntry>, to results: inout [CommitItemResult]
  ) {
    for entry in entries { results.append(.skipped(entry.regionID, reason: "plan-invalidated")) }
  }

  private nonisolated static func appendSkippedEntries(
    _ entries: ArraySlice<WindowPlanEntry>, reason: String, to results: inout [CommitItemResult]
  ) {
    for entry in entries { results.append(.skipped(entry.regionID, reason: reason)) }
  }

  private nonisolated static func removeJournalEntries(
    for entries: ArraySlice<WindowPlanEntry>, from record: inout UndoRecord
  ) {
    let references = Set(entries.compactMap(\.reference))
    record.entries.removeAll { references.contains($0.reference) }
  }

  private func persistUndoProgress(_ record: UndoRecord) async throws {
    try await configuration.updateUndoRecord(record)
  }

  private func persistUndoRecord(
    _ record: UndoRecord, for reference: WindowRef?, actual: Rect2D?,
    results: inout [CommitItemResult]
  ) async {
    do {
      try await configuration.updateUndoRecord(record)
    } catch {
      if let reference {
        results.append(
          .failed(reference, reason: "undo-journal-update-failed", actual: actual))
      }
    }
  }

  private nonisolated static func errorCode(_ error: Error) -> String {
    if let accessError = error as? WindowAccessPortError {
      switch accessError {
      case .permissionNotGranted: return "permission-not-granted"
      case .timeout: return "timeout"
      }
    }
    if let serviceError = error as? CommandServiceError {
      switch serviceError {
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
    if error is CancellationError { return "cancelled" }
    return "window-operation-failed"
  }
}

private actor AsyncCommandGate {
  private struct Waiter {
    var id: UUID
    var continuation: CheckedContinuation<Void, any Error>
  }

  private let maximumWaiters: Int
  private var isHeld = false
  private var waiters: [Waiter] = []

  init(maximumWaiters: Int) { self.maximumWaiters = maximumWaiters }

  func acquire() async throws {
    try Task.checkCancellation()
    if !isHeld {
      isHeld = true
      return
    }
    guard waiters.count < maximumWaiters else { throw CommandServiceError.busy }
    let id = UUID()
    let _: Void = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, Error>) in
        if Task.isCancelled {
          continuation.resume(throwing: CancellationError())
        } else if !isHeld {
          isHeld = true
          continuation.resume()
        } else if waiters.count >= maximumWaiters {
          continuation.resume(throwing: CommandServiceError.busy)
        } else {
          waiters.append(Waiter(id: id, continuation: continuation))
        }
      }
    } onCancel: {
      Task { await self.cancelWaiter(id) }
    }
  }

  private func cancelWaiter(_ id: UUID) {
    guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
    let waiter = waiters.remove(at: index)
    waiter.continuation.resume(throwing: CancellationError())
  }

  func release() {
    guard !waiters.isEmpty else {
      isHeld = false
      return
    }
    let waiter = waiters.removeFirst()
    waiter.continuation.resume()
  }

  func withLock<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
    try await acquire()
    do {
      try Task.checkCancellation()
      let result = try await operation()
      release()
      return result
    } catch {
      release()
      throw error
    }
  }
}
