import AppKit
import Mods
import SwiftUI
import Terminal

/// Reads the overlay in its own body so changes do not invalidate the terminal view.
struct ModOverlayView: View {
  let host: ModHost

  var body: some View {
    if let overlay = host.overlay {
      ModOverlayContent(host: host, overlay: overlay.content)
        .id(overlay.content.id)
    }
  }
}

struct ModOverlayContent: View {
  let host: ModHost
  let overlay: ModOverlay
  @FocusState private var focused: Bool

  func dismiss() {
    host.dismissOverlay(overlay.id)
  }

  var body: some View {
    GeometryReader { geometry in
      let top = overlay.options.position == .top
      let inset = min(20, geometry.size.height / 10)
      ZStack(alignment: top ? .top : .center) {
        Color.black.opacity(0.35)
          .contentShape(Rectangle())
          .onTapGesture(perform: dismiss)
          .accessibilityHidden(true)

        ModSurface(node: overlay.node) {
          ModNodeView(node: overlay.node, actions: ModNodeActions(
            overlayID: overlay.id,
            send: { host.input($0, overlay: overlay.id) },
            escape: { _ in dismiss() }
          ))
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(
          width: min(overlay.options.width, geometry.size.width),
          height: min(overlay.options.height, max(0, geometry.size.height - (top ? inset : 0)))
        )
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 16)
        .padding(.top, top ? inset : 0)
        .focusable()
        .focused($focused)
        .focusSection()
      }
    }
    .background {
      OverlayKeyMonitor(
        active: { host.capturesFocus },
        overlayID: overlay.id,
        dismiss: {
          if let id = host.overlay?.content.id { host.dismissOverlay(id) }
        },
        reclaimFocus: { focused = true }
      )
    }
    .onAppear { focused = true }
  }
}

private struct OverlayKeyMonitor: NSViewRepresentable {
  let active: () -> Bool
  let overlayID: UUID
  let dismiss: () -> Void
  let reclaimFocus: () -> Void

  func makeNSView(context: Context) -> MonitorView {
    MonitorView()
  }

  func updateNSView(_ view: MonitorView, context: Context) {
    view.active = active
    view.overlayID = overlayID
    view.dismiss = dismiss
    view.reclaimFocus = reclaimFocus
  }

  static func dismantleNSView(_ view: MonitorView, coordinator: Void) {
    view.removeMonitor()
  }

  final class MonitorView: NSView {
    var active: (() -> Bool)?
    var overlayID: UUID?
    var dismiss: (() -> Void)?
    var reclaimFocus: (() -> Void)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      removeMonitor()
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
        guard let self else { return event }
        return filter(event)
      }
    }

    func removeMonitor() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }

    private func filter(_ event: NSEvent) -> NSEvent? {
      guard let window, window.isKeyWindow, event.window === window, active?() == true else { return event }
      if window.firstResponder is TerminalView {
        window.makeFirstResponder(nil)
        reclaimFocus?()
      }
      if event.type == .flagsChanged { return event }
      let editor = window.firstResponder as? ModFieldEditor
      let editingInput = editor != nil && editor?.field?.overlayID == overlayID
      switch ModOverlayKeyAction.resolve(
        event.charactersIgnoringModifiers, modifiers: event.modifierFlags,
        editingInput: editingInput, markedText: editingInput && editor?.hasMarkedText() == true
      ) {
      case .forward:
        return event
      case .dismiss:
        if event.type == .keyDown { dismiss?() }
        return nil
      case .consume:
        return nil
      }
    }
  }
}

enum ModOverlayKeyAction {
  case forward
  case dismiss
  case consume

  static func resolve(
    _ characters: String?, modifiers: NSEvent.ModifierFlags,
    editingInput: Bool = false, markedText: Bool = false
  ) -> Self {
    if modifiers.contains(.command) { return .forward }
    if editingInput, markedText || characters != String(KeyEquivalent.escape.character) { return .forward }
    switch characters {
    case String(KeyEquivalent.escape.character):
      return .dismiss
    case String(KeyEquivalent.tab.character), String(KeyEquivalent.space.character),
         String(KeyEquivalent.return.character), "\u{3}", "\u{19}":
      return modifiers.isDisjoint(with: [.control, .option]) ? .forward : .consume
    default:
      return .consume
    }
  }
}
