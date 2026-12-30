import Darwin
import Foundation
import PaneSketchApplication
import PaneSketchDomain

public enum ConfigurationStoreError: Error, Equatable, Sendable {
  case fileTooLarge
  case excessiveNesting
  case unsupportedVersion(Int)
  case corruptConfiguration
  case tooManyLayouts
  case tooManyWorkspaces
  case tooManySnapZones
  case tooManyUndoRecords
  case invalidLayout
  case undoRecordNotFound(UUID)
  case invalidWorkspaceBindings
  case invalidWorkspaceName
  case cannotWrite(URL)
  case configurationLockTimedOut(URL)
  case windowMutationLockTimedOut(URL)
}

private struct ConfigurationDocument: Codable, Sendable {
  var schemaVersion: Int
  var snapDragModifier: SnapDragModifier
  var snapZones: [SnapZoneDefinition]
  var layouts: [LayoutDefinition]
  var workspaces: [WorkspaceDefinition]
  var undoRecords: [UndoRecord]
  var consumedUndoRecordIDs: [UUID]

  enum CodingKeys: String, CodingKey {
    case schemaVersion, snapDragModifier, snapZones, layouts, workspaces, undoRecords
    case consumedUndoRecordIDs
  }

  init(
    schemaVersion: Int, snapDragModifier: SnapDragModifier = .controlShift,
    snapZones: [SnapZoneDefinition] = [],
    layouts: [LayoutDefinition], workspaces: [WorkspaceDefinition],
    undoRecords: [UndoRecord], consumedUndoRecordIDs: [UUID]
  ) {
    self.schemaVersion = schemaVersion
    self.snapDragModifier = snapDragModifier
    self.snapZones = snapZones
    self.layouts = layouts
    self.workspaces = workspaces
    self.undoRecords = undoRecords
    self.consumedUndoRecordIDs = consumedUndoRecordIDs
  }

  init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
    snapDragModifier =
      try values.decodeIfPresent(SnapDragModifier.self, forKey: .snapDragModifier) ?? .controlShift
    snapZones = try values.decodeIfPresent([SnapZoneDefinition].self, forKey: .snapZones) ?? []
    layouts = try values.decodeIfPresent([LayoutDefinition].self, forKey: .layouts) ?? []
    workspaces = try values.decodeIfPresent([WorkspaceDefinition].self, forKey: .workspaces) ?? []
    undoRecords = try values.decodeIfPresent([UndoRecord].self, forKey: .undoRecords) ?? []
    consumedUndoRecordIDs =
      try values.decodeIfPresent([UUID].self, forKey: .consumedUndoRecordIDs) ?? []
  }

  static var empty: Self {
    Self(
      schemaVersion: 1, snapDragModifier: .controlShift, snapZones: [], layouts: [], workspaces: [],
      undoRecords: [], consumedUndoRecordIDs: [])
  }
}

private struct LegacyConfigurationV0: Decodable {
  var schemaVersion: Int
  var layouts: [LayoutDefinition]
  var workspaces: [WorkspaceDefinition]?
}

