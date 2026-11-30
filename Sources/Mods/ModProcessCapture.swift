import Darwin
import Dispatch
import Foundation

/// Read and exit callbacks run on the capture executor only when work is ready.
actor ModProcessCapture {
  typealias Launch = @Sendable (Int32, Int32) throws -> pid_t
  typealias Timeout = @Sendable (Duration) async throws -> Void

  private enum Stop {
    case timedOut
    case cancelled
    case failed(any Error)
  }

  private enum Stream {
    case stdout
    case stderr
  }

  nonisolated private let queue = DispatchSerialQueue(label: "swift-terminal.mods.processes", qos: .userInitiated)

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    queue.asUnownedSerialExecutor()
  }

  private let launch: Launch
  private let timeout: Duration
  private let waitForTimeout: Timeout
  private var continuation: CheckedContinuation<ModExecResult, any Error>?
  private var pid: pid_t?
  private var stdout: ModProcessPipe?
  private var stderr: ModProcessPipe?
  private var outputSource: (any DispatchSourceRead)?
  private var errorSource: (any DispatchSourceRead)?
  private var exitSource: (any DispatchSourceProcess)?
  private var timeoutTask: Task<Void, Never>?
  private var graceTask: Task<Void, Never>?
  private var exitRetry: Task<Void, Never>?
  private var leaderExited = false
  private var stopReason: Stop?
  private var sentKill = false

  init(timeout: Duration, waitForTimeout: @escaping Timeout, launch: @escaping Launch) {
    self.timeout = timeout
    self.waitForTimeout = waitForTimeout
    self.launch = launch
  }

  func collect() async throws -> ModExecResult {
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { continuation in
        self.continuation = continuation
        do { try start() } catch { finish(.failure(error)) }
      }
    } onCancel: {
      Task { await self.stop(.cancelled) }
    }
  }

  private func start() throws {
    let output = try ModProcessPipe()
    let errors: ModProcessPipe
    do {
      errors = try ModProcessPipe()
    } catch {
      close(output.reader)
      close(output.writer)
      throw error
    }
    defer {
      close(output.writer)
      close(errors.writer)
    }
    let child: pid_t
    do {
      child = try launch(output.writer, errors.writer)
    } catch {
      close(output.reader)
      close(errors.reader)
      throw error
    }
    pid = child
    stdout = output
    stderr = errors
    outputSource = watchPipe(output.reader, stream: .stdout)
    errorSource = watchPipe(errors.reader, stream: .stderr)
    watchExit(child)
    guard continuation != nil else { return }
    timeoutTask = Task { [weak self, waitForTimeout, timeout] in
      do { try await waitForTimeout(timeout) } catch { return }
      guard !Task.isCancelled else { return }
      await self?.stop(.timedOut)
    }
  }

  private func watchPipe(_ fd: Int32, stream: Stream) -> any DispatchSourceRead {
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler { [weak self] in
      self?.assumeIsolated { $0.read(stream) }
    }
    source.setCancelHandler { _ = close(fd) }
    source.activate()
    return source
  }

  private func watchExit(_ child: pid_t) {
    let source = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: queue)
    source.setEventHandler { [weak self] in
      self?.assumeIsolated { $0.observeExit() }
    }
    // A fast child may have exited before the source registered.
    source.setRegistrationHandler { [weak self] in
      self?.assumeIsolated { $0.checkExit() }
    }
    exitSource = source
    source.activate()
    checkExit()
  }

  private func observeExit() {
    checkExit()
    guard pid != nil, !leaderExited, exitRetry == nil else { return }
    // A process exit notification can precede the waitable status.
    exitRetry = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
      await self?.retryExit()
    }
  }

  private func retryExit() {
    exitRetry = nil
    observeExit()
  }

  private func checkExit() {
    guard let pid, !leaderExited else { return }
    var info = siginfo_t()
    // Reserve the PID until the final signal to its process group.
    while waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == -1 {
      if errno == EINTR { continue }
      finish(.failure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)))
      return
    }
    if info.si_pid == pid {
      leaderExited = true
      exitSource?.cancel()
      completeIfReady()
    }
  }

  private func read(_ stream: Stream) {
    guard continuation != nil else { return }
    do {
      switch stream {
      case .stdout:
        try stdout?.drain()
        if stdout?.ended == true { outputSource?.cancel() }
      case .stderr:
        try stderr?.drain()
        if stderr?.ended == true { errorSource?.cancel() }
      }
    } catch {
      switch stream {
      case .stdout:
        stdout?.ended = true
        outputSource?.cancel()
      case .stderr:
        stderr?.ended = true
        errorSource?.cancel()
      }
      stop(.failed(error))
    }
    if stdout?.ended == true, stderr?.ended == true { checkExit() }
    completeIfReady()
  }

  private func stop(_ reason: Stop) {
    guard stopReason == nil else { return }
    if case .timedOut = reason { checkExit() }
    guard let pid else { return }
    stopReason = reason
    timeoutTask?.cancel()
    kill(-pid, SIGTERM)
    graceTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
      await self?.killGroup()
    }
  }

  private func killGroup() {
    guard let pid else { return }
    kill(-pid, SIGKILL)
    sentKill = true
    observeExit()
    completeIfReady()
  }
}

extension ModProcessCapture {
  private func completeIfReady() {
    guard leaderExited, let pid else { return }
    if stopReason == nil {
      guard stdout?.ended == true, stderr?.ended == true else { return }
      kill(-pid, SIGKILL)
    } else {
      guard sentKill else { return }
      // A descendant may still hold a pipe open after leaving the process group.
      try? stdout?.drain()
      try? stderr?.drain()
    }
    do {
      let status = try reap(pid)
      switch stopReason {
      case .cancelled: finish(.failure(CancellationError()))
      case let .failed(error): finish(.failure(error))
      case .timedOut: finish(.success(result(status: status, timedOut: true)))
      case nil: finish(.success(result(status: status, timedOut: false)))
      }
    } catch {
      finish(.failure(error))
    }
  }

  private func result(status: Int32, timedOut: Bool) -> ModExecResult {
    let signal = status & 0x7F
    return ModExecResult(
      code: signal == 0 ? (status >> 8) & 0xFF : 128 + signal,
      stdout: decodeModUTF8(stdout?.data ?? Data()),
      stderr: decodeModUTF8(stderr?.data ?? Data()),
      timedOut: timedOut,
      truncated: stdout?.truncated == true || stderr?.truncated == true
    )
  }

  private func reap(_ child: pid_t) throws -> Int32 {
    var status: Int32 = 0
    // waitid already observed this child exit. Do not block the shared queue.
    while true {
      let result = waitpid(child, &status, WNOHANG)
      if result == child { return status }
      if result == -1, errno == EINTR { continue }
      throw POSIXError(result == 0 ? .EAGAIN : POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  private func finish(_ result: Result<ModExecResult, any Error>) {
    pid = nil
    timeoutTask?.cancel()
    graceTask?.cancel()
    exitRetry?.cancel()
    outputSource?.cancel()
    errorSource?.cancel()
    exitSource?.cancel()
    let pending = continuation
    continuation = nil
    pending?.resume(with: result)
  }
}
