import CQuickJS
import Foundation
import Synchronization

final class QuickJSVM {
  struct InputHandlers {
    let change: QJSValue?
    let submit: QJSValue?
  }

  struct Render {
    let node: ModNode
    let buttons: [UInt64: QJSValue]
    let inputs: [[UInt32]: InputHandlers]
  }

  let runtime: OpaquePointer
  let context: OpaquePointer
  let bridge: QuickJSBridge
  private let timeLimit: Duration
  private let now: @Sendable () -> ContinuousClock.Instant
  private let didFree: (@Sendable () -> Void)?
  private let deadline = Mutex<ContinuousClock.Instant?>(nil)
  private var freeze: QJSValue?
  private var buttons: [UInt64: QJSValue] = [:]
  private var overlayButtons: [UInt64: QJSValue] = [:]
  private var inputs: [[UInt32]: InputHandlers] = [:]
  private var overlayInputs: [[UInt32]: InputHandlers] = [:]
  private var revisions: [[UInt32]: UInt64] = [:]
  private var overlayRevisions: [[UInt32]: UInt64] = [:]
  private var nextButtonID: UInt64 = 0

  init(
    modID: String, timeLimit: Duration, emitEffect: @escaping (ModEffect) -> Void,
    didFree: (@Sendable () -> Void)?, exec: ModExec?, now: @escaping @Sendable () -> ContinuousClock.Instant
  ) throws {
    guard let runtime = JS_NewRuntime() else { throw ModFailure("Could not create a QuickJS runtime.") }
    JS_SetMaxStackSize(runtime, ModLimits.stackBytes)
    JS_SetMemoryLimit(runtime, ModLimits.memoryBytes)
    guard let context = JS_NewContext(runtime) else {
      JS_FreeRuntime(runtime)
      didFree?()
      throw ModFailure("Could not create a QuickJS context.")
    }
    self.runtime = runtime
    self.context = context
    self.timeLimit = timeLimit
    self.now = now
    self.didFree = didFree
    bridge = QuickJSBridge(context: context, modID: modID, emitEffect: emitEffect, exec: exec)
    JS_SetContextOpaque(context, Unmanaged.passUnretained(bridge).toOpaque())
    JS_SetInterruptHandler(runtime, { _, opaque in
      guard let opaque else { return 0 }
      let vm = Unmanaged<QuickJSVM>.fromOpaque(opaque).takeUnretainedValue()
      return vm.pastDeadline ? 1 : 0
    }, Unmanaged.passUnretained(self).toOpaque())
  }

  deinit {
    freeze = nil
    buttons.removeAll()
    overlayButtons.removeAll()
    inputs.removeAll()
    overlayInputs.removeAll()
    bridge.clearCallbacks()
    JS_SetContextOpaque(context, nil)
    JS_SetInterruptHandler(runtime, nil, nil)
    JS_FreeContext(context)
    JS_FreeRuntime(runtime)
    didFree?()
  }

  var pastDeadline: Bool {
    deadline.withLock { limit in
      limit.map { now() >= $0 } ?? false
    }
  }

  var hasRenderer: Bool {
    bridge.renderer != nil
  }

  func bounded<Value>(_ operation: () throws -> Value) throws -> Value {
    // A DispatchSerialQueue can resume on a different worker thread between actor jobs.
    JS_UpdateStackTop(runtime)
    deadline.withLock { $0 = now().advanced(by: timeLimit) }
    defer { deadline.withLock { $0 = nil } }
    let result = Result { try operation() }
    if pastDeadline {
      discardException()
      throw QuickJSTimeout()
    }
    return try result.get()
  }

  func installAPI() throws {
    try bridge.install()
    freeze = try evaluate(Self.bootstrap, filename: "<swift-terminal>")
  }

  func evaluate(_ source: String, filename: String) throws -> QJSValue {
    try source.utf8CString.withUnsafeBufferPointer { buffer in
      try take(JS_Eval(context, buffer.baseAddress, buffer.count - 1, filename, JS_EVAL_TYPE_GLOBAL))
    }
  }

  func call(_ function: QJSValue, argument: QJSValue? = nil) throws -> QJSValue {
    if let argument {
      var raw = argument.raw
      return try take(JS_Call(context, function.raw, ST_JS_Undefined(), 1, &raw))
    }
    return try take(JS_Call(context, function.raw, ST_JS_Undefined(), 0, nil))
  }

  func drainJobs() throws {
    while JS_IsJobPending(runtime) {
      if pastDeadline { throw QuickJSTimeout() }
      var jobContext: OpaquePointer?
      if JS_ExecutePendingJob(runtime, &jobContext) < 0 { throw exception() }
    }
  }

  func deliver(_ event: ModEvent, to handler: QJSValue) throws {
    let payload = try frozenJSON(event.json)
    _ = try call(handler, argument: payload)
    try drainJobs()
  }

