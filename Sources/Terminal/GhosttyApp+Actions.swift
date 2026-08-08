import AppKit
import GhosttyKit

// MARK: - Action Dispatch

extension GhosttyApp {
  /// libghostty から受信したアクションをディスパッチする。
  /// - Returns: アクションが処理された場合は `true`。
  static func handleAction( // swiftlint:disable:this function_body_length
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
    case GHOSTTY_ACTION_COLOR_CHANGE:
      withSurfaceView(target) { view in
        let change = action.action.color_change
        guard change.kind == GHOSTTY_ACTION_COLOR_KIND_BACKGROUND else { return }
        let r = CGFloat(change.r) / 255
        let g = CGFloat(change.g) / 255
        let b = CGFloat(change.b) / 255
        DispatchQueue.main.async { @Sendable in
          view.updateBackgroundColor(r: r, g: g, b: b)
        }
      }
      return true
    case GHOSTTY_ACTION_NEW_SPLIT:
      withSurfaceView(target) { view in
        let direction = action.action.new_split
        DispatchQueue.main.async { @Sendable in
          view.onNewSplit?(direction)
        }
      }
      return true
    case GHOSTTY_ACTION_GOTO_SPLIT:
      withSurfaceView(target) { view in
        let direction = action.action.goto_split
        DispatchQueue.main.async { @Sendable in
          view.onGotoSplit?(direction)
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
    case GHOSTTY_ACTION_PWD:
      withSurfaceView(target) { view in
        if let cstr = action.action.pwd.pwd {
          let pwd = String(cString: cstr)
          DispatchQueue.main.async { @Sendable in
            view.onPwdChange?(pwd)
          }
        }
      }
      return true
    case GHOSTTY_ACTION_COMMAND_FINISHED:
      withSurfaceView(target) { view in
        let finished = action.action.command_finished
        DispatchQueue.main.async { @Sendable in
          view.onCommandFinished?(finished.exit_code, finished.duration)
        }
      }
      return true
    case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
      withSurfaceView(target) { view in
        let notif = action.action.desktop_notification
        let title = notif.title.map { String(cString: $0) } ?? ""
        let body = notif.body.map { String(cString: $0) } ?? ""
        DispatchQueue.main.async { @Sendable in
          view.onDesktopNotification?(title, body)
        }
      }
      return true
    case GHOSTTY_ACTION_PROMPT_TITLE:
      return true
    case GHOSTTY_ACTION_CONFIG_CHANGE:
      withSurfaceView(target) { view in
        DispatchQueue.main.async { @Sendable in
          view.onConfigChange?()
        }
      }
      return true
    case GHOSTTY_ACTION_RELOAD_CONFIG:
      return true
    case GHOSTTY_ACTION_CELL_SIZE:
      withSurfaceView(target) { view in
        let cs = action.action.cell_size
        DispatchQueue.main.async { @Sendable in
          view.onCellSizeChange?(cs.width, cs.height)
        }
      }
      return true
    case GHOSTTY_ACTION_SCROLLBAR:
      withSurfaceView(target) { view in
        let sb = action.action.scrollbar
        DispatchQueue.main.async { @Sendable in
          view.onScrollbarUpdate?(sb.total, sb.offset, sb.len)
        }
      }
      return true
    case GHOSTTY_ACTION_MOUSE_VISIBILITY:
      withSurfaceView(target) { _ in
        let visible = action.action.mouse_visibility
        DispatchQueue.main.async { @Sendable in
          NSCursor.setHiddenUntilMouseMoves(visible == GHOSTTY_MOUSE_HIDDEN)
        }
      }
      return true
    case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
      withSurfaceView(target) { view in
        let ce = action.action.child_exited
        DispatchQueue.main.async { @Sendable in
          MainActor.assumeIsolated {
            view.handleChildExited(exitCode: ce.exit_code, runtimeMs: ce.timetime_ms)
          }
        }
      }
      return true
    case GHOSTTY_ACTION_SIZE_LIMIT,
         GHOSTTY_ACTION_INITIAL_SIZE,
         GHOSTTY_ACTION_RENDERER_HEALTH:
      return true
    default:
      return false
    }
  }

  /// ターゲットからサーフェスに紐づく ``TerminalView`` を取得し、クロージャに渡す。
  static func withSurfaceView(_ target: ghostty_target_s, _ body: (TerminalView) -> Void) {
    guard target.tag == GHOSTTY_TARGET_SURFACE,
          let surface = target.target.surface,
          let ud = ghostty_surface_userdata(surface) else { return }
    body(Unmanaged<TerminalView>.fromOpaque(ud).takeUnretainedValue())
  }
}
