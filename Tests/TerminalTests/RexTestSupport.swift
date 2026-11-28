import Foundation
import Synchronization
@testable import TerminalSession

// Waiting in the Rex tests against `RexMockServer`: every wait has a bound, so a regression
// fails instead of stopping the run.

/// A gate a mock script waits on until the test opens it.
final class MockGate: Sendable {
  private let semaphore = DispatchSemaphore(value: 0)

  func open() {
    semaphore.signal()
  }

  func wait() {
    _ = semaphore.wait(timeout: .now() + 20)
  }
}

/// Polls `condition` until it holds; false after `timeout`.
func eventually(timeout: Duration = .seconds(10), _ condition: () async -> Bool) async -> Bool {
  let deadline = ContinuousClock.now + timeout
  while ContinuousClock.now < deadline {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return await condition()
}

/// A pane on a shared link that one more holder keeps open after the pane closes.
func sharedLinkPane(_ server: RexMockServer,
                    ownership: RexOwnership = .observe) -> (RexRemoteSession, RexSessionLink) {
  let link = RexSessionLink(socketPath: server.path, sessionID: "session:a")
  link.retain()
  link.retain()
  let session = RexRemoteSession(socketPath: server.path, target: RexTarget(sessionID: "session:a"),
                                 ownership: ownership, link: link)
  return (session, link)
}

/// `task`'s result, or nil when it has not finished within `timeout` (a regression fails
/// instead of hanging the run).
func finished<Value: Sendable>(_ task: Task<Value, Error>,
                               timeout: Duration = .seconds(10)) async -> Result<Value, Error>? {
  let box = Mutex<Result<Value, Error>?>(nil)
  Task {
    let result = await task.result
    box.withLock { $0 = result }
  }
  _ = await eventually(timeout: timeout) { box.withLock { $0 != nil } }
  return box.withLock { $0 }
}

struct TimedOut: Error {}

/// `body`'s value, or `TimedOut` after `timeout`: a test that would wait forever fails instead.
func bounded<Value: Sendable>(_ timeout: Duration = .seconds(10),
                              _ body: @escaping @Sendable () async throws -> Value) async throws -> Value {
  guard let result = await finished(Task { try await body() }, timeout: timeout) else { throw TimedOut() }
  return try result.get()
}
