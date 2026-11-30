import Foundation

/// The subscription, interactive attach and observing attach belong to one attempt. A late
/// allocation after detach is closed on its original connection before any DATA is dispatched.
struct HCAttempt {
  enum Role { case events, input, observer }
  enum Recovery {
    case watching
    case waiting
    case restarted
    case finished(UInt32)
  }

  enum Event {
    case grid(Int, Int)
    case output(UInt32, Data)
    case inputChannel(UInt32?)
    case reportedSize(Int, Int)
    case programStatus([ProgramStatusRecords.Record])
    case waitingForRestart
    case restarted
    case exited(UInt32)
    case failure(HCError)
  }

  let id: UUID
  let terminal: String
  let columns: Int
  let rows: Int
  let notify: @Sendable (Event) -> Void
  var recovery: Recovery = .watching
}

extension HerdrCoreClient {
  func attach(_ attempt: HCAttempt) {
    attempts[attempt.id] = attempt
    open(.events, for: attempt)
  }

  private func open(_ role: HCAttempt.Role, for attempt: HCAttempt) {
    var params = ["terminal": JSONValue.string(attempt.terminal)]
    if role != .events {
      params["cols"] = .int(attempt.columns)
      params["rows"] = .int(attempt.rows)
    }
    if role == .observer {
      params["observe"] = .bool(true)
      params["resize_notifications"] = .bool(true)
      params["history"] = .int(1000)
    }
    request(role == .events ? "events.subscribe" : "terminal.attach", params, owner: attempt.id) { client, result in
      do {
        let json = try result.get()
        guard let number = json["channel"]?.int, let channel = UInt32(exactly: number), channel != 0,
              client.channels[channel] == nil else { throw HCError.invalid("Invalid herdr-core channel") }
        guard client.attempts[attempt.id] != nil else {
          client.send(.close, channel: channel)
          client.closeIfIdle()
          return
        }
        client.channels[channel] = (attempt, role)
        switch role {
        case .events:
          if let terminal = json["terminals"]?.array?.first(where: { $0["address"]?.string == attempt.terminal }) {
            Self.deliverProgramStatus(terminal, to: attempt)
          }
          client.open(.input, for: attempt)
        case .input:
          attempt.notify(.inputChannel(channel))
          client.open(.observer, for: attempt)
        case .observer:
          guard json["resize_notifications"]?.bool == true else {
            throw HCError.invalid("herdr-core observer did not negotiate resize_notifications")
          }
        }
      } catch HCError.rpc("unavailable", _) where role != .events {
        // A new core can accept connections before it has started the replacement shell.
        client.waitForRestart(attempt)
      } catch {
        client.end(attempt, with: .failure(error as? HCError ?? .invalid("herdr-core attach failed")))
      }
    }
  }

  func detach(_ id: UUID) {
    attempts.removeValue(forKey: id)
    closeChannels(of: id, includingEvents: true)
    closeIfIdle()
  }

  private func closeChannels(of id: UUID, includingEvents: Bool) {
    for (channel, route) in channels where route.0.id == id && (includingEvents || route.1 != .events) {
      channels.removeValue(forKey: channel)
      events.removeValue(forKey: channel)
      send(.close, channel: channel)
    }
  }

  func end(_ attempt: HCAttempt, with event: HCAttempt.Event) {
    guard attempts[attempt.id] != nil else { return }
    detach(attempt.id)
    attempt.notify(event)
  }

  func send(_ kind: HCFrame.Kind, channel: UInt32, _ data: Data, owner: UUID) {
    let role: HCAttempt.Role = kind == .credit ? .observer : .input
    guard let route = channels[channel], route.0.id == owner, route.1 == role else { return }
    if kind == .data, data.count > HCFrame.limit {
      var rest = data
      while !rest.isEmpty {
        send(kind, channel: channel, rest.prefix(HCFrame.limit))
        rest = rest.dropFirst(HCFrame.limit)
      }
    } else {
      send(kind, channel: channel, data)
    }
  }

  func deliver(_ frame: HCFrame, to attempt: HCAttempt, role: HCAttempt.Role) throws {
    switch frame.kind {
    case .data:
      if role == .observer {
        attempt.notify(.output(frame.channel, frame.payload))
      } else {
        send(.credit, channel: frame.channel, HCFrame.bytes(UInt32(frame.payload.count)))
        if role == .events { try ingestEvents(frame, attempt: attempt) }
      }
    case .resize where role == .observer:
      guard frame.payload.count == 4 else { throw HCError.invalid("Invalid observer RESIZE") }
      let cols: UInt16 = HCFrame.integer(frame.payload, at: 0)
      let rows: UInt16 = HCFrame.integer(frame.payload, at: 2)
      guard cols > 0, rows > 0 else { throw HCError.invalid("Empty observer grid") }
      attempt.notify(.grid(Int(cols), Int(rows)))
    case .close:
      try channelClosed(frame, attempt: attempt, role: role)
    case .credit, .resize, .focus, .facts, .automaticInput: break
    default: throw HCError.invalid("Unknown herdr-core frame kind \(frame.kind.rawValue)")
    }
  }

