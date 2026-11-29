import CQuickJS
import Foundation
import os

/// The native functions execute synchronously inside the VM's actor job.
final class QuickJSBridge {
  struct Timer {
    let callback: QJSValue
    let deadline: ContinuousClock.Instant
  }

  struct OverlayRequest {
    let id: UUID
    let renderer: QJSValue
    let options: ModOverlay.Options
  }

  private enum Function: Int32, CaseIterable {
    case render, on, rerender, run, toast, setTimeout, clearTimeout, log, openOverlay, closeOverlay, isOverlayOpen
  }

  let context: OpaquePointer
  private let emitEffect: (ModEffect) -> Void
  private let logger = Logger(subsystem: "com.bivre.terminal", category: "Mods")
  private let modID: String
  private var nextTimerID: Int32 = 0
  private(set) var renderer: QJSValue?
  private(set) var overlay: OverlayRequest?
  private var allowsOverlay = true
  private(set) var handlers: [ModEvent.Kind: [QJSValue]] = [:]
  private(set) var timers: [Int32: Timer] = [:]
  var wantsRender = false

  init(context: OpaquePointer, modID: String, emitEffect: @escaping (ModEffect) -> Void) {
    self.context = context
    self.modID = modID
    self.emitEffect = emitEffect
  }

  func install() throws {
    let global = try owned(JS_GetGlobalObject(context))
    let api = try owned(JS_NewObject(context))
    for function in Function.allCases {
      let name = String(describing: function)
      let callback = JS_NewCFunctionMagic(context, { ctx, _, argc, argv, magic in
        guard let ctx, let opaque = JS_GetContextOpaque(ctx), let function = Function(rawValue: magic) else {
          return ST_JS_Undefined()
        }
        let bridge = Unmanaged<QuickJSBridge>.fromOpaque(opaque).takeUnretainedValue()
        return bridge.invoke(function, args: UnsafeBufferPointer(start: argv, count: Int(argc)))
      }, name, 0, JS_CFUNC_generic_magic, function.rawValue)
      let value = try owned(callback)
      try set(api, name, value)
    }
    try set(global, "__swiftTerminal", api)
  }

  func clearCallbacks() {
    renderer = nil
    overlay = nil
    handlers.removeAll()
    timers.removeAll()
  }

  func takeTimer(_ id: Int32) -> Timer? {
    timers.removeValue(forKey: id)
  }

  private func invoke(_ function: Function, args: UnsafeBufferPointer<JSValue>) -> JSValue {
    let first = args.first ?? ST_JS_Undefined()
    let second = args.count > 1 ? args[1] : ST_JS_Undefined()
    switch function {
    case .render:
      guard JS_IsFunction(context, first) else { return fail("render requires a function.") }
      renderer = QJSValue(retaining: first, in: context)
    case .openOverlay:
      guard allowsOverlay else { return ST_JS_Undefined() }
      do {
        try openOverlay(first, options: second)
      } catch {
        return fail(error.localizedDescription)
      }
    case .closeOverlay:
      overlay = nil
    case .isOverlayOpen:
      return JS_NewBool(context, overlay != nil)
    case .on:
      guard let name = string(first), let kind = ModEvent.Kind(rawValue: name), JS_IsFunction(context, second) else {
        return fail("on requires a supported event and a function.")
      }
      guard handlers[kind, default: []].count < ModLimits.eventHandlers else { return fail("Too many event handlers.") }
      handlers[kind, default: []].append(QJSValue(retaining: second, in: context))
    case .rerender:
      wantsRender = true
    case .run:
      return run(first, args: second)
    case .toast:
      guard let message = string(first) else { return fail("toast requires text.") }
      emitEffect(.toast(message))
    case .setTimeout:
      return schedule(first, delay: second)
    case .clearTimeout:
      var id: Int32 = 0
      if JS_IsNumber(first), JS_ToInt32(context, &id, first) == 0 { timers.removeValue(forKey: id) }
    case .log:
      guard let message = string(first) else { return fail("console.log could not read its arguments.") }
      let id = modID
      logger.info("[\(id, privacy: .public)] \(message, privacy: .public)")
    }
    return ST_JS_Undefined()
  }

  func dismissOverlay(_ id: UUID) {
    if overlay?.id == id { overlay = nil }
  }

  func stopOverlay() {
    allowsOverlay = false
    overlay = nil
  }

