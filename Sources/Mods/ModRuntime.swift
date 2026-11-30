import Dispatch
import Foundation

public enum ModLimits {
  public static let time: Duration = .milliseconds(100)
  public static let pendingActions = 128
  public static let inputBytes = 4 * 1024
  public static let codeBytes = 1024 * 1024
  public static let codeRenderBytes = 4 * 1024 * 1024
  public static let execTimeout: Duration = .seconds(10)
  static let execMaximumTimeoutMilliseconds = 60000.0
  static let execOutputBytes = 1024 * 1024
  static let execDeclarations = 8
  static let concurrentExecs = 4
  public static func clampInput(_ text: String) -> String {
    clampUTF8(text, limit: inputBytes)
  }

  static let consecutiveTimeouts = 3
  static let memoryBytes = 32 * 1024 * 1024
  // GCD workers have about 512 KiB on macOS. Leave room for Swift and native calls.
  static let stackBytes = 256 * 1024
  static let panelSize = 800
  static let keyBindings = 8
  static let overlayWidth = 800.0
  static let overlayHeight = 600.0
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
    public let overlay: ModOverlay?
    public let error: String?
  }

  public enum Update: Sendable {
    case effect(ModEffect)
    case presentation(Presentation)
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
  /// Keeps app commands and presentation changes in JavaScript invocation order.
  nonisolated public let updates = ModUpdates()
  private let nodeOutput: AsyncStream<ModNode>.Continuation
  private let effectOutput: AsyncStream<ModEffect>.Continuation
  private let presentationOutput: AsyncStream<Presentation>.Continuation

  private let modID: String
  private let exec: ModExec?
  private let timeLimit: Duration
  private let javascriptNow: @Sendable () -> ContinuousClock.Instant
  private let didFreeVM: (@Sendable () -> Void)?
  private var state: ModState
  private var presentation = Presentation(node: nil, overlay: nil, error: nil)
  private var vm: QuickJSVM?
  private var timerTasks: [Int32: Task<Void, Never>] = [:]
  private var execTasks: [UUID: Task<Void, Never>] = [:]
  private var stoppingExecs: [Task<Void, Never>] = []
  private var renderTask: Task<Void, Never>?
  private var timeouts = 0
  private var started = false
  private var closed = false

  public init(modID: String, state: ModState, timeLimit: Duration = ModLimits.time, exec: ModExec? = nil) {
    self.init(modID: modID, state: state, timeLimit: timeLimit, exec: exec, didFreeVM: nil)
  }

  init(
    modID: String, state: ModState, timeLimit: Duration, exec: ModExec? = nil, didFreeVM: (@Sendable () -> Void)?,
    javascriptNow: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
  ) {
    self.modID = modID
    self.state = state
    self.timeLimit = timeLimit
    self.javascriptNow = javascriptNow
    self.exec = exec
    self.didFreeVM = didFreeVM
    (nodes, nodeOutput) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    (effects, effectOutput) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(ModLimits.pendingEffects))
    (presentations, presentationOutput) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  isolated deinit {
    beginClose()
  }

  public func start(source: String, filename: String = "main.js") {
    guard !started, !closed else { return }
    started = true
    do {
      let emitEffect = { [effectOutput, updates] (effect: ModEffect) in
        effectOutput.yield(effect)
        updates.send(.effect(effect))
      }
      let vm = try QuickJSVM(
        modID: modID, timeLimit: timeLimit, emitEffect: emitEffect, didFree: didFreeVM, exec: exec, now: javascriptNow
      )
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
    if result == .interrupted {
      _ = settleOverlay()
    } else {
      deliver(.state(state), carryingError: result == .failed)
    }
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
    let result = invokeHandlers(for: event)
    finishInput(result, carryingError: carryingError)
  }

  private func invokeHandlers(for event: ModEvent) -> Invocation {
    // Do not keep QuickJS references across invocations. A timeout can destroy the VM.
    guard let count = vm?.bridge.handlers[event.kind]?.count else { return .succeeded }
    var failed = false
    for index in 0 ..< count {
      let result = invoke { vm in
        if let handler = vm.bridge.handlers[event.kind]?[index] {
          try vm.deliver(event, to: handler)
        }
      }
      if result == .interrupted { return result }
      failed = failed || result == .failed
    }
    return failed ? .failed : .succeeded
  }

  private func finishInput(_ result: Invocation, carryingError: Bool = false) {
    let closure = settleOverlay()
    guard result != .interrupted, closure != .interrupted else { return }
    render(clearingError: result == .succeeded && closure == .succeeded && !carryingError)
  }

  public func click(_ id: UInt64) {
    guard vm?.button(id) != nil else { return }
    let result = invoke { vm in
      if let button = vm.button(id) { _ = try vm.call(button) }
      try vm.drainJobs()
    }
    finishInput(result)
  }

  public func input(
    _ action: ModNode.InputAction, path: [UInt32], text: String, revision: UInt64, overlayID: UUID? = nil
  ) {
    if let overlayID, presentation.overlay?.id != overlayID { return }
    let overlay = overlayID != nil
    guard vm?.hasInput(path, overlay: overlay) == true else { return }
    let result = invoke { vm in
      try vm.input(action, path: path, text: ModLimits.clampInput(text), revision: revision, overlay: overlay)
    }
    finishInput(result)
  }

  public func dismissOverlay(_ id: UUID) {
    guard presentation.overlay?.id == id else { return }
    vm?.bridge.dismissOverlay(id)
    finishInput(.succeeded)
  }

  public func close() async {
    beginClose()
    for task in stoppingExecs {
      await task.value
    }
    stoppingExecs.removeAll()
  }

  private func beginClose() {
    guard !closed else { return }
    closed = true
    stopVM()
    nodeOutput.finish()
    effectOutput.finish()
    presentationOutput.finish()
    updates.finish()
  }
}

extension ModRuntime {
  private func publish(_ presentation: Presentation) {
    self.presentation = presentation
    presentationOutput.yield(presentation)
    updates.send(.presentation(presentation))
  }

  private func publishError(_ message: String) {
    effectOutput.yield(.error(message))
    publish(Presentation(node: presentation.node, overlay: presentation.overlay, error: message))
  }

  private func render(clearingError: Bool) {
    guard let bridge = vm?.bridge else { return }
    bridge.wantsRender = false
    let panelResult = renderPanel()
    let panelClosure = settleOverlay()
    let overlayResult = renderOverlay()
    let overlayClosure = settleOverlay()
    let results = [panelResult, panelClosure, overlayResult, overlayClosure]
    if !results.contains(.interrupted) { timeouts = 0 }
    if results.allSatisfy({ $0 == .succeeded }), clearingError, presentation.error != nil {
      publish(Presentation(node: presentation.node, overlay: presentation.overlay, error: nil))
    }
    if vm?.bridge.wantsRender == true, renderTask == nil {
      renderTask = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
        await self?.renderRequested()
      }
    }
  }

  private func renderPanel() -> Invocation {
    guard vm?.hasRenderer == true else { return .succeeded }
    return invoke(resetsTimeouts: false) { vm in
      guard let renderer = vm.bridge.renderer else { throw ModFailure("No panel render function is registered.") }
      return try vm.render(renderer, state: state)
    } receive: { vm, render in
      vm.commit(render)
      nodeOutput.yield(render.node)
      publish(Presentation(node: render.node, overlay: presentation.overlay, error: presentation.error))
    }
  }

  private func renderOverlay() -> Invocation {
    guard let id = vm?.bridge.overlay?.id else { return .succeeded }
    let result = invoke(resetsTimeouts: false) { vm in
      guard let overlay = vm.bridge.overlay else { throw ModFailure("No overlay render function is registered.") }
      return try (vm.render(overlay.renderer, state: state, overlay: true), overlay.options)
    } receive: { vm, output in
      guard vm.bridge.overlay?.id == id else { return }
      let (render, options) = output
      vm.commitOverlay(render)
      publish(Presentation(
        node: presentation.node,
        overlay: ModOverlay(id: id, node: render.node, options: options),
        error: presentation.error
      ))
    }
    if result == .failed, presentation.overlay == nil {
      vm?.bridge.dismissOverlay(id)
    }
    return result
  }

  private func settleOverlay() -> Invocation {
    guard let id = presentation.overlay?.id, vm?.bridge.overlay?.id != id else { return .succeeded }
    removeOverlay()
    vm?.bridge.wantsRender = true
    return invokeHandlers(for: .overlayClosed)
  }

  private func removeOverlay() {
    vm?.commitOverlay(nil)
    publish(Presentation(node: presentation.node, overlay: nil, error: presentation.error))
  }

  private func renderRequested() {
    renderTask = nil
    if vm?.bridge.wantsRender == true { render(clearingError: false) }
  }

  /// An interrupted input must leave unpublished overlays out of future renders.
  private func invoke<Value>(
    resetsTimeouts: Bool = true,
    _ body: (QuickJSVM) throws -> Value,
    receive: (QuickJSVM, Value) -> Void = { _, _ in }
  ) -> Invocation {
    guard let vm else { return .interrupted }
    var result = Invocation.succeeded
    do {
      let value = try vm.bounded { try body(vm) }
      receive(vm, value)
    } catch is QuickJSTimeout {
      if let id = vm.bridge.overlay?.id, id != presentation.overlay?.id {
        vm.bridge.dismissOverlay(id)
      }
      timeouts += 1
      let limit = ModLimits.consecutiveTimeouts
      let stopped = timeouts >= limit
      let message = stopped
        ? "Mod stopped after \(limit) consecutive timeouts. Reload Mods to restart it."
        : "JavaScript timed out."
      publishError(message)
      if stopped {
        stopVM()
      } else {
        updateTimers(vm.bridge.timers)
        launchExecs(vm.bridge)
      }
      return .interrupted
    } catch {
      publishError(error.localizedDescription)
      result = .failed
    }
    if resetsTimeouts { timeouts = 0 }
    updateTimers(vm.bridge.timers)
    launchExecs(vm.bridge)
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
    finishInput(result)
  }

  private func stopVM() {
    vm?.bridge.stopExec()
    for task in execTasks.values {
      task.cancel()
    }
    stoppingExecs.append(contentsOf: execTasks.values)
    execTasks.removeAll()
    if let vm, presentation.overlay != nil {
      vm.bridge.stopOverlay()
      removeOverlay()
      let handlers = vm.bridge.handlers[.overlayClosed] ?? []
      for handler in handlers {
        do {
          try vm.bounded { try vm.deliver(.overlayClosed, to: handler) }
        } catch is QuickJSTimeout {
          break
        } catch {
          publishError(error.localizedDescription)
        }
      }
    }
    renderTask?.cancel()
    renderTask = nil
    for task in timerTasks.values {
      task.cancel()
    }
    timerTasks.removeAll()
    vm = nil
  }
}

extension ModRuntime {
  private func launchExecs(_ bridge: QuickJSBridge) {
    guard let exec else { return }
    for (id, request) in bridge.takeExecRequests() {
      execTasks[id] = Task.detached { [weak self] in
        let result: Result<ModExecResult, ModFailure>
        do {
          try Task.checkCancellation()
          guard exec.isApproved() else { throw ModFailure("Exec is not approved. Open Settings → Mods.") }
          result = try await .success(exec.run(request))
        } catch {
          result = .failure(ModFailure(error.localizedDescription))
        }
        guard !Task.isCancelled else { return }
        await self?.execFinished(id, result: result)
      }
    }
  }

  private func execFinished(_ id: UUID, result: Result<ModExecResult, ModFailure>) {
    guard execTasks.removeValue(forKey: id) != nil else { return }
    let invocation = invoke { vm in
      try vm.completeExec(id, result: result)
    }
    finishInput(invocation)
  }
}
