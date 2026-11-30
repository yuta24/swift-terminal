import Foundation
import Synchronization
@testable import TerminalSession
import Testing

struct ProgramStatusTests {
  @Test func reportsReplaceRecordsAndUseTheNearestApp() throws {
    let terminal = try StatusTerminal()
    terminal.feed("state=working:app=root:progress=15")
    terminal.feed("state=blocked:id=build:kind=permission:app=builder:title=QnVpbGQ=:msg=QXBwbHk/")
    terminal.feed("state=working:id=build/test/unit:progress=42")
    terminal.feed("state=idle:id=build/test2")
    let records = try terminal.flush()
    #expect(records.root?.progress == 15)
    #expect(records.children.map(\.id) == ["build", "build/test/unit", "build/test2"])
    #expect(records.children.map(\.app) == ["builder", "builder", "builder"])
    #expect(records.children.first?.kind == .permission)
    #expect(records.children.first?.title == "Build")
    #expect(records.children.first?.message == "Apply?")

    terminal.feed("state=done:id=build")
    let updated = try terminal.flush()
    #expect(updated.children.first == .init(id: "build", state: .done, app: "root"))
    #expect(updated.children.map(\.app) == ["root", "root", "root"])

    terminal.feed("state=clear:id=build/test")
    #expect(try terminal.flush().children.map(\.id) == ["build", "build/test2"])
    terminal.feed("state=clear:id=build")
    #expect(try terminal.flush().children.isEmpty)
    terminal.feed("state=clear")
    #expect(try terminal.flush().root == nil)
  }

  @Test func evictsTheLeastRecentlyUpdatedRecordAtTheLimit() throws {
    let terminal = try StatusTerminal()
    terminal.feed("state=idle:app=root")
    for index in 0 ..< 255 {
      terminal.feed("state=working:id=task/\(index)")
    }
    terminal.feed("state=idle:app=recent")
    terminal.feed("state=working:id=extra")
    let records = try terminal.flush()
    #expect(records.root?.app == "recent")
    #expect(records.children.count == 255)
    #expect(!records.children.contains { $0.id == "task/0" })
    #expect(records.children.contains { $0.id == "extra" })
  }

  @Test func clearRequiresOmittingTheIDToRemoveAllRecords() throws {
    let terminal = try StatusTerminal()
    terminal.feed("state=working:app=builder")
    terminal.feed("state=blocked:id=build/test")
    let before = try terminal.flush()
    #expect(before.root?.state == .working)
    #expect(before.children.map(\.id) == ["build/test"])

    terminal.feed("state=clear:id=")
    #expect(terminal.delays == [.milliseconds(100)])
    #expect(terminal.deliveries == [before])

    terminal.feed("state=clear")
    let after = try terminal.flush()
    #expect(after.root == nil)
    #expect(after.children.isEmpty)
  }

  @Test(arguments: ["A", "D;0"]) func promptAndCommandEndClearOngoingRecords(_ marker: String) throws {
    let terminal = try StatusTerminal()
    terminal.feed("state=idle")
    terminal.feed("state=working:id=working")
    terminal.feed("state=blocked:id=blocked")
    terminal.feed("state=done:id=done")
    terminal.feed("state=error:id=error")
    terminal.screen.feed(Data("\u{1b}]133;\(marker)\u{7}".utf8))
    let records = try terminal.flush()
    #expect(records.root?.state == .idle)
    #expect(records.children.map(\.state) == [.done, .error])

    terminal.screen.feed(Data("\u{1b}c".utf8))
    let reset = try terminal.flush()
    #expect(reset.root == nil)
    #expect(reset.children.isEmpty)
  }

  @Test func removesInvisibleFormattingAndAnswersSupportQuery() throws {
    let terminal = try StatusTerminal()
    var output = Data()
    terminal.screen.write = { output.append($0) }
    terminal.feed("?")
    #expect(String(bytes: output, encoding: .utf8)?.hasPrefix("\u{1b}]7501;?") == true)
    #expect(terminal.deliveries.isEmpty)
    let title = Data("Build\u{202e} task\u{200b}".utf8).base64EncodedString()
    let message = Data("Wait\u{2067} here\u{2069}".utf8).base64EncodedString()
    terminal.feed("state=blocked:id=one:kind=question:title=\(title):msg=\(message)")
    let record = try #require(terminal.flush().children.first)
    #expect(record.title == "Build task")
    #expect(record.message == "Wait here")
  }

