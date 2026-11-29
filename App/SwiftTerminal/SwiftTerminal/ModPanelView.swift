import Mods
import SwiftUI

/// Observes only which panels exist. Each panel observes its own render and error state.
struct ModPanelGroup: View {
  let host: ModHost
  let placement: ModManifest.Placement

  var body: some View {
    ForEach(host.panels.filter { $0.manifest.place == placement }) { panel in
      let size = panel.manifest.size.map { CGFloat($0) }
      Divider()
      ModPanelView(panel: panel) { host.click($0, panel: panel) }
        .frame(
          width: placement == .right ? size : nil,
          height: placement == .bottom ? size : nil
        )
    }
  }
}

struct ModToastView: View {
  let host: ModHost

  var body: some View {
    if let toast = host.toast {
      Text(toast)
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding(8)
        .allowsHitTesting(false)
    }
  }
}

struct ModPanelView: View {
  let panel: ModHost.Panel
  let click: (UInt64) -> Void

  var body: some View {
    ScrollView([.vertical, .horizontal]) {
      VStack(alignment: .leading, spacing: 4) {
        if let node = panel.node {
          ModNodeView(node: node, click: click)
        }
        if let error = panel.error {
          Text(error)
            .font(.caption)
            .foregroundStyle(.red)
            .padding(8)
        }
      }
    }
    .background(.background)
    .accessibilityLabel(panel.manifest.name)
  }
}

struct ModNodeView: View {
  let node: ModNode
  var overlay = false
  let click: (UInt64) -> Void

  var body: some View {
    switch node {
    case let .box(direction, gap, padding, align, children):
      box(direction, gap: gap, align: align, children: children)
        .padding(padding)
    case let .text(value, style, color):
      Text(value)
        .font(font(style))
        .foregroundStyle(textColor(color))
    case let .button(label, handler):
      Button(label) { click(handler) }
        .onKeyPress(.return) {
          guard overlay else { return .ignored }
          click(handler)
          return .handled
        }
    }
  }

  private func box(
    _ direction: ModNode.Direction, gap: Double, align: ModNode.Alignment, children: [ModNode]
  ) -> some View {
    let layout = switch direction {
    case .row: AnyLayout(HStackLayout(alignment: vertical(align), spacing: gap))
    case .column: AnyLayout(VStackLayout(alignment: horizontal(align), spacing: gap))
    }
    return layout {
      ForEach(Array(children.enumerated()), id: \.offset) { _, child in
        Self(node: child, overlay: overlay, click: click)
      }
    }
  }

  private func vertical(_ alignment: ModNode.Alignment) -> VerticalAlignment {
    switch alignment {
    case .start: .top
    case .center: .center
    case .end: .bottom
    }
  }

  private func horizontal(_ alignment: ModNode.Alignment) -> HorizontalAlignment {
    switch alignment {
    case .start: .leading
    case .center: .center
    case .end: .trailing
    }
  }

  private func font(_ style: ModNode.TextStyle) -> Font {
    switch style {
    case .body: .body
    case .caption: .caption
    case .mono: .body.monospaced()
    }
  }

  private func textColor(_ color: ModNode.TextColor) -> Color {
    switch color {
    case .primary: .primary
    case .secondary: .secondary
    case .accent: .accentColor
    case .red: .red
    case .green: .green
    }
  }
}