  private func openOverlay(_ callback: JSValue, options: JSValue) throws {
    guard JS_IsFunction(context, callback), JS_IsObject(options) else {
      throw ModFailure("overlay.open requires a function and options.")
    }
    let width = try dimension("width", of: options, limit: ModLimits.overlayWidth)
    let height = try dimension("height", of: options, limit: ModLimits.overlayHeight)
    let positionValue = try option("position", of: options)
    let position: ModOverlay.Options.Position
    if JS_IsUndefined(positionValue.raw) {
      position = .center
    } else if let name = string(positionValue.raw), let parsed = ModOverlay.Options.Position(rawValue: name) {
      position = parsed
    } else {
      throw ModFailure("Overlay position must be center or top.")
    }
    wantsRender = true
    overlay = OverlayRequest(
      id: overlay?.id ?? UUID(),
      renderer: QJSValue(retaining: callback, in: context),
      options: ModOverlay.Options(width: width, height: height, position: position)
    )
  }

  private func dimension(_ name: String, of options: JSValue, limit: Double) throws -> Double {
    let value = try option(name, of: options)
    var dimension = 0.0
    guard JS_IsNumber(value.raw), JS_ToFloat64(context, &dimension, value.raw) == 0,
          dimension.isFinite, dimension > 0 else {
      throw ModFailure("Overlay \(name) must be a positive number.")
    }
    return min(dimension, limit)
  }

  private func option(_ name: String, of options: JSValue) throws -> QJSValue {
    let value = JS_GetPropertyStr(context, options, name)
    guard !JS_IsException(value) else { throw ModFailure("Could not read overlay options.") }
    return QJSValue(owning: value, in: context)
  }

  private func run(_ name: JSValue, args: JSValue) -> JSValue {
    guard let name = string(name), let command = ModCommand(rawValue: name) else {
      return fail("Unknown mod command.")
    }
    var arguments: [String: String] = [:]
    if let key = command.argumentName {
      guard JS_IsObject(args) else { return fail("\(name) requires \(key).") }
      let raw = JS_GetPropertyStr(context, args, key)
      if JS_IsException(raw) { return raw }
      let value = QJSValue(owning: raw, in: context)
      guard let argument = string(value.raw), command.accepts(argument) else {
        return fail("\(name) requires a valid \(key).")
      }
      arguments[key] = argument
    }
    emitEffect(.run(command, arguments))
    return ST_JS_Undefined()
  }

  private func schedule(_ callback: JSValue, delay: JSValue) -> JSValue {
    guard JS_IsFunction(context, callback) else { return fail("setTimeout requires a function.") }
    guard timers.count < ModLimits.activeTimers, nextTimerID < Int32.max else { return fail("Too many timers.") }
    var milliseconds = 0.0
    if !JS_IsUndefined(delay) {
      guard JS_IsNumber(delay), JS_ToFloat64(context, &milliseconds, delay) == 0, milliseconds.isFinite else {
        return fail("setTimeout requires a finite delay.")
      }
    }
    nextTimerID += 1
    let bounds = ModLimits.timerDelayMilliseconds
    let duration = Duration.milliseconds(max(Double(bounds.lowerBound), min(milliseconds, Double(bounds.upperBound))))
    timers[nextTimerID] = Timer(
      callback: QJSValue(retaining: callback, in: context),
      deadline: ContinuousClock.now.advanced(by: duration)
    )
    return JS_NewInt32(context, nextTimerID)
  }

  private func string(_ value: JSValue) -> String? {
    guard JS_IsString(value) else { return nil }
    return quickJSString(value, in: context, byteLimit: ModLimits.stringBytes)
  }

  private func fail(_ message: String) -> JSValue {
    JS_HasException(context) ? ST_JS_Exception() : ST_JS_ThrowTypeError(context, message)
  }

  private func owned(_ value: JSValue) throws -> QJSValue {
    guard !JS_IsException(value) else { throw ModFailure("Could not install the mod API.") }
    return QJSValue(owning: value, in: context)
  }

  private func set(_ object: QJSValue, _ name: String, _ value: QJSValue) throws {
    guard JS_SetPropertyStr(context, object.raw, name, JS_DupValue(context, value.raw)) >= 0 else {
      throw ModFailure("Could not install the mod API.")
    }
  }
}