/// Versioned, local-only configuration with atomic replacement and last-known-good recovery.
/// Layout data excludes machine-specific display and process information by construction.
public actor FileConfigurationStore: WindowConfigurationPort, WindowMutationLockPort {
  public static let maximumBytes = 8 * 1_024 * 1_024
  public static let maximumNestingDepth = 64
  public static let maximumLayouts = 500
  public static let maximumWorkspaces = 100
  public static let maximumUndoRecords = 100

  private let fileURL: URL
  private let backupURL: URL
  private let lockURL: URL
  private let windowMutationLockURL: URL
  private let usesPrivateDefaultDirectory: Bool
  private let documentLockTimeout: Duration
  private var mutationLockWaitObserverForTesting: (@Sendable () async -> Void)?

  /// The optional lock override is a test seam. Production App and CLI composition roots use the
  /// default per-user lock path so different configuration paths cannot split the lock domain.
  public init(
    fileURL: URL? = nil, mutationLockFileURLForTesting: URL? = nil,
    documentLockTimeoutForTesting: Duration = .seconds(2)
  ) {
    let defaultURL = Self.defaultFileURL()
    let resolvedURL = fileURL ?? defaultURL
    self.fileURL = resolvedURL
    backupURL = resolvedURL.appendingPathExtension("backup")
    lockURL = resolvedURL.appendingPathExtension("lock")
    windowMutationLockURL =
      mutationLockFileURLForTesting ?? defaultURL.appendingPathExtension("commands.lock")
    usesPrivateDefaultDirectory = fileURL == nil
    documentLockTimeout = documentLockTimeoutForTesting
  }

  /// Holds an advisory BSD file lock across the full multi-window operation. App and CLI use
  /// separate processes and therefore coordinate through the same lock file.
  public func withWindowMutationLock<T: Sendable>(
    timeout: Duration, operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    try FileManager.default.createDirectory(
      at: windowMutationLockURL.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let descriptor = windowMutationLockURL.path.withCString {
      Darwin.open(
        $0, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(S_IRUSR | S_IWUSR))
    }
    guard descriptor >= 0 else { throw ConfigurationStoreError.cannotWrite(windowMutationLockURL) }
    defer { _ = Darwin.close(descriptor) }

    let deadline = ContinuousClock.now.advanced(by: timeout)
    var acquired = false
    var didReportWait = false
    defer {
      if acquired { _ = flock(descriptor, LOCK_UN) }
    }
    while true {
      try Task.checkCancellation()
      let now = ContinuousClock.now
      guard now < deadline else {
        throw ConfigurationStoreError.windowMutationLockTimedOut(windowMutationLockURL)
      }
      if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
        acquired = true
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else {
          throw ConfigurationStoreError.windowMutationLockTimedOut(windowMutationLockURL)
        }
        break
      }
      guard errno == EWOULDBLOCK || errno == EAGAIN else {
        throw ConfigurationStoreError.cannotWrite(windowMutationLockURL)
      }
      if !didReportWait, let observer = mutationLockWaitObserverForTesting {
        didReportWait = true
        await observer()
        try Task.checkCancellation()
      }
      try await Task.sleep(for: min(.milliseconds(8), now.duration(to: deadline)))
    }
    return try await operation()
  }

  func setMutationLockWaitObserverForTesting(_ observer: (@Sendable () async -> Void)?) {
    mutationLockWaitObserverForTesting = observer
  }

  public func allLayouts() async throws -> [LayoutDefinition] {
    try await withDocumentLock { $0.layouts }
  }

  public func snapDragModifier() async throws -> SnapDragModifier {
    try await withDocumentLock { $0.snapDragModifier }
  }

  public func saveSnapDragModifier(_ modifier: SnapDragModifier) async throws {
    try await withDocumentLock(persistChanges: true) { document in
      document.snapDragModifier = modifier
    }
  }

  public func snapZones() async throws -> [SnapZoneDefinition] {
    try await withDocumentLock { $0.snapZones }
  }

  public func saveSnapZones(_ zones: [SnapZoneDefinition]) async throws {
    do {
      try SnapZoneDefinition.validateCollection(zones)
    } catch SnapZoneValidationError.tooManyZones {
      throw ConfigurationStoreError.tooManySnapZones
    }
    try await withDocumentLock(persistChanges: true) { document in
      document.snapZones = zones
    }
  }

  public func saveLayout(_ layout: LayoutDefinition) async throws {
    try Self.validateLayoutForStorage(layout)
    try await withWindowMutationLock(timeout: documentLockTimeout) { [self] in
      try await self.withDocumentLock(persistChanges: true) { document in
        guard
          document.layouts.count < Self.maximumLayouts
            || document.layouts.contains(where: { $0.id == layout.id })
        else { throw ConfigurationStoreError.tooManyLayouts }
        if let index = document.layouts.firstIndex(where: { $0.id == layout.id }) {
          document.layouts[index] = layout
        } else {
          document.layouts.append(layout)
        }
      }
    }
  }

  public func insertImportedLayout(_ layout: LayoutDefinition) async throws -> LayoutDefinition {
    try Self.validateLayoutForStorage(layout)
    return try await withWindowMutationLock(timeout: documentLockTimeout) { [self] in
      try await self.withDocumentLock(persistChanges: true) { document in
        guard document.layouts.count < Self.maximumLayouts else {
          throw ConfigurationStoreError.tooManyLayouts
        }
        var inserted = layout
        if document.layouts.contains(where: { $0.id == inserted.id }) {
          inserted.id = "imported-\(UUID().uuidString)"
        }
        document.layouts.append(inserted)
        return inserted
      }
    }
  }

  public func deleteLayout(id: String) async throws {
    try await withWindowMutationLock(timeout: documentLockTimeout) { [self] in
      try await self.withDocumentLock(persistChanges: true) { document in
        document.layouts.removeAll { $0.id == id }
      }
    }
  }

  public func allWorkspaces() async throws -> [WorkspaceDefinition] {
    try await withDocumentLock { $0.workspaces }
  }

  public func saveWorkspace(_ workspace: WorkspaceDefinition) async throws {
    try await withWindowMutationLock(timeout: documentLockTimeout) { [self] in
      try await self.withDocumentLock(persistChanges: true) { document in
        guard
          document.workspaces.count < Self.maximumWorkspaces
            || document.workspaces.contains(where: { $0.id == workspace.id })
        else { throw ConfigurationStoreError.tooManyWorkspaces }
        let sanitized = try Self.sanitizeWorkspace(workspace)
        if let index = document.workspaces.firstIndex(where: { $0.id == workspace.id }) {
          document.workspaces[index] = sanitized
        } else {
          document.workspaces.append(sanitized)
        }
      }
    }
  }

  public func deleteWorkspace(id: String) async throws {
    try await withWindowMutationLock(timeout: documentLockTimeout) { [self] in
      try await self.withDocumentLock(persistChanges: true) { document in
        document.workspaces.removeAll { $0.id == id }
      }
    }
  }

  public func saveUndoRecord(_ record: UndoRecord) async throws {
    try await withDocumentLock(persistChanges: true) { document in
      document.undoRecords.removeAll { $0.id == record.id }
      document.consumedUndoRecordIDs.removeAll { $0 == record.id }
      document.undoRecords.append(record)
      if document.undoRecords.count > Self.maximumUndoRecords {
        let excess = document.undoRecords.count - Self.maximumUndoRecords
        let removed = document.undoRecords.prefix(excess)
        let removedIDs = Set(removed.map(\.id))
        document.undoRecords.removeFirst(excess)
        document.consumedUndoRecordIDs.removeAll { removedIDs.contains($0) }
      }
    }
  }

  public func updateUndoRecord(_ record: UndoRecord) async throws {
    try await withDocumentLock(persistChanges: true) { document in
      guard let index = document.undoRecords.firstIndex(where: { $0.id == record.id }) else {
        throw ConfigurationStoreError.undoRecordNotFound(record.id)
      }
      document.undoRecords[index] = record
    }
  }

  public func latestUndoRecord() async throws -> UndoRecord? {
    try await withDocumentLock { document in
      let consumed = Set(document.consumedUndoRecordIDs)
      return document.undoRecords.last { !consumed.contains($0.id) }
    }
  }

  public func markUndoRecordConsumed(_ id: UUID) async throws {
    try await withDocumentLock(persistChanges: true) { document in
      guard document.undoRecords.contains(where: { $0.id == id }) else {
        throw ConfigurationStoreError.undoRecordNotFound(id)
      }
      if !document.consumedUndoRecordIDs.contains(id) {
        document.consumedUndoRecordIDs.append(id)
      }
    }
  }

  public func discardUndoRecord(_ id: UUID) async throws {
    try await withDocumentLock(persistChanges: true) { document in
      document.undoRecords.removeAll { $0.id == id }
      document.consumedUndoRecordIDs.removeAll { $0 == id }
    }
  }

  private func withDocumentLock<T>(
    persistChanges: Bool = false,
    _ operation: (inout ConfigurationDocument) throws -> T
  ) async throws -> T {
    let key = lockURL.standardizedFileURL.path
    let deadline = ContinuousClock.now.advanced(by: documentLockTimeout)
    var acquiredProcessLock = false
    do {
      try await ProcessFileLockRegistry.shared.acquire(key, until: deadline)
      acquiredProcessLock = true
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else {
        throw ConfigurationStoreError.configurationLockTimedOut(lockURL)
      }
      let result = try await withExclusiveFileLock(until: deadline) {
        var current = try loadDocumentWhileLocked()
        let value = try operation(&current)
        if persistChanges { try persistWhileLocked(current) }
        return value
      }
      await ProcessFileLockRegistry.shared.release(key)
      acquiredProcessLock = false
      return result
    } catch {
      if acquiredProcessLock {
        await ProcessFileLockRegistry.shared.release(key)
      }
      throw error
    }
  }

  private func withExclusiveFileLock<T>(
    until deadline: ContinuousClock.Instant, _ operation: () throws -> T
  ) async throws -> T {
    let directory = fileURL.deletingLastPathComponent()
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    } catch {
      throw ConfigurationStoreError.cannotWrite(fileURL)
    }
    let descriptor = lockURL.path.withCString {
      Darwin.open($0, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, mode_t(S_IRUSR | S_IWUSR))
    }
    guard descriptor >= 0 else { throw ConfigurationStoreError.cannotWrite(fileURL) }
    defer { _ = Darwin.close(descriptor) }
    var fileLock = flock(
      l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
    var acquired = false
    defer {
      if acquired {
        fileLock.l_type = Int16(F_UNLCK)
        _ = Darwin.fcntl(descriptor, F_SETLK, &fileLock)
      }
    }
    while true {
      try Task.checkCancellation()
      let now = ContinuousClock.now
      guard now < deadline else {
        throw ConfigurationStoreError.configurationLockTimedOut(lockURL)
      }
      if Darwin.fcntl(descriptor, F_SETLK, &fileLock) == 0 {
        acquired = true
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else {
          throw ConfigurationStoreError.configurationLockTimedOut(lockURL)
        }
        break
      }
      if errno == EINTR { continue }
      guard errno == EACCES || errno == EAGAIN else {
        throw ConfigurationStoreError.cannotWrite(fileURL)
      }
      try await Task.sleep(for: min(.milliseconds(8), now.duration(to: deadline)))
    }
    return try operation()
  }

  private func loadDocumentWhileLocked() throws -> ConfigurationDocument {
    guard FileManager.default.fileExists(atPath: fileURL.path) else {
      guard FileManager.default.fileExists(atPath: backupURL.path) else {
        return .empty
      }
      return try recoverFromBackupWhileLocked(orThrow: .corruptConfiguration)
    }
    do {
      let data = try Self.readConfigurationData(from: fileURL)
      let decoded = try Self.decodeDocument(data)
      if Self.isLegacyVersionZero(data) || Self.requiresWorkspaceCanonicalization(data) {
        let safeData = try Self.encodeDocument(decoded)
        try Self.atomicWrite(safeData, to: backupURL)
        try Self.atomicWrite(safeData, to: fileURL)
      }
      return decoded
    } catch let error as ConfigurationStoreError {
      if case .unsupportedVersion = error { throw error }
      return try recoverFromBackupWhileLocked(orThrow: error)
    } catch {
      return try recoverFromBackupWhileLocked(orThrow: .corruptConfiguration)
    }
  }

  private func recoverFromBackupWhileLocked(orThrow originalError: ConfigurationStoreError) throws
    -> ConfigurationDocument
  {
    guard FileManager.default.fileExists(atPath: backupURL.path) else { throw originalError }
    do {
      let backup = try Self.readConfigurationData(from: backupURL)
      let recovered = try Self.decodeDocument(backup)
      let safeData = try Self.encodeDocument(recovered)
      try Self.atomicWrite(safeData, to: backupURL)
      try Self.atomicWrite(safeData, to: fileURL)
      return recovered
    } catch let error as ConfigurationStoreError {
      throw error
    } catch {
      throw ConfigurationStoreError.corruptConfiguration
    }
  }

  private func persistWhileLocked(_ next: ConfigurationDocument) throws {
    guard next.layouts.count <= Self.maximumLayouts else {
      throw ConfigurationStoreError.tooManyLayouts
    }
    guard next.undoRecords.count <= Self.maximumUndoRecords else {
      throw ConfigurationStoreError.tooManyUndoRecords
    }
    guard next.workspaces.count <= Self.maximumWorkspaces else {
      throw ConfigurationStoreError.tooManyWorkspaces
    }
    guard next.snapZones.count <= 64 else { throw ConfigurationStoreError.tooManySnapZones }
    let data = try Self.encodeDocument(next)
    guard data.count <= Self.maximumBytes else { throw ConfigurationStoreError.fileTooLarge }
    do {
      let directory = fileURL.deletingLastPathComponent()
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      if usesPrivateDefaultDirectory,
        directory.path.withCString({ Darwin.chmod($0, mode_t(S_IRWXU)) }) != 0
      {
        throw Self.posixError()
      }
      if FileManager.default.fileExists(atPath: fileURL.path) {
        let existing = try Self.readConfigurationData(from: fileURL)
        try Self.atomicWrite(existing, to: backupURL)
      }
      try Self.atomicWrite(data, to: fileURL)
    } catch {
      throw ConfigurationStoreError.cannotWrite(fileURL)
    }
  }

  private static func decodeDocument(_ data: Data) throws -> ConfigurationDocument {
    guard data.count <= maximumBytes else { throw ConfigurationStoreError.fileTooLarge }
    guard JSONDepthScanner.isWithinLimit(data, maximumDepth: maximumNestingDepth) else {
      throw ConfigurationStoreError.excessiveNesting
    }
    guard
      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let version = root["schemaVersion"] as? Int
    else { throw ConfigurationStoreError.corruptConfiguration }
    let decoder = JSONDecoder()
    if version == 0 {
      do {
        let legacy = try decoder.decode(LegacyConfigurationV0.self, from: data)
        guard legacy.layouts.count <= maximumLayouts else {
          throw ConfigurationStoreError.tooManyLayouts
        }
        try validatePersistedLayouts(legacy.layouts)
        let workspaces = legacy.workspaces ?? []
        guard workspaces.count <= maximumWorkspaces else {
          throw ConfigurationStoreError.tooManyWorkspaces
        }
        let sanitizedWorkspaces = try workspaces.map(sanitizeWorkspace)
        return ConfigurationDocument(
          schemaVersion: 1, layouts: legacy.layouts, workspaces: sanitizedWorkspaces,
          undoRecords: [], consumedUndoRecordIDs: [])
      } catch let error as ConfigurationStoreError {
        throw error
      } catch {
        throw ConfigurationStoreError.corruptConfiguration
      }
    }
    guard version == 1 else { throw ConfigurationStoreError.unsupportedVersion(version) }
    do {
      let current = try decoder.decode(ConfigurationDocument.self, from: data)
      guard current.layouts.count <= maximumLayouts else {
        throw ConfigurationStoreError.tooManyLayouts
      }
      try validatePersistedLayouts(current.layouts)
      guard current.workspaces.count <= maximumWorkspaces else {
        throw ConfigurationStoreError.tooManyWorkspaces
      }
      do {
        try SnapZoneDefinition.validateCollection(current.snapZones)
      } catch SnapZoneValidationError.tooManyZones {
        throw ConfigurationStoreError.tooManySnapZones
      } catch {
        throw ConfigurationStoreError.corruptConfiguration
      }
      guard current.undoRecords.count <= maximumUndoRecords else {
        throw ConfigurationStoreError.tooManyUndoRecords
      }
      var sanitized = current
      sanitized.workspaces = try current.workspaces.map(sanitizeWorkspace)
      return sanitized
    } catch let error as ConfigurationStoreError {
      throw error
    } catch {
      throw ConfigurationStoreError.corruptConfiguration
    }
  }

  private static func validatePersistedLayouts(_ layouts: [LayoutDefinition]) throws {
    for layout in layouts {
      do {
        try validateLayoutForStorage(layout)
      } catch {
        throw ConfigurationStoreError.corruptConfiguration
      }
    }
  }

  private static func validateLayoutForStorage(_ layout: LayoutDefinition) throws {
    guard !layout.id.isEmpty, layout.id.count <= 128,
      !layout.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      layout.name.count <= 128
    else { throw ConfigurationStoreError.invalidLayout }
    do {
      try LayoutResolver.validateStructure(layout)
    } catch {
      throw ConfigurationStoreError.invalidLayout
    }
  }

  private static func isLegacyVersionZero(_ data: Data) -> Bool {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let version = root["schemaVersion"] as? Int
    else { return false }
    return version == 0
  }

  private static func requiresWorkspaceCanonicalization(_ data: Data) -> Bool {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let workspaces = root["workspaces"] as? [[String: Any]]
    else { return false }
    for workspace in workspaces {
      let bindings = workspace["bindings"] as? [[String: Any]] ?? []
      for binding in bindings {
        guard let rule = binding["rule"] as? [String: Any] else { continue }
        if rule["explicitReference"] is [String: Any] || rule["isExcluded"] as? Bool == true {
          return true
        }
      }
      let exclusionRules = workspace["exclusionRules"] as? [[String: Any]] ?? []
      var uniqueRules: Set<WindowMatchRule> = []
      for rule in exclusionRules {
        if rule["explicitReference"] is [String: Any] || rule["isExcluded"] as? Bool != true {
          return true
        }
        let explicitReference = rule["explicitReference"] as? [String: Any]
        let normalized = WindowMatchRule(
          bundleIdentifier: rule["bundleIdentifier"] as? String
            ?? explicitReference?["bundleIdentifier"] as? String,
          role: rule["role"] as? String,
          titleContains: rule["titleContains"] as? String,
          titleEquals: rule["titleEquals"] as? String, isExcluded: true)
        guard uniqueRules.insert(normalized).inserted else { return true }
      }
    }
    return false
  }

  private static func encodeDocument(_ document: ConfigurationDocument) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(document)
  }

  private static func sanitizeWorkspace(_ workspace: WorkspaceDefinition) throws
    -> WorkspaceDefinition
  {
    let name = workspace.name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name.count <= 128 else {
      throw ConfigurationStoreError.invalidWorkspaceName
    }
    var regions: Set<RegionID> = []
    var references: Set<WindowRef> = []
    for binding in workspace.bindings {
      guard regions.insert(binding.regionID).inserted else {
        throw ConfigurationStoreError.invalidWorkspaceBindings
      }
      if let reference = binding.rule.explicitReference, !references.insert(reference).inserted {
        throw ConfigurationStoreError.invalidWorkspaceBindings
      }
    }
    return WorkspaceDefinition(
      id: workspace.id, name: name, layoutID: workspace.layoutID,
      displayID: workspace.displayID, displayTopologyShape: workspace.displayTopologyShape,
      bindings: workspace.bindings, mode: workspace.mode,
      exclusionRules: workspace.exclusionRules,
      automaticReflowEnabled: workspace.automaticReflowEnabled)
  }

  private static func atomicWrite(_ data: Data, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let temporaryURL = url.deletingLastPathComponent()
      .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    let descriptor = temporaryURL.path.withCString {
      Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL, mode_t(S_IRUSR | S_IWUSR))
    }
    guard descriptor >= 0 else { throw Self.posixError() }
    var activeDescriptor = descriptor
    defer {
      if activeDescriptor >= 0 { _ = Darwin.close(activeDescriptor) }
      try? FileManager.default.removeItem(at: temporaryURL)
    }
    try data.withUnsafeBytes { bytes in
      guard var address = bytes.baseAddress else { return }
      var remaining = bytes.count
      while remaining > 0 {
        let written = Darwin.write(activeDescriptor, address, remaining)
        guard written > 0 else { throw Self.posixError() }
        remaining -= written
        address = address.advanced(by: written)
      }
    }
    guard Darwin.fsync(activeDescriptor) == 0 else { throw Self.posixError() }
    guard Darwin.close(activeDescriptor) == 0 else {
      activeDescriptor = -1
      throw Self.posixError()
    }
    activeDescriptor = -1
    let renameResult = temporaryURL.path.withCString { source in
      url.path.withCString { destination in Darwin.rename(source, destination) }
    }
    guard renameResult == 0 else { throw Self.posixError() }
  }

  private static func readConfigurationData(from url: URL) throws -> Data {
    let descriptor = url.path.withCString {
      Darwin.open($0, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    }
    guard descriptor >= 0 else { throw ConfigurationStoreError.cannotWrite(url) }
    defer { _ = Darwin.close(descriptor) }

    var status = stat()
    guard Darwin.fstat(descriptor, &status) == 0 else {
      throw ConfigurationStoreError.cannotWrite(url)
    }
    guard status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
      throw ConfigurationStoreError.corruptConfiguration
    }
    guard status.st_size >= 0 else { throw ConfigurationStoreError.corruptConfiguration }
    guard UInt64(status.st_size) <= UInt64(maximumBytes) else {
      throw ConfigurationStoreError.fileTooLarge
    }

    var data = Data()
    data.reserveCapacity(Int(status.st_size))
    var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
    while data.count <= maximumBytes {
      let requested = min(buffer.count, maximumBytes + 1 - data.count)
      let count = buffer.withUnsafeMutableBytes { bytes in
        guard let baseAddress = bytes.baseAddress else { return 0 }
        return Darwin.read(descriptor, baseAddress, requested)
      }
      if count < 0 {
        if errno == EINTR { continue }
        throw ConfigurationStoreError.cannotWrite(url)
      }
      if count == 0 { return data }
      data.append(contentsOf: buffer.prefix(count))
    }
    throw ConfigurationStoreError.fileTooLarge
  }

  private static func posixError() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }

  private static func defaultFileURL() -> URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("PaneSketch", isDirectory: true)
      .appendingPathComponent("configuration.json", isDirectory: false)
  }
}

