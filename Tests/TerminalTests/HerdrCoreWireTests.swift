import Foundation
@testable import TerminalSession
import Testing

struct HerdrCoreWireTests {
  @Test func partialHeaderAndBinaryPayload() throws {
    let bytes = Data([0x34, 0x12, 0, 0, 3, 4, 0, 0, 0, 0x34, 1, 0, 2])
    for split in 0 ..< bytes.count {
      var buffer = Data(bytes.prefix(split))
      #expect(try HCFrame.next(in: &buffer) == nil)
      buffer.append(bytes.dropFirst(split))
      buffer.append(contentsOf: [0, 0, 0, 0, 2, 0, 0, 0, 0])
      let decoded = try HCFrame.next(in: &buffer)
      let frame = try #require(decoded)
      #expect(frame.channel == 0x1234 && frame.kind == .resize)
      #expect(frame.payload == Data([0x34, 1, 0, 2]))
      #expect(frame.encoded() == bytes)
      #expect(try HCFrame.next(in: &buffer)?.kind == .close)
      #expect(buffer.isEmpty)
    }
  }

  @Test func softResetAndFullRepaint() throws {
    let mirror = try VTScreen(columns: 40, rows: 8)
    var sent = Data()
    mirror.write = { sent.append($0) }
    mirror.feed(Data("\u{1b}[?1000h\u{1b}[?2004h\u{1b}[?1049hOLD\u{1b}]2;partial".utf8))
    mirror.feed(Data("\u{18}\u{1b}[!p".utf8))
    mirror.paste("a")
    #expect(sent == Data("\u{1b}[200~a\u{1b}[201~".utf8))
    #expect(mirror.frame().mouseReporting)
    mirror.feed(Data((HCMockServer.reset + "NEW").utf8))
    sent.removeAll()
    mirror.paste("b")
    #expect(sent == Data("b".utf8))
    let frame = mirror.frame()
    #expect(!frame.mouseReporting)
    #expect(frame.plainText.hasPrefix("NEW"))
    #expect(!frame.plainText.contains("OLD"))
  }
}
