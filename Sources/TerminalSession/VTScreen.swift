import Foundation
import GhosttyVt

/// Confined to the owning session's serial queue. Tests can use it synchronously.
final class VTScreen {
  let terminal: GhosttyTerminal
  let state: GhosttyRenderState
  let iterator: GhosttyRenderStateRowIterator
  let cells: GhosttyRenderStateRowCells
  let keyEncoder: GhosttyKeyEncoder
  let mouseEncoder: GhosttyMouseEncoder
  var searchHandle: GhosttySearch?
  var selectionIsSearchMatch = false
  var receive: (SessionEvent) -> Void = { _ in }
  var write: (Data) -> Void = { _ in }
  let programStatus: ProgramStatusUpdates?
  var scheduleProgramStatus: (() -> Void)?
  var hasProgramStatusChanges = false
  /// Programs' clipboard requests (`VTScreen+Clipboard.swift`). The owning session shares it,
  /// so that closing the session denies a request this screen is waiting on.
  var clipboard = ClipboardGate()
  var answersClipboardReads = true
  /// Sends `SessionEvent.clipboard` for a write the person allowed later (`clipboard-write =
  /// ask`). It is called on the thread that answered, so the owner hops onto its own queue;
  /// without one, allowed writes are dropped.
  var deliverConfirmedClipboard: (@Sendable (String) -> Void)?
  var commandStart: UInt64?
  var selectionGesture: GhosttySelectionGesture?
  var selectionAutoscroll = GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE
  var selectionRectangle = false
  var lastSelectionPosition = GhosttySurfacePosition(x: 0, y: 0)
  var pressedMouseButtons: Set<UInt32> = []
  var cellWidth = 8
  var cellHeight = 16
  var columns = 80
  var rowCount = 24

  /// `adopting` takes ownership of a terminal restored from a Ghostty snapshot (remote sessions);
  /// its size and colors are kept as restored.
  init(columns: Int = 80, rows: Int = 24,
       scrollbackMaxBytes: Int = SessionConfiguration.defaultScrollbackMaxBytes,
       adopting restored: GhosttyTerminal? = nil,
       programStatus: ProgramStatusUpdates? = nil) throws {
    self.programStatus = programStatus
    var terminal: GhosttyTerminal? = restored
    if terminal == nil {
      guard ghostty_terminal_new(nil, &terminal, UInt16(columns), UInt16(rows)) == GHOSTTY_SUCCESS else {
        throw POSIXError(.ENOMEM)
      }
    }
    guard let terminal else { throw POSIXError(.ENOMEM) }
    self.terminal = terminal
    var state: GhosttyRenderState?
    var iterator: GhosttyRenderStateRowIterator?
    var cells: GhosttyRenderStateRowCells?
    var keyEncoder: GhosttyKeyEncoder?
    var mouseEncoder: GhosttyMouseEncoder?
    var selectionGesture: GhosttySelectionGesture?
    ghostty_render_state_new(nil, &state)
    ghostty_render_state_row_iterator_new(nil, &iterator)
    ghostty_render_state_row_cells_new(nil, &cells)
    ghostty_key_encoder_new(nil, &keyEncoder)
    ghostty_mouse_encoder_new(nil, &mouseEncoder)
    ghostty_selection_gesture_new(nil, &selectionGesture)
    guard let state, let iterator, let cells, let keyEncoder, let mouseEncoder, let selectionGesture else {
      ghostty_selection_gesture_free(selectionGesture, terminal)
      ghostty_render_state_free(state)
      ghostty_render_state_row_iterator_free(iterator)
      ghostty_render_state_row_cells_free(cells)
      ghostty_key_encoder_free(keyEncoder)
      ghostty_mouse_encoder_free(mouseEncoder)
      ghostty_terminal_free(terminal)
      throw POSIXError(.ENOMEM)
    }
    self.state = state
    self.iterator = iterator
    self.cells = cells
    self.keyEncoder = keyEncoder
    self.mouseEncoder = mouseEncoder
    self.selectionGesture = selectionGesture
    var restoredColumns = UInt16(clamping: columns)
    var restoredRows = UInt16(clamping: rows)
    if restored != nil {
      ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_COLS, &restoredColumns)
      ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ROWS, &restoredRows)
    }
    self.columns = Int(restoredColumns)
    rowCount = Int(restoredRows)
    var scrollbackBytes = max(0, scrollbackMaxBytes)
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &scrollbackBytes)
    installCallbacks()
    installProgramStatusCallback()
    if restored == nil { configureColors([:]) }
  }

  deinit {
    ghostty_search_free(searchHandle)
    ghostty_selection_gesture_free(selectionGesture, terminal)
    ghostty_mouse_encoder_free(mouseEncoder)
    ghostty_key_encoder_free(keyEncoder)
    ghostty_render_state_row_cells_free(cells)
    ghostty_render_state_row_iterator_free(iterator)
    ghostty_render_state_free(state)
    ghostty_terminal_free(terminal)
  }
}

