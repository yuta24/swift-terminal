import AppKit

extension TerminalView: NSTextInputClient {
  public func insertText(_ string: Any, replacementRange: NSRange) {
    let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    unmarkText()
    if keyTextAccumulator != nil { keyTextAccumulator?.append(text) } else { session?.send(Data(text.utf8)) }
  }

  public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    markedTextStorage.setAttributedString((string as? NSAttributedString)
      ?? NSAttributedString(string: (string as? String) ?? ""))
    markedSelectedRange = selectedRange
    needsDisplay = true
  }

  public func unmarkText() {
    markedTextStorage.setAttributedString(NSAttributedString(string: ""))
    markedSelectedRange = NSRange(location: NSNotFound, length: 0)
    needsDisplay = true
  }

  public func selectedRange() -> NSRange {
    markedSelectedRange
  }

  public func markedRange() -> NSRange {
    NSRange(location: hasMarkedText() ? 0 : NSNotFound, length: markedTextStorage.length)
  }

  public func hasMarkedText() -> Bool {
    markedTextStorage.length > 0
  }

  public func attributedSubstring(forProposedRange range: NSRange,
                                  actualRange: NSRangePointer?) -> NSAttributedString? {
    guard range.location != NSNotFound, NSMaxRange(range) <= markedTextStorage.length else { return nil }
    actualRange?.pointee = range
    return markedTextStorage.attributedSubstring(from: range)
  }

  public func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    []
  }

  public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    actualRange?.pointee = markedRange()
    return window?.convertToScreen(convert(cursorRect, to: nil)) ?? .zero
  }

  public func characterIndex(for point: NSPoint) -> Int {
    NSNotFound
  }

  override public func doCommand(by selector: Selector) {}
}
