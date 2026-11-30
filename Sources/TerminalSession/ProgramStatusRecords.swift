import Foundation

public struct ProgramStatusRecords: Equatable, Sendable {
  public struct Record: Equatable, Sendable {
    public enum State: String, Sendable {
      case idle, working, done, blocked, error

      var isOngoing: Bool {
        self == .working || self == .blocked
      }

      var isFinished: Bool {
        self == .done || self == .error
      }
    }

    public enum Kind: String, Sendable {
      case permission, question, auth
    }

    public let id: String
    public let state: State
    public let kind: Kind?
    public let progress: Int?
    fileprivate var appName: String?
    public var app: String? {
      appName
    }

    public let title: String?
    public let message: String?

    public init(id: String = "", state: State, kind: Kind? = nil, progress: Int? = nil,
                app: String? = nil, title: String? = nil, message: String? = nil) {
      self.id = id
      self.state = state
      self.kind = state == .blocked ? kind : nil
      self.progress = state.isOngoing ? progress.flatMap { (0 ... 100).contains($0) ? $0 : nil } : nil
      appName = app.flatMap { $0.isEmpty ? nil : $0 }
      self.title = Self.displayText(title)
      self.message = Self.displayText(message)
    }

    /// Removes invisible formatting controls from a display label.
    public static func displayText(_ text: String?) -> String? {
      guard let text, !text.isEmpty else { return nil }
      let visible = text.unicodeScalars.filter { scalar in
        switch scalar.value {
        case 0x061C, 0x200E ... 0x200F, 0x202A ... 0x202E, 0x2066 ... 0x2069: false // Bidi controls
        case 0x200B, 0x2060, 0xFEFF: false // Zero-width spaces and word joiner
        default: true
        }
      }
      return visible.isEmpty ? nil : String(visible)
    }
  }

  private struct Entry: Equatable {
    var record: Record
    var revision: UInt64
    var acknowledged = false
  }

  private let source = UUID()
  private var revision: UInt64 = 0
  private var entries: [String: Entry] = [:]

  public init() {}

  public var root: Record? {
    guard let root = entries[""], !root.acknowledged else { return nil }
    return root.record
  }

  public var children: [Record] {
    entries.keys.sorted().compactMap { id in
      guard !id.isEmpty, let entry = entries[id], !entry.acknowledged else { return nil }
      var record = entry.record
      if record.appName == nil { record.appName = inheritedApp(for: id) }
      return record
    }
  }

  private func inheritedApp(for id: String) -> String? {
    var ancestor = id[...]
    while let slash = ancestor.lastIndex(of: "/") {
      ancestor = ancestor[..<slash]
      if let app = entries[String(ancestor)]?.record.app { return app }
    }
    return entries[""]?.record.app
  }

  public mutating func report(_ record: Record) {
    revision += 1
    if entries[record.id] == nil, entries.count == 256,
       let oldest = entries.min(by: { $0.value.revision < $1.value.revision })?.key {
      entries.removeValue(forKey: oldest)
    }
    entries[record.id] = Entry(record: record, revision: revision)
  }

  @discardableResult
  mutating func clear(_ id: String) -> Bool {
    let count = entries.count
    if id.isEmpty {
      entries.removeAll(keepingCapacity: true)
    } else {
      let prefix = id + "/"
      entries = entries.filter { $0.key != id && !$0.key.hasPrefix(prefix) }
    }
    return count != entries.count
  }

  mutating func removeOngoing() -> Bool {
    guard entries.values.contains(where: \.record.state.isOngoing) else { return false }
    entries = entries.filter { !$0.value.record.state.isOngoing }
    return true
  }

  mutating func replace(with records: [Record]) -> Bool {
    var snapshot = [String: Entry](minimumCapacity: records.count)
    for record in records {
      if let entry = entries[record.id], entry.record == record {
        snapshot[record.id] = entry
      } else {
        revision += 1
        snapshot[record.id] = Entry(record: record, revision: revision)
      }
    }
    guard entries != snapshot else { return false }
    entries = snapshot
    return true
  }

  /// Keeps acknowledged records available for app inheritance. A new report for an ID is visible again.
  public mutating func acknowledgeFinished() -> Bool {
    var changed = false
    for (id, entry) in entries where entry.record.state.isFinished && !entry.acknowledged {
      entries[id]?.acknowledged = true
      changed = true
    }
    return changed
  }

  public mutating func retainAcknowledgements(from previous: Self) {
    guard previous.source == source else { return }
    for (id, entry) in previous.entries where entry.acknowledged && entries[id]?.revision == entry.revision {
      entries[id]?.acknowledged = true
    }
  }
}
