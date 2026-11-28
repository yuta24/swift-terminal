import Foundation

extension TerminalFrame {
  /// The visible grid as plain text, one line per row, trailing spaces trimmed.
  public var plainText: String {
    rows.map { row in
      var line = row.map { $0.text.isEmpty && $0.width > 0 ? " " : $0.text }.joined()
      while line.last == " " {
        line.removeLast()
      }
      return line
    }.joined(separator: "\n")
  }
}
