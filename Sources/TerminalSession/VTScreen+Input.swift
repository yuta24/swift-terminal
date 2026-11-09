import Foundation
import GhosttyVt

extension VTScreen {
  func key(_ input: TerminalKeyInput) {
    var event: GhosttyKeyEvent?
    guard ghostty_key_event_new(nil, &event) == GHOSTTY_SUCCESS else { return }
    defer { ghostty_key_event_free(event) }
    ghostty_key_event_set_key(event, GhosttyKey(rawValue: input.code))
    ghostty_key_event_set_action(event, GhosttyKeyAction(rawValue: input.action))
    ghostty_key_event_set_mods(event, input.modifiers)
    ghostty_key_event_set_consumed_mods(event, input.consumedModifiers)
    ghostty_key_event_set_composing(event, input.composing)
    ghostty_key_event_set_unshifted_codepoint(event, input.unshifted)
    Array(input.text.utf8).withUnsafeBufferPointer { buf in
      ghostty_key_event_set_utf8(event, GhosttyString(ptr: buf.baseAddress, len: buf.count))
      ghostty_key_encoder_set_from_terminal(keyEncoder, terminal)
      var buffer = [UInt8](repeating: 0, count: max(256, buf.count * 8 + 128))
      var written = 0
      if ghostty_key_encoder_encode(keyEncoder, event, &buffer, buffer.count, &written) == GHOSTTY_SUCCESS {
        write(Data(buffer.prefix(written)))
        if written > 0, input.action != GHOSTTY_KEY_ACTION_RELEASE.rawValue {
          scroll(tag: GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM, value: 0)
          ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, nil)
        }
      }
    }
  }

  func paste(_ text: String) {
    // The MIME reader is synchronous; the borrowed Data lives for this call.
    var data = Data(text.utf8)
    withUnsafeMutablePointer(to: &data) { dataPointer in
      Array("text/plain".utf8).withUnsafeBufferPointer { mimeBytes in
        var mime = GhosttyString(ptr: mimeBytes.baseAddress, len: mimeBytes.count)
        withUnsafePointer(to: &mime) { mimePointer in
          var paste = GhosttyPaste()
          paste.size = MemoryLayout<GhosttyPaste>.stride
          paste.mimes = mimePointer
          paste.mimes_len = 1
          paste.allow_unsafe = true
          paste.reader.userdata = UnsafeMutableRawPointer(dataPointer)
          paste.reader.read = { userdata, _, writer in
            guard let userdata else { return false }
            let value = userdata.assumingMemoryBound(to: Data.self).pointee
            return value.withUnsafeBytes { bytes in
              guard !bytes.isEmpty else { return true }
              return writer.write?(writer.userdata, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count) ?? false
            }
          }
          ghostty_terminal_paste(terminal, &paste, nil)
        }
      }
    }
    scroll(tag: GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM, value: 0)
  }

  func mouse(x: Double, y: Double, button: UInt32, action: UInt32, modifiers: UInt16) {
    var event: GhosttyMouseEvent?
    guard ghostty_mouse_event_new(nil, &event) == GHOSTTY_SUCCESS else { return }
    defer { ghostty_mouse_event_free(event) }
    ghostty_mouse_event_set_action(event, GhosttyMouseAction(rawValue: action))
    if button != 0 { ghostty_mouse_event_set_button(event, GhosttyMouseButton(rawValue: button)) }
    ghostty_mouse_event_set_mods(event, modifiers)
    ghostty_mouse_event_set_position(event, GhosttyMousePosition(x: Float(x), y: Float(y)))
    ghostty_mouse_encoder_set_from_terminal(mouseEncoder, terminal)
    if action == GHOSTTY_MOUSE_ACTION_PRESS.rawValue, (1 ... 3).contains(button) { pressedMouseButtons.insert(button) }
    if action == GHOSTTY_MOUSE_ACTION_RELEASE.rawValue { pressedMouseButtons.remove(button) }
    var anyPressed = !pressedMouseButtons.isEmpty
    ghostty_mouse_encoder_set(mouseEncoder, GHOSTTY_MOUSE_ENCODER_OPT_ANY_BUTTON_PRESSED, &anyPressed)
    var size = GhosttyMouseEncoderSize()
    size.size = MemoryLayout<GhosttyMouseEncoderSize>.stride
    size.screen_width = UInt32(columns * cellWidth)
    size.screen_height = UInt32(rowCount * cellHeight)
    size.cell_width = UInt32(cellWidth)
    size.cell_height = UInt32(cellHeight)
    ghostty_mouse_encoder_set(mouseEncoder, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size)
    var buffer = [UInt8](repeating: 0, count: 256)
    var written = 0
    if ghostty_mouse_encoder_encode(mouseEncoder, event, &buffer, buffer.count, &written) == GHOSTTY_SUCCESS {
      write(Data(buffer.prefix(written)))
    }
  }

  func focus(_ focused: Bool) {
    var mode = GhosttyTerminalModeConfig(mode: ghostty_mode_new(1004, false), value: false)
    ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &mode)
    guard mode.value else { return }
    var buffer = [UInt8](repeating: 0, count: 16)
    var written = 0
    if ghostty_focus_encode(focused ? GHOSTTY_FOCUS_GAINED : GHOSTTY_FOCUS_LOST, &buffer, buffer.count, &written) ==
      GHOSTTY_SUCCESS {
      write(Data(buffer.prefix(written)))
    }
  }

  func point(x: Int, y: Int) -> GhosttyPoint {
    var point = GhosttyPoint()
    point.tag = GHOSTTY_POINT_TAG_VIEWPORT
    point.value.coordinate = GhosttyPointCoordinate(x: UInt16(clamping: max(0, min(columns - 1, x))),
                                                    y: UInt32(clamping: max(0, min(rowCount - 1, y))))
    return point
  }

  func select(x: Int, y: Int, phase: Int, clicks: Int, rectangle: Bool) {
    var ref = GhosttyGridRef()
    guard ghostty_terminal_grid_ref(terminal, point(x: x, y: y), &ref) == GHOSTTY_SUCCESS else { return }
    var selection = GhosttySelection()
    if phase == 0 {
      ghostty_tracked_grid_ref_free(selectionAnchor)
      selectionAnchor = nil
      ghostty_terminal_grid_ref_track(terminal, point(x: x, y: y), &selectionAnchor)
      ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, nil)
      if clicks >= 3 {
        var options = GhosttyTerminalSelectLineOptions()
        options.size = MemoryLayout<GhosttyTerminalSelectLineOptions>.stride
        options.ref = ref
        guard ghostty_terminal_select_line(terminal, &options, &selection) == GHOSTTY_SUCCESS else { return }
      } else if clicks == 2 {
        var options = GhosttyTerminalSelectWordOptions()
        options.size = MemoryLayout<GhosttyTerminalSelectWordOptions>.stride
        options.ref = ref
        guard ghostty_terminal_select_word(terminal, &options, &selection) == GHOSTTY_SUCCESS else { return }
      } else { return }
    } else {
      var anchor = GhosttyGridRef()
      guard ghostty_tracked_grid_ref_snapshot(selectionAnchor, &anchor) == GHOSTTY_SUCCESS else { return }
      selection.start = anchor
      selection.end = ref
      selection.rectangle = rectangle
    }
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection)
  }

  func selectAll() {
    var selection = GhosttySelection()
    if ghostty_terminal_select_all(terminal, &selection) == GHOSTTY_SUCCESS {
      ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection)
    }
  }

  func copySelection() {
    var selection = GhosttySelection()
    guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SELECTION, &selection) == GHOSTTY_SUCCESS else { return }
    var formatter: GhosttyFormatter?
    guard ghostty_formatter_terminal_new(nil, &formatter, terminal) == GHOSTTY_SUCCESS else { return }
    defer { ghostty_formatter_free(formatter) }
    ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection)
    var trim = true
    ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_TRIM, &trim)
    var bytes: UnsafeMutablePointer<UInt8>?
    var length = 0
    if ghostty_formatter_format_alloc(formatter, nil, &bytes, &length) == GHOSTTY_SUCCESS {
      defer { ghostty_free(nil, bytes, length) }
      receive(.clipboard(Self.string(GhosttyString(ptr: bytes, len: length))))
    }
  }

  func search(_ query: String?) {
    guard let query, !query.isEmpty else {
      ghostty_search_free(searchHandle)
      searchHandle = nil
      receive(.searchResults(0, nil))
      return
    }
    if searchHandle == nil { ghostty_search_new(nil, &searchHandle, terminal) }
    Array(query.utf8).withUnsafeBufferPointer { buf in
      var needle = GhosttyString(ptr: buf.baseAddress, len: buf.count)
      ghostty_search_set(searchHandle, GHOSTTY_SEARCH_OPT_NEEDLE, &needle)
    }
    updateSearch()
    navigateSearch(forward: true)
  }

  func updateSearch() {
    guard let searchHandle else { return }
    ghostty_search_feed(searchHandle)
    ghostty_search_run(searchHandle)
    var total = 0, selected = 0
    ghostty_search_get(searchHandle, GHOSTTY_SEARCH_DATA_TOTAL_MATCHES, &total)
    let hasSelected = ghostty_search_get(searchHandle, GHOSTTY_SEARCH_DATA_SELECTED_INDEX, &selected) == GHOSTTY_SUCCESS
    receive(.searchResults(total, hasSelected ? selected : nil))
  }

  func navigateSearch(forward: Bool) {
    guard let searchHandle else { return }
    if forward { ghostty_search_select_next(searchHandle) } else { ghostty_search_select_prev(searchHandle) }
    var selection = GhosttySelection()
    if ghostty_search_get(searchHandle, GHOSTTY_SEARCH_DATA_SELECTED_MATCH, &selection) == GHOSTTY_SUCCESS {
      ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection)
    }
    updateSearch()
  }
}
