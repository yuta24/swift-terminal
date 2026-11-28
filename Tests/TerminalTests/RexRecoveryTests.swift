import Foundation
@testable import TerminalSession
import Testing

/// Starting a stream over after it cannot be resumed, and the control reconnect schedule.
@Suite("Rex recovery")
struct RexRecoveryTests {
  @Test func whichEndsStartTheStreamOver() {
    // 1000: the stream ended. 4000: the block closed. 1008: the block has no terminal stream.
    #expect(!RexDataStreamState.canRestart(after: nil))
    #expect(!RexDataStreamState.canRestart(after: RexError.closed(code: 4000, reason: "block closed")))
    #expect(!RexDataStreamState.canRestart(after: RexError.closed(code: 1008, reason: "data provider unavailable")))
    #expect(!RexDataStreamState.canRestart(after: RexError.dataRejected(reason: 0x07)))
    // New ticket and a fresh snapshot.
    #expect(RexDataStreamState.canRestart(after: RexError.closed(code: 1013, reason: "data reconnect required")))
    #expect(RexDataStreamState.canRestart(after: RexError.closed(code: 1001, reason: "data provider canceled")))
    #expect(RexDataStreamState.canRestart(after: RexError.closed(code: 1011, reason: "data provider failed")))
    #expect(RexDataStreamState.canRestart(after: RexError.dataRejected(reason: 0x01)))
    #expect(RexDataStreamState.canRestart(after: RexError.connectionClosed("connection dropped")))
    #expect(RexDataStreamState.canRestart(after: RexError.timeout("data handshake")))
  }

  @Test func resumableEndsAreTriedFirst() {
    // A drop the server holds for 60 s resumes; 1013 never does and goes straight to a restart.
    let drop = RexError.connectionClosed("connection dropped")
    #expect(RexDataStreamState.canResume(after: drop))
    let reconnect = RexError.closed(code: 1013, reason: "data reconnect required")
    #expect(!RexDataStreamState.canResume(after: reconnect))
    #expect(RexDataStreamState.canRestart(after: reconnect))
  }

  @Test func finalDataConnectErrors() {
    #expect(RexRemoteSession.isFinalRestartError(RexError.remote(code: "session_not_found", status: 404, message: "")))
    #expect(RexRemoteSession.isFinalRestartError(RexError.remote(code: "not_found", status: 404, message: "")))
    #expect(!RexRemoteSession.isFinalRestartError(RexError.remote(code: "unavailable", status: 503, message: "")))
    #expect(!RexRemoteSession.isFinalRestartError(RexError.notSent("data.connect: no control connection")))
    #expect(!RexRemoteSession.isFinalRestartError(RexError.closed(code: 1013, reason: "")))
  }

  @Test func backoffIsCappedAtEightSeconds() {
    let steps = (1 ... 10).map { RexSessionLink.backoff($0) }
    #expect(steps.prefix(5) == [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(8)])
    #expect(steps.dropFirst(5).allSatisfy { $0 == .seconds(8) })
  }

  @Test func forgottenTokenIsLeftOutOfTheHello() {
    let link = RexSessionLink(sessionID: "session:x")
    link.state.withLock { $0.reconnectToken = "secret" }
    link.forgetReconnectToken()
    #expect(link.state.withLock { $0.reconnectToken } == nil)
  }
}
