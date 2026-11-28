import Foundation
import GhosttyVt

/// Programs' clipboard requests: OSC 52 (and OSC 5522, answered by the same policy; its
/// `remember` grants are not offered). libghostty-vt calls these synchronously on the
/// session's queue and the VT stream waits until they reply.
extension VTScreen {
  /// MIME types read as UTF-8 text. OSC 52 asks for and writes "text/plain".
  static func isTextMIME(_ mime: String) -> Bool {
    let type = mime.lowercased().split(separator: ";", maxSplits: 1).first.map {
      $0.trimmingCharacters(in: .whitespaces)
    } ?? ""
    return type == "text/plain" || ["utf8_string", "text", "string"].contains(type)
  }

  /// Only the standard clipboard: macOS has no selection or primary clipboard for others to
  /// read, so writing there would put text where the person cannot paste it.
  func clipboardWrite(location: GhosttyClipboardLocation,
                      contents: [(mime: String, data: Data)]) -> GhosttyClipboardWriteResult {
    guard location == GHOSTTY_CLIPBOARD_LOCATION_STANDARD else { return GHOSTTY_CLIPBOARD_WRITE_RESULT_UNSUPPORTED }
    let policy = clipboard.settings.write
    guard policy != .deny else { return GHOSTTY_CLIPBOARD_WRITE_RESULT_DENIED }
    let text: String
    if contents.isEmpty {
      // A request to clear the clipboard: it replaces what is there, like any write.
      text = ""
    } else {
      guard let content = contents.first(where: { Self.isTextMIME($0.mime) }) else {
        return GHOSTTY_CLIPBOARD_WRITE_RESULT_UNSUPPORTED
      }
      guard let decoded = String(data: content.data, encoding: .utf8) else {
        return GHOSTTY_CLIPBOARD_WRITE_RESULT_INVALID_DATA
      }
      text = decoded
    }
    if policy == .ask {
      // OSC 52 sends no result back (libghostty-vt drops the reply), so the stream does not
      // wait for the person: SUCCESS now, and the text goes to the clipboard once allowed.
      // For OSC 5522, which does report the result, SUCCESS may not match the person's answer;
      // 5522 is not supported beyond answering with the OSC 52 policy.
      let deliver = deliverConfirmedClipboard
      clipboard.confirmWrite(text) { deliver?(text) }
      return GHOSTTY_CLIPBOARD_WRITE_RESULT_SUCCESS
    }
    receive(.clipboard(text))
    return GHOSTTY_CLIPBOARD_WRITE_RESULT_SUCCESS
  }

  /// `granted` is set when the terminal already holds the person's consent, such as the read
  /// that follows a paste in Kitty's paste-event mode: it skips the prompt, not the policy.
  func clipboardRead(location: GhosttyClipboardLocation, mimes: [String], granted: Bool) -> String? {
    guard location == GHOSTTY_CLIPBOARD_LOCATION_STANDARD else { return nil }
    guard mimes.isEmpty || mimes.contains(where: Self.isTextMIME) else { return nil }
    let policy = clipboard.settings.read
    guard policy != .deny else { return nil }
    let confirm = policy == .ask && !granted
    // Checked again against the policy at the answer: a reload may make it stricter while the
    // person is asked (allow -> ask or deny, ask -> deny).
    let permits: @Sendable (ClipboardSettings) -> Bool = { settings in
      settings.read == .allow || (settings.read == .ask && (confirm || granted))
    }
    if case let .text(text) = clipboard.ask(.read(confirm: confirm), permits: permits) { return text }
    return nil
  }

  /// The Rex mirror sets this to false: its replies never reach the program, so it does not
  /// take reads at all (and keeps Kitty paste events, which the read callback turns on, off).
  func setAnswersClipboardReads(_ answers: Bool) {
    guard answersClipboardReads != answers else { return }
    answersClipboardReads = answers
    installClipboardRead()
  }

  // C callbacks require a concrete type, rather than a captured Self metatype.
  // swiftlint:disable prefer_self_in_static_references
  func installClipboardCallbacks() {
    let write: GhosttyTerminalClipboardWriteFn = { _, userdata, request in
      guard let userdata, let request else { return }
      let screen = Unmanaged<VTScreen>.fromOpaque(userdata).takeUnretainedValue()
      let value = request.pointee
      let contents = (0 ..< value.contents_len).map { index -> (mime: String, data: Data) in
        let content = value.contents[index]
        return (VTScreen.string(content.mime), VTScreen.data(content.data))
      }
      var reply = GhosttyClipboardWriteReply()
      reply.size = MemoryLayout<GhosttyClipboardWriteReply>.stride
      reply.result = screen.clipboardWrite(location: value.location, contents: contents)
      value.reply?(request, &reply)
    }
    ghostty_terminal_set(
      terminal,
      GHOSTTY_TERMINAL_OPT_CLIPBOARD_WRITE,
      unsafeBitCast(write, to: UnsafeRawPointer.self)
    )
    installClipboardRead()
  }

  private func installClipboardRead() {
    guard answersClipboardReads else {
      ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CLIPBOARD_READ, nil)
      return
    }
    let read: GhosttyTerminalClipboardReadFn = { _, userdata, request in
      guard let userdata, let request else { return }
      let screen = Unmanaged<VTScreen>.fromOpaque(userdata).takeUnretainedValue()
      let value = request.pointee
      let mimes = (0 ..< value.mimes_len).map { VTScreen.string(value.mimes[$0]) }
      var reply = GhosttyClipboardReadReply()
      reply.size = MemoryLayout<GhosttyClipboardReadReply>.stride
      guard let text = screen.clipboardRead(location: value.location, mimes: mimes, granted: value.granted) else {
        reply.result = GHOSTTY_CLIPBOARD_READ_RESULT_DENIED
        value.reply?(request, &reply)
        return
      }
      reply.result = GHOSTTY_CLIPBOARD_READ_RESULT_SUCCESS
      let mime = Array((mimes.first(where: VTScreen.isTextMIME) ?? "text/plain").utf8)
      let data = Array(text.utf8)
      mime.withUnsafeBufferPointer { mime in
        data.withUnsafeBufferPointer { data in
          var content = GhosttyClipboardContent(
            mime: GhosttyString(ptr: mime.baseAddress, len: mime.count),
            data: GhosttyString(ptr: data.baseAddress, len: data.count)
          )
          withUnsafePointer(to: &content) { content in
            reply.contents = content
            reply.contents_len = 1
            value.reply?(request, &reply)
          }
        }
      }
    }
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CLIPBOARD_READ, unsafeBitCast(read, to: UnsafeRawPointer.self))
  }

  // swiftlint:enable prefer_self_in_static_references

  static func data(_ value: GhosttyString) -> Data {
    guard let ptr = value.ptr, value.len > 0 else { return Data() }
    return Data(bytes: ptr, count: value.len)
  }
}
