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

  var isClosed: Bool {
    queue.sync { closed }
  }

  // MARK: - Data stream

  /// Reads the terminal stream, resuming dropped data connections with the exact byte count.
  func runDataStream(first: RexWebSocket, bytes: RexByteQueue,
                     handshake: RexOneShot<RexDataHandshake.Welcome>) async {
    var stream = RexDataStreamState()
    var socket: RexWebSocket? = first
    var attempt = 0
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
        if stream.connections > connectionsBefore { attempt = 0 }
      }
      guard !isClosed, !Task.isCancelled, RexDataStreamState.canResume(after: lastError),
            let resume = stream.resumeMessage(), attempt < Self.maxReconnectAttempts else {
        let error = lastError ?? RexError.connectionClosed("data connection closed")
        await handshake.resolve(.failure(error))
        bytes.close(lastError)
        return
      }
      stream.connectionLost()
      attempt += 1
      try? await Task.sleep(for: Self.backoff(attempt))
      // A restart replaced this stream while it slept.
      guard !Task.isCancelled else { return }
      let next = RexWebSocket(socketPath: socketPath, resource: "/api/data", subprotocol: RexAPI.dataSubprotocol)
      do {
        try await next.connect()
        next.sendBinary(resume)
        dataSocket = next
        socket = next
        queue.async { self.messageCounts["data_resume", default: 0] += 1 }
      } catch {
        lastError = error
        socket = nil
      }
    }
  }

  private func read(_ socket: RexWebSocket, stream: inout RexDataStreamState, bytes: RexByteQueue,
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

  /// Sends `SessionEvent.status` when it changes. On `queue`.
  func setStatus(_ text: String?) {
    guard text != statusText else { return }
    statusText = text
    receive?(.status(text))
  }

  /// Drops the current stream and opens a new one with a new ticket and a fresh snapshot.
  /// On `queue`; does nothing while a restart is running.
  func restartStream() {
    guard !closed, restartTask == nil else { return }
    messageCounts["data_restart", default: 0] += 1
    setStatus(Self.reconnectingStatus)
    // Callbacks from the old stream are ignored from here on.
    streamGeneration += 1
    let oldPump = pump
    let oldSocket = dataSocket
    pump = nil
    let first = restartCount
    restartCount += 1
    restartTask = Task { [weak self] in
      oldPump?.cancel()
      oldSocket?.close()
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
      guard !Task.isCancelled, !isClosed else { return }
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
        queue.async { self.restartSucceeded(opened) }
        return
      } catch {
        if Self.isFinalRestartError(error) {
          restartFailed("Rex: \(error)")
          return
        }
        queue.async { self.messageCounts["data_restart_failed", default: 0] += 1 }
      }
    }
  }

  private func restartSucceeded(_ opened: OpenedStream) {
    restartTask = nil
    guard !closed else {
      opened.pump.cancel()
      dataSocket?.close()
      return
    }
    install(opened)
    if !controlDown { setStatus(nil) }
    // A stream that stays up for 30 s resets the restart backoff.
    let generation = streamGeneration
    queue.asyncAfter(deadline: .now() + .seconds(30)) {
      if generation == self.streamGeneration { self.restartCount = 0 }
    }
  }

  private func restartFailed(_ message: String) {
    queue.async {
      self.restartTask = nil
      guard !self.closed else { return }
      self.setStatus(nil)
      self.receive?(.error(message))
    }
  }

  /// `data.connect` failures that another attempt cannot fix: the session or block is gone.
  static func isFinalRestartError(_ error: Error) -> Bool {
    if case let RexError.remote(code, _, _) = error {
      return ["session_not_found", "not_found", "bad_request", "forbidden"].contains(code)
    }
    return false
  }
}
