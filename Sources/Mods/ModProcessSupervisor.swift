import Foundation

/// Tracks captures independently of the windows and runtimes that started them.
actor ModProcessSupervisor {
  private var operations: [UUID: Task<ModExecResult, any Error>] = [:]
  private var stopping = false

  func capture(
    timeout: Duration, waitForTimeout: @escaping ModProcessCapture.Timeout,
    launch: @escaping ModProcessCapture.Launch
  ) async throws -> ModExecResult {
    guard !stopping else { throw CancellationError() }
    try Task.checkCancellation()
    let id = UUID()
    let capture = ModProcessCapture(timeout: timeout, waitForTimeout: waitForTimeout, launch: launch)
    let operation = Task { try await capture.collect() }
    operations[id] = operation
    defer { operations.removeValue(forKey: id) }
    return try await withTaskCancellationHandler {
      try await operation.value
    } onCancel: {
      operation.cancel()
    }
  }

  func shutdown() async {
    stopping = true
    let active = Array(operations.values)
    for operation in active {
      operation.cancel()
    }
    for operation in active {
      _ = await operation.result
    }
  }
}
