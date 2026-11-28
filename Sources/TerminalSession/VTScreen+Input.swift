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
          setSelection(nil)
          resetSelectionGesture()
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
    select(TerminalSelectionInput(x: x, y: y, phase: phase, clicks: clicks, rectangle: rectangle))
  }

  func select(_ input: TerminalSelectionInput) {
    let x = input.x, y = input.y
    // libghostty-vt includes a cell once the pointer crosses 60% of its width.
    // Cell-index callers have no pointer, so press at 25% and drag at 75%.
    let fraction = input.phase <= 0 ? 0.25 : 0.75
    var position = GhosttySurfacePosition(
      x: input.pixelX ?? (Double(x) + fraction) * Double(max(1, cellWidth)),
      y: input.pixelY ?? (Double(y) + 0.5) * Double(max(1, cellHeight))
    )
    lastSelectionPosition = position
    selectionRectangle = input.rectangle
    if input.phase <= 0 {
      selectionPress(x: x, y: y, clicks: input.clicks, rectangle: input.rectangle, position: &position)
    } else if input.phase == 1 {
      selectionDrag(x: x, y: y, rectangle: input.rectangle, position: &position)
    } else {
      selectionRelease(x: x, y: y)
    }
  }

  func tickSelectionAutoscroll() -> Bool {
    guard selectionAutoscroll != GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE else { return false }
    guard let event = makeSelectionEvent(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_AUTOSCROLL_TICK) else {
      return false
    }
    defer { ghostty_selection_gesture_event_free(event) }
    let column = Int(lastSelectionPosition.x) / max(1, cellWidth)
    var viewport = GhosttyPointCoordinate(
      x: UInt16(clamping: max(0, min(columns - 1, column))),
      y: UInt32(clamping: selectionAutoscroll == GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_UP
        ? 0 : max(0, rowCount - 1))
    )
    var geometry = selectionGeometry()
    var rectangle = selectionRectangle
    var position = lastSelectionPosition
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_VIEWPORT, &viewport)
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_GEOMETRY, &geometry)
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_RECTANGLE, &rectangle)
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, &position)
    return applySelectionEvent(event, install: true, stopOnNoValue: true)
  }

  func resetSelectionGesture() {
    ghostty_selection_gesture_reset(selectionGesture, terminal)
    selectionAutoscroll = GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE
  }

  private func selectionPress(x: Int, y: Int, clicks: Int, rectangle: Bool,
                              position: inout GhosttySurfacePosition) {
    var ref = GhosttyGridRef()
    guard let event = makeSelectionEvent(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_PRESS),
          ghostty_terminal_grid_ref(terminal, point(x: x, y: y), &ref) == GHOSTTY_SUCCESS else { return }
    defer { ghostty_selection_gesture_event_free(event) }
    var behaviors = GhosttySelectionGestureBehaviors()
    behaviors.single_click = clicks >= 3 ? GHOSTTY_SELECTION_GESTURE_BEHAVIOR_LINE :
      (clicks == 2 ? GHOSTTY_SELECTION_GESTURE_BEHAVIOR_WORD : GHOSTTY_SELECTION_GESTURE_BEHAVIOR_CELL)
    behaviors.double_click = GHOSTTY_SELECTION_GESTURE_BEHAVIOR_WORD
    behaviors.triple_click = GHOSTTY_SELECTION_GESTURE_BEHAVIOR_LINE
    var rectangle = rectangle
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &ref)
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, &position)
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_BEHAVIORS, &behaviors)
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_RECTANGLE, &rectangle)
    setSelection(nil)
    // Single click only plants an anchor; word/line clicks install a selection immediately.
    _ = applySelectionEvent(event, install: clicks >= 2)
  }

  private func selectionDrag(x: Int, y: Int, rectangle: Bool,
                             position: inout GhosttySurfacePosition) {
    var ref = GhosttyGridRef()
    guard let event = makeSelectionEvent(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_DRAG),
          ghostty_terminal_grid_ref(terminal, point(x: x, y: y), &ref) == GHOSTTY_SUCCESS else { return }
    defer { ghostty_selection_gesture_event_free(event) }
    var geometry = selectionGeometry()
    var rectangle = rectangle
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &ref)
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_GEOMETRY, &geometry)
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, &position)
    ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_RECTANGLE, &rectangle)
    _ = applySelectionEvent(event, install: true)
  }

  private func selectionRelease(x: Int, y: Int) {
    guard let event = makeSelectionEvent(GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_RELEASE) else { return }
    defer { ghostty_selection_gesture_event_free(event) }
    var ref = GhosttyGridRef()
    if ghostty_terminal_grid_ref(terminal, point(x: x, y: y), &ref) == GHOSTTY_SUCCESS {
      ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &ref)
    }
    _ = applySelectionEvent(event, install: false)
    selectionAutoscroll = GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE
  }

  private func makeSelectionEvent(_ type: GhosttySelectionGestureEventType) -> GhosttySelectionGestureEvent? {
    var event: GhosttySelectionGestureEvent?
    guard ghostty_selection_gesture_event_new(nil, &event, type) == GHOSTTY_SUCCESS else { return nil }
    return event
  }

  private func selectionGeometry() -> GhosttySelectionGestureGeometry {
    GhosttySelectionGestureGeometry(
      columns: UInt32(max(1, columns)),
      cell_width: UInt32(max(1, cellWidth)),
      padding_left: 0,
      screen_height: UInt32(max(1, rowCount * cellHeight))
    )
  }

  @discardableResult
  private func applySelectionEvent(_ event: GhosttySelectionGestureEvent, install: Bool,
                                   stopOnNoValue: Bool = false) -> Bool {
    var selection = GhosttySelection()
    let result = ghostty_selection_gesture_event(selectionGesture, terminal, event, &selection)
    if result == GHOSTTY_SUCCESS, install {
      setSelection(&selection)
    }
    if result == GHOSTTY_NO_VALUE, stopOnNoValue {
      selectionAutoscroll = GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE
      return false
    }
    refreshSelectionAutoscroll()
    return result == GHOSTTY_SUCCESS
  }

  private func refreshSelectionAutoscroll() {
    var direction = GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE
    if ghostty_selection_gesture_get(
      selectionGesture,
      terminal,
      GHOSTTY_SELECTION_GESTURE_DATA_AUTOSCROLL,
      &direction
    ) == GHOSTTY_SUCCESS {
      selectionAutoscroll = direction
    } else {
      selectionAutoscroll = GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE
    }
  }

  func selectAll() {
    var selection = GhosttySelection()
    if ghostty_terminal_select_all(terminal, &selection) == GHOSTTY_SUCCESS {
      setSelection(&selection)
    }
  }

  private func setSelection(_ selection: UnsafePointer<GhosttySelection>?, fromSearch: Bool = false) {
    if ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, selection) == GHOSTTY_SUCCESS {
      selectionIsSearchMatch = fromSearch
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
      if selectionIsSearchMatch { setSelection(nil) }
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
      setSelection(&selection, fromSearch: true)
    }
    updateSearch()
  }
}