  private func channelClosed(_ frame: HCFrame, attempt: HCAttempt, role: HCAttempt.Role) throws {
    // CLOSE retires the route even when its reason is malformed. Never echo it to
    // a channel number the peer is already free to allocate again.
    channels.removeValue(forKey: frame.channel)
    events.removeValue(forKey: frame.channel)
    let details = frame.payload.isEmpty ? nil : try? JSONValue.parse(frame.payload)
    let reason = details?["reason"]?.string
    if !frame.payload.isEmpty, reason == nil {
      throw HCError.invalid("Invalid herdr-core CLOSE reason")
    }
    switch role {
    case .input:
      // The observer may still have final output. The core can reuse this input channel immediately.
      attempt.notify(.inputChannel(nil))
    case .observer where details?["finished_ms"]?.int != nil:
      // Even a shutdown or holder loss is final if core finished the record.
      terminalExited(attempt, details: details)
    case .observer where reason == "server_stop" || reason == "host_shutdown":
      end(attempt, with: .failure(.disconnected))
    case .observer where reason == "signaled" || reason == "holder_lost" || reason == "stopped_by_restart":
      waitForRestart(attempt)
    case .observer where reason != nil:
      terminalExited(attempt, details: details)
    default:
      end(attempt, with: .failure(.disconnected))
    }
  }

  private func terminalExited(_ attempt: HCAttempt, details: JSONValue?) {
    closeChannels(of: attempt.id, includingEvents: false)
    attempt.notify(.exited(UInt32(clamping: details?["exit_code"]?.int ?? 1)))
  }

  private func waitForRestart(_ attempt: HCAttempt) {
    guard let recovery = attempts[attempt.id]?.recovery else { return }
    closeChannels(of: attempt.id, includingEvents: false)
    attempt.notify(.waitingForRestart)
    attempts[attempt.id]?.recovery = .waiting
    recordRecovery(recovery, for: attempt)
  }

  private func recordRecovery(_ recovery: HCAttempt.Recovery, for attempt: HCAttempt) {
    // Events and observer frames are independently flow controlled. Remember the outcome
    // even if the events line gets here before the observer has drained and closed.
    if case .waiting = attempts[attempt.id]?.recovery {
      switch recovery {
      case .restarted: attempt.notify(.restarted)
      case let .finished(code): attempt.notify(.exited(code))
      case .watching, .waiting: return
      }
    }
    attempts[attempt.id]?.recovery = recovery
  }

  private func ingestEvents(_ frame: HCFrame, attempt: HCAttempt) throws {
    var line = events.removeValue(forKey: frame.channel) ?? Data()
    var remaining = frame.payload
    while !remaining.isEmpty {
      let newline = remaining.firstIndex(of: 10)
      let part = remaining[..<(newline ?? remaining.endIndex)]
      guard part.count <= HCFrame.limit - line.count else { throw HCError.invalid("Oversized herdr-core event") }
      line.append(part)
      guard let newline else { break }
      guard let notice = try? JSONValue.parse(line), let method = notice["method"]?.string else {
        throw HCError.invalid("Invalid herdr-core event line")
      }
      line = Data()
      remaining = remaining.suffix(from: newline + 1)
      let params = notice["params"]
      if method == "missed", let list = params?["terminals"]?.array {
        guard let record = list.first(where: { $0["address"]?.string == attempt.terminal }) else {
          end(attempt, with: .failure(.rpc("not_found", "端末が削除されました")))
          return
        }
        Self.deliverProgramStatus(record, to: attempt)
        // A running snapshot only resolves a wait already in progress. It does
        // not stand in for a restart after a future loss.
        guard case .waiting = attempts[attempt.id]?.recovery else { continue }
        if record["state"]?.string == "finished" {
          recordRecovery(.finished(UInt32(clamping: record["exit_code"]?.int ?? 1)), for: attempt)
        } else if record["state"]?.string == "live", record["reason"]?.string == nil {
          recordRecovery(.restarted, for: attempt)
        }
        continue
      }
      guard params?["terminal"]?.string == attempt.terminal else { continue }
      switch params?["type"]?.string {
      case "removed":
        end(attempt, with: .failure(.rpc("not_found", "端末が削除されました")))
        return
      case "lost":
        recordRecovery(.watching, for: attempt)
      case "restarted":
        recordRecovery(.restarted, for: attempt)
      case "finished":
        recordRecovery(.finished(UInt32(clamping: params?["data"]?["exit_code"]?.int ?? 1)), for: attempt)
      case "size":
        if let cols = params?["data"]?["cols"]?.int, let rows = params?["data"]?["rows"]?.int {
          attempt.notify(.reportedSize(cols, rows))
        }
      case "status":
        if let data = params?["data"] { Self.deliverProgramStatus(data, to: attempt) }
      default: break
      }
    }
    events[frame.channel] = line
  }

  private static func deliverProgramStatus(_ data: JSONValue, to attempt: HCAttempt) {
    guard data["status"] != nil || data["records"] != nil || data["reported"] != nil else { return }
    let children = data["records"]?.object ?? [:]
    var records = children.compactMap { id, record in
      id.isEmpty ? nil : programStatusRecord(record, id: id)
    }
    if let root = data["status"].flatMap({ programStatusRecord($0, id: "") }) { records.append(root) }
    attempt.notify(.programStatus(records))
  }

  private static func programStatusRecord(_ json: JSONValue, id: String) -> ProgramStatusRecords.Record? {
    guard let state = json["state"]?.string.flatMap(ProgramStatusRecords.Record.State.init(rawValue:))
    else { return nil }
    return ProgramStatusRecords.Record(
      id: id, state: state, kind: json["kind"]?.string.flatMap(ProgramStatusRecords.Record.Kind.init(rawValue:)),
      progress: json["progress"]?.int, app: json["app"]?.string, title: json["title"]?.string,
      message: json["msg"]?.string
    )
  }
}
