import CTerminalPTY
import Darwin
import Foundation
import GhosttyVt
import Synchronization

/// Owns the PTY, child lifecycle, and VT state. Every mutable field is confined to queue.
public final class PTYSession: TerminalSessionProtocol, @unchecked Sendable {
  private let queue = DispatchQueue(label: "swift-terminal.session", qos: .userInteractive)
  private let configuration: SessionConfiguration
  private var screen: VTScreen?
  /// Thread-safe: `close()` denies a clipboard request the queue is waiting on.
  private let clipboard = ClipboardGate()
  private var receive: (@Sendable (SessionEvent) -> Void)?
  private var ptyFD: Int32 = -1
  private var child: pid_t = -1
  private var reader: DispatchSourceRead?
  private var writer: DispatchSourceWrite?
  private var timer: DispatchSourceTimer?
  private var waiter: DispatchSourceProcess?
  private let descriptorUsers = DispatchGroup()
  private var pending = Data()
  private var dirty = true
  private var started = false
  private var closed = false
  private var startedAt: UInt64 = 0
  /// `start` was called (and has not failed) or `close` was: checked before `queue.sync`, so that
  /// a second `start` throws at once instead of waiting on a queue that may be waiting on the
  /// caller (a clipboard read the UI answers from main).
  private let lifecycle = Mutex((started: false, closed: false))

  public init(configuration: SessionConfiguration = SessionConfiguration()) {
    self.configuration = configuration
  }

  deinit {
    clipboard.close()
    reader?.cancel()
    writer?.cancel()
    timer?.cancel()
    waiter?.cancel()
    if ptyFD >= 0 {
      let descriptor = ptyFD
      descriptorUsers.notify(queue: queue) { Darwin.close(descriptor) }
    }
    if child > 0 {
      let pid = child
      kill(pid, SIGHUP)
      DispatchQueue.global().async {
        // A dropped session must not leave a child or zombie behind.
        kill(-pid, SIGKILL)
        kill(pid, SIGKILL)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
      }
    }
  }

