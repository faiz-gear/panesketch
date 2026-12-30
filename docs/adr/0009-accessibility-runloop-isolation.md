# ADR 0009 · Isolate AX observers on a serial run loop

**Status**: Accepted for the local implementation. Native observer behavior still requires isolated-desktop verification.

## Context

The process observer factory, AXObserver, and window enumeration previously ran on MainActor. The per-element messaging timeout bounded one remote call, while many windows could still accumulate several calls on the UI thread. The application contract requires remote operations to use an appropriate isolated execution domain and forbids passing native AX references across that boundary.

## Decision

MacAccessibilityObserverRuntime owns all AXObserver, application and window AXUIElement, window lists, and retained C callback contexts. Its actor uses one process-lifetime SerialExecutor backed by a dedicated CFRunLoop thread. AX observer sources are added and removed on that run loop. Factory and window observer wrappers remain on MainActor and exchange only identifiers, immutable process snapshots, a privacy-safe AsyncStream continuation, a thread-safe validity gate, and Boolean results.

The run-loop address is held as an integer inside an OSAllocatedUnfairLock. The actual run loop remains owned by its dedicated thread. The executor schedules actor jobs with CFRunLoopPerformBlock and wakes the loop. No native AX object or run-loop reference is returned to the UI actor.

Every remote AX element receives the existing 50 ms messaging timeout. Window refresh yields between windows and checks the validity gate before remote calls. Revocation synchronously invalidates the gate on MainActor. After native registration succeeds, the factory re-reads the PID and only accepts an observer when the live bundle identifier and known launch date still match. Stale registration results are closed after returning to the current observer generation. A failed window-notification registration reports an incomplete refresh and enters the existing bounded retry path. Observer removal is queued on the dedicated runtime actor, so UI teardown does not wait for a remote AX call. Internal callers and diagnostics can await completion through the observer wrapper's cleanup method.

## Consequences

- UI work is not blocked by process observer creation or per-window AX reads.
- AX callback delivery, source registration, source removal, and AX element access share one serial run loop.
- Observer cleanup is asynchronous. The gate suppresses callbacks immediately, and removal completes when the runtime actor processes its queued close operation. An internal awaitable cleanup point is available while the public synchronous notifier stop remains non-blocking.
- Unit evidence proves actor execution on the dedicated non-main thread and UI-actor progress while that executor is blocked. Fake ports still do not prove real AXObserver registration, source removal, callback delivery, or callback-context release.
- A single process-lifetime run-loop thread and a recurring distant-future keep-alive timer remain alive until process exit.
- earlier macOS minimum-target builds are required because OSAllocatedUnfairLock is available on that deployment target.

## Verification

- swift build --build-tests -Xswiftc -warnings-as-errors
- swift test --filter AXRunLoopSerialExecutorTests
- swift test --filter MacAccessibilityWindowChangeNotifierTests
- Real AX source and callback lifecycle checks remain part of V04/V05 and are not inferred from these tests.
