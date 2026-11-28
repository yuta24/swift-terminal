import Foundation
import TerminalSession

// Headless probe for the Rex remote pane: attaches to an existing Rex session over the
// server's Unix socket, restores the Ghostty snapshot, prints the screen, and optionally types.
//
//   swift run RexProbe                      attach to the first session, print its screen
//   swift run RexProbe --session <label|id> [--block <id>] [--wait <seconds>]
//   swift run RexProbe --list               list sessions
//   swift run RexProbe --type-test          create a throwaway session, type into it, destroy it
//
// Tokens and data tickets are never printed.

@main
struct RexProbe {
  static func main() async {
    var arguments = Array(CommandLine.arguments.dropFirst())
    func value(_ name: String) -> String? {
      guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
      return arguments[index + 1]
    }
    let socket = value("--socket") ?? RexAPI.defaultSocketPath
    let wait = Double(value("--wait") ?? "") ?? 1.5
    do {
      if arguments.contains("--list") {
        try await list(socket: socket)
      } else if arguments.contains("--type-test") {
        try await typeTest(socket: socket)
      } else {
        let target = RexTarget(sessionLabel: value("--session"), blockID: value("--block"))
        try await attach(socket: socket, target: target, wait: wait)
      }
    } catch {
      FileHandle.standardError.write(Data("rex-probe failed: \(error)\n".utf8))
      arguments.removeAll()
      exit(1)
    }
  }

  static func list(socket: String) async throws {
    let control = try await RexControlClient.connect(socketPath: socket)
    await print("welcome: \(control.welcome.map { "\($0)" } ?? "none")")
    let sessions = try await control.call("session.list")["sessions"]?.array ?? []
    for session in sessions {
      print("\(session["session_id"]?.string ?? "?")  \(session["label"]?.string ?? "")")
    }
    await control.close()
  }

  static func attach(socket: String, target: RexTarget, wait: Double) async throws {
    let session = RexRemoteSession(socketPath: socket, target: target, clientName: "swift-terminal-probe")
    let attachment = try await session.connect()
    defer { session.close() }
    print("attached: session \(attachment.sessionLabel) (\(attachment.sessionID)) block \(attachment.blockID)")
    print("size: \(attachment.columns)x\(attachment.rows)  api revision: \(attachment.apiRevision)")
    try await Task.sleep(for: .seconds(wait))
    printScreen(session)
    print("stream messages: \(session.diagnostics())")
  }

  static func typeTest(socket: String) async throws {
    let creator = try await RexControlClient.connect(socketPath: socket)
    let created = try await creator.call("session.create", .object([
      "label": .string("swift-terminal-probe"),
      "initial_windows": .array([.object([
        "window_label": .string("probe"),
        "layout": .object(["block": .object(["flavor": .string("com.superlogical.terminal.shell")])])
      ])])
    ]))
    guard let sessionID = created["session_id"]?.string else { throw RexError.protocolViolation("no session_id") }
    print("created temporary session \(sessionID)")
    var failure: Error?
    do {
      let session = RexRemoteSession(
        socketPath: socket, target: RexTarget(sessionID: sessionID), clientName: "swift-terminal-probe"
      )
      let attachment = try await session.connect()
      print("attached: block \(attachment.blockID) \(attachment.columns)x\(attachment.rows)")
      try await Task.sleep(for: .seconds(2))
      try await session.type("echo rex-poc-$((6*7))\n")
      let frame = await session.waitForFrame(timeout: 10) { frame in
        frame.plainText.split(separator: "\n").contains { $0.hasPrefix("rex-poc-42") }
      }
      printScreen(session)
      print("stream messages: \(session.diagnostics())")
      print(frame == nil ? "TYPE TEST FAILED: output line not seen" : "TYPE TEST PASSED: typed input echoed back")
      session.close()
      if frame == nil { failure = RexError.protocolViolation("type test failed") }
      if failure == nil { try await terminalTest(socket: socket, sessionID: sessionID) }
      if failure == nil { try await layoutTest(socket: socket, sessionID: sessionID) }
    } catch {
      failure = error
    }
    // session.destroy requires this connection to be attached; the probe's own
    // control client has already closed. Attach, then destroy, and surface errors.
    _ = try await creator.call("session.attach", .object(["session_id": .string(sessionID)]))
    _ = try await creator.call("session.destroy", .object(["session_id": .string(sessionID)]))
    print("destroyed temporary session \(sessionID)")
    await creator.close()
    if let failure { throw failure }
  }