extension VTScreen {
  func feed(_ data: Data) {
    data.withUnsafeBytes { bytes in
      ghostty_terminal_vt_write(terminal, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
    }
    if hasProgramStatusChanges {
      hasProgramStatusChanges = false
      scheduleProgramStatus?()
    }
  }

  func resize(columns: Int, rows: Int, cellWidth: Int, cellHeight: Int, gridLimit: Int = 1000) {
    self.columns = max(1, min(gridLimit, columns))
    rowCount = max(1, min(gridLimit, rows))
    self.cellWidth = max(1, cellWidth)
    self.cellHeight = max(1, cellHeight)
    ghostty_terminal_resize(terminal, UInt16(self.columns), UInt16(rowCount),
                            UInt32(self.cellWidth), UInt32(self.cellHeight))
  }

  func scroll(tag: GhosttyTerminalScrollViewportTag, value: Int) {
    var behavior = GhosttyTerminalScrollViewport()
    behavior.tag = tag
    if tag == GHOSTTY_TERMINAL_SCROLL_VIEWPORT_ROW {
      behavior.value.row = max(0, value)
    } else {
      behavior.value.delta = value
    }
    ghostty_terminal_scroll_viewport(terminal, behavior)
  }

  // Snapshot copies the VT render state into values for the UI/daemon boundary.
  // swiftlint:disable:next function_body_length
  func frame() -> TerminalFrame {
    ghostty_render_state_update(state, terminal)
    var colors = GhosttyRenderStateColors()
    colors.size = MemoryLayout<GhosttyRenderStateColors>.stride
    ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors)
    var cursor = GhosttyRenderStateCursor()
    cursor.size = MemoryLayout<GhosttyRenderStateCursor>.stride
    ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursor)
    var scrollbar = GhosttyTerminalScrollbar()
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBAR, &scrollbar)
    var iterator: GhosttyRenderStateRowIterator? = iterator
    ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &iterator)
    var result: [[TerminalCell]] = []
    while ghostty_render_state_row_iterator_next(iterator) {
      var cells: GhosttyRenderStateRowCells? = cells
      ghostty_render_state_row_get(iterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &cells)
      var row: [TerminalCell] = []
      while ghostty_render_state_row_cells_next(cells) {
        var style = GhosttyStyle()
        ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style)
        var fg = colors.foreground, bg = colors.background
        ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &fg)
        ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &bg)
        var raw: GhosttyCell = 0
        ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw)
        var wide = GHOSTTY_CELL_WIDE_NARROW
        ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide)
        var selected = false
        ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_SELECTED, &selected)
        var bytes = [UInt8](repeating: 0, count: 64)
        let text = bytes.withUnsafeMutableBufferPointer { buf -> String in
          var buffer = GhosttyBuffer(ptr: buf.baseAddress, cap: buf.count, len: 0)
          let status = ghostty_render_state_row_cells_get(
            cells,
            GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8,
            &buffer
          )
          if status == GHOSTTY_OUT_OF_SPACE {
            var large = [UInt8](repeating: 0, count: buffer.len)
            return large.withUnsafeMutableBufferPointer { larger in
              buffer.ptr = larger.baseAddress
              buffer.cap = larger.count
              ghostty_render_state_row_cells_get(cells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8, &buffer)
              return String(bytes: larger.prefix(buffer.len), encoding: .utf8) ?? ""
            }
          }
          return String(bytes: buf.prefix(buffer.len), encoding: .utf8) ?? ""
        }
        row.append(TerminalCell(text: text, foreground: color(fg), background: color(bg),
                                flags: style.flags, width: wide == GHOSTTY_CELL_WIDE_WIDE ? 2 :
                                  (wide == GHOSTTY_CELL_WIDE_NARROW ? 1 : 0), selected: selected))
      }
      result.append(row)
    }
    ghostty_render_state_clean(state)
    var mouseReporting = false
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, &mouseReporting)
    return TerminalFrame(columns: columns, rows: result, background: color(colors.background),
                         cursorColor: color(colors.cursor_has_value ? colors.cursor : colors.foreground),
                         cursorColumn: Int(cursor.viewport_x), cursorRow: Int(cursor.viewport_y),
                         cursorVisible: cursor.visible && cursor.viewport_has_value,
                         cursorStyle: cursor.visual_style.rawValue, mouseReporting: mouseReporting,
                         cursorBlinking: cursor.blinking,
                         scrollTotal: scrollbar.total, scrollOffset: scrollbar.offset, scrollLength: scrollbar.len)
  }

  private func color(_ rgb: GhosttyColorRgb) -> TerminalColor {
    TerminalColor(rgb.r, rgb.g, rgb.b)
  }

  static func string(_ value: GhosttyString) -> String {
    guard let ptr = value.ptr else { return "" }
    return String(bytes: UnsafeBufferPointer(start: ptr, count: value.len), encoding: .utf8) ?? ""
  }

  static func workingDirectoryPath(_ value: String) -> String? {
    if value.hasPrefix("/") { return value }
    guard let url = URL(string: value),
          ["file", "kitty-shell-cwd"].contains(url.scheme?.lowercased() ?? "") else { return nil }
    let host = url.host?.lowercased() ?? ""
    let localHost = ProcessInfo.processInfo.hostName.lowercased()
    guard host.isEmpty || host == "localhost" || host == localHost ||
      host == localHost.components(separatedBy: ".").first else { return nil }
    let path = url.path(percentEncoded: false)
    return path.hasPrefix("/") ? path : nil
  }

  // C callbacks require a concrete type, rather than a captured Self metatype.
  // swiftlint:disable prefer_self_in_static_references
  // swiftlint:disable:next function_body_length
  func installCallbacks() {
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_USERDATA, Unmanaged.passUnretained(self).toOpaque())
    let output: GhosttyTerminalWritePtyFn = { _, userdata, bytes, count in
      guard let userdata, let bytes else { return }
      Unmanaged<VTScreen>.fromOpaque(userdata).takeUnretainedValue().write(Data(bytes: bytes, count: count))
    }
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(output, to: UnsafeRawPointer.self))
    let bell: GhosttyTerminalBellFn = { _, userdata in
      guard let userdata else { return }
      Unmanaged<VTScreen>.fromOpaque(userdata).takeUnretainedValue().receive(.bell)
    }
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_BELL, unsafeBitCast(bell, to: UnsafeRawPointer.self))
    let title: GhosttyTerminalTitleChangedFn = { terminal, userdata in
      guard let userdata else { return }
      var value = GhosttyString()
      ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_TITLE, &value)
      Unmanaged<VTScreen>.fromOpaque(userdata).takeUnretainedValue().receive(.title(VTScreen.string(value)))
    }
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, unsafeBitCast(title, to: UnsafeRawPointer.self))
    let pwd: GhosttyTerminalPwdChangedFn = { terminal, userdata in
      guard let userdata else { return }
      var value = GhosttyString()
      ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_PWD, &value)
      let raw = VTScreen.string(value)
      let screen = Unmanaged<VTScreen>.fromOpaque(userdata).takeUnretainedValue()
      if raw.isEmpty {
        screen.receive(.workingDirectory(""))
      } else if let path = VTScreen.workingDirectoryPath(raw) {
        screen.receive(.workingDirectory(path))
      }
    }
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_PWD_CHANGED, unsafeBitCast(pwd, to: UnsafeRawPointer.self))
    let prompt: GhosttyTerminalSemanticPromptFn = { _, userdata, event in
      guard let userdata, let event else { return }
      let screen = Unmanaged<VTScreen>.fromOpaque(userdata).takeUnretainedValue()
      let now = DispatchTime.now().uptimeNanoseconds
      if event.pointee.kind == GHOSTTY_SEMANTIC_PROMPT_PROMPT_START ||
        event.pointee.kind == GHOSTTY_SEMANTIC_PROMPT_COMMAND_END {
        screen.updateProgramStatus { $0.removeOngoing() }
      }
      if event.pointee.kind == GHOSTTY_SEMANTIC_PROMPT_OUTPUT_START { screen.commandStart = now }
      if event.pointee.kind == GHOSTTY_SEMANTIC_PROMPT_COMMAND_END {
        let elapsed = screen.commandStart.map { now - $0 } ?? 0
        screen.commandStart = nil
        screen.receive(.commandFinished(Int16(clamping: event.pointee.exit_code), elapsed))
      }
    }
    ghostty_terminal_set(
      terminal,
      GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT,
      unsafeBitCast(prompt, to: UnsafeRawPointer.self)
    )
    let notification: GhosttyTerminalDesktopNotificationFn = { _, userdata, value in
      guard let userdata, let value else { return }
      Unmanaged<VTScreen>.fromOpaque(userdata).takeUnretainedValue().receive(
        .notification(VTScreen.string(value.pointee.title), VTScreen.string(value.pointee.body))
      )
    }
    ghostty_terminal_set(
      terminal,
      GHOSTTY_TERMINAL_OPT_DESKTOP_NOTIFICATION,
      unsafeBitCast(notification, to: UnsafeRawPointer.self)
    )
    installClipboardCallbacks()
  }
}

// swiftlint:enable prefer_self_in_static_references
