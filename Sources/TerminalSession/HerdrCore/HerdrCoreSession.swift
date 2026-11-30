import Foundation

public actor HerdrCoreSession {
  typealias ProgramStatusScheduler = @Sendable (DispatchTimeInterval, @escaping @Sendable () -> Void) -> Void

  static let gridLimit = 4096
  let queue: DispatchSerialQueue
  let clipboard = ClipboardGate()
  private let programStatus = ProgramStatusUpdates()
  private let scheduleProgramStatus: ProgramStatusScheduler
  let client: HerdrCoreClient
  let reference: HerdrCoreReference
  var screen: VTScreen?
  var colors = [String: String]()
  var forwardingInput = false
  var desired = TerminalGridSize(columns: 80, rows: 24, cellWidth: 8, cellHeight: 16)
  var focused: Bool?
  var receive: (@Sendable (SessionEvent) -> Void)?
  var closed = false
  var ready = false
  private var restoring: Bool
  private var attempt: UUID?
  private var inputChannel: UInt32?
  private var receivedGrid = false
  private var hasExited = false
  private var backoff = 0.25
  private var publishPending = false
  private(set) var reportedSize: (Int, Int)?

  public init(reference: HerdrCoreReference, restoring: Bool = false) {
    self.init(reference: reference, restoring: restoring, scheduleProgramStatus: nil)
  }

  init(reference: HerdrCoreReference, restoring: Bool = false, scheduleProgramStatus: ProgramStatusScheduler?) {
    let queue = DispatchSerialQueue(label: "swift-terminal.hc.pane")
    self.queue = queue
    self.reference = reference
    self.restoring = restoring
    self.scheduleProgramStatus = scheduleProgramStatus ?? { delay, work in
      queue.asyncAfter(deadline: .now() + delay, execute: work)
    }
    client = HerdrCoreClient.shared(path: reference.socketPath)
  }

  isolated deinit {
    if let attempt { client.enqueue { $0.detach(attempt) } }
  }

  nonisolated public var unownedExecutor: UnownedSerialExecutor {
    queue.asUnownedSerialExecutor()
  }

  nonisolated func enqueue(_ work: @escaping @Sendable (isolated HerdrCoreSession) -> Void) {
    queue.async { self.assumeIsolated(work) }
  }

  func begin() {
    guard !closed, acceptGrid(columns: desired.columns, rows: desired.rows) else { return }
    let previous = attempt
    let id = UUID()
    attempt = id
    receivedGrid = false
    let attach = HCAttempt(id: id, terminal: reference.terminal,
                           columns: desired.columns, rows: desired.rows) { [weak self] event in
      self?.enqueue { pane in
        if pane.attempt == id { pane.handle(event) }
      }
    }
    client.enqueue {
      $0.attach(attach)
      if let previous { $0.detach(previous) }
    }
  }

  private func handle(_ event: HCAttempt.Event) {
    switch event {
    case let .inputChannel(channel):
      inputChannel = channel
      guard channel != nil else { return }
      sendSize()
      if let focused { sendInput(.focus, Data([focused ? 1 : 0])) }
    case let .reportedSize(cols, rows):
      // The authoritative output boundary is the observer's in-stream RESIZE.
      reportedSize = (cols, rows)
    case let .programStatus(records):
      updateProgramStatus(records)
    case let .grid(cols, rows):
      guard acceptGrid(columns: cols, rows: rows) else { return }
      do {
        if !receivedGrid {
          screen = try makeScreen(columns: cols, rows: rows)
          receivedGrid = true
        }
        screen?.resize(columns: cols, rows: rows, cellWidth: desired.cellWidth, cellHeight: desired.cellHeight,
                       gridLimit: Self.gridLimit)
      } catch {
        finish(.invalid("Could not create herdr-core terminal screen"))
      }
    case let .output(channel, bytes):
      guard receivedGrid, let screen, let attempt else {
        finish(.invalid("herdr-core observer sent DATA before RESIZE"))
        return
      }
      screen.feed(bytes)
      client.enqueue { $0.send(.credit, channel: channel, HCFrame.bytes(UInt32(bytes.count)), owner: attempt) }
      if !ready {
        ready = true
        restoring = false
        backoff = 0.25
        receive?(.status(nil))
      }
      schedulePublish()
    case .waitingForRestart:
      inputChannel = nil
      ready = false
      receive?(.status("端末の再起動を待っています…"))
    case .restarted:
      begin()
    case let .exited(code):
      programExited(code)
    case let .failure(error):
      finish(error)
    }
  }

  private func updateProgramStatus(_ records: [ProgramStatusRecords.Record]) {
    // The core owns the complete snapshot, including what survives process exit.
    programStatus.update { $0.replace(with: records) }
    programStatus.schedule(scheduleProgramStatus) { [weak self] event in
      self?.assumeIsolated { if !$0.closed { $0.receive?(event) } }
    }
  }

  private func programExited(_ code: UInt32) {
    hasExited = true
    if let screen { receive?(.frame(screen.frame())) }
    inputChannel = nil
    ready = false
    receive?(.status(nil))
    receive?(.exited(code, 0))
  }

  func acceptGrid(columns: Int, rows: Int) -> Bool {
    guard columns <= Self.gridLimit, rows <= Self.gridLimit else {
      finish(.invalid("herdr-core grid \(columns)×\(rows) exceeds the \(Self.gridLimit) per-side limit"))
      return false
    }
    return true
  }

  private func finish(_ error: HCError) {
    releaseAttempt()
    switch error {
    case .disconnected:
      retry("再接続中… hc server start で herdr-core を起動できます")
    case let .timedOut(method):
      retry("再接続中… \(method) がタイムアウトしました")
    default:
      closed = true
      if restoring, case let .rpc(kind, _) = error, kind == "not_found" || kind == "finished" {
        receive?(.restoreTargetMissing)
      } else {
        receive?(.status(error.description))
        receive?(.error(error.description))
      }
    }
  }

  private func retry(_ message: String) {
    guard !hasExited else { return }
    receive?(.status(message))
    queue.asyncAfter(deadline: .now() + backoff) { [weak self] in self?.assumeIsolated { $0.begin() } }
    backoff = min(8, backoff * 2)
  }

  func releaseAttempt() {
    if let attempt { client.enqueue { $0.detach(attempt) } }
    attempt = nil
    inputChannel = nil
    ready = false
    reportedSize = nil
  }

  private func makeScreen(columns: Int, rows: Int) throws -> VTScreen {
    // The core owns OSC 7501 state, including across replacement paints.
    let screen = try VTScreen(columns: columns, rows: rows)
    screen.write = { [weak self] bytes in
      self?.assumeIsolated { pane in
        if pane.forwardingInput { pane.sendInput(.data, bytes) }
      }
    }
    screen.receive = { [weak self] event in self?.assumeIsolated { $0.receive?(event) } }
    screen.clipboard = clipboard
    screen.setAnswersClipboardReads(false)
    screen.deliverConfirmedClipboard = { [weak self] value in
      self?.enqueue { if !$0.closed { $0.receive?(.clipboard(value)) } }
    }
    screen.configureColors(colors)
    return screen
  }

  func schedulePublish() {
    guard !publishPending else { return }
    publishPending = true
    queue.asyncAfter(deadline: .now() + .milliseconds(8)) { [weak self] in
      self?.assumeIsolated { pane in
        pane.publishPending = false
        guard !pane.closed, let screen = pane.screen else { return }
        screen.updateSearch()
        pane.receive?(.frame(screen.frame()))
      }
    }
  }

  func sendInput(_ kind: HCFrame.Kind, _ data: Data) {
    guard let channel = inputChannel, let attempt, !data.isEmpty else { return }
    client.enqueue { $0.send(kind, channel: channel, data, owner: attempt) }
  }

  func sendSize() {
    guard inputChannel != nil else { return }
    let size = HCFrame.bytes(UInt16(desired.columns)) + HCFrame.bytes(UInt16(desired.rows))
    sendInput(.resize, size)
  }
}