  func render(_ renderer: QJSValue, state: ModState, overlay: Bool = false) throws -> Render {
    let payload = try frozenJSON(state.json)
    let value = try call(renderer, argument: payload)
    var decoder = QuickJSNodeDecoder(vm: self, revisions: overlay ? overlayRevisions : revisions)
    let node = try decoder.decode(value.raw)
    try drainJobs()
    return Render(node: node, buttons: decoder.buttons, inputs: decoder.inputs)
  }

  func commit(_ render: Render) {
    buttons = render.buttons
    inputs = render.inputs
    revisions = revisions.filter { inputs[$0.key] != nil }
  }

  func commitOverlay(_ render: Render?) {
    overlayButtons = render?.buttons ?? [:]
    overlayInputs = render?.inputs ?? [:]
    overlayRevisions = overlayRevisions.filter { overlayInputs[$0.key] != nil }
  }

  func button(_ id: UInt64) -> QJSValue? {
    buttons[id] ?? overlayButtons[id]
  }

  func hasInput(_ path: [UInt32], overlay: Bool) -> Bool {
    (overlay ? overlayInputs : inputs)[path] != nil
  }

  func input(
    _ action: ModNode.InputAction, path: [UInt32], text: String, revision: UInt64, overlay: Bool
  ) throws {
    guard let handlers = (overlay ? overlayInputs : inputs)[path] else { return }
    if overlay { overlayRevisions[path] = revision } else { revisions[path] = revision }
    if let callback = action == .change ? handlers.change : handlers.submit {
      _ = try call(callback, argument: makeString(text))
    }
    try drainJobs()
  }

  func makeString(_ string: String) throws -> QJSValue {
    try string.utf8CString.withUnsafeBufferPointer {
      try take(JS_NewStringLen(context, $0.baseAddress, $0.count - 1))
    }
  }

  func allocateButtonID() -> UInt64 {
    nextButtonID += 1
    return nextButtonID
  }

  func take(_ value: JSValue) throws -> QJSValue {
    if JS_IsException(value) { throw exception() }
    return QJSValue(owning: value, in: context)
  }

  func property(_ value: JSValue, _ name: String) throws -> QJSValue {
    try take(JS_GetPropertyStr(context, value, name))
  }

  func string(_ value: JSValue) throws -> String {
    guard let string = quickJSString(value, in: context, byteLimit: ModLimits.stringBytes) else { throw exception() }
    return string
  }

  private func frozenJSON(_ payload: [String: Any]) throws -> QJSValue {
    var data = try JSONSerialization.data(withJSONObject: payload)
    data.append(0)
    let json = try data.withUnsafeBytes { bytes in
      let buffer = bytes.bindMemory(to: CChar.self)
      return try take(JS_ParseJSON(context, buffer.baseAddress, buffer.count - 1, "<mod-state>"))
    }
    guard let freeze else { return json }
    return try call(freeze, argument: json)
  }

  func exception() -> ModFailure {
    let value = QJSValue(owning: JS_GetException(context), in: context)
    guard !pastDeadline else { return ModFailure("JavaScript timed out.") }
    // QuickJS throws null when it cannot allocate an error object.
    if JS_IsNull(value.raw) { return ModFailure("Out of memory.") }
    guard let message = quickJSString(value.raw, in: context, byteLimit: ModLimits.exceptionBytes) else {
      discardException()
      return ModFailure("JavaScript threw an exception.")
    }
    return ModFailure(message)
  }

  private func discardException() {
    guard JS_HasException(context) else { return }
    JS_FreeValue(context, JS_GetException(context))
  }
}

struct QuickJSTimeout: Error {}

extension QuickJSVM {
  func completeExec(_ id: UUID, result: Result<ModExecResult, ModFailure>) throws {
    guard let promise = bridge.takeExecPromise(id) else { return }
    switch result {
    case let .success(output):
      let value = try take(JS_NewObject(context))
      try setExecProperty(value, "code", JS_NewInt32(context, output.code))
      let stdout = try makeString(output.stdout)
      let stderr = try makeString(output.stderr)
      try setExecProperty(value, "stdout", JS_DupValue(context, stdout.raw))
      try setExecProperty(value, "stderr", JS_DupValue(context, stderr.raw))
      try setExecProperty(value, "timedOut", JS_NewBool(context, output.timedOut))
      try setExecProperty(value, "truncated", JS_NewBool(context, output.truncated))
      _ = try call(promise.resolve, argument: value)
    case let .failure(error):
      let value = try take(JS_NewError(context))
      let message = try makeString(error.message)
      try setExecProperty(value, "message", JS_DupValue(context, message.raw))
      _ = try call(promise.reject, argument: value)
    }
    try drainJobs()
  }

  private func setExecProperty(_ object: QJSValue, _ name: String, _ value: JSValue) throws {
    let flags = JS_PROP_CONFIGURABLE | JS_PROP_WRITABLE | JS_PROP_ENUMERABLE
    guard JS_DefinePropertyValueStr(context, object.raw, name, value, flags) >= 0 else {
      throw exception()
    }
  }
}
