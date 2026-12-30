# ADR 0011 · Isolated cross-application E2E harness

## Status

Accepted as the implementation boundary. The runner and host protocol are not complete yet.

## Context

V05 requires real user input, an independently observed Accessibility frame, scenario-specific assertions, and cleanup of every resource owned by the run. A test host bundle can be built without launching it, but packaging evidence cannot prove input, window behavior, observation, or cleanup. The current user desktop is not an authorized disposable test session.

## Decision

- Keep the host, runner, input driver, observer, and PaneSketch as separate processes. The host has no production-module dependency.
- Use a per-run, nonce-bound command channel for host setup and cleanup. Host replies may acknowledge an owned fixture identifier and its configured behavior. They must never provide observed geometry.
- Read observed window geometry through a separate Accessibility observer that verifies the target process and owned window identity. A product plan or host configuration value cannot be used as a frame observation.
- Validate a short-lived session lease before launching a process or sending input. The lease binds the disposable session, run identifier, source-tree digest, execution-plan digest, authorized scenario, Accessibility authorization state, and display inventory. Missing or unverifiable lease data fails closed. Permission prompts and system setting changes remain manual.
- Permanently reserve the run identifier and channel nonce with a cross-process exclusive marker under a private artifacts-root directory before any external side effect. Markers contain no run data and are never released, including after a failed or crashed run. This makes valid run identifiers and channel nonces one-shot. A partial reservation remains consumed so a collision or storage error cannot make a lease reusable.
- Separate descriptive process identity from a controller-issued opaque ownership handle. Cleanup resolves only handles registered by the child-process controller. A PID or identity mismatch does not grant termination authority.
- Bound plan encoding before hashing: no more than 128 steps, 16 fixture declarations, three process roles, 32 arguments per process, and 64 KiB of encoded plan data. Oversized plans fail before any authorization or process side effect.
- Validate fixture identifiers for uniqueness and require any product configuration file to be a normalized file URL beneath a run-specific directory named for the current run ID. The launch adapter must still open it through a no-follow directory handle because path validation alone cannot establish filesystem ownership.
- A process controller that creates a child and then encounters a launch error before returning its handle must confirm cleanup of that child before throwing. The runner cannot safely infer ownership from a PID or descriptive identity returned through an error.
- Attempt cleanup on success, failure, timeout, and cancellation. Runner-side soft deadlines currently bound cleanup waits only. They request cancellation and record timeout, but do not prove an adapter or its underlying I/O has stopped. Live adapters must provide bounded, cancellation-safe I/O and confirm cleanup before the scenario can pass.
- Do not soft-time the final report commit. A late storage operation could otherwise persist a synthetic PASS after the runner returned a timeout failure. The file writer fsyncs a private temporary file and publishes it with a no-replace atomic rename. Parent-directory fsync is best effort, so the local writer guarantees complete atomic visibility during normal operation but does not claim power-loss durability for the renamed directory entry.
- Validate the report state at the file writer boundary. PASS_SYNTHETIC requires at least one successful typed step, no failure reason, and no cleanup error. FAIL requires a reason code or cleanup error. Each successful evidence step must use one of the operation/status pairs emitted by the runner.
- Bind the synthetic file writer to an execution-plan digest and expected step count. A synthetic PASS must include exactly the number of successful steps declared by that binding. This consistency check remains synthetic and does not replace scenario-specific assertions or real observations.
- Open lease files with nonblocking and no-follow flags, then verify the opened descriptor is a private regular file. This prevents a FIFO at the lease path from blocking authorization before the file-type check.
- Cancellation is checked after each successful step record and again after cleanup, immediately before report assembly. That final cancellation sample is the cutoff. Cancellation after the sample does not rewrite the report while the writer finishes the final commit. The writer must settle the commit outcome before the runner returns.
- Synthetic port tests may prove protocol and cleanup behavior. Their evidence remains synthetic and cannot advance E01–E12.
- The local completion check for V05 is separate from real execution. Host packaging alone does not satisfy the local harness criterion. Real E01–E12 results remain blocked until the complete runner is used in an authorized isolated GUI session.

## Consequences

The current preflight correctly stays BLOCKED. The strict host protocol, lease codec/verifier, one-shot run registry, synthetic runner, frame assertion validator, process-handle contract and private synthetic report writer are foundations only. Complete E01–E12 assertions, trusted source/artifact identity, live permission/display providers, production composition wiring, controlled process and pipe adapters, real input, independent AX observation, cancellation-confirmed cleanup and report integration remain local engineering work. Testing window movement, TCC states, multiple physical displays, sleep/wake, input devices, and supported applications requires the authorized external environment.

No app, host, observer, or input driver was launched to make this decision.
