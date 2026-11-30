import CQuickJS

struct QuickJSNodeDecoder {
  let vm: QuickJSVM
  let revisions: [[UInt32]: UInt64]
  private var remainingNodes = ModLimits.treeNodes
  private var remainingCodeBytes = ModLimits.codeRenderBytes
  private(set) var buttons: [UInt64: QJSValue] = [:]
  private(set) var inputs: [[UInt32]: QuickJSVM.InputHandlers] = [:]

  init(vm: QuickJSVM, revisions: [[UInt32]: UInt64]) {
    self.vm = vm
    self.revisions = revisions
  }

  mutating func decode(_ value: JSValue, path: [UInt32] = []) throws -> ModNode {
    if vm.pastDeadline { throw QuickJSTimeout() }
    guard path.count < ModLimits.treeDepth, remainingNodes > 0 else {
      throw ModFailure("The panel tree is too large.")
    }
    guard JS_IsObject(value) else { throw ModFailure("render must return a mod element.") }
    remainingNodes -= 1
    let kind = try vm.property(value, "kind")
    let props = try vm.property(value, "props")
    switch try vm.string(kind.raw) {
    case "box":
      let children = try children(of: value, path: path)
      return try .box(
        direction: option(props.raw, "direction") ?? .column,
        gap: dimension(props.raw, "gap") ?? 0,
        padding: dimension(props.raw, "padding") ?? 0,
        align: option(props.raw, "align") ?? .start,
        children: children
      )
    case "text":
      let text = try vm.property(value, "text")
      return try .text(
        vm.string(text.raw),
        style: option(props.raw, "style") ?? .body,
        color: option(props.raw, "color") ?? .primary,
        lineLimit: lineLimit(props.raw)
      )
    case "button":
      return try button(value, props: props.raw)
    case "input":
      return try input(props.raw, path: path)
    case "scroll":
      let height = try dimension(props.raw, "maxHeight")
      return try .scroll(maxHeight: height, children: children(of: value, path: path))
    case "code":
      return try code(value, props: props.raw)
    default:
      throw ModFailure("render must return a mod element.")
    }
  }

  private mutating func code(_ value: JSValue, props: JSValue) throws -> ModNode {
    let language: ModNode.CodeLanguage = try option(props, "language") ?? .plain
    guard remainingCodeBytes > 0 else { return .code("", language: language) }
    let text = try vm.property(value, "text")
    let limit = min(ModLimits.codeBytes, remainingCodeBytes)
    guard let code = quickJSString(text.raw, in: vm.context, byteLimit: limit, bounded: true, suffix: "\n(truncated)")
    else { throw vm.exception() }
    remainingCodeBytes -= code.utf8.count
    return .code(code, language: language)
  }

  private mutating func button(_ value: JSValue, props: JSValue) throws -> ModNode {
    let handler = try vm.property(value, "onClick")
    guard JS_IsFunction(vm.context, handler.raw) else { throw ModFailure("A button requires an onClick function.") }
    let label = try vm.property(value, "label")
    let id = vm.allocateButtonID()
    buttons[id] = handler
    // API 1 scripts may also return the original plain objects directly.
    let style: ModNode.ButtonStyle? = try JS_IsUndefined(props) ? nil : option(props, "style")
    return try .button(label: vm.string(label.raw), handlerID: id, style: style)
  }

  private mutating func input(_ props: JSValue, path: [UInt32]) throws -> ModNode {
    let value = try vm.property(props, "value")
    let placeholder = try vm.property(props, "placeholder")
    let autofocus = try vm.property(props, "autofocus")
    guard JS_IsUndefined(autofocus.raw) || JS_IsBool(autofocus.raw) else {
      throw ModFailure("Invalid panel property: autofocus.")
    }
    inputs[path] = try QuickJSVM.InputHandlers(
      change: callback(props, "onChange"), submit: callback(props, "onSubmit")
    )
    return try .input(ModNode.Input(
      path: path,
      value: inputString(value.raw),
      placeholder: inputString(placeholder.raw),
      autofocus: JS_ToBool(vm.context, autofocus.raw) == 1,
      revision: revisions[path, default: 0]
    ))
  }

  private func callback(_ props: JSValue, _ name: String) throws -> QJSValue? {
    let callback = try vm.property(props, name)
    if JS_IsUndefined(callback.raw) { return nil }
    guard JS_IsFunction(vm.context, callback.raw) else { throw ModFailure("Invalid panel property: \(name).") }
    return callback
  }

  private func inputString(_ value: JSValue) throws -> String {
    if JS_IsUndefined(value) { return "" }
    guard JS_IsString(value) else { throw ModFailure("Input value and placeholder must be strings.") }
    guard let text = quickJSString(value, in: vm.context, byteLimit: ModLimits.inputBytes, bounded: true) else {
      throw vm.exception()
    }
    return text
  }

  private mutating func children(of value: JSValue, path: [UInt32]) throws -> [ModNode] {
    let array = try vm.property(value, "children")
    guard JS_IsArray(array.raw) else { throw ModFailure("Container children must be an array.") }
    let length = try vm.property(array.raw, "length")
    var count: UInt32 = 0
    guard JS_ToUint32(vm.context, &count, length.raw) == 0 else { throw vm.exception() }
    guard count <= remainingNodes else { throw ModFailure("The panel tree is too large.") }
    var children: [ModNode] = []
    for index in 0 ..< count {
      let child = try vm.take(JS_GetPropertyUint32(vm.context, array.raw, index))
      try children.append(decode(child.raw, path: path + [index]))
    }
    return children
  }

  private func option<Option: RawRepresentable>(
    _ props: JSValue, _ name: String
  ) throws -> Option? where Option.RawValue == String {
    let value = try vm.property(props, name)
    if JS_IsUndefined(value.raw) { return nil }
    guard let option = try Option(rawValue: vm.string(value.raw)) else {
      throw ModFailure("Invalid panel property: \(name).")
    }
    return option
  }

  private func lineLimit(_ props: JSValue) throws -> Int? {
    guard let number = try dimension(props, "lineLimit") else { return nil }
    guard number.rounded() == number, number > 0, number <= Double(Int32.max) else {
      throw ModFailure("Invalid panel property: lineLimit.")
    }
    return Int(number)
  }

  private func dimension(_ props: JSValue, _ name: String) throws -> Double? {
    let value = try vm.property(props, name)
    if JS_IsUndefined(value.raw) { return nil }
    var number = 0.0
    guard JS_IsNumber(value.raw) else { throw ModFailure("Invalid panel property: \(name).") }
    guard JS_ToFloat64(vm.context, &number, value.raw) == 0 else { throw vm.exception() }
    guard number.isFinite, number >= 0 else { throw ModFailure("Invalid panel property: \(name).") }
    return number
  }
}
