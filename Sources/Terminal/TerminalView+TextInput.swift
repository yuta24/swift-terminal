import AppKit
import GhosttyKit

// MARK: - NSTextInputClient

extension TerminalView: NSTextInputClient {
  public func insertText(_ string: Any, replacementRange: NSRange) {
    guard NSApp.currentEvent != nil else { return }

    let text: String
    if let s = string as? NSAttributedString {
      text = s.string
    } else if let s = string as? String {
      text = s
    } else {
      return
    }

    unmarkText()

    if keyTextAccumulator != nil {
      keyTextAccumulator!.append(text)
      return
    }

    guard let surface else { return }
    let len = text.lengthOfBytes(using: .utf8)
    ghostty_surface_text(surface, text, UInt(len))
  }

  public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    guard let surface else { return }

    if let s = string as? NSAttributedString {
      markedTextStorage.setAttributedString(s)
    } else if let s = string as? String {
      markedTextStorage.setAttributedString(NSAttributedString(string: s))
    }
    markedSelectedRange = selectedRange

    let text = markedTextStorage.string
    if text.isEmpty {
      ghostty_surface_preedit(surface, nil, 0)
    } else {
      let len = text.lengthOfBytes(using: .utf8)
      ghostty_surface_preedit(surface, text, UInt(len))
    }
  }

  public func unmarkText() {
    markedTextStorage.setAttributedString(NSAttributedString())
    markedSelectedRange = .init(location: NSNotFound, length: 0)
    if let surface {
      ghostty_surface_preedit(surface, nil, 0)
    }
  }

  public func selectedRange() -> NSRange {
    .init(location: NSNotFound, length: 0)
  }

  public func markedRange() -> NSRange {
    guard markedTextStorage.length > 0 else {
      return .init(location: NSNotFound, length: 0)
    }
    return .init(location: 0, length: markedTextStorage.length)
  }

  public func hasMarkedText() -> Bool {
    markedTextStorage.length > 0
  }

  public func attributedSubstring(
    forProposedRange range: NSRange, actualRange: NSRangePointer?
  ) -> NSAttributedString? {
    nil
  }

  public func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    []
  }

  public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    guard let surface, let window else { return .zero }

    var x: Double = 0
    var y: Double = 0
    var w: Double = 0
    var h: Double = 0
    ghostty_surface_ime_point(surface, &x, &y, &w, &h)

    let scale = window.backingScaleFactor
    let viewRect = NSRect(
      x: x / scale,
      y: y / scale,
      width: w / scale,
      height: h / scale
    )
    let windowRect = convert(viewRect, to: nil)
    return window.convertToScreen(windowRect)
  }

  public func characterIndex(for point: NSPoint) -> Int {
    0
  }

  override public func doCommand(by selector: Selector) {}
}
