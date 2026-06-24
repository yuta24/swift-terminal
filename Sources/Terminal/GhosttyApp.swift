import AppKit
import Dispatch
import Foundation
import GhosttyKit

/// libghostty のアプリケーションインスタンスを管理するシングルトン。
///
/// ランタイムコールバック（描画・クリップボード・サーフェス終了など）を設定し、
/// ``TerminalView`` と libghostty 間のイベントブリッジとして機能する。
public final class GhosttyApp: @unchecked Sendable {
  /// 共有シングルトンインスタンス。
  public static let shared = GhosttyApp()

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
    Self.loadBuiltinConfig(config)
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

  /// Ghostty 形式の設定ファイルを読み込んで全サーフェスに適用する。
  ///
  /// ユーザーの `~/.config/ghostty/config` をベースとして読み込んだ上で、
  /// 指定ファイルの値で上書きする。
  ///
  /// - Parameter path: Ghostty 形式（`key = value`）の設定ファイルパス。
  public func reloadConfig(from path: String) {
    guard let app else { return }
    guard let config = ghostty_config_new() else { return }
    ghostty_config_load_default_files(config)
    ghostty_config_load_file(config, path)
    ghostty_config_finalize(config)
    defer { ghostty_config_free(config) }

    let diagCount = ghostty_config_diagnostics_count(config)
    for i in 0 ..< diagCount {
      let diag = ghostty_config_get_diagnostic(config, i)
      if let msg = diag.message {
        print("[GhosttyApp] config diagnostic: \(String(cString: msg))")
      }
    }

    ghostty_app_update_config(app, config)
  }

  /// アプリ組み込みのデフォルト設定を config に読み込む。
  private static func loadBuiltinConfig(_ config: ghostty_config_t) {
    let tempDir = FileManager.default.temporaryDirectory
    let tempFile = tempDir.appendingPathComponent("swiftterminal-builtin-config")
    let lines = "desktop-notifications = true"
    do {
      try lines.write(to: tempFile, atomically: true, encoding: .utf8)
      tempFile.path.withCString { path in
        ghostty_config_load_file(config, path)
      }
      try? FileManager.default.removeItem(at: tempFile)
    } catch {}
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
