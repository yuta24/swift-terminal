import Foundation

/// Resuming this pane's data connection. The server keeps a dropped stream for 60 seconds;
/// attempts back off 0.5, 1, 2, 4, 8, 8, 8 s (about 31 s in all). The control connection is the
/// link's.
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
}