  /// `TerminalSessionProtocol` path on the probe's own session: own the block (take), resize,
  /// send, paste, a write larger than one chunk, and search.
  static func terminalTest(socket: String, sessionID: String) async throws {
    let log = EventLog()
    let session = RexRemoteSession(
      socketPath: socket, target: RexTarget(sessionID: sessionID), clientName: "swift-terminal-probe",
      ownership: .take
    )
    defer { session.close() }
    try session.start { log.append($0) }
    func expect(_ name: String, timeout: TimeInterval = 10, _ predicate: @escaping @Sendable (TerminalFrame) -> Bool)
      async throws {
      guard await session.waitForFrame(timeout: timeout, where: predicate) != nil else {
        printScreen(session)
        print("TERMINAL TEST FAILED: \(name); errors: \(log.errors)")
        throw RexError.protocolViolation("terminal test: \(name)")
      }
      print("ok: \(name)")
    }
    func line(_ prefix: String) -> @Sendable (TerminalFrame) -> Bool {
      { frame in frame.plainText.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == prefix } }
    }
    try await expect("attached") { _ in true }
    session.resize(columns: 100, rows: 30, cellWidth: 16, cellHeight: 32)
    try await expect("resized to 100x30 as owner") { $0.columns == 100 && $0.rows.count == 30 }
    session.send(Data("echo send-$((5*5))\r".utf8))
    try await expect("send", line("send-25"))
    session.paste("echo paste-$((7*7))")
    session.send(Data("\r".utf8))
    try await expect("paste", line("paste-49"))
    session.send(Data("stty -icanon -echo; head -c 300000 | wc -c; stty sane\r".utf8))
    try await Task.sleep(for: .seconds(1))
    session.send(Data(repeating: UInt8(ascii: "x"), count: 300_000))
    try await expect("300000-byte write in chunks", timeout: 20, line("300000"))
    session.search("paste-49")
    try await Task.sleep(for: .milliseconds(300))
    let found = log.searchTotal ?? 0
    print(found > 0 ? "ok: search (\(found) matches)" : "TERMINAL TEST FAILED: search")
    if found == 0 { throw RexError.protocolViolation("terminal test: search") }
    session.search(nil)
    try await reconnectTest(session, expect: expect, line: line)
    try await clientExpiryTest(session, expect: expect, line: line)
    print("stream messages: \(session.diagnostics())")
    print("TERMINAL TEST PASSED")
  }

  /// Drops both connections without close frames: the control client must resume with its
  /// token, the data stream with RESUME, and a write sent during the drop must not run twice.
  static func reconnectTest(
    _ session: RexRemoteSession,
    expect: (String, TimeInterval, @escaping @Sendable (TerminalFrame) -> Bool) async throws -> Void,
    line: (String) -> @Sendable (TerminalFrame) -> Bool
  ) async throws {
    session.simulateConnectionDrop()
    session.send(Data("echo during-$((4*4))\r".utf8))
    try await Task.sleep(for: .seconds(1))
    session.send(Data("echo after-$((3*3))\r".utf8))
    try await expect("reconnected: output after the drop", 30, line("after-9"))
    try await Task.sleep(for: .milliseconds(500))
    let lines = session.currentFrame()?.plainText.split(separator: "\n") ?? []
    let during = lines.count(where: { $0.trimmingCharacters(in: .whitespaces) == "during-16" })
    let counts = session.diagnostics()
    print("write sent during the drop ran \(during) time(s); resumes: data \(counts["data_resume"] ?? 0), "
      + "control \(counts["control_resumed"] ?? 0), new client \(counts["control_new_client"] ?? 0)")
    guard during <= 1, counts["data_resume", default: 0] >= 1, counts["control_resumed", default: 0] >= 1 else {
      throw RexError.protocolViolation("terminal test: reconnect")
    }
    print("ok: reconnect")
  }

  /// Drops both connections and forgets the control token: the link comes back as a new client
  /// and the pane starts its stream over with a new ticket and a fresh snapshot.
  static func clientExpiryTest(
    _ session: RexRemoteSession,
    expect: (String, TimeInterval, @escaping @Sendable (TerminalFrame) -> Bool) async throws -> Void,
    line: (String) -> @Sendable (TerminalFrame) -> Bool
  ) async throws {
    let restartsBefore = session.diagnostics()["data_restart", default: 0]
    session.simulateClientExpiry()
    try await Task.sleep(for: .seconds(3))
    session.send(Data("echo expired-$((8*8))\r".utf8))
    try await expect("new client: output after a fresh snapshot", 30, line("expired-64"))
    let counts = session.diagnostics()
    print("restarts: data \(counts["data_restart", default: 0] - restartsBefore), "
      + "new client \(counts["control_new_client", default: 0])")
    guard counts["data_restart", default: 0] > restartsBefore, counts["control_new_client", default: 0] >= 1 else {
      throw RexError.protocolViolation("terminal test: client expiry")
    }
    print("ok: client expiry")
  }

  static func printScreen(_ session: RexRemoteSession) {
    guard let frame = session.currentFrame() else {
      print("(no frame)")
      return
    }
    print("---- screen \(frame.columns)x\(frame.rows.count) cursor (\(frame.cursorColumn),\(frame.cursorRow)) ----")
    print(frame.plainText)
    print("----")
  }
}

/// Collects session events from the session queue.
final class EventLog: @unchecked Sendable {
  private let lock = NSLock()
  private var storedErrors = [String]()
  private var storedSearchTotal: Int?

  var errors: [String] {
    lock.withLock { storedErrors }
  }

  var searchTotal: Int? {
    lock.withLock { storedSearchTotal }
  }

  func append(_ event: SessionEvent) {
    lock.withLock {
      switch event {
      case let .error(message): storedErrors.append(message)
      case let .searchResults(total, _): storedSearchTotal = total
      default: break
      }
    }
  }
}
