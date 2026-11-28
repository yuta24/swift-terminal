import Foundation

/// Reconnecting both connections. The server keeps a dropped client and its data stream for
/// 60 seconds; attempts back off 0.5, 1, 2, 4, 8, 8, 8 s (about 31 s in all).
extension RexRemoteSession {
  static let maxReconnectAttempts = 7

  static func backoff(_ attempt: Int) -> Duration {
    .milliseconds(250 << min(max(attempt, 1), 5))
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

  // MARK: - Control connection

  func controlLost(_ lost: RexControlClient) async {
    guard !Task.isCancelled, !isClosed, control === lost else { return }
    queue.sync {
      controlDown = true
      connectionGeneration += 1
      if writes.inFlight != nil {
        // Its answer is gone with the connection; it may have been typed already.
        writes.abandonInFlight()
        messageCounts["abandoned_write", default: 0] += 1
      }
      sentSize = nil
      messageCounts["control_lost", default: 0] += 1
    }
    for attempt in 1 ... Self.maxReconnectAttempts {
      try? await Task.sleep(for: Self.backoff(attempt))
      guard !Task.isCancelled, !isClosed else { return }
      if await reconnectControl() { return }
    }
    queue.async {
      guard !self.closed else { return }
      self.receive?(.error("Rex control connection lost"))
    }
  }

  private func reconnectControl() async -> Bool {
    var info = RexControlClient.ClientInfo()
    info.name = clientName
    // The newest token. An attempt that got no welcome changed nothing, so it is still the newest.
    let token = queue.sync { reconnectToken }
    guard let next = try? await RexControlClient.connect(socketPath: socketPath, client: info, reconnectToken: token)
    else { return false }
    let welcome = await next.welcome
    queue.sync { reconnectToken = welcome?.reconnectToken }
    let resumed = welcome?.resumed == true
    if !resumed {
      // A new client: attach again (the old client's data stream ends with it).
      do {
        _ = try await next.call("session.attach", .object(["session_id": .string(sessionID)]))
      } catch {
        await next.close()
        return false
      }
    }
    control = next
    startEvents(next)
    queue.sync {
      controlDown = false
      messageCounts[resumed ? "control_resumed" : "control_new_client", default: 0] += 1
    }
    // A resumed owner gets its blocks back unless someone else took them meanwhile.
    if !resumed { await claimOwnership() }
    requestViewRefresh(revision: nil)
    queue.async {
      self.pumpWrites()
      self.scheduleResize()
    }
    return true
  }
}
