import Foundation

@MainActor
enum ModTermination {
  static let cleanupLimit: Duration = .seconds(2)

  static func waitForCleanup(
    waitForDeadline: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    shutdown: @escaping @MainActor () async -> Void,
    reply: @escaping @MainActor () -> Void
  ) {
    var replied = false
    let replyOnce = {
      guard !replied else { return }
      replied = true
      reply()
    }
    let deadline = Task {
      do { try await waitForDeadline(cleanupLimit) } catch { return }
      replyOnce()
    }
    // A structured task group would wait for cleanup even after the deadline.
    Task {
      await shutdown()
      deadline.cancel()
      replyOnce()
    }
  }
}