  @Test func preservesJoinersVariationSelectorsAndEmojiTags() throws {
    let terminal = try StatusTerminal()
    let emoji = "👨‍💻 ❤️"
    let persian = "می\u{200c}روم"
    let flag = "🏴\u{e0067}\u{e0062}\u{e0065}\u{e006e}\u{e0067}\u{e007f}"
    let bidi = "\u{061c}\u{200e}\u{200f}\u{202a}\u{202b}\u{202c}\u{202d}\u{202e}\u{2066}\u{2067}\u{2068}\u{2069}"
    let title = Data("\(bidi)\(emoji)\u{200b}".utf8).base64EncodedString()
    let message = Data("\u{feff}\(persian)\u{2060} \(flag)".utf8).base64EncodedString()
    terminal.feed("state=done:title=\(title):msg=\(message)")
    let record = try #require(terminal.flush().root)
    #expect(record.title.map { Array($0.utf8) } == Array(emoji.utf8))
    #expect(record.message.map { Array($0.utf8) } == Array("\(persian) \(flag)".utf8))
  }

  @Test func burstUsesOneTimerAndPublishesTheLatestSnapshot() throws {
    let terminal = try StatusTerminal()
    for progress in 0 ... 100 {
      terminal.feed("state=working:progress=\(progress)")
    }
    #expect(terminal.delays == [.milliseconds(100)])
    #expect(terminal.deliveries.isEmpty)
    #expect(try terminal.flush().root?.progress == 100)

    terminal.feed("state=done")
    terminal.feed("state=error:id=child")
    #expect(terminal.delays == [.milliseconds(100), .milliseconds(100)])
    #expect(terminal.deliveries.count == 1)
    let result = try terminal.flush()
    #expect(result.root?.state == .done)
    #expect(result.children.first?.state == .error)
    #expect(terminal.deliveries.count == 2)
  }

  @Test func ptyExitClearsOngoingRecordsAndDeliversTheFinalSnapshot() async throws {
    let session = PTYSession(configuration: SessionConfiguration(
      shell: "/bin/sh", arguments: ["sh", "-c", """
      printf '\\033]7501;state=working\\007\\033]7501;state=blocked:id=wait\\007'
      read -r line
      printf '\\033]7501;state=done:id=finished\\007'
      """], workingDirectory: FileManager.default.currentDirectoryPath, environment: [:]
    ))
    let events = Mutex<[SessionEvent]>([])
    try session.start { event in events.withLock { $0.append(event) } }
    defer { session.close() }
    try #require(await eventually {
      events.withLock { events in
        events.contains { if case let .programStatus(records) = $0 { records.root?.state == .working } else { false } }
      }
    })
    session.send(Data("continue\n".utf8))
    try #require(await eventually {
      events.withLock { $0.contains { if case .exited = $0 { true } else { false } } }
    })
    let final = try #require(events.withLock { events in
      events.prefix { if case .exited = $0 { false } else { true } }.compactMap { event in
        if case let .programStatus(records) = event { records } else { nil }
      }.last
    })
    #expect(final.root == nil)
    #expect(final.children.map(\.state) == [.done])
  }
}

/// Drives the production batching code without using a wall clock.
private final class StatusTerminal {
  private final class SnapshotLog: Sendable {
    let records = Mutex<[ProgramStatusRecords]>([])
  }

  let screen: VTScreen
  let updates = ProgramStatusUpdates()
  private let snapshots = SnapshotLog()
  private var pending: (@Sendable () -> Void)?
  private(set) var delays: [DispatchTimeInterval] = []

  var deliveries: [ProgramStatusRecords] {
    snapshots.records.withLock { $0 }
  }

  init() throws {
    screen = try VTScreen(programStatus: updates)
    screen.scheduleProgramStatus = { [weak self] in self?.schedule() }
  }

  func feed(_ body: String) {
    screen.feed(Data("\u{1b}]7501;\(body)\u{1b}\\".utf8))
  }

  func flush() throws -> ProgramStatusRecords {
    let run = try #require(pending)
    pending = nil
    run()
    return try #require(deliveries.last)
  }

  private func schedule() {
    updates.schedule { delay, run in
      delays.append(delay)
      pending = run
    } receive: { [snapshots] event in
      if case let .programStatus(records) = event { snapshots.records.withLock { $0.append(records) } }
    }
  }
}
