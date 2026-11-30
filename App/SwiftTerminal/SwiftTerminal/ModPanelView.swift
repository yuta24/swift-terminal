import Foundation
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
      ModPanelView(panel: panel, host: host)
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
    VStack(spacing: 0) {
      if let notice = host.execNotice { message(notice) }
      if let toast = host.toast { message(toast) }
    }
    .allowsHitTesting(false)
  }

  private func message(_ text: String) -> some View {
    Text(text)
      .padding(8)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
      .padding(8)
  }
}

struct ModPanelView: View {
  let panel: ModHost.Panel
  let host: ModHost

  var body: some View {
    ModSurface(node: panel.node) {
      VStack(alignment: .leading, spacing: 4) {
        if let node = panel.node {
          ModNodeView(node: node, actions: ModNodeActions(
            send: { host.input($0, panel: panel) },
            focusedPane: { host.focusedPane },
            escape: { host.dismissPanelInput(returningTo: $0) }
          ))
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

/// Scroll and code nodes need a bounded viewport. Older trees keep their surface scrolling.
struct ModSurface<Content: View>: View {
  let node: ModNode?
  @ViewBuilder let content: () -> Content

  var body: some View {
    if node?.containsViewport == true {
      content()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    } else {
      ScrollView([.vertical, .horizontal]) { content() }
    }
  }
}

extension ModNode {
  fileprivate var containsViewport: Bool {
    switch self {
    case .scroll, .code: true
    case let .box(_, _, _, _, children): children.contains(where: \.containsViewport)
    case .text, .button, .input: false
    }
  }
}

struct ModNodeActions {
  var overlayID: UUID?
  let send: (ModInputBuffer.Input) -> Void
  var focusedPane: () -> ModHost.Pane? = { nil }
  let escape: (ModHost.Pane?) -> Void
}

struct ModNodeView: View {
  let node: ModNode
  let actions: ModNodeActions

  var body: some View {
    switch node {
    case let .box(direction, gap, padding, align, children):
      box(direction, gap: gap, align: align, children: children)
        .padding(padding)
    case let .text(value, style, color, lineLimit):
      Text(value)
        .font(font(style))
        .foregroundStyle(textColor(color))
        .lineLimit(lineLimit)
    case let .button(label, handler, style):
      button(label, handler: handler, style: style)
    case let .input(input):
      ModInputView(input: input, actions: actions)
        .frame(minWidth: 100, idealWidth: 180)
        .fixedSize(horizontal: false, vertical: true)
    case let .scroll(maxHeight, children):
      ScrollView(.vertical) {
        LazyVStack(alignment: .leading) { rows(children) }
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: maxHeight ?? .infinity)
    case let .code(code, language):
      ModCodeView(code: code, language: language)
    }
  }

  @ViewBuilder
  private func button(_ label: String, handler: UInt64, style: ModNode.ButtonStyle?) -> some View {
    let button = Button(label) { actions.send(.click(handler)) }
      .onKeyPress(.return) {
        guard actions.overlayID != nil else { return .ignored }
        actions.send(.click(handler))
        return .handled
      }
    switch style {
    case .plain: button.buttonStyle(.plain)
    case .bordered: button.buttonStyle(.bordered)
    case nil: button
    }
  }

  private func box(
    _ direction: ModNode.Direction, gap: Double, align: ModNode.Alignment, children: [ModNode]
  ) -> some View {
    let layout = switch direction {
    case .row: AnyLayout(HStackLayout(alignment: vertical(align), spacing: gap))
    case .column: AnyLayout(VStackLayout(alignment: horizontal(align), spacing: gap))
    }
    return layout { rows(children) }
  }

  private func rows(_ children: [ModNode]) -> some View {
    ForEach(Array(children.enumerated()), id: \.offset) { _, child in
      Self(node: child, actions: actions)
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
    case .yellow: .yellow
    case .blue: .blue
    case .purple: .purple
    }
  }
}
