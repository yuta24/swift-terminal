import AppKit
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
    runtime.write_clipboard_cb = { _, clipboard, content, count, _ in
      guard clipboard == GHOSTTY_CLIPBOARD_STANDARD,
            count > 0, let content,
            let data = content.pointee.data else { return }
      let str = String(cString: data)
      DispatchQueue.main.async { @Sendable in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(str, forType: .string)
      }
    }
    runtime.close_surface_cb = { ud, _ in
      guard let ud else { return }
      let view = Unmanaged<TerminalView>.fromOpaque(ud).takeUnretainedValue()
      view.onClose?()
    }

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
          DispatchQueue.main.async { @Sendable in
            view.window?.title = title
          }
        }
      }
      return true
    case GHOSTTY_ACTION_START_SEARCH:
      withSurfaceView(target) { view in
        let needle: String?
        if let cstr = action.action.start_search.needle {
          needle = String(cString: cstr)
        } else {
          needle = nil
        }
        DispatchQueue.main.async { @Sendable in
          view.startSearch(needle: needle)
        }
      }
      return true
    case GHOSTTY_ACTION_END_SEARCH:
      withSurfaceView(target) { view in
        DispatchQueue.main.async { @Sendable in
          view.endSearch()
        }
      }
      return true
    case GHOSTTY_ACTION_SEARCH_TOTAL:
      withSurfaceView(target) { view in
        let total: Int? =
          action.action.search_total.total >= 0
          ? Int(action.action.search_total.total) : nil
        DispatchQueue.main.async { @Sendable in
          view.updateSearchTotal(total)
        }
      }
      return true
    case GHOSTTY_ACTION_SEARCH_SELECTED:
      withSurfaceView(target) { view in
        let selected: Int? =
          action.action.search_selected.selected >= 0
          ? Int(action.action.search_selected.selected) : nil
        DispatchQueue.main.async { @Sendable in
          view.updateSearchSelected(selected)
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
