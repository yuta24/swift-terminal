import AppKit
import Foundation
import GhosttyVt
@testable import Terminal
@testable import TerminalSession
import Testing

private let benchEnabled = ProcessInfo.processInfo.environment["ST_BENCH"] == "1"
private let reportURL = URL(fileURLWithPath: "/tmp/swift-terminal-perf.json")
private let summaryURL = URL(fileURLWithPath: "/tmp/swift-terminal-perf.txt")

private final class PerfStore: @unchecked Sendable {
  static let shared = PerfStore()
  private let lock = NSLock()
  private var cases: [PerfCase] = []

  func add(_ value: PerfCase) {
    lock.lock()
    cases.append(value)
    lock.unlock()
    write()
  }

  func write() {
    lock.lock()
    let report = PerfReport(
      timestamp: ISO8601DateFormatter().string(from: Date()),
      host: ProcessInfo.processInfo.hostName,
      commit: ProcessInfo.processInfo.environment["ST_BENCH_COMMIT"] ?? "",
      cases: cases
    )
    lock.unlock()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try? encoder.encode(report).write(to: reportURL, options: .atomic)
    var lines = ["swift-terminal performance", "host: \(report.host)", "commit: \(report.commit)", ""]
    for item in report.cases {
      let metrics = item.metrics.keys.sorted().map { key in
        "\(key)=\(Self.format(item.metrics[key] ?? 0))"
      }.joined(separator: "  ")
      lines.append("\(item.name): \(metrics)")
      for (key, value) in item.notes.sorted(by: { $0.key < $1.key }) {
        lines.append("  \(key): \(value)")
      }
    }
    try? (lines.joined(separator: "\n") + "\n").write(to: summaryURL, atomically: true, encoding: .utf8)
  }

  private static func format(_ value: Double) -> String {
    if value >= 100 { return String(format: "%.1f", value) }
    if value >= 10 { return String(format: "%.2f", value) }
    return String(format: "%.3f", value)
  }
}

private struct PerfReport: Codable {
  var timestamp: String
  var host: String
  var commit: String
  var cases: [PerfCase]
}

private struct PerfCase: Codable {
  var name: String
  var metrics: [String: Double]
  var notes: [String: String]
}

private func milliseconds(_ duration: Duration) -> Double {
  let parts = duration.components
  return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
}

private func median(_ values: [Double]) -> Double {
  let sorted = values.sorted()
  guard !sorted.isEmpty else { return 0 }
  let mid = sorted.count / 2
  if sorted.count.isMultiple(of: 2) {
    return (sorted[mid - 1] + sorted[mid]) / 2
  }
  return sorted[mid]
}

private func measure(iterations: Int, warmup: Int = 1, _ body: () throws -> Void) throws -> [Double] {
  for _ in 0 ..< warmup {
    try body()
  }
  var samples: [Double] = []
  samples.reserveCapacity(iterations)
  for _ in 0 ..< iterations {
    let start = ContinuousClock().now
    try body()
    samples.append(milliseconds(start.duration(to: ContinuousClock().now)))
  }
  return samples
}

private enum Workload: String, CaseIterable {
  case ascii
  case ansi
  case utf8

  func data(bytes target: Int, columns: Int) -> Data {
    var output = Data()
    output.reserveCapacity(target + 256)
    var index = 0
    while output.count < target {
      output.append(line(index: index, columns: columns))
      index += 1
    }
    return output
  }

  private func line(index: Int, columns: Int) -> Data {
    switch self {
    case .ascii:
      let payload = String(
        repeating: String(Character(UnicodeScalar(0x41 + (index % 26))!)),
        count: max(1, columns - 2)
      )
      return Data("\(payload)\r\n".utf8)
    case .ansi:
      let color = index % 256
      let style = index % 3 == 0 ? "1" : (index % 3 == 1 ? "3" : "0")
      let payload = String(
        repeating: String(Character(UnicodeScalar(0x61 + (index % 26))!)),
        count: max(1, columns - 8)
      )
      return Data("\u{1b}[\(style);38;5;\(color)m\(payload)\u{1b}[0m\r\n".utf8)
    case .utf8:
      let glyphs = ["あ", "日", "本", "語", "漢", "字", "e\u{301}", "🙂"]
      var cells = 0
      var payload = ""
      var offset = 0
      while cells + 2 <= max(2, columns - 2) {
        let glyph = glyphs[(index + offset) % glyphs.count]
        payload += glyph
        cells += glyph == "e\u{301}" ? 1 : 2
        offset += 1
      }
      return Data("\(payload)\r\n".utf8)
    }
  }
}

