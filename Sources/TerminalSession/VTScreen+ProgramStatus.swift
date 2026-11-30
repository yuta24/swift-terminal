import GhosttyVt

extension VTScreen {
  func installProgramStatusCallback() {
    // C callbacks cannot capture a Self metatype.
    let callback: GhosttyTerminalProgramStatusFn = { _, userdata, report in
      guard let userdata, let report else { return }
      let screen = Unmanaged<VTScreen>.fromOpaque(userdata).takeUnretainedValue()
      screen.recordProgramStatus(report.pointee)
    }
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS,
                         programStatus == nil ? nil : unsafeBitCast(callback, to: UnsafeRawPointer.self))
  }

  func updateProgramStatus(_ update: (inout ProgramStatusRecords) -> Bool) {
    if programStatus?.update(update) == true { hasProgramStatusChanges = true }
  }

  private func recordProgramStatus(_ report: GhosttyTerminalProgramStatus) {
    let id = Self.string(report.id)
    if report.state == GHOSTTY_PROGRAM_STATUS_STATE_CLEAR {
      updateProgramStatus { $0.clear(id) }
      return
    }

    let state: ProgramStatusRecords.Record.State
    switch report.state {
    case GHOSTTY_PROGRAM_STATUS_STATE_IDLE: state = .idle
    case GHOSTTY_PROGRAM_STATUS_STATE_WORKING: state = .working
    case GHOSTTY_PROGRAM_STATUS_STATE_DONE: state = .done
    case GHOSTTY_PROGRAM_STATUS_STATE_BLOCKED: state = .blocked
    case GHOSTTY_PROGRAM_STATUS_STATE_ERROR: state = .error
    default: return
    }
    let kind: ProgramStatusRecords.Record.Kind? = switch report.kind {
    case GHOSTTY_PROGRAM_STATUS_KIND_PERMISSION: .permission
    case GHOSTTY_PROGRAM_STATUS_KIND_QUESTION: .question
    case GHOSTTY_PROGRAM_STATUS_KIND_AUTH: .auth
    default: nil
    }
    let record = ProgramStatusRecords.Record(id: id, state: state, kind: kind, progress: Int(report.progress),
                                             app: Self.string(report.app), title: Self.string(report.title),
                                             message: Self.string(report.message))
    updateProgramStatus { records in
      records.report(record)
      return true
    }
  }
}
