import CQuickJS

/// Owns one QuickJS reference. Values are created and destroyed on the runtime executor.
final class QJSValue {
  private let context: OpaquePointer
  let raw: JSValue

  init(owning raw: JSValue, in context: OpaquePointer) {
    self.context = context
    self.raw = raw
  }

  init(retaining raw: JSValue, in context: OpaquePointer) {
    self.context = context
    self.raw = JS_DupValue(context, raw)
  }

  deinit {
    JS_FreeValue(context, raw)
  }
}

func quickJSString(_ value: JSValue, in context: OpaquePointer, byteLimit: Int) -> String? {
  var count = 0
  guard let bytes = JS_ToCStringLen(context, &count, value) else { return nil }
  defer { JS_FreeCString(context, bytes) }
  let buffer = UnsafeRawBufferPointer(start: bytes, count: min(count, byteLimit))
  // Truncation can split a UTF-8 sequence. Preserve the prefix with a replacement character.
  // swiftlint:disable:next optional_data_string_conversion
  return String(decoding: buffer, as: UTF8.self)
}
