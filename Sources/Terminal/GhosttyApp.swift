import AppKit
import Dispatch
import Foundation
import GhosttyKit

/// libghostty のアプリケーションインスタンスを管理するシングルトン。
///
/// ランタイムコールバック（描画・クリップボード・サーフェス終了など）を設定し、
/// ``TerminalView`` と libghostty 間のイベントブリッジとして機能する。
final class GhosttyApp: @unchecked Sendable {
  /// 共有シングルトンインスタンス。
  static let shared = GhosttyApp()

  /// libghostty のアプリケーションハンドル。初期化に失敗した場合は `nil`。
  let app: ghostty_app_t?

  private init() {
    Self.setupResourcesDir()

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

    var runtime = Self.makeRuntimeConfig()
    app = ghostty_app_new(&runtime, config)
  }

  private static func makeRuntimeConfig() -> ghostty_runtime_config_s {
    var cfg = ghostty_runtime_config_s()
    cfg.wakeup_cb = { _ in
      DispatchQueue.main.async { @Sendable in
        GhosttyApp.shared.tick() // swiftlint:disable:this prefer_self_in_static_references
      }
    }
    cfg.action_cb = { _, target, action in
      GhosttyApp.handleAction(target, action) // swiftlint:disable:this prefer_self_in_static_references
    }
    cfg.read_clipboard_cb = { ud, clipboard, state in
      guard clipboard == GHOSTTY_CLIPBOARD_STANDARD, let ud else { return false }
      let view = Unmanaged<TerminalView>.fromOpaque(ud).takeUnretainedValue()
      guard let surface = view.surface else { return false }
      guard let str = NSPasteboard.general.string(forType: .string) else { return false }
      str.withCString { ptr in
        ghostty_surface_complete_clipboard_request(surface, ptr, state, false)
      }
      return true
    }
    cfg.confirm_read_clipboard_cb = { ud, cString, state, request in
      guard let ud, let cString else { return }
      let view = Unmanaged<TerminalView>.fromOpaque(ud).takeUnretainedValue()
      let contents = String(cString: cString)
      nonisolated(unsafe) let sendableState = state
      DispatchQueue.main.async { @Sendable in
        view.showClipboardConfirmation(contents: contents, state: sendableState, request: request)
      }
    }
    cfg.write_clipboard_cb = { _, clipboard, content, count, _ in
      guard clipboard == GHOSTTY_CLIPBOARD_STANDARD,
            count > 0, let content,
            let data = content.pointee.data else { return }
      let str = String(cString: data)
      DispatchQueue.main.async { @Sendable in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(str, forType: .string)
      }
    }
    cfg.close_surface_cb = { ud, _ in
      guard let ud else { return }
      let view = Unmanaged<TerminalView>.fromOpaque(ud).takeUnretainedValue()
      DispatchQueue.main.async { @Sendable in
        view.onClose?()
      }
    }
    return cfg
  }

  /// libghostty のメインループを1フレーム分進める。
  func tick() {
    guard let app else { return }
    ghostty_app_tick(app)
  }

  /// libghostty から受信したアクションをディスパッチする。
  /// - Returns: アクションが処理された場合は `true`。
  private static func handleAction( // swiftlint:disable:this function_body_length
    _ target: ghostty_target_s,
    _ action: ghostty_action_s
  ) -> Bool {
    switch action.tag {
    case GHOSTTY_ACTION_RENDER:
      withSurfaceView(target) { $0.render() }
      return true
    case GHOSTTY_ACTION_SET_TITLE:
      withSurfaceView(target) { view in
        if let cstr = action.action.set_title.title {
          let title = String(cString: cstr)
          DispatchQueue.main.async { @Sendable in
            view.onTitleChange?(title)
          }
        }
      }
      return true
    case GHOSTTY_ACTION_START_SEARCH:
      withSurfaceView(target) { view in
        let needle: String? = if let cstr = action.action.start_search.needle {
          String(cString: cstr)
        } else {
          nil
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
    case GHOSTTY_ACTION_MOUSE_SHAPE:
      withSurfaceView(target) { view in
        let shape = action.action.mouse_shape
        DispatchQueue.main.async { @Sendable in
          view.setCursorShape(shape)
        }
      }
      return true
    case GHOSTTY_ACTION_MOUSE_OVER_LINK:
      withSurfaceView(target) { view in
        let link = action.action.mouse_over_link
        let url: String? = if link.len > 0, let ptr = link.url {
          String(data: Data(bytes: ptr, count: link.len), encoding: .utf8)
        } else {
          nil
        }
        DispatchQueue.main.async { @Sendable in
          view.onHoverUrlChange?(url)
        }
      }
      return true
    case GHOSTTY_ACTION_OPEN_URL:
      withSurfaceView(target) { view in
        let v = action.action.open_url
        guard let cstr = v.url, v.len > 0,
              let urlString = String(
                data: Data(bytes: cstr, count: Int(v.len)), encoding: .utf8
              ) else { return }
        DispatchQueue.main.async { @Sendable in
          view.openUrl(urlString)
        }
      }
      return true
    case GHOSTTY_ACTION_RING_BELL:
      withSurfaceView(target) { view in
        DispatchQueue.main.async { @Sendable in
          NSSound.beep()
          view.onBell?()
        }
      }
      return true
    case GHOSTTY_ACTION_CELL_SIZE,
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

  /// ターゲットからサーフェスに紐づく ``TerminalView`` を取得し、クロージャに渡す。
  private static func withSurfaceView(_ target: ghostty_target_s, _ body: (TerminalView) -> Void) {
    guard target.tag == GHOSTTY_TARGET_SURFACE,
          let surface = target.target.surface,
          let ud = ghostty_surface_userdata(surface) else { return }
    body(Unmanaged<TerminalView>.fromOpaque(ud).takeUnretainedValue())
  }

  /// SPM バンドル内の ghostty リソースパスを `GHOSTTY_RESOURCES_DIR` に設定する。
  ///
  /// libghostty はこのディレクトリの親から terminfo を検索する。
  /// Shell integration リソースは意図的にバンドルしていない。
  private static func setupResourcesDir() {
    guard let bundlePath = Bundle.module.resourcePath else { return }
    let ghosttyDir = (bundlePath as NSString)
      .appendingPathComponent("ghostty-resources/ghostty")
    setenv("GHOSTTY_RESOURCES_DIR", ghosttyDir, 1)
  }

  deinit {
    if let app { ghostty_app_free(app) }
  }
}