actor ProcessFileLockRegistry {
  private struct Waiter {
    var id: UUID
    var deadline: ContinuousClock.Instant
    var continuation: CheckedContinuation<Void, any Error>
    var timeoutTask: Task<Void, Never>
  }

  static let shared = ProcessFileLockRegistry()

  private var heldKeys: Set<String> = []
  private var waitersByKey: [String: [Waiter]] = [:]
  private var waiterEnqueueObserverForTesting: (@Sendable (String) -> Void)?
  private var beforeWaiterResumeObserverForTesting: (@Sendable (String) async -> Void)?

  func setWaiterObserversForTesting(
    onEnqueue: (@Sendable (String) -> Void)?,
    beforeResume: (@Sendable (String) async -> Void)?
  ) {
    waiterEnqueueObserverForTesting = onEnqueue
    beforeWaiterResumeObserverForTesting = beforeResume
  }

  func acquire(_ key: String, until deadline: ContinuousClock.Instant) async throws {
    try Task.checkCancellation()
    guard ContinuousClock.now < deadline else {
      throw ConfigurationStoreError.configurationLockTimedOut(URL(fileURLWithPath: key))
    }
    if heldKeys.insert(key).inserted { return }
    let id = UUID()
    let _: Void = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        if Task.isCancelled {
          continuation.resume(throwing: CancellationError())
        } else if ContinuousClock.now >= deadline {
          continuation.resume(
            throwing: ConfigurationStoreError.configurationLockTimedOut(
              URL(fileURLWithPath: key)))
        } else if heldKeys.insert(key).inserted {
          continuation.resume()
        } else {
          let remaining = ContinuousClock.now.duration(to: deadline)
          let timeoutTask = Task.detached { [weak self] in
            do { try await Task.sleep(for: remaining) } catch { return }
            await self?.expireWaiter(id, for: key)
          }
          waitersByKey[key, default: []].append(
            Waiter(
              id: id, deadline: deadline, continuation: continuation, timeoutTask: timeoutTask))
          waiterEnqueueObserverForTesting?(key)
        }
      }
    } onCancel: {
      Task { await self.cancelWaiter(id, for: key) }
    }
  }

  private func expireWaiter(_ id: UUID, for key: String) {
    guard var waiters = waitersByKey[key],
      let index = waiters.firstIndex(where: { $0.id == id })
    else { return }
    let waiter = waiters.remove(at: index)
    if waiters.isEmpty {
      waitersByKey.removeValue(forKey: key)
    } else {
      waitersByKey[key] = waiters
    }
    waiter.timeoutTask.cancel()
    waiter.continuation.resume(
      throwing: ConfigurationStoreError.configurationLockTimedOut(
        URL(fileURLWithPath: key)))
  }

  private func cancelWaiter(_ id: UUID, for key: String) {
    guard var waiters = waitersByKey[key],
      let index = waiters.firstIndex(where: { $0.id == id })
    else { return }
    let waiter = waiters.remove(at: index)
    if waiters.isEmpty {
      waitersByKey.removeValue(forKey: key)
    } else {
      waitersByKey[key] = waiters
    }
    waiter.timeoutTask.cancel()
    waiter.continuation.resume(throwing: CancellationError())
  }

  func release(_ key: String) async {
    while var waiters = waitersByKey[key], !waiters.isEmpty {
      let waiter = waiters.removeFirst()
      if waiters.isEmpty {
        waitersByKey.removeValue(forKey: key)
      } else {
        waitersByKey[key] = waiters
      }
      waiter.timeoutTask.cancel()
      guard ContinuousClock.now < waiter.deadline else {
        waiter.continuation.resume(
          throwing: ConfigurationStoreError.configurationLockTimedOut(
            URL(fileURLWithPath: key)))
        continue
      }
      await beforeWaiterResumeObserverForTesting?(key)
      waiter.continuation.resume()
      return
    }
    heldKeys.remove(key)
  }
}

private enum JSONDepthScanner {
  static func isWithinLimit(_ data: Data, maximumDepth: Int) -> Bool {
    var depth = 0
    var insideString = false
    var escaped = false
    for byte in data {
      if insideString {
        if escaped {
          escaped = false
        } else if byte == 0x5C {
          escaped = true
        } else if byte == 0x22 {
          insideString = false
        }
        continue
      }
      if byte == 0x22 {
        insideString = true
      } else if byte == 0x7B || byte == 0x5B {
        depth += 1
        if depth > maximumDepth { return false }
      } else if byte == 0x7D || byte == 0x5D {
        depth -= 1
        if depth < 0 { return false }
      }
    }
    return depth == 0 && !insideString
  }
}