  // Keep PTY creation and event-source registration in one serial transaction.
  // `queue.sync` is safe with clipboard requests: only the first `start` gets here, and until it
  // returns there is no screen, so the queue cannot be waiting on the UI that called `start`.
  // swiftlint:disable:next function_body_length
  fileprivate func startOnQueue(
    receive: @escaping @Sendable (SessionEvent) -> Void,
    clipboard: SessionClipboard
  ) throws {
    try queue.sync {
      guard !started, !closed else { throw POSIXError(.EINVAL) }
      self.receive = receive
      let screen = try makeScreen(receive: receive)
      share(clipboard, with: screen)
      self.screen = screen
      let shell = configuration.shell
      var args = configuration.arguments ?? ["-" + URL(fileURLWithPath: shell).lastPathComponent]
      if configuration.arguments == nil, URL(fileURLWithPath: shell).lastPathComponent == "bash",
         configuration.resourcesDirectory != nil {
        args.append("--posix")
      }
      var environment = configuration.environment
      environment["TERM"] = "xterm-ghostty"
      environment["COLORTERM"] = "truecolor"
      environment["TERM_PROGRAM"] = "SwiftTerminal"
      if let resources = configuration.resourcesDirectory {
        environment["GHOSTTY_RESOURCES_DIR"] = resources + "/ghostty"
        environment["TERMINFO"] = resources + "/terminfo"
        configureShellIntegration(shell: shell, environment: &environment, resources: resources)
      }
      let argv = args.map { strdup($0) } + [nil]
      let envp = environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
      defer { argv.forEach { free($0) }
        envp.forEach { free($0) }
      }
      child = shell.withCString { path in
        configuration.workingDirectory.withCString { cwd in
          argv.withUnsafeBufferPointer { argv in
            envp.withUnsafeBufferPointer { env in
              terminal_spawn(&ptyFD, path, argv.baseAddress, env.baseAddress, cwd, 80, 24)
            }
          }
        }
      }
      guard child > 0 else {
        self.screen = nil
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      started = true
      startedAt = DispatchTime.now().uptimeNanoseconds
      _ = fcntl(ptyFD, F_SETFL, fcntl(ptyFD, F_GETFL) | O_NONBLOCK)
      let reader = DispatchSource.makeReadSource(fileDescriptor: ptyFD, queue: queue)
      reader.setEventHandler { [weak self] in self?.readAvailable() }
      descriptorUsers.enter()
      reader.setCancelHandler { [descriptorUsers] in descriptorUsers.leave() }
      self.reader = reader
      reader.resume()
      let waiter = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: queue)
      waiter.setEventHandler { [weak self] in self?.childExited() }
      self.waiter = waiter
      waiter.resume()
      let timer = DispatchSource.makeTimerSource(queue: queue)
      timer.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(2))
      timer.setEventHandler { [weak self] in self?.publish() }
      self.timer = timer
      timer.resume()
    }
  }

  private func makeScreen(receive: @escaping @Sendable (SessionEvent) -> Void) throws -> VTScreen {
    let updates = ProgramStatusUpdates()
    let screen = try VTScreen(scrollbackMaxBytes: configuration.scrollbackMaxBytes, programStatus: updates)
    screen.receive = receive
    screen.write = { [weak self] bytes in self?.enqueueWrite(bytes) }
    screen.scheduleProgramStatus = { [weak self] in
      guard let self else { return }
      updates.schedule { delay, work in
        queue.asyncAfter(deadline: .now() + delay, execute: work)
      } receive: { [weak self] event in
        if self?.closed == false { receive(event) }
      }
    }
    return screen
  }

  private func readAvailable() {
    guard ptyFD >= 0 else { return }
    var bytes = [UInt8](repeating: 0, count: 65536)
    // Bound each turn so a producer cannot starve input, resize or close.
    for _ in 0 ..< 16 {
      let count = Darwin.read(ptyFD, &bytes, bytes.count)
      if count > 0 { screen?.feed(Data(bytes.prefix(count)))
        dirty = true
      } else if count < 0, errno == EINTR { continue } else {
        if count == 0 || (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
          reader?.cancel()
          reader = nil
        }
        break
      }
    }
  }

  private func enqueueWrite(_ data: Data) {
    guard ptyFD >= 0, !closed, !data.isEmpty else { return }
    pending.append(data)
    flushWrite()
  }

  private func flushWrite() {
    guard ptyFD >= 0 else { return }
    while !pending.isEmpty {
      let count = pending.withUnsafeBytes { Darwin.write(ptyFD, $0.baseAddress, $0.count) }
      if count > 0 { pending.removeFirst(count) } else if count < 0, errno == EINTR { continue } else if count < 0,
                                                                                                         errno ==
                                                                                                         EAGAIN ||
                                                                                                         errno ==
                                                                                                         EWOULDBLOCK {
        if writer == nil {
          let source = DispatchSource.makeWriteSource(fileDescriptor: ptyFD, queue: queue)
          source.setEventHandler { [weak self] in self?.flushWrite() }
          descriptorUsers.enter()
          source.setCancelHandler { [descriptorUsers] in descriptorUsers.leave() }
          writer = source
          source.resume()
        }
        return
      } else { pending.removeAll()
        break
      }
    }
    writer?.cancel()
    writer = nil
  }

  private func publish() {
    guard let screen, !closed else { return }
    if screen.tickSelectionAutoscroll() { dirty = true }
    guard dirty else { return }
    dirty = false
    screen.updateSearch()
    receive?(.frame(screen.frame()))
  }

  private func childExited() {
    guard child > 0 else { return }
    readAvailable()
    publish()
    var status: Int32 = 0
    var result: pid_t
    repeat {
      result = waitpid(child, &status, 0)
    } while result < 0 && errno == EINTR
    child = -1
    waiter?.cancel()
    waiter = nil
    let code = status & 0x7F == 0 ? UInt32((status >> 8) & 0xFF) : UInt32(128 + (status & 0x7F))
    if !closed, let receive {
      screen?.programStatus?.programExited(receive: receive)
    }
    receive?(.exited(code, (DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000))
    cleanup()
  }

  private func mutate(_ action: @escaping @Sendable (VTScreen) -> Void) {
    queue.async { [weak self] in
      guard let self, !closed, let screen else { return }
      action(screen)
      dirty = true
    }
  }
}

extension PTYSession {
  public func send(_ data: Data) {
    queue.async { [weak self] in self?.enqueueWrite(data) }
  }

  public func key(_ input: TerminalKeyInput) {
    mutate { $0.key(input) }
  }

  public func configureColors(_ values: [String: String]) {
    mutate { $0.configureColors(values) }
  }

  public func configureClipboard(_ settings: ClipboardSettings) {
    clipboard.configure(settings)
  }

  public func paste(_ text: String) {
    mutate { $0.paste(text) }
  }

  public func resize(columns: Int, rows: Int, cellWidth: Int, cellHeight: Int) {
    queue.async { [weak self] in
      guard let self, !closed, let screen else { return }
      screen.resize(columns: columns, rows: rows, cellWidth: cellWidth, cellHeight: cellHeight)
      if ptyFD >= 0 {
        var size = winsize(ws_row: UInt16(screen.rowCount), ws_col: UInt16(screen.columns),
                           ws_xpixel: UInt16(clamping: screen.columns * screen.cellWidth),
                           ws_ypixel: UInt16(clamping: screen.rowCount * screen.cellHeight))
        if ioctl(ptyFD, TIOCSWINSZ, &size) < 0 { receive?(.error("PTY resize: \(errno)")) }
      }
      dirty = true
    }
  }

