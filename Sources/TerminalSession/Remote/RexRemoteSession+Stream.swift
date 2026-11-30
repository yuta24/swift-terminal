import Foundation

/// One try at this pane's data stream: from its `data.connect` ticket, through HELLO, WELCOME
/// and the snapshot, to live bytes and any RESUMEs, until it is closed. It owns its socket (the
/// first one, or the one a RESUME opens), its pump and its byte queue, and only it replaces its
/// socket. Not `Sendable`: it lives in `RexRemoteSession.attempts`, on the actor; the pump and
/// the callbacks name it by `id`.
final class RexStreamAttempt {
  let id: Int
  let bytes = RexByteQueue()
  private(set) var socket: RexWebSocket?
  var pump: Task<Void, Never>?

  init(id: Int) {
    self.id = id
  }

  /// `socket` is this attempt's connection from now on (the first, or a RESUME's).
  func use(_ socket: RexWebSocket) {
    self.socket = socket
  }

  /// Closes the socket, stops the pump, and closes the byte queue, which also wakes a snapshot
  /// decoder waiting on it.
  func close() {
    socket?.close()
    pump?.cancel()
    bytes.close(RexError.connectionClosed("data stream closed"))
  }
}

extension RexRemoteSession {
  /// A data stream opened with a new ticket, its snapshot restored, not yet live. Not `Sendable`:
  /// it carries the new `VTScreen`, and it never leaves the actor (`openStream` to `install`).
  struct OpenedStream {
    let attempt: Int
    let screen: VTScreen
    let nonce: UInt64
    let consumedBytes: Int
  }

  // MARK: - Attempts

  /// Registers a new attempt. Throws when the pane is closed.
  private func beginAttempt() throws -> RexStreamAttempt {
    try ensureStillOpen()
    lastAttemptID += 1
    let attempt = RexStreamAttempt(id: lastAttemptID)
    attempts[attempt.id] = attempt
    return attempt
  }

  /// After an `await` while opening: throws when `attempt` was closed (with the pane) or the
  /// task was cancelled meanwhile.
  private func ensureOpen(_ attempt: RexStreamAttempt) throws {
    try ensureStillOpen()
    guard attempts[attempt.id] === attempt else { throw RexError.connectionClosed(Self.closedWhileOpening) }
  }

  /// The cancellation of the task that opens attempt `id`: closes it while it is still opening.
  /// Once installed (`currentAttempt`), opening succeeded and the cancellation came too late.
  /// `openStream` returns to its caller, which installs at once, with no `await` between, so no
  /// job (this one included) runs on the actor in between.
  func cancelOpening(_ id: Int) {
    guard currentAttempt != id else { return }
    endAttempt(id)
  }

  /// Closes attempt `id` and forgets it; its later callbacks find it gone.
  func endAttempt(_ id: Int) {
    attempts.removeValue(forKey: id)?.close()
    if currentAttempt == id { currentAttempt = nil }
  }

  func closeAllAttempts() {
    for attempt in attempts.values {
      attempt.close()
    }
    attempts.removeAll()
    currentAttempt = nil
  }

  /// Whether attempt `id` is still registered (not closed).
  func isOpen(_ id: Int) -> Bool {
    attempts[id] != nil
  }

  /// The live stream's socket.
  var liveSocket: RexWebSocket? {
    currentAttempt.flatMap { attempts[$0] }?.socket
  }

  /// A RESUME's new connection for attempt `id`, before it connects: it becomes the attempt's
  /// socket (so closing the attempt closes it too), or is closed when the attempt is gone.
  func useResumeSocket(_ socket: RexWebSocket, for id: Int) -> Bool {
    guard let attempt = attempts[id] else {
      socket.close()
      return false
    }
    attempt.use(socket)
    return true
  }

  /// After the RESUME's connection is up: sends `resume` on it, while attempt `id` is still open.
  func sendResume(_ resume: Data, on socket: RexWebSocket, for id: Int) -> Bool {
    guard attempts[id]?.socket === socket else {
      socket.close()
      return false
    }
    socket.sendBinary(resume)
    messageCounts["data_resume", default: 0] += 1
    return true
  }

  // MARK: - Opening and installing

