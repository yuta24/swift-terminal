import AppKit
import Mods
import SwiftUI

struct ModCodeView: NSViewRepresentable {
  let code: String
  let language: ModNode.CodeLanguage

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    scroll.hasHorizontalScroller = true
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    guard let text = scroll.documentView as? NSTextView else { return scroll }
    text.drawsBackground = false
    text.isEditable = false
    text.isSelectable = true
    text.isHorizontallyResizable = true
    text.isVerticallyResizable = true
    text.autoresizingMask = [.width]
    text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    text.textContainer?.widthTracksTextView = false
    text.textContainer?.containerSize = text.maxSize
    text.textContainerInset = NSSize(width: 4, height: 4)
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    let cache = context.coordinator
    guard cache.code != code || cache.language != language,
          let text = scroll.documentView as? NSTextView else { return }
    cache.code = code
    cache.language = language
    text.textStorage?.setAttributedString(styledCode())
  }

  private func styledCode() -> NSAttributedString {
    let text = NSMutableAttributedString(string: code, attributes: [
      .font: NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
      .foregroundColor: NSColor.labelColor
    ])
    if language == .diff {
      let characters = code as NSString
      text.beginEditing()
      defer { text.endEditing() }
      Self.diffLines?.enumerateMatches(in: code, range: NSRange(location: 0, length: text.length)) { match, _, _ in
        guard let range = match?.range else { return }
        let character = characters.character(at: range.location)
        let color = switch character {
        case 43: NSColor.systemGreen
        case 45: NSColor.systemRed
        default: NSColor.systemBlue
        }
        text.addAttribute(.foregroundColor, value: color, range: range)
      }
    }
    return text
  }

  private static let diffLines = try? NSRegularExpression(pattern: "^(?:[+\\-]|@@)[^\\r\\n]*",
                                                          options: .anchorsMatchLines)

  final class Coordinator {
    var code: String?
    var language: ModNode.CodeLanguage?
  }
}
