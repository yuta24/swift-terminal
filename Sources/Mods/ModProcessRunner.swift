import Darwin
import Foundation

public struct ModProcessRunner: Sendable {
  private static let appProcesses = ModProcessSupervisor()
  private static let loginEnvironment = Task.detached(priority: .utility) {
    await readLoginEnvironment()
  }

  private let environment: [String: String]?
  private let home: String
  private let processes: ModProcessSupervisor
  private let waitForTimeout: ModProcessCapture.Timeout

  public init() {
    environment = nil
    home = NSHomeDirectory()
    processes = Self.appProcesses
    waitForTimeout = { try await Task.sleep(for: $0) }
  }

  init(
    environment: [String: String], home: String,
    waitForTimeout: @escaping ModProcessCapture.Timeout
  ) {
    self.environment = environment
    self.home = home
    processes = ModProcessSupervisor()
    self.waitForTimeout = waitForTimeout
  }

  /// Inject a complete environment, including PATH, without starting a login shell.
  public init(environment: [String: String], home: String) {
    self.init(environment: environment, home: home, waitForTimeout: { try await Task.sleep(for: $0) })
  }

  public func run(
    _ request: ModExecRequest, defaultWorkingDirectory: String? = nil,
    isApproved: @escaping @Sendable () -> Bool = { true }
  ) async throws -> ModExecResult {
    guard ModExec.isProgramName(request.program) else { throw ModFailure("exec requires a program name.") }
    let cwd = request.cwd ?? defaultWorkingDirectory ?? home
    guard cwd.hasPrefix("/"), !cwd.utf8.contains(0) else { throw ModFailure("exec cwd must be an absolute path.") }
    let base = if let environment { environment } else { await Self.loginEnvironment.value }
    try Task.checkCancellation()
    let limit = Duration.milliseconds(ModLimits.execMaximumTimeoutMilliseconds)
    let launch: ModProcessCapture.Launch = { output, errors in
      let directories = Self.absoluteDirectories(in: base["PATH"] ?? "/usr/bin:/bin")
      guard let executable = Self.find(request.program, in: directories) else {
        throw ModFailure("\(request.program) not found in PATH.")
      }
      guard isApproved() else { throw ModFailure("Exec is not approved. Open Settings → Mods.") }
      var environment = base
      environment["PATH"] = directories.joined(separator: ":")
      environment["PWD"] = cwd
      return try ModSpawn.start(executable, args: request.arguments, cwd: cwd, environment: environment,
                                output: (stdout: output, stderr: errors))
    }
    return try await processes.capture(timeout: min(request.timeout, limit), waitForTimeout: waitForTimeout,
                                       launch: launch)
  }

  /// Stops all app-owned CLI groups, including the shared login-shell probe.
  public static func shutdownAppProcesses() async {
    await appProcesses.shutdown()
  }

  func shutdown() async {
    await processes.shutdown()
  }

  private static func absoluteDirectories(in path: String) -> [Substring] {
    path.split(separator: ":").filter { $0.hasPrefix("/") }
  }

  private static func find(_ program: String, in directories: [Substring]) -> String? {
    for directory in directories {
      let executable = "\(directory)/\(program)"
      var info = stat()
      if stat(executable, &info) == 0, info.st_mode & S_IFMT == S_IFREG, access(executable, X_OK) == 0 {
        return executable
      }
    }
    return nil
  }

  private static func readLoginEnvironment() async -> [String: String] {
    let inherited = ProcessInfo.processInfo.environment
    let home = NSHomeDirectory()
    let shell = inherited["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
    // Ignore profile banners before the marker. NUL delimiters preserve multiline values.
    let marker = "SWIFT_TERMINAL_MOD_ENV_V1"
    let command = "/usr/bin/printf '%s\\0' '\(marker)'; /usr/bin/env -0"
    guard let result = try? await appProcesses.capture(
      timeout: ModLimits.execTimeout, waitForTimeout: { try await Task.sleep(for: $0) }, launch: { output, errors in
        try ModSpawn.start(shell, args: ["-l", "-c", command], cwd: home, environment: inherited,
                           output: (stdout: output, stderr: errors))
      }
    ), result.code == 0, !result.timedOut, !result.truncated else { return inherited }
    let entries = result.stdout.split(separator: "\0", omittingEmptySubsequences: false)
    guard let start = entries.firstIndex(where: { $0.hasSuffix(marker) }) else { return inherited }
    var environment: [String: String] = [:]
    for entry in entries.suffix(from: start + 1) {
      let pair = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      if pair.count == 2, !pair[0].isEmpty {
        environment[String(pair[0])] = String(pair[1])
      }
    }
    return environment["PATH"] == nil ? inherited : environment
  }
}
