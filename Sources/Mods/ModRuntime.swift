import Dispatch
import Foundation

public enum ModLimits {
  public static let time: Duration = .milliseconds(100)
  public static let pendingActions = 128
  static let consecutiveTimeouts = 3
  static let memoryBytes = 32 * 1024 * 1024
  // GCD workers have about 512 KiB on macOS. Leave room for Swift and native calls.
  static let stackBytes = 256 * 1024
  static let panelSize = 800
  static let treeNodes = 2048
  static let treeDepth = 64
  static let eventHandlers = 128
  static let activeTimers = 512
  static let stringBytes = 16 * 1024
  static let exceptionBytes = 4 * 1024
  static let pendingEffects = 256
  static let timerDelayMilliseconds = 1 ... Int32.max
}

public actor ModRuntime {
  public struct Presentation: Sendable, Equatable {
    public let node: ModNode?
    public let error: String?
  }

  private enum Invocation {
    case succeeded
    case failed
    case interrupted
  }

  nonisolated private let queue = DispatchSerialQueue(label: "swift-terminal.mods.runtime")
  nonisolated public var unownedExecutor: UnownedSerialExecutor {
    queue.asUnownedSerialExecutor()
  }

  nonisolated public let nodes: AsyncStream<ModNode>
  nonisolated public let effects: AsyncStream<ModEffect>
  nonisolated public let presentations: AsyncStream<Presentation>
  private let nodeOutput: AsyncStream<ModNode>.Continuation
  private let effectOutput: AsyncStream<ModEffect>.Continuation
  private let presentationOutput: AsyncStream<Presentation>.Continuation

  private let modID: String
  private let timeLimit: Duration
  private let didFreeVM: (@Sendable () -> Void)?
  private var state: ModState
  private var presentation = Presentation(node: nil, error: nil)
  private var vm: QuickJSVM?
  private var timerTasks: [Int32: Task<Void, Never>] = [:]
  private var renderTask: Task<Void, Never>?
  private var timeouts = 0
  private var started = false
  private var closed = false

  public init(modID: String, state: ModState, timeLimit: Duration = ModLimits.time) {
    self.init(modID: modID, state: state, timeLimit: timeLimit, didFreeVM: nil)
  }

  init(modID: String, state: ModState, timeLimit: Duration, didFreeVM: (@Sendable () -> Void)?) {
    self.modID = modID
    self.state = state
    self.timeLimit = timeLimit
    self.didFreeVM = didFreeVM
    (nodes, nodeOutput) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    (effects, effectOutput) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(ModLimits.pendingEffects))
    (presentations, presentationOutput) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  isolated deinit {
    close()
  }

  public func start(source: String, filename: String = "main.js") {
    guard !started, !closed else { return }
    started = true
    do {
      let vm = try QuickJSVM(modID: modID, timeLimit: timeLimit, effects: effectOutput, didFree: didFreeVM)
      try vm.bounded { try vm.installAPI() }
      self.vm = vm
    } catch {
      publishError(error.localizedDescription)
      return
    }
    let result = invoke { vm in
      _ = try vm.evaluate(source, filename: filename)
      try vm.drainJobs()
    }
    if result != .interrupted { deliver(.state(state), carryingError: result == .failed) }
  }

  public func updateState(_ state: ModState) {
    guard self.state != state else { return }
    self.state = state
    deliver(.state(state))
  }

  public func deliver(_ event: ModEvent) {
    deliver(event, carryingError: false)
  }

  private func deliver(_ event: ModEvent, carryingError: Bool) {
    // Only retain references inside an invocation. Stopping can destroy the VM after this returns.
    guard vm != nil else { return }
    var failed = carryingError
    let count = vm?.bridge.handlers[event.kind]?.count ?? 0
    for index in 0 ..< count {
      let result = invoke { vm in
        if let handler = vm.bridge.handlers[event.kind]?[index] {
          try vm.deliver(event, to: handler)
        }
      }
      if result == .interrupted { return }
      failed = failed || result == .failed
    }
    render(clearingError: !failed)
  }

  public func click(_ id: UInt64) {
    guard vm?.button(id) != nil else { return }
    let result = invoke { vm in
      if let button = vm.button(id) { _ = try vm.call(button) }
      try vm.drainJobs()
    }
    if result != .interrupted { render(clearingError: result == .succeeded) }
  }

  public func close() {
    guard !closed else { return }
    closed = true
    stopVM()
    nodeOutput.finish()
    effectOutput.finish()
    presentationOutput.finish()
  }

  private func publishError(_ message: String) {
    effectOutput.yield(.error(message))
    presentation = Presentation(node: presentation.node, error: message)
    presentationOutput.yield(presentation)
  }

  private func render(clearingError: Bool) {
    guard vm?.hasRenderer == true else { return }
    vm?.bridge.wantsRender = false
    let result = invoke {
      try $0.render(state)
    } receive: { vm, render in
      vm.commit(render)
      nodeOutput.yield(render.node)
      presentation = Presentation(node: render.node, error: clearingError ? nil : presentation.error)
      presentationOutput.yield(presentation)
    }
    if result != .interrupted, vm?.bridge.wantsRender == true, renderTask == nil {
      renderTask = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
        await self?.renderRequested()
      }
    }
  }

  private func renderRequested() {
    renderTask = nil
    if vm?.bridge.wantsRender == true { render(clearingError: false) }
  }

  /// An interrupted input skips rendering to keep the last good panel.
  private func invoke<Value>(
    _ body: (QuickJSVM) throws -> Value,
    receive: (QuickJSVM, Value) -> Void = { _, _ in }
  ) -> Invocation {
    guard let vm else { return .interrupted }
    var result = Invocation.succeeded
    do {
      let value = try vm.bounded { try body(vm) }
      receive(vm, value)
    } catch is QuickJSTimeout {
      timeouts += 1
      let limit = ModLimits.consecutiveTimeouts
      let stopped = timeouts >= limit
      let message = stopped
        ? "Mod stopped after \(limit) consecutive timeouts. Reload Mods to restart it."
        : "JavaScript timed out."
      publishError(message)
      if stopped { stopVM() } else { updateTimers(vm.bridge.timers) }
      return .interrupted
    } catch {
      publishError(error.localizedDescription)
      result = .failed
    }
    timeouts = 0
    updateTimers(vm.bridge.timers)
    return result
  }

  private func updateTimers(_ timers: [Int32: QuickJSBridge.Timer]) {
    for id in timerTasks.keys where timers[id] == nil {
      timerTasks.removeValue(forKey: id)?.cancel()
    }
    for (id, timer) in timers where timerTasks[id] == nil {
      let deadline = timer.deadline
      timerTasks[id] = Task { [weak self] in
        do { try await ContinuousClock().sleep(until: deadline) } catch { return }
        await self?.timerFired(id)
      }
    }
  }

  private func timerFired(_ id: Int32) {
    timerTasks.removeValue(forKey: id)
    guard vm?.bridge.timers[id] != nil else { return }
    let result = invoke { vm in
      if let timer = vm.bridge.takeTimer(id) { _ = try vm.call(timer.callback) }
      try vm.drainJobs()
    }
    if result != .interrupted { render(clearingError: result == .succeeded) }
  }

  private func stopVM() {
    renderTask?.cancel()
    renderTask = nil
    for task in timerTasks.values {
      task.cancel()
    }
    timerTasks.removeAll()
    vm = nil
  }
}
