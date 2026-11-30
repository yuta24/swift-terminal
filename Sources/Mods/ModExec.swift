import Foundation

public struct ModExecRequest: Sendable {
  public let program: String
  public let arguments: [String]
  public let cwd: String?
  public let timeout: Duration

  public init(program: String, arguments: [String], cwd: String? = nil, timeout: Duration = ModLimits.execTimeout) {
    self.program = program
    self.arguments = arguments
    self.cwd = cwd
    self.timeout = timeout
  }
}

public struct ModExecResult: Sendable, Equatable {
  public let code: Int32
  public let stdout: String
  public let stderr: String
  public let timedOut: Bool
  public let truncated: Bool

  public init(code: Int32, stdout: String, stderr: String, timedOut: Bool, truncated: Bool) {
    self.code = code
    self.stdout = stdout
    self.stderr = stderr
    self.timedOut = timedOut
    self.truncated = truncated
  }
}

public struct ModExec: Sendable {
  let programs: [String]
  let isApproved: @Sendable () -> Bool
  let run: @Sendable (ModExecRequest) async throws -> ModExecResult

  public init(
    programs: [String],
    isApproved: @escaping @Sendable () -> Bool,
    run: @escaping @Sendable (ModExecRequest) async throws -> ModExecResult
  ) {
    self.programs = programs
    self.isApproved = isApproved
    self.run = run
  }

  static func isProgramName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
  }
}
