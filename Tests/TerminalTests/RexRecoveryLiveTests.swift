import Foundation
@testable import TerminalSession
import Testing

/// Opt-in (REX_INTEGRATION=1): a pane on a temporary session of its own comes back after its
/// client expired (new client, new ticket, fresh snapshot). The session is destroyed afterwards;
/// user sessions are never touched.
@Suite("Live Rex recovery (opt-in)", .serialized)
struct RexRecoveryLiveTests {
  static let enabled = ProcessInfo.processInfo.environment["REX_INTEGRATION"] == "1"

  final class Statuses: @unchecked Sendable {
    private let lock = NSLock()
    private var values = [String?]()
    private var errorValues = [String]()

    func append(_ event: SessionEvent) {
      lock.withLock {
        switch event {
        case let .status(text): values.append(text)
        case let .error(message): errorValues.append(message)
        default: break
        }
      }
    }

    var all: [String?] {
      lock.withLock { values }
    }

    var errors: [String] {
      lock.withLock { errorValues }
    }
  }

  @Test(.enabled(if: enabled))
  func paneComesBackAsANewClient() async throws {
    let socket = ProcessInfo.processInfo.environment["REX_SOCKET"] ?? RexAPI.defaultSocketPath
    let creator = try await RexControlClient.connect(socketPath: socket)
    let created = try await creator.call("session.create", .object([
      "label": .string("swift-terminal-recovery-test"),
      "initial_windows": .array([.object([
        "window_label": .string("recovery"),
        "layout": .object(["block": .object(["flavor": .string("com.superlogical.terminal.shell")])])
      ])])
    ]))
    let sessionID = try #require(created["session_id"]?.string)
    let pane = RexRemoteSession(
      socketPath: socket, target: RexTarget(sessionID: sessionID), clientName: "swift-terminal-tests",
      ownership: .request
    )
    let statuses = Statuses()
    do {
      try pane.start { statuses.append($0) }
      func line(_ text: String) -> @Sendable (TerminalFrame) -> Bool {
        { frame in frame.plainText.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == text } }
      }
      #expect(await pane.waitForFrame(timeout: 10) { _ in true } != nil)
      try await Task.sleep(for: .seconds(1))
      pane.send(Data("echo before-$((2*3))\r".utf8))
      #expect(await pane.waitForFrame(timeout: 10, where: line("before-6")) != nil)

      pane.simulateClientExpiry()
      // Wait for the restart to finish: a status shown, then cleared.
      let deadline = Date().addingTimeInterval(30)
      while Date() < deadline, pane.diagnostics()["data_restart", default: 0] == 0 || statuses.all.last != .some(nil) {
        try await Task.sleep(for: .milliseconds(100))
      }
      let counts = pane.diagnostics()
      #expect(counts["control_new_client", default: 0] >= 1, "\(counts)")
      #expect(counts["data_restart", default: 0] >= 1, "\(counts)")
      #expect(statuses.all.contains(RexRemoteSession.reconnectingStatus))
      #expect(statuses.all.last == .some(nil))
      // The fresh snapshot has the earlier output, and the pane takes input again.
      #expect(await pane.waitForFrame(timeout: 10, where: line("before-6")) != nil)
      pane.send(Data("echo after-$((3*4))\r".utf8))
      #expect(await pane.waitForFrame(timeout: 20, where: line("after-12")) != nil)
      #expect(statuses.errors.isEmpty, "\(statuses.errors)")
    } catch {
      await cleanUp(creator: creator, pane: pane, sessionID: sessionID)
      throw error
    }
    await cleanUp(creator: creator, pane: pane, sessionID: sessionID)
  }

  private func cleanUp(creator: RexControlClient, pane: RexRemoteSession, sessionID: String) async {
    pane.close()
    // Only this test's own session: attach (destroy needs it), then destroy.
    _ = try? await creator.call("session.attach", .object(["session_id": .string(sessionID)]))
    _ = try? await creator.call("session.destroy", .object(["session_id": .string(sessionID)]))
    await creator.close()
  }
}
