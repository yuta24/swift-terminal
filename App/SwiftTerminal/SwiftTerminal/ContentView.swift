import SwiftUI
import Terminal

@main struct SwiftTerminalApp: App {
    var body: some Scene {
        WindowGroup {
            TerminalRepresentable()
                .ignoresSafeArea()
        }
    }
}

struct TerminalRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> TerminalView {
        TerminalView(frame: .zero)
    }

    func updateNSView(_ nsView: TerminalView, context: Context) {}
}
