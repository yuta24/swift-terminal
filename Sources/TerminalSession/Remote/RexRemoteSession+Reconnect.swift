import Foundation

/// Resuming this pane's data connection. The server keeps a dropped stream for 60 seconds;
/// attempts back off 0.5, 1, 2, 4, 8, 8, 8 s (about 31 s in all). The control connection is the
/// link's.
///
/// When a stream cannot be resumed (1013 `data reconnect required`, a refused RESUME, the old
/// client left the server, or the link came back as a new client), the pane starts over: a new
/// `data.connect` ticket, a HELLO, and a fresh snapshot in a new screen. Attempts back off the
/// same way, capped at 8 s, for as long as the block is in the session.
extension RexRemoteSession {
  static let maxReconnectAttempts = RexSessionLink.maxReconnectAttempts

  static func backoff(_ attempt: Int) -> Duration {
    RexSessionLink.backoff(attempt)
  }

  // MARK: - Data stream

  /// Reads attempt `id`'s terminal stream, resuming dropped data connections with the exact byte
  /// count. Off the actor (like the reads); it enters the actor for the attempt's socket and
  /// counters. However it ends, it fails the handshake if still waiting and closes `bytes`.
  nonisolated func runDataStream(attempt id: Int, first: RexWebSocket, bytes: RexByteQueue,
                                 handshake: RexOneShot<RexDataHandshake.Welcome>) async {
    let error = await readStream(attempt: id, first: first, bytes: bytes, handshake: handshake)
    await handshake.resolve(.failure(error ?? RexError.connectionClosed("data connection closed")))
    bytes.close(error)
  }

  /// Returns how the stream ended: nil when it closed normally.
  nonisolated private func readStream(attempt id: Int, first: RexWebSocket, bytes: RexByteQueue,
                                      handshake: RexOneShot<RexDataHandshake.Welcome>) async -> Error? {
    var stream = RexDataStreamState()
    var socket: RexWebSocket? = first
    var retries = 0
    var lastError: Error?
    while !Task.isCancelled {
      if let current = socket {
        let connectionsBefore = stream.connections
        do {
          try await read(current, stream: &stream, bytes: bytes, handshake: handshake)
          lastError = nil
        } catch {
          lastError = error
        }
        if stream.connections > connectionsBefore { retries = 0 }
      }
      guard await isOpen(id), !Task.isCancelled, RexDataStreamState.canResume(after: lastError),
            let resume = stream.resumeMessage(), retries < Self.maxReconnectAttempts else { return lastError }
      stream.connectionLost()
      retries += 1
      try? await Task.sleep(for: Self.backoff(retries))
      // The attempt is closed (pane closed, restart): the new connection is not opened, or not
      // used. Only the attempt's own socket is replaced.
      let next = RexWebSocket(socketPath: socketPath, resource: "/api/data", subprotocol: RexAPI.dataSubprotocol)
      guard !Task.isCancelled, await useResumeSocket(next, for: id) else { return Self.attemptClosed }
      do {
        try await next.connect()
        guard await sendResume(resume, on: next, for: id) else { return Self.attemptClosed }
        socket = next
      } catch {
        lastError = error
        socket = nil
      }
    }
    return lastError
  }

  /// How a closed attempt's stream ends.
  nonisolated static var attemptClosed: Error {
    RexError.connectionClosed("data connection closed")
  }

  nonisolated private func read(_ socket: RexWebSocket, stream: inout RexDataStreamState, bytes: RexByteQueue,
                                handshake: RexOneShot<RexDataHandshake.Welcome>) async throws {
    for try await message in socket.messages {
      guard case let .binary(chunk) = message else { continue }
      switch try stream.receive(chunk) {
      case let .welcome(welcome, resumed):
        if !resumed { await handshake.resolve(.success(welcome)) }
      case let .data(payload):
        bytes.append(payload)
      }
    }
  }

  // MARK: - Starting the stream over

  static let reconnectingStatus = "Rex: 再接続中…"

  /// Sends `SessionEvent.status` when it changes.
  func setStatus(_ text: String?) {
    guard text != statusText else { return }
    statusText = text
    receive?(.status(text))
  }

  /// Drops the current stream and opens a new one with a new ticket and a fresh snapshot.
  /// Does nothing while a restart is running.
  func restartStream() {
    guard !closed, restartTask == nil else { return }
    messageCounts["data_restart", default: 0] += 1
    setStatus(Self.reconnectingStatus)
    // The live attempt is closed first: its late callbacks find it gone.
    if let live = currentAttempt { endAttempt(live) }
    let first = restartCount
    restartCount += 1
    restartTask = Task { [weak self] in
      await self?.runRestart(firstAttempt: first)
    }
  }

  private func runRestart(firstAttempt: Int) async {
    var attempt = firstAttempt
    while !Task.isCancelled {
      if attempt > 0 { try? await Task.sleep(for: Self.backoff(attempt)) }
      attempt += 1
      // The control connection is reconnecting: data.connect needs it.
      while link.isDown, link.isUsable, !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(250))
      }
      guard !Task.isCancelled, !closed else { return }
      guard link.isUsable else {
        restartFailed("Rex control connection lost")
        return
      }
      guard link.view?.block(blockID) != nil else {
        restartFailed("Rex block closed")
        return
      }
      do {
        let opened = try await openStream()
        restartSucceeded(opened)
        return
      } catch {
        // Closed meanwhile (`openStream` gave up): not a failed attempt.
        if closed || Task.isCancelled { return }
        if Self.isFinalRestartError(error) {
          restartFailed("Rex: \(error)")
          return
        }
        messageCounts["data_restart_failed", default: 0] += 1
      }
    }
  }

  private func restartSucceeded(_ opened: OpenedStream) {
    restartTask = nil
    install(opened)
    if !controlDown { setStatus(nil) }
    // A stream that stays up for 30 s resets the restart backoff.
    let attempt = opened.attempt
    enqueue(after: .seconds(30)) { session in
      if attempt == session.currentAttempt { session.restartCount = 0 }
    }
  }

  private func restartFailed(_ message: String) {
    restartTask = nil
    guard !closed else { return }
    setStatus(nil)
    receive?(.error(message))
  }

  /// `data.connect` failures that another attempt cannot fix: the session or block is gone.
  nonisolated static func isFinalRestartError(_ error: Error) -> Bool {
    if case let RexError.remote(code, _, _) = error {
      return ["session_not_found", "not_found", "bad_request", "forbidden"].contains(code)
    }
    return false
  }
}
