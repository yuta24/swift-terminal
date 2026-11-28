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
