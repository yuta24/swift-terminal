import Darwin
import Foundation

enum ModSpawn {
  static func start(
    _ executable: String, args: [String], cwd: String, environment: [String: String],
    output: (stdout: Int32, stderr: Int32)
  ) throws -> pid_t {
    var actions: posix_spawn_file_actions_t?
    try check(posix_spawn_file_actions_init(&actions))
    defer { posix_spawn_file_actions_destroy(&actions) }
    try check(posix_spawn_file_actions_addchdir(&actions, cwd))
    try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
    try check(posix_spawn_file_actions_adddup2(&actions, output.stdout, STDOUT_FILENO))
    try check(posix_spawn_file_actions_adddup2(&actions, output.stderr, STDERR_FILENO))

    var attributes: posix_spawnattr_t?
    try check(posix_spawnattr_init(&attributes))
    defer { posix_spawnattr_destroy(&attributes) }
    var mask = sigset_t()
    sigemptyset(&mask)
    try check(posix_spawnattr_setsigmask(&attributes, &mask))
    var defaults = sigset_t()
    sigfillset(&defaults)
    try check(posix_spawnattr_setsigdefault(&attributes, &defaults))
    try check(posix_spawnattr_setpgroup(&attributes, 0))
    try check(posix_spawnattr_setflags(
      &attributes, Int16(bitPattern: UInt16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
          | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
    ))

    let argv = try vector([executable] + args)
    defer { freeVector(argv) }
    let envp = try vector(environment.map { "\($0.key)=\($0.value)" })
    defer { freeVector(envp) }
    var pid: pid_t = 0
    try check(posix_spawn(&pid, executable, &actions, &attributes, argv, envp))
    return pid
  }

  static func check(_ status: Int32) throws {
    guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO) }
  }

  private static func vector(_ strings: [String]) throws -> [UnsafeMutablePointer<CChar>?] {
    var vector: [UnsafeMutablePointer<CChar>?] = []
    for string in strings {
      guard !string.utf8.contains(0), let pointer = strdup(string) else {
        freeVector(vector)
        throw ModFailure("Could not prepare program arguments or environment.")
      }
      vector.append(pointer)
    }
    vector.append(nil)
    return vector
  }

  private static func freeVector(_ vector: [UnsafeMutablePointer<CChar>?]) {
    for pointer in vector {
      free(pointer)
    }
  }
}
