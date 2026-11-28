import Foundation
@testable import TerminalSession
import Testing

@Suite("Rex input writes")
struct RexWriteQueueTests {
  /// JSON size of the `data` string the server will see.
  private func encodedSize(_ text: String) throws -> Int {
    try JSONValue.string(text).serialized().count - 2
  }

  @Test func costMatchesJSONEscaping() throws {
    for text in ["a", "\u{1b}", "\"", "\\", "é", "日", "😀", "\n"] {
      let cost = text.unicodeScalars.map(RexWriteChunker.jsonCost).reduce(0, +)
      #expect(try cost >= encodedSize(text), "\(text.debugDescription)")
    }
  }

  @Test func chunksStayUnderTheMessageLimitAndKeepEveryByte() throws {
    let maxMessageBytes = 1024 + 100 // budget 100
    let text = String(repeating: "ab\u{1b}[A日本😀\"", count: 40)
    var queue = RexWriteQueue()
    queue.enqueue(Data(text.utf8))
    var rebuilt = ""
    while let chunk = queue.next(maxMessageBytes: maxMessageBytes) {
      #expect(try encodedSize(chunk) <= 100)
      #expect(queue.inFlight == chunk.utf8.count)
      #expect(queue.next(maxMessageBytes: maxMessageBytes) == nil) // one in flight at a time
      queue.completed()
      rebuilt += chunk
    }
    #expect(rebuilt == text)
    #expect(queue.pending.isEmpty)
    #expect(queue.droppedBytes == 0)
  }

  @Test func neverSplitsAScalar() {
    // Budget 64 (the minimum): 64 bytes of "a" then a 4-byte emoji must not be cut.
    let data = Data((String(repeating: "a", count: 62) + "😀").utf8)
    let chunk = RexWriteChunker.take(from: data, maxMessageBytes: 0)
    #expect(chunk.text == String(repeating: "a", count: 62))
    #expect(chunk.consumed == 62)
  }

  @Test func invalidUTF8IsDroppedAndCounted() {
    var queue = RexWriteQueue()
    queue.enqueue(Data([0x61, 0xFF, 0x62, 0xC3]))
    #expect(queue.next(maxMessageBytes: 1 << 20) == "ab")
    queue.completed()
    #expect(queue.droppedBytes == 2)
    queue.enqueue(Data([0xFE]))
    #expect(queue.next(maxMessageBytes: 1 << 20) == nil)
    #expect(queue.droppedBytes == 3)
  }

  @Test func abandonedWriteIsNotResent() {
    var queue = RexWriteQueue()
    queue.enqueue(Data("ls\r".utf8))
    #expect(queue.next(maxMessageBytes: 1 << 20) == "ls\r")
    queue.enqueue(Data("pwd\r".utf8))
    #expect(queue.abandonInFlight() == 3)
    #expect(queue.next(maxMessageBytes: 1 << 20) == "pwd\r")
  }

  @Test func unsentWriteGoesBackInOrder() {
    var queue = RexWriteQueue()
    queue.enqueue(Data("echo a\r".utf8))
    #expect(queue.next(maxMessageBytes: 1 << 20) == "echo a\r")
    queue.enqueue(Data("echo b\r".utf8))
    queue.retryInFlight()
    #expect(queue.inFlight == nil)
    #expect(queue.next(maxMessageBytes: 1 << 20) == "echo a\recho b\r")
  }
}
