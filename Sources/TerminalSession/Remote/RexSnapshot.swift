import Foundation
import GhosttyVt

/// A blocking byte pipe between the network pump and the snapshot decoder thread.
///
/// Phase 1 (buffering): `read` blocks until bytes arrive; it reports end-of-file once closed.
/// Everything served to the decoder is remembered so that, when the decoder says how many
/// bytes it consumed, any over-read is handed back. Phase 2 (live): `goLive` forwards the
/// unconsumed remainder, then every later chunk, to a handler.
final class RexByteQueue: @unchecked Sendable {
  private let condition = NSCondition()
  private var buffer = [UInt8]()
  private var head = 0
  private var served = [UInt8]()
  private var closed = false
  private var failure: Error?
  private var onData: (@Sendable (Data) -> Void)?
  private var onClose: (@Sendable (Error?) -> Void)?

  func append(_ data: Data) {
    condition.lock()
    defer { condition.unlock() }
    if let onData {
      onData(data)
      return
    }
    buffer.append(contentsOf: data)
    condition.signal()
  }

  func close(_ error: Error?) {
    condition.lock()
    defer { condition.unlock() }
    guard !closed else { return }
    closed = true
    failure = error
    onClose?(error)
    condition.broadcast()
  }

  /// Blocks. Returns the byte count, 0 at end-of-file, or nil after a failure.
  func read(into pointer: UnsafeMutablePointer<UInt8>, capacity: Int) -> Int? {
    condition.lock()
    defer { condition.unlock() }
    while head >= buffer.count, !closed {
      condition.wait()
    }
    if head >= buffer.count { return failure == nil ? 0 : nil }
    let count = min(capacity, buffer.count - head)
    buffer.withUnsafeBufferPointer { source in
      if let base = source.baseAddress { memcpy(pointer, base + head, count) }
    }
    served.append(contentsOf: buffer[head ..< head + count])
    head += count
    if head == buffer.count {
      buffer.removeAll(keepingCapacity: true)
      head = 0
    }
    return count
  }

  /// `consumed` is the decoder's SOURCE_OFFSET. The handler is called under the queue lock, so
  /// it must only hand the data off (for example to a dispatch queue).
  func goLive(consumed: Int, onData: @escaping @Sendable (Data) -> Void,
              onClose: @escaping @Sendable (Error?) -> Void) {
    condition.lock()
    defer { condition.unlock() }
    let unread = served.suffix(from: min(max(consumed, 0), served.count))
    var leftover = Array(unread)
    leftover.append(contentsOf: buffer[head...])
    served.removeAll()
    buffer.removeAll()
    head = 0
    self.onData = onData
    self.onClose = onClose
    if !leftover.isEmpty { onData(Data(leftover)) }
    if closed { onClose(failure) }
  }
}

struct RestoredTerminal: @unchecked Sendable {
  let handle: GhosttyTerminal
  let consumedBytes: Int
}

enum RexSnapshot {
  /// Decodes a Ghostty snapshot (header through FINISH, history included) from `source`.
  /// Blocks the calling thread while the bytes arrive; call it off the cooperative pool.
  static func restore(from source: RexByteQueue) throws -> RestoredTerminal {
    defer { withExtendedLifetime(source) {} }
    let reader = GhosttyReader(
      read: { userdata, buffer, capacity, outRead in
        guard let userdata, let buffer, let outRead else { return false }
        let queue = Unmanaged<RexByteQueue>.fromOpaque(userdata).takeUnretainedValue()
        guard let count = queue.read(into: buffer, capacity: capacity) else { return false }
        outRead.pointee = count
        return true
      },
      userdata: Unmanaged.passUnretained(source).toOpaque()
    )
    var decoder: GhosttySnapshotDecoder?
    let created = ghostty_snapshot_decoder_new(nil, &decoder, reader)
    guard created == GHOSTTY_SUCCESS, let decoder else { throw RexError.snapshot("decoder_new: \(created)") }
    defer { ghostty_snapshot_decoder_free(decoder) }

    var terminal: GhosttyTerminal?
    let ready = ghostty_snapshot_decoder_ready(decoder, &terminal)
    guard ready == GHOSTTY_SUCCESS, let terminal else { throw RexError.snapshot("decoder_ready: \(ready)") }
    while true {
      let next = ghostty_snapshot_decoder_next(decoder)
      if next == GHOSTTY_NO_VALUE { break }
      guard next == GHOSTTY_SUCCESS else {
        ghostty_terminal_free(terminal)
        throw RexError.snapshot("decoder_next: \(next)")
      }
    }
    var offset = 0
    let status = ghostty_snapshot_decoder_get(decoder, GHOSTTY_SNAPSHOT_DECODER_DATA_SOURCE_OFFSET, &offset)
    guard status == GHOSTTY_SUCCESS else {
      ghostty_terminal_free(terminal)
      throw RexError.snapshot("source offset: \(status)")
    }
    return RestoredTerminal(handle: terminal, consumedBytes: offset)
  }
}