  /// `data.connect` for this pane's block, HELLO, WELCOME, and the snapshot, in a new attempt.
  /// Closing the pane or cancelling the task closes the attempt; this then throws
  /// `connectionClosed(closedWhileOpening)`.
  func openStream() async throws -> OpenedStream {
    let attempt = try beginAttempt()
    let id = attempt.id
    do {
      return try await withTaskCancellationHandler {
        try await open(attempt)
      } onCancel: { [weak self] in
        self?.enqueue { $0.cancelOpening(id) }
      }
    } catch {
      // Closed meanwhile: whatever the step failed with, the reason is the close.
      let closedMeanwhile = (try? ensureOpen(attempt)) == nil
      endAttempt(id)
      throw closedMeanwhile ? RexError.connectionClosed(Self.closedWhileOpening) : error
    }
  }

  private func open(_ attempt: RexStreamAttempt) async throws -> OpenedStream {
    // The ticket is a one-time credential: it is never logged or stored.
    let ticket = try await link.call("data.connect", .object([
      "session_id": .string(sessionID),
      "block_id": .string(blockID),
      "data_ref_id": .string("terminal"),
      "subprotocol": .string(RexAPI.dataSubprotocol)
    ]))
    try ensureOpen(attempt)
    guard let ticketText = ticket["ticket"]?.string else { throw RexError.protocolViolation("no data ticket") }
    let hello = try RexDataHandshake.hello(ticket: ticketText)

    let data = RexWebSocket(socketPath: socketPath, resource: "/api/data", subprotocol: RexAPI.dataSubprotocol)
    attempt.use(data)
    try await data.connect()
    try ensureOpen(attempt)
    data.sendBinary(hello)
    let bytes = attempt.bytes
    let handshake = RexOneShot<RexDataHandshake.Welcome>()
    let id = attempt.id
    attempt.pump = Task { [weak self] in
      await self?.runDataStream(attempt: id, first: data, bytes: bytes, handshake: handshake)
    }
    let welcome = try await handshake.value(timeout: 5)
    try ensureOpen(attempt)
    let restored = try await Self.restore(from: bytes)
    let screen = try VTScreen(adopting: restored.handle, programStatus: programStatus)
    try ensureOpen(attempt)
    openedForTesting?()
    return OpenedStream(attempt: id, screen: screen, nonce: welcome.nonce, consumedBytes: restored.consumedBytes)
  }

  /// Makes `opened` the pane's screen and live stream, in place of the one before.
  func install(_ opened: OpenedStream) {
    guard let attempt = attempts[opened.attempt] else { return }
    if let previous = currentAttempt, previous != attempt.id { endAttempt(previous) }
    let screen = opened.screen
    // The screen calls these synchronously from its own methods, which run on the actor.
    screen.receive = { [weak self] event in self?.assumeIsolated { $0.receive?(event) } }
    screen.scheduleProgramStatus = { [weak self] in
      self?.assumeIsolated { session in
        session.programStatus.schedule { delay, work in
          session.queue.asyncAfter(deadline: .now() + delay, execute: work)
        } receive: { [weak self] event in
          self?.assumeIsolated { if !$0.closed { $0.receive?(event) } }
        }
      }
    }
    screen.write = { [weak self] data in self?.assumeIsolated { $0.forward(data) } }
    // The mirror's reply would be dropped and never reach the program (the server's terminal
    // answers it), so the mirror takes no reads. Writes still reach this Mac's clipboard.
    screen.clipboard = clipboard
    screen.deliverConfirmedClipboard = { [weak self] text in
      self?.enqueue { session in
        guard !session.closed else { return }
        session.receive?(.clipboard(text))
      }
    }
    screen.setAnswersClipboardReads(false)
    if let size = requestedSize {
      screen.resize(columns: screen.columns, rows: screen.rowCount,
                    cellWidth: size.cellWidth, cellHeight: size.cellHeight)
    }
    if !appColors.isEmpty { screen.configureColors(mergedColors()) }
    self.screen = screen
    // A fresh snapshot contains screen state but cannot restore OSC 7501 reports.
    if programStatus.update({ $0.clear("") }) { screen.scheduleProgramStatus?() }
    filter = RexStreamFilter(nonce: opened.nonce)
    maxMessageBytes = link.maxMessageBytes
    currentAttempt = attempt.id
    let id = attempt.id
    attempt.bytes.goLive(consumed: opened.consumedBytes, onData: { [weak self] chunk in
      self?.enqueue { session in
        guard session.currentAttempt == id else { return }
        session.ingest(chunk)
      }
    }, onClose: { [weak self] error in
      self?.enqueue { $0.connectionEnded(error, attempt: id) }
    })
    schedulePublish()
  }

  private static func restore(from bytes: RexByteQueue) async throws -> sending RestoredTerminal {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(with: Result { try RexSnapshot.restore(from: bytes) })
      }
    }
  }
}