@Suite("Performance bench", .serialized, .enabled(if: benchEnabled))
struct PerformanceBench {
  // swiftlint:disable:next function_body_length
  @Test func throughputAndSnapshots() throws {
    let targetBytes = 8 * 1024 * 1024
    let sizes = [(80, 24), (120, 40)]
    for (columns, rows) in sizes {
      for workload in Workload.allCases {
        let payload = workload.data(bytes: targetBytes, columns: columns)
        let chunks = stride(from: 0, to: payload.count, by: 64 * 1024).map { start in
          payload[start ..< min(start + 64 * 1024, payload.count)]
        }

        let feedSamples = try measure(iterations: 3) {
          let screen = try VTScreen(columns: columns, rows: rows)
          for chunk in chunks {
            screen.feed(Data(chunk))
          }
        }
        let feedMs = median(feedSamples)
        PerfStore.shared.add(PerfCase(
          name: "feed \(workload.rawValue) \(columns)x\(rows)",
          metrics: [
            "median_ms": feedMs,
            "mb_s": (Double(payload.count) / 1_048_576) / (feedMs / 1000),
            "bytes": Double(payload.count)
          ],
          notes: ["mode": "vt parse only, 64KiB chunks, 3 iterations"]
        ))

        let combinedSamples = try measure(iterations: 3) {
          let screen = try VTScreen(columns: columns, rows: rows)
          var last = ContinuousClock().now
          for chunk in chunks {
            screen.feed(Data(chunk))
            if last.duration(to: ContinuousClock().now) >= .milliseconds(16) {
              _ = screen.frame()
              last = ContinuousClock().now
            }
          }
          _ = screen.frame()
        }
        let combinedMs = median(combinedSamples)
        PerfStore.shared.add(PerfCase(
          name: "feed+60Hz snapshot \(workload.rawValue) \(columns)x\(rows)",
          metrics: [
            "median_ms": combinedMs,
            "mb_s": (Double(payload.count) / 1_048_576) / (combinedMs / 1000),
            "bytes": Double(payload.count)
          ],
          notes: ["mode": "feed 64KiB chunks and snapshot at most every 16ms"]
        ))
      }

      let snapshotPayload = Workload.ansi.data(bytes: 256 * 1024, columns: columns)
      let screen = try VTScreen(columns: columns, rows: rows)
      screen.feed(snapshotPayload)
      let snapshotSamples = try measure(iterations: 30, warmup: 5) {
        _ = screen.frame()
      }
      PerfStore.shared.add(PerfCase(
        name: "snapshot frame() \(columns)x\(rows)",
        metrics: [
          "median_ms": median(snapshotSamples),
          "min_ms": snapshotSamples.min() ?? 0,
          "max_ms": snapshotSamples.max() ?? 0,
          "fps_equiv": 1000 / max(median(snapshotSamples), 0.001)
        ],
        notes: ["mode": "copy VT grid into TerminalFrame, 30 iterations after warmup"]
      ))
    }
  }

  @Test @MainActor func offscreenRender() throws {
    _ = NSApplication.shared
    let sizes = [(80, 24), (120, 40), (200, 60)]
    for (columns, rows) in sizes {
      for workload in Workload.allCases {
        let screen = try VTScreen(columns: columns, rows: rows)
        screen.feed(workload.data(bytes: columns * rows * 8, columns: columns))
        let frame = screen.frame()
        let view = TerminalView(frame: .zero)
        defer { view.teardown() }
        let size = NSSize(
          width: max(1, view.cellSize.width * CGFloat(columns)),
          height: max(1, view.cellSize.height * CGFloat(rows))
        )
        view.setFrameSize(size)
        view.terminalFrame = frame
        let bounds = view.bounds
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: bounds))

        let coldStart = ContinuousClock().now
        view.cacheDisplay(in: bounds, to: bitmap)
        let coldMs = milliseconds(coldStart.duration(to: ContinuousClock().now))

        let warmSamples = try measure(iterations: 30, warmup: 5) {
          view.cacheDisplay(in: bounds, to: bitmap)
        }
        let warmMs = median(warmSamples)
        PerfStore.shared.add(PerfCase(
          name: "render \(workload.rawValue) \(columns)x\(rows)",
          metrics: [
            "cold_ms": coldMs,
            "warm_median_ms": warmMs,
            "warm_min_ms": warmSamples.min() ?? 0,
            "warm_max_ms": warmSamples.max() ?? 0,
            "warm_fps_equiv": 1000 / max(warmMs, 0.001)
          ],
          notes: [
            "mode": "offscreen cacheDisplay, 30 warm iterations",
            "view": "\(Int(size.width))x\(Int(size.height))"
          ]
        ))
      }
    }
  }

  // swiftlint:disable:next function_body_length
  @Test func searchScrollback() throws {
    let columns = 80
    let rows = 24
    let lineCounts = [2000, 10000, 50000]
    for lineCount in lineCounts {
      let screen = try VTScreen(columns: columns, rows: rows)
      var scrollbackBytes = 64 * 1024 * 1024
      ghostty_terminal_set(
        screen.terminal,
        GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES,
        &scrollbackBytes
      )
      var payload = Data()
      payload.reserveCapacity(lineCount * 90)
      for index in 0 ..< lineCount {
        if index == 250 || index == lineCount - 25 {
          payload.append(Data("marker UNIQUE_NEEDLE_42 appears here\r\n".utf8))
        } else if index.isMultiple(of: 50) {
          payload.append(Data("hello world line \(index)\r\n".utf8))
        } else {
          payload.append(Data("lorem ipsum dolor sit amet \(index)\r\n".utf8))
        }
      }
      screen.feed(payload)
      let filled = screen.frame()
      let queries = [
        ("unique", "UNIQUE_NEEDLE_42"),
        ("common", "hello"),
        ("missing", "zzz_not_present")
      ]
      for (label, query) in queries {
        var totals: [Double] = []
        let samples = try measure(iterations: 5, warmup: 1) {
          var total = 0
          screen.receive = { event in
            if case let .searchResults(count, _) = event { total = count }
          }
          screen.search(query)
          totals.append(Double(total))
          screen.search(nil)
        }
        PerfStore.shared.add(PerfCase(
          name: "search \(label) \(lineCount) lines",
          metrics: [
            "median_ms": median(samples),
            "min_ms": samples.min() ?? 0,
            "max_ms": samples.max() ?? 0,
            "matches": totals.sorted()[totals.count / 2],
            "scroll_total": Double(filled.scrollTotal),
            "fed_lines": Double(lineCount)
          ],
          notes: ["mode": "native VT search with 64MiB scrollback cap, 5 iterations"]
        ))
      }
    }
  }
}
