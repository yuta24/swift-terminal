import Foundation
import GhosttyVt

extension VTScreen {
  func configureColors(_ values: [String: String]) {
    for (name, option) in [("foreground", GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND),
                           ("background", GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND),
                           ("cursor-color", GHOSTTY_TERMINAL_OPT_COLOR_CURSOR)] {
      var rgb = GhosttyColorRgb()
      if let text = values[name],
         text.withCString({ ghostty_color_parse($0, text.utf8.count, &rgb) }) == GHOSTTY_SUCCESS {
        ghostty_terminal_set(terminal, option, &rgb)
      } else if name == "cursor-color" { ghostty_terminal_set(terminal, option, nil) } else {
        let component: UInt8 = name == "foreground" ? 255 : 0
        rgb = GhosttyColorRgb(r: component, g: component, b: component)
        ghostty_terminal_set(terminal, option, &rgb)
      }
    }
    var palette = [GhosttyColorRgb](repeating: GhosttyColorRgb(), count: 256)
    ghostty_color_palette_default(&palette)
    for index in 0 ..< 256 {
      guard let text = values["palette:\(index)"] else { continue }
      var rgb = GhosttyColorRgb()
      if text
        .withCString({ ghostty_color_parse($0, text.utf8.count, &rgb) }) == GHOSTTY_SUCCESS { palette[index] = rgb }
    }
    ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, &palette)
  }
}
