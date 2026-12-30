import Foundation
import PaneSketchApplication

/// Bounds a read-only snapshot that must be performed on the main actor. The unstructured tasks
/// are intentional because structured cancellation waits for an already queued MainActor task to
/// finish, which would defeat the caller's deadline when that actor is stalled. A late snapshot is
/// discarded by the one-shot result gate. Callers must keep the operation free of side effects.
enum MainActorDeadline {
  static func run<Value: Sendable>(
    until deadline: ContinuousClock.Instant,
    operation: @escaping @MainActor @Sendable () -> Value
  ) async throws -> Value {
    guard ContinuousClock.now < deadline else { throw WindowAccessPortError.timeout }

    return try await withCheckedThrowingContinuation { continuation in
      let result = MainActorDeadlineResult(continuation, deadline: deadline)
      let timer = Task.detached {
        do {
          try await ContinuousClock().sleep(until: deadline)
        } catch {
          return
        }
        _ = await result.finish(.failure(WindowAccessPortError.timeout))
      }
      Task { @MainActor in
        guard await result.canRunSnapshot() else { return }
        guard ContinuousClock.now < deadline else {
          _ = await result.finish(.failure(WindowAccessPortError.timeout))
          return
        }
        let value = operation()
        if await result.finish(.success(value)) { timer.cancel() }
      }
    }
  }
}

private actor MainActorDeadlineResult<Value: Sendable> {
  private let deadline: ContinuousClock.Instant
  private var continuation: CheckedContinuation<Value, any Error>?
  private var isFinished = false

  init(_ continuation: CheckedContinuation<Value, any Error>, deadline: ContinuousClock.Instant) {
    self.continuation = continuation
    self.deadline = deadline
  }

  func canRunSnapshot() -> Bool {
    guard !isFinished else { return false }
    guard ContinuousClock.now < deadline else {
      _ = finish(.failure(WindowAccessPortError.timeout))
      return false
    }
    return true
  }

  @discardableResult
  func finish(_ result: Result<Value, any Error>) -> Bool {
    guard !isFinished else { return false }
    isFinished = true
    let continuation = self.continuation
    self.continuation = nil
    if case .success = result, ContinuousClock.now >= deadline {
      continuation?.resume(throwing: WindowAccessPortError.timeout)
    } else {
      continuation?.resume(with: result)
    }
    return true
  }
}
