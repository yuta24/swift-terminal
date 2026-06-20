import AppKit
import GhosttyKit

public class TerminalView: NSView {

    private var app: ghostty_app_t?
    private var surface: ghostty_surface_t?

    override public init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }
}
