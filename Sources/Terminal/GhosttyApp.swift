import Dispatch
import GhosttyKit

final class GhosttyApp: @unchecked Sendable {
    static let shared = GhosttyApp()

    let app: ghostty_app_t?

    private init() {
        guard ghostty_init(0, nil) == 0 else {
            app = nil
            return
        }

        guard let config = ghostty_config_new() else {
            app = nil
            return
        }
        ghostty_config_load_default_files(config)
        ghostty_config_finalize(config)
        defer { ghostty_config_free(config) }

        var runtime = ghostty_runtime_config_s()
        runtime.wakeup_cb = { _ in
            DispatchQueue.main.async { @Sendable in
                GhosttyApp.shared.tick()
            }
        }
        runtime.action_cb = { _, target, action in
            GhosttyApp.handleAction(target, action)
        }
        runtime.read_clipboard_cb = { _, _, _ in false }
        runtime.confirm_read_clipboard_cb = { _, _, _, _ in }
        runtime.write_clipboard_cb = { _, _, _, _, _ in }
        runtime.close_surface_cb = { _, _ in }

        app = ghostty_app_new(&runtime, config)
    }

    func tick() {
        guard let app else { return }
        ghostty_app_tick(app)
    }

    private static func handleAction(_ target: ghostty_target_s, _ action: ghostty_action_s) -> Bool {
        switch action.tag {
        case GHOSTTY_ACTION_RENDER:
            withSurfaceView(target) { $0.render() }
            return true
        case GHOSTTY_ACTION_SET_TITLE:
            withSurfaceView(target) { view in
                if let cstr = action.action.set_title.title {
                    let title = String(cString: cstr)
                    MainActor.assumeIsolated {
                        view.window?.title = title
                    }
                }
            }
            return true
        case GHOSTTY_ACTION_CELL_SIZE,
             GHOSTTY_ACTION_MOUSE_SHAPE,
             GHOSTTY_ACTION_MOUSE_VISIBILITY,
             GHOSTTY_ACTION_SCROLLBAR,
             GHOSTTY_ACTION_SIZE_LIMIT,
             GHOSTTY_ACTION_INITIAL_SIZE,
             GHOSTTY_ACTION_RENDERER_HEALTH:
            return true
        default:
            return false
        }
    }

    private static func withSurfaceView(_ target: ghostty_target_s, _ body: (TerminalView) -> Void) {
        guard target.tag == GHOSTTY_TARGET_SURFACE,
              let surface = target.target.surface,
              let ud = ghostty_surface_userdata(surface) else { return }
        body(Unmanaged<TerminalView>.fromOpaque(ud).takeUnretainedValue())
    }

    deinit {
        if let app { ghostty_app_free(app) }
    }
}
