import Foundation
import Synchronization
@testable import TerminalSession
import Testing

struct RexProgramStatusTests {
  @Test func mirrorReadsForwardedProgramStatusAndClearsItOnFreshAttach() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    let reconnect = MockGate()
    defer { reconnect.open() }
    server.setData { connection in
      guard connection.index == 1 else { return connection.serve() }
      connection.upgrade()
      guard connection.readHandshake() != nil else { return }
      connection.welcome()
      connection.sendSnapshot()
      let root = "\u{1b}]7501;state=working:app=build:progress=20\u{7}"
      let child = "\u{1b}]7501;state=blocked:id=test\u{7}"
      connection.send(Data((root + child).utf8))
      reconnect.wait()
      connection.close(code: 1013)
    }
    let (session, link) = sharedLinkPane(server)
    defer {
      session.close()
      link.close()
    }
    let reports = Mutex<[ProgramStatusRecords]>([])
    try session.start { event in
      if case let .programStatus(status) = event { reports.withLock { $0.append(status) } }
    }
    try #require(await eventually { reports.withLock { !$0.isEmpty } })
    let first = try #require(reports.withLock { $0.first })
    #expect(first.root == .init(state: .working, progress: 20, app: "build"))
    #expect(first.children == [.init(id: "test", state: .blocked, app: "build")])

    reconnect.open()
    try #require(await eventually { reports.withLock { $0.count == 2 } })
    let cleared = try #require(reports.withLock { $0.last })
    #expect(cleared.root == nil)
    #expect(cleared.children.isEmpty)
  }
}
