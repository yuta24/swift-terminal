import Foundation
@testable import TerminalSession
import Testing

/// Which directory a new split inherits from `pwd` / `process` results.
@Suite("Rex split working directory")
struct RexSplitDirectoryTests {
  static func json(_ text: String) throws -> JSONValue {
    try JSONValue.parse(Data(text.utf8))
  }

  @Test func reportedDirectory() throws {
    #expect(try RexSessionLink.directory(fromPwd: Self.json(#"{"pwd":"file://localhost/Users/me/My%20Dir"}"#))
      == "/Users/me/My Dir")
    #expect(try RexSessionLink.directory(fromPwd: Self.json(#"{"pwd":"file:///tmp"}"#)) == "/tmp")
    #expect(try RexSessionLink.directory(fromPwd: Self.json(#"{"pwd":"/opt/plain"}"#)) == "/opt/plain")
    // A remote host's path is not a local directory.
    #expect(try RexSessionLink.directory(fromPwd: Self.json(#"{"pwd":"file://far-away.example/srv"}"#)) == nil)
    #expect(try RexSessionLink.directory(fromPwd: Self.json(#"{}"#)) == nil)
    #expect(try RexSessionLink.directory(fromPwd: Self.json(#"{"pwd":""}"#)) == nil)
  }

  @Test func processDirectoryPrefersTheForeground() throws {
    let both = try Self.json(#"{"foreground":{"pid":2,"cwd":"/work"},"child":{"pid":1,"cwd":"/Users/me"}}"#)
    #expect(RexSessionLink.directory(fromProcess: both) == "/work")
    let childOnly = try Self.json(#"{"foreground":{"pid":2},"child":{"pid":1,"cwd":"/Users/me"}}"#)
    #expect(RexSessionLink.directory(fromProcess: childOnly) == "/Users/me")
    #expect(try RexSessionLink.directory(fromProcess: Self.json(#"{"last_exit":null}"#)) == nil)
    #expect(try RexSessionLink.directory(fromProcess: Self.json(#"{"child":{"cwd":"relative"}}"#)) == nil)
  }
}
