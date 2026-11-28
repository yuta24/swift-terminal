import AppKit
import CoreText
import TerminalSession

struct GlyphKey: Hashable {
  let text: String
  let flags: UInt16
  let color: NSColor
}

extension TerminalColor {
  var nsColor: NSColor {
    NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255,
            blue: CGFloat(blue) / 255, alpha: 1)
  }
}

extension TerminalView {
  override public func resetCursorRects() {
    addCursorRect(bounds, cursor: currentCursor)
  }

  // Backgrounds must be drawn before graphemes to preserve wide cells.
  // swiftlint:disable:next function_body_length
  override public func draw(_ dirtyRect: NSRect) {
    let dirtyRect = dirtyRect.intersection(bounds)
    guard !dirtyRect.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
    defer { drawStatusBadge() }
    let background = terminalFrame?.background.nsColor ?? .black
    background.setFill()
    dirtyRect.fill()
    guard let frame = terminalFrame else { return }
    let firstRow = max(0, Int(dirtyRect.minY / cellSize.height))
    let lastRow = min(frame.rows.count, Int(ceil(dirtyRect.maxY / cellSize.height)))
    guard firstRow < lastRow else { return }
    // One column more on the left: a wide grapheme may start just outside the dirty rect.
    let firstColumn = max(0, Int(dirtyRect.minX / cellSize.width) - 1)
    let lastColumn = Int(ceil(dirtyRect.maxX / cellSize.width))
    let viewBackground = CellBackground.color(frame.background)
    for y in firstRow ..< lastRow {
      let row = frame.rows[y]
      let end = min(row.count, lastColumn)
      guard firstColumn < end else { continue }
      // Fill every background before drawing wide graphemes over spacer cells. Cells in one
      // colour are filled together; the view's background is already there.
      var x = firstColumn
      while x < end {
        let fill = CellBackground(row[x])
        var next = x + 1
        while next < end, CellBackground(row[next]) == fill {
          next += 1
        }
        if fill != viewBackground {
          fill.nsColor.setFill()
          NSRect(x: CGFloat(x) * cellSize.width, y: CGFloat(y) * cellSize.height,
                 width: CGFloat(next - x) * cellSize.width, height: cellSize.height).fill()
        }
        x = next
      }
      for x in firstColumn ..< end {
        let cell = row[x]
        guard cell.width > 0, !cell.text.isEmpty, cell.flags & 32 == 0 else { continue }
        let inverse = cell.flags & 16 != 0
        let fg = cell.selected ? NSColor.selectedTextColor :
          (inverse ? cell.background.nsColor : cell.foreground.nsColor)
        let rect = NSRect(x: CGFloat(x) * cellSize.width, y: CGFloat(y) * cellSize.height,
                          width: CGFloat(cell.width) * cellSize.width, height: cellSize.height)
        drawText(cell.text, in: rect, color: fg, flags: cell.flags, context: context)
      }
    }
    if frame.cursorVisible, !frame.cursorBlinking || cursorPhase || !markedTextStorage.string.isEmpty {
      var rect = cursorRect
      let focused = window?.isKeyWindow == true && window?.firstResponder === self && wantsFocus
      frame.cursorColor.nsColor.setStroke()
      if !focused || frame.cursorStyle == 3 {
        context.setLineWidth(1)
        context.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
      } else {
        if frame.cursorStyle == 0 {
          rect.size.width = 2
        } else if frame.cursorStyle == 2 {
          rect.origin.y += rect.height - 2
          rect.size.height = 2
        }
        frame.cursorColor.nsColor.withAlphaComponent(frame.cursorStyle == 1 ? 0.45 : 1).setFill()
        rect.fill()
      }
    }
    if hasMarkedText() {
      let rect = NSRect(x: cursorRect.minX, y: cursorRect.minY,
                        width: max(cellSize.width, CGFloat(markedTextStorage.string.count) * cellSize.width),
                        height: cellSize.height)
      background.setFill()
      rect.fill()
      drawText(markedTextStorage.string, in: rect, color: .textColor, flags: 1 << 8, context: context)
    }
  }

  /// The remote connection state in the top-right corner, over the grid.
  private func drawStatusBadge() {
    guard let statusText, !statusText.isEmpty else { return }
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 11, weight: .medium),
      .foregroundColor: NSColor.white
    ]
    let text = statusText as NSString
    let size = text.size(withAttributes: attributes)
    let badge = NSRect(x: bounds.maxX - size.width - 20, y: bounds.minY + 6,
                       width: size.width + 12, height: size.height + 4)
    NSColor.black.withAlphaComponent(0.6).setFill()
    NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5).fill()
    text.draw(at: NSPoint(x: badge.minX + 6, y: badge.minY + 2), withAttributes: attributes)
  }

  /// The colour a cell's background is filled with: the selection, or its own (inverse) colour.
  private enum CellBackground: Equatable {
    case selection
    case color(TerminalColor)

    init(_ cell: TerminalCell) {
      if cell.selected {
        self = .selection
      } else {
        self = .color(cell.flags & 16 != 0 ? cell.foreground : cell.background)
      }
    }

    var nsColor: NSColor {
      switch self {
      case .selection: NSColor.selectedTextBackgroundColor
      case let .color(color): color.nsColor
      }
    }
  }

  var cursorRect: NSRect {
    NSRect(x: CGFloat(terminalFrame?.cursorColumn ?? 0) * cellSize.width,
           y: CGFloat(terminalFrame?.cursorRow ?? 0) * cellSize.height,
           width: cellSize.width, height: cellSize.height)
  }

  private func drawText(_ text: String, in rect: NSRect, color: NSColor, flags: UInt16, context: CGContext) {
    let fontFlags = flags & 3
    let face: NSFont
    if let cached = fontCache[fontFlags] { face = cached } else {
      var traits: NSFontTraitMask = []
      if flags & 1 != 0 { traits.insert(.boldFontMask) }
      if flags & 2 != 0 { traits.insert(.italicFontMask) }
      face = NSFontManager.shared.convert(font, toHaveTrait: traits)
      fontCache[fontFlags] = face
    }
    let foreground = flags & 4 != 0 ? color.withAlphaComponent(0.5) : color
    let key = GlyphKey(text: text, flags: fontFlags, color: foreground)
    let line: CTLine
    if let cached = glyphCache[key] { line = cached } else {
      line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
        .font: face, .foregroundColor: foreground
      ]))
      if glyphCache.count > 4096 { glyphCache.removeAll(keepingCapacity: true) }
      glyphCache[key] = line
    }
    context.saveGState()
    context.clip(to: rect)
    context.textMatrix = .identity
    context.translateBy(x: rect.minX, y: rect.minY + font.ascender + 1)
    context.scaleBy(x: 1, y: -1)
    context.textPosition = .zero
    CTLineDraw(line, context)
    context.restoreGState()
    foreground.setFill()
    if flags & 0x700 != 0 {
      NSRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 1).fill()
      if (flags >> 8) & 7 == 2 {
        NSRect(x: rect.minX, y: rect.maxY - 4, width: rect.width, height: 1).fill()
      }
    }
    if flags & 64 != 0 {
      NSRect(x: rect.minX, y: rect.midY, width: rect.width, height: 1).fill()
    }
  }
}
