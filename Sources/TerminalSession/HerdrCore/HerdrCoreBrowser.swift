import Darwin
import Foundation

public enum HerdrCoreBrowser {
  private static func socketPath() throws -> String {
    let env = ProcessInfo.processInfo.environment
    if let path = env["HC_SOCKET"], !path.isEmpty { return path }
    let configured = env["HC_SESSION"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let session = configured.isEmpty ? "default" : configured
    let forbidden = CharacterSet(charactersIn: #"/\:*?"<>|"#).union(.controlCharacters)
    guard session != ".", session != "..", session.rangeOfCharacter(from: forbidden) == nil else {
      throw HCError.invalid("Invalid HC_SESSION name")
    }
    let runtime = "/run/user/\(getuid())"
    var directory: ObjCBool = false
    let base: String
    if let path = env["XDG_RUNTIME_DIR"], !path.isEmpty {
      base = path + "/herdr-core"
    } else if FileManager.default.fileExists(atPath: runtime, isDirectory: &directory), directory.boolValue {
      base = runtime + "/herdr-core"
    } else {
      let home = env["HOME"] ?? NSHomeDirectory()
      let state = env["XDG_STATE_HOME"] ?? ""
      base = (state.isEmpty ? home + "/.local/state" : state) + "/herdr-core/" + session
    }
    return base + "/\(session).sock"
  }

  public static func list(path: String? = nil) async throws -> [HerdrCoreReference] {
    let path = try path ?? socketPath()
    let result = try await HerdrCoreClient.shared(path: path).call("terminal.list")
    guard let terminals = result["terminals"]?.array else { throw HCError.invalid("Invalid terminal.list result") }
    return terminals.filter { $0["state"]?.string == "live" }.compactMap { reference($0, path: path) }
  }

  public static func run(path: String? = nil) async throws -> HerdrCoreReference {
    let path = try path ?? socketPath()
    let shell = try loginShell()
    let result = try await HerdrCoreClient.shared(path: path).call("terminal.run", [
      "argv": .array([.string(shell), .string("-l")])
    ])
    guard let reference = reference(result, path: path) else { throw HCError.invalid("Invalid terminal.run result") }
    return reference
  }

  private static func loginShell() throws -> String {
    var entry = passwd()
    var result: UnsafeMutablePointer<passwd>?
    var storage = [CChar](repeating: 0, count: max(1024, sysconf(_SC_GETPW_R_SIZE_MAX)))
    return try storage.withUnsafeMutableBufferPointer { bytes in
      guard getpwuid_r(getuid(), &entry, bytes.baseAddress, bytes.count, &result) == 0,
            result != nil, let shell = entry.pw_shell, shell.pointee != 0 else {
        throw HCError.invalid("Could not determine your login shell")
      }
      return String(cString: shell)
    }
  }

  private static func reference(_ record: JSONValue, path: String) -> HerdrCoreReference? {
    guard let id = record["address"]?.string, !id.contains("/") else { return nil }
    let label = [record["name"]?.string, record["title"]?.string].compactMap(\.self).first { !$0.isEmpty } ?? id
    return HerdrCoreReference(socketPath: path, terminal: id, label: label)
  }
}
