import AppKit
import Foundation
import PaneSketchApplication

/// Converts AppKit's screen-parameter notification into a semantic topology-change stream.
@MainActor
public final class MacDisplayParameterNotifier: DisplayTopologyChangePort {
  private var observer: NSObjectProtocol?
  private var continuations: [UUID: AsyncStream<Void>.Continuation] = [:]

  public init() {
    observer = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.publishChange() }
    }
  }

  isolated deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  public func topologyChanges() -> AsyncStream<Void> {
    let identifier = UUID()
    let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
    continuations[identifier] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor [weak self] in self?.removeContinuation(identifier) }
    }
    return stream
  }

  private func publishChange() {
    for continuation in continuations.values { continuation.yield(()) }
  }

  private func removeContinuation(_ identifier: UUID) {
    continuations.removeValue(forKey: identifier)
  }
}
