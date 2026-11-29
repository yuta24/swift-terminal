import CQuickJS

struct QuickJSNodeDecoder {
  let vm: QuickJSVM
  private var remainingNodes = ModLimits.treeNodes
  private(set) var buttons: [UInt64: QJSValue] = [:]

  init(vm: QuickJSVM) {
    self.vm = vm
  }

  mutating func decode(_ value: JSValue, depth: Int = 0) throws -> ModNode {
    if vm.pastDeadline { throw QuickJSTimeout() }
    guard depth < ModLimits.treeDepth, remainingNodes > 0 else { throw ModFailure("The panel tree is too large.") }
    guard JS_IsObject(value) else { throw ModFailure("render must return a box, text, or button.") }
    remainingNodes -= 1
    let kind = try vm.property(value, "kind")
    switch try vm.string(kind.raw) {
    case "box":
      return try box(value, depth: depth)
    case "text":
      let props = try vm.property(value, "props")
      let text = try vm.property(value, "text")
      return try .text(
        vm.string(text.raw),
        style: option(props.raw, "style", default: .body),
        color: option(props.raw, "color", default: .primary)
      )
    case "button":
      let handler = try vm.property(value, "onClick")
      guard JS_IsFunction(vm.context, handler.raw) else { throw ModFailure("A button requires an onClick function.") }
      let label = try vm.property(value, "label")
      let id = vm.allocateButtonID()
      buttons[id] = handler
      return try .button(label: vm.string(label.raw), handlerID: id)
    default:
      throw ModFailure("render must return a box, text, or button.")
    }
  }

  private mutating func box(_ value: JSValue, depth: Int) throws -> ModNode {
    let props = try vm.property(value, "props")
    let array = try vm.property(value, "children")
    guard JS_IsArray(array.raw) else { throw ModFailure("Box children must be an array.") }
    let length = try vm.property(array.raw, "length")
    var count: UInt32 = 0
    guard JS_ToUint32(vm.context, &count, length.raw) == 0 else { throw vm.exception() }
    guard count <= remainingNodes else { throw ModFailure("The panel tree is too large.") }
    var children: [ModNode] = []
    for index in 0 ..< count {
      let child = try vm.take(JS_GetPropertyUint32(vm.context, array.raw, index))
      try children.append(decode(child.raw, depth: depth + 1))
    }
    return try .box(
      direction: option(props.raw, "direction", default: .column),
      gap: dimension(props.raw, "gap"),
      padding: dimension(props.raw, "padding"),
      align: option(props.raw, "align", default: .start),
      children: children
    )
  }

  private func option<Option: RawRepresentable>(
    _ props: JSValue, _ name: String, default fallback: Option
  ) throws -> Option where Option.RawValue == String {
    let value = try vm.property(props, name)
    if JS_IsUndefined(value.raw) { return fallback }
    guard let option = try Option(rawValue: vm.string(value.raw)) else {
      throw ModFailure("Invalid panel property: \(name).")
    }
    return option
  }

  private func dimension(_ props: JSValue, _ name: String) throws -> Double {
    let value = try vm.property(props, name)
    if JS_IsUndefined(value.raw) { return 0 }
    var number = 0.0
    guard JS_IsNumber(value.raw) else { throw ModFailure("Invalid panel property: \(name).") }
    guard JS_ToFloat64(vm.context, &number, value.raw) == 0 else { throw vm.exception() }
    guard number.isFinite, number >= 0 else { throw ModFailure("Invalid panel property: \(name).") }
    return number
  }
}