  public func scroll(delta: Int) {
    mutate { $0.scroll(tag: GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA, value: delta) }
  }

  public func scroll(toRow row: Int) {
    mutate { $0.scroll(tag: GHOSTTY_TERMINAL_SCROLL_VIEWPORT_ROW, value: row) }
  }

  public func select(_ input: TerminalSelectionInput) {
    mutate { $0.select(input) }
  }

  public func selectAll() {
    mutate { $0.selectAll() }
  }

  public func copySelection() {
    mutate { $0.copySelection() }
  }

  public func search(_ query: String?) {
    mutate { $0.search(query) }
  }

  public func navigateSearch(forward: Bool) {
    mutate { $0.navigateSearch(forward: forward) }
  }

  public func mouse(x: Double, y: Double, button: UInt32, action: UInt32, modifiers: UInt16) {
    mutate { $0.mouse(x: x, y: y, button: button, action: action, modifiers: modifiers) }
  }

  public func focus(_ focused: Bool) {
    mutate { $0.focus(focused) }
  }

  public func close() {
    lifecycle.withLock { $0.closed = true }
    // Not on the queue: it may be waiting on a clipboard answer.
    clipboard.close()
    queue.async { [self] in
      guard !closed else { return }
      closed = true
      // Closing the controlling PTY hangs up the foreground job as well as the shell.
      if child > 0 { kill(child, SIGHUP) }
      cleanup()
      let exitingChild = child
      if exitingChild > 0 {
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
          guard let self, child == exitingChild else { return }
          kill(-exitingChild, SIGKILL)
          kill(exitingChild, SIGKILL)
        }
      }
      // The process source retains this session until waitpid has reaped the child.
      if child > 0 {
        waiter?.setEventHandler { [self] in childExited() }
      }
    }
  }

  private func cleanup() {
    reader?.cancel()
    reader = nil
    writer?.cancel()
    writer = nil
    timer?.cancel()
    timer = nil
    if ptyFD >= 0 {
      let descriptor = ptyFD
      ptyFD = -1
      descriptorUsers.notify(queue: queue) { Darwin.close(descriptor) }
    }
    pending.removeAll()
  }
}

extension PTYSession {
  /// Starts once. A second call, or one after `close()`, throws `EINVAL` at once, without
  /// entering the queue.
  public func start(receive: @escaping @Sendable (SessionEvent) -> Void, clipboard: SessionClipboard) throws {
    let first = lifecycle.withLock { state -> Bool in
      guard !state.started, !state.closed else { return false }
      state.started = true
      return true
    }
    guard first else { throw POSIXError(.EINVAL) }
    do {
      try startOnQueue(receive: receive, clipboard: clipboard)
    } catch {
      // A start that failed may be tried again, as before.
      lifecycle.withLock { $0.started = false }
      throw error
    }
  }

  /// The screen asks through this session's gate, which `close()` reaches off the queue. A
  /// write allowed later comes back onto the queue to be sent.
  private func share(_ clipboard: SessionClipboard, with screen: VTScreen) {
    self.clipboard.configure(clipboard)
    screen.clipboard = self.clipboard
    screen.deliverConfirmedClipboard = { [weak self] text in
      self?.queue.async { [weak self] in
        guard let self, !closed else { return }
        receive?(.clipboard(text))
      }
    }
  }

  private func configureShellIntegration(shell: String, environment: inout [String: String], resources: String) {
    let integration = resources + "/ghostty/shell-integration"
    switch URL(fileURLWithPath: shell).lastPathComponent {
    case "zsh":
      if let zdotdir = environment["ZDOTDIR"] { environment["GHOSTTY_ZSH_ZDOTDIR"] = zdotdir }
      environment["ZDOTDIR"] = integration + "/zsh"
    case "bash":
      if let original = environment["ENV"] { environment["GHOSTTY_BASH_ENV"] = original }
      environment["ENV"] = integration + "/bash/ghostty.bash"
      environment["GHOSTTY_BASH_INJECT"] = "1"
    case "fish":
      environment["XDG_DATA_DIRS"] = integration + ":" + (environment["XDG_DATA_DIRS"] ?? "/usr/local/share:/usr/share")
    default: break
    }
    environment["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"] = integration
    environment["GHOSTTY_SHELL_FEATURES"] = "cursor,sudo,title"
  }
}
