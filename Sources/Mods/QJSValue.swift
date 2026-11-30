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

func quickJSString(
  _ value: JSValue, in context: OpaquePointer, byteLimit: Int,
  bounded: Bool = false, suffix: String = "", rejectingOverflow: Bool = false
) -> String? {
  var count = 0
  guard let bytes = JS_ToCStringLen(context, &count, value) else { return nil }
  defer { JS_FreeCString(context, bytes) }
  if rejectingOverflow, count > byteLimit { return nil }
  let whole = UnsafeRawBufferPointer(start: bytes, count: count)
  if bounded {
    let end = utf8PrefixEnd(whole, limit: byteLimit)
    let text = decodeModUTF8(whole.prefix(end))
    if count <= byteLimit, text.utf8.count <= byteLimit { return text }
    guard byteLimit >= suffix.utf8.count else { return "" }
    return clampUTF8(text, limit: byteLimit - suffix.utf8.count) + suffix
  }
  let buffer = whole.prefix(byteLimit)
  // Truncation can split a UTF-8 sequence. Preserve the prefix with a replacement character.
  return decodeModUTF8(buffer)
}

/// A UTF-8 scalar can be split at the end of a byte-limited prefix.
private func utf8PrefixEnd<Bytes: RandomAccessCollection>(_ bytes: Bytes, limit: Int) -> Bytes.Index
  where Bytes.Element == UInt8, Bytes.Index == Int {
  var end = min(bytes.endIndex, limit)
  while end < bytes.endIndex, end > bytes.startIndex, bytes[end] & 0xC0 == 0x80 {
    end -= 1
  }
  return end
}

func clampUTF8(_ text: String, limit: Int) -> String {
  guard text.utf8.count > limit else { return text }
  let bytes = Array(text.utf8.prefix(limit + 1))
  return decodeModUTF8(bytes.prefix(utf8PrefixEnd(bytes, limit: limit)))
}

/// Keep usable text when process output or a truncated string contains invalid UTF-8.
func decodeModUTF8(_ bytes: some Collection<UInt8>) -> String {
  // swiftlint:disable:next optional_data_string_conversion
  String(decoding: bytes, as: UTF8.self)
}
