import AppKit
import GhosttyKit
import QuartzCore

public class TerminalView: NSView {

    nonisolated(unsafe) private var surface: ghostty_surface_t?

    override public var isFlipped: Bool { true }
    override public var acceptsFirstResponder: Bool { true }

    override public init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    deinit {
        if let surface { ghostty_surface_free(surface) }
    }

    // MARK: - Layer

    override public func makeBackingLayer() -> CALayer {
        CAMetalLayer()
    }

    // MARK: - Lifecycle

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, surface == nil else { return }
        createSurface()
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard let surface else { return }
        let scale = window?.backingScaleFactor ?? 2.0
        ghostty_surface_set_size(surface, UInt32(newSize.width * scale), UInt32(newSize.height * scale))
    }

    override public func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let surface, let window else { return }
        let scale = window.backingScaleFactor
        (layer as? CAMetalLayer)?.contentsScale = scale
        ghostty_surface_set_content_scale(surface, scale, scale)
    }

    override public func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result, let surface {
            ghostty_surface_set_focus(surface, true)
        }
        return result
    }

    override public func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result, let surface {
            ghostty_surface_set_focus(surface, false)
        }
        return result
    }

    // MARK: - Keyboard

    override public func keyDown(with event: NSEvent) {
        let key = translateKeyCode(event.keyCode)
        guard let surface, key != GHOSTTY_KEY_UNIDENTIFIED else {
            super.keyDown(with: event)
            return
        }

        let mods = translateModifiers(event.modifierFlags)
        let text = event.characters ?? ""
        let unshifted = event.charactersIgnoringModifiers?.unicodeScalars.first.map { UInt32($0.value) } ?? 0

        text.withCString { cstr in
            var input = ghostty_input_key_s()
            input.action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
            input.mods = mods
            input.consumed_mods = GHOSTTY_MODS_NONE
            input.keycode = UInt32(key.rawValue)
            input.text = cstr
            input.unshifted_codepoint = unshifted
            input.composing = false
            _ = ghostty_surface_key(surface, input)
        }
    }

    override public func keyUp(with event: NSEvent) {
        let key = translateKeyCode(event.keyCode)
        guard let surface, key != GHOSTTY_KEY_UNIDENTIFIED else { return }

        var input = ghostty_input_key_s()
        input.action = GHOSTTY_ACTION_RELEASE
        input.mods = translateModifiers(event.modifierFlags)
        input.consumed_mods = GHOSTTY_MODS_NONE
        input.keycode = UInt32(key.rawValue)
        _ = ghostty_surface_key(surface, input)
    }

    override public func flagsChanged(with event: NSEvent) {
        let key = translateKeyCode(event.keyCode)
        guard let surface, key != GHOSTTY_KEY_UNIDENTIFIED else { return }

        let flags = event.modifierFlags
        let pressed: Bool
        switch event.keyCode {
        case 0x38, 0x3C: pressed = flags.contains(.shift)
        case 0x3B, 0x3E: pressed = flags.contains(.control)
        case 0x3A, 0x3D: pressed = flags.contains(.option)
        case 0x37, 0x36: pressed = flags.contains(.command)
        case 0x39: pressed = flags.contains(.capsLock)
        default: return
        }

        var input = ghostty_input_key_s()
        input.action = pressed ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE
        input.mods = translateModifiers(flags)
        input.consumed_mods = GHOSTTY_MODS_NONE
        input.keycode = UInt32(key.rawValue)
        _ = ghostty_surface_key(surface, input)
    }

    // MARK: - Mouse

    override public func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        ))
    }

    override public func mouseDown(with event: NSEvent) {
        handleMouseButton(event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT)
    }

    override public func mouseUp(with event: NSEvent) {
        handleMouseButton(event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
    }

    override public func rightMouseDown(with event: NSEvent) {
        handleMouseButton(event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_RIGHT)
    }

    override public func rightMouseUp(with event: NSEvent) {
        handleMouseButton(event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_RIGHT)
    }

    override public func mouseMoved(with event: NSEvent) {
        updateMousePosition(event)
    }

    override public func mouseDragged(with event: NSEvent) {
        updateMousePosition(event)
    }

    override public func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        ghostty_surface_mouse_scroll(
            surface,
            event.scrollingDeltaX,
            event.scrollingDeltaY,
            event.hasPreciseScrollingDeltas ? 1 : 0
        )
    }

    // MARK: - Rendering

    nonisolated func render() {
        guard let surface else { return }
        ghostty_surface_draw(surface)
    }

    // MARK: - Private

    private func createSurface() {
        guard let app = GhosttyApp.shared.app, let window else { return }

        var config = ghostty_surface_config_new()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform.macos = ghostty_platform_macos_s(
            nsview: Unmanaged.passUnretained(self).toOpaque()
        )
        config.userdata = Unmanaged.passUnretained(self).toOpaque()
        config.scale_factor = window.backingScaleFactor

        surface = ghostty_surface_new(app, &config)

        if let surface {
            ghostty_surface_set_focus(surface, window.isKeyWindow)
        }
    }

    private func handleMouseButton(
        _ event: NSEvent,
        state: ghostty_input_mouse_state_e,
        button: ghostty_input_mouse_button_e
    ) {
        guard let surface else { return }
        updateMousePosition(event)
        let mods = translateModifiers(event.modifierFlags)
        _ = ghostty_surface_mouse_button(surface, state, button, mods)
    }

    private func updateMousePosition(_ event: NSEvent) {
        guard let surface else { return }
        let point = convert(event.locationInWindow, from: nil)
        let scale = window?.backingScaleFactor ?? 1.0
        let mods = translateModifiers(event.modifierFlags)
        ghostty_surface_mouse_pos(surface, point.x * scale, point.y * scale, mods)
    }
}
