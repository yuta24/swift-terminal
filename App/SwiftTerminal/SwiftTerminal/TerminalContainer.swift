import SwiftUI
import Terminal

/// ``TerminalContainerView`` を SwiftUI に橋渡しする `NSViewRepresentable`。
///
/// ``WindowModel`` のセッション状態に応じて ``TerminalView`` の
/// 生成・表示切替・破棄を行う。
struct TerminalContainerRepresentable: NSViewRepresentable {
  /// 対象ウィンドウのモデル。
  let model: WindowModel
  /// アプリケーションコーディネーター。
  let coordinator: AppCoordinator

  func makeNSView(context: Context) -> TerminalContainerView {
    let container = TerminalContainerView()
    container.onSessionClose = { [weak model] id in
      model?.closeSession(id)
    }
    container.onTitleUpdate = { [weak model] title, sessionID in
      model?.updateTitle(title, for: sessionID)
    }
    container.onHoverUrlUpdate = { [weak model] url in
      model?.hoverUrl = url
    }
    container.onBell = { [weak model] sessionID in
      model?.markBell(for: sessionID)
    }
    coordinator.registerContainer(container, for: model.id)
    return container
  }

  func updateNSView(_ container: TerminalContainerView, context: Context) {
    container.update(
      sessions: model.sessions,
      selectedID: model.selectedSessionID,
      consumePending: { coordinator.consumePendingTransfer(for: $0) }
    )
  }

  static func dismantleNSView(_ nsView: TerminalContainerView, coordinator: ()) {
    nsView.teardownAll()
  }
}

/// 複数の ``TerminalView`` を管理し、選択されたタブのみを表示するコンテナ。
///
/// セッション ID ごとに ``TerminalView`` を保持し、セッションの追加・削除・
/// 選択切替・ウィンドウ間転送に対応する。
class TerminalContainerView: NSView {
  private var terminalViews: [UUID: TerminalView] = [:]
  private var detachedIDs: Set<UUID> = []
  private var currentSelectedID: UUID?
  /// セッションが閉じられたときのコールバック。
  var onSessionClose: ((UUID) -> Void)?
  /// セッションのタイトルが更新されたときのコールバック。
  var onTitleUpdate: ((String, UUID) -> Void)?
  /// ホバー URL が変更されたときのコールバック。
  var onHoverUrlUpdate: ((String?) -> Void)?
  /// ベルが鳴ったときのコールバック。セッション ID を渡す。
  var onBell: ((UUID) -> Void)?

  /// セッション一覧と選択状態に基づいてビューを同期する。
  ///
  /// 不要になったビューの破棄、新規セッション用ビューの生成、
  /// 選択タブの表示切替を行う。
  /// - Parameters:
  ///   - sessions: 現在のセッション一覧。
  ///   - selectedID: 選択されているセッションの ID。
  ///   - consumePending: 転送中のビューを取得するクロージャ。
  func update(
    sessions: [TerminalSession],
    selectedID: UUID?,
    consumePending: ((UUID) -> TerminalView?)? = nil
  ) {
    let sessionIDs = Set(sessions.map(\.id))

    for id in terminalViews.keys where !sessionIDs.contains(id) {
      if detachedIDs.contains(id) {
        terminalViews.removeValue(forKey: id)
        detachedIDs.remove(id)
        continue
      }
      terminalViews[id]?.teardown()
      terminalViews[id]?.removeFromSuperview()
      terminalViews.removeValue(forKey: id)
    }

    for session in sessions where terminalViews[session.id] == nil {
      if let existingView = consumePending?(session.id) {
        adoptView(existingView, for: session.id)
      } else {
        let view = TerminalView(frame: bounds)
        view.autoresizingMask = [.width, .height]
        let sessionID = session.id
        view.onClose = { [weak self] in
          self?.onSessionClose?(sessionID)
        }
        view.onTitleChange = { [weak self] title in
          self?.onTitleUpdate?(title, sessionID)
        }
        view.onHoverUrlChange = { [weak self] url in
          self?.onHoverUrlUpdate?(url)
        }
        view.onBell = { [weak self] in
          self?.onBell?(sessionID)
        }
        addSubview(view)
        terminalViews[session.id] = view
      }
    }

    for (id, view) in terminalViews {
      let hidden = id != selectedID
      view.isHidden = hidden
      view.setOccluded(hidden)
      view.setFocus(id == selectedID)
    }

    if selectedID != currentSelectedID {
      currentSelectedID = selectedID
      onHoverUrlUpdate?(nil)
      if let selectedID, let selectedView = terminalViews[selectedID] {
        DispatchQueue.main.async { [weak self] in
          guard let window = self?.window, selectedView.window === window else { return }
          window.makeFirstResponder(selectedView)
        }
      }
    }
  }

  /// すべてのターミナルビューを破棄してクリーンアップする。
  func teardownAll() {
    for (_, view) in terminalViews {
      view.teardown()
      view.removeFromSuperview()
    }
    terminalViews.removeAll()
  }

  /// 指定セッションのビューを分離して返す。ウィンドウ間転送に使用。
  /// - Parameter sessionID: 分離するセッションの ID。
  /// - Returns: 分離された ``TerminalView``。見つからない場合は `nil`。
  func detachView(for sessionID: UUID) -> TerminalView? {
    guard let view = terminalViews.removeValue(forKey: sessionID) else { return nil }
    detachedIDs.insert(sessionID)
    view.setOccluded(true)
    view.removeFromSuperview()
    return view
  }

  /// 転送されたビューをこのコンテナに取り込む。
  private func adoptView(_ view: TerminalView, for sessionID: UUID) {
    view.frame = bounds
    view.autoresizingMask = [.width, .height]
    let sid = sessionID
    view.onClose = { [weak self] in
      self?.onSessionClose?(sid)
    }
    view.onTitleChange = { [weak self] title in
      self?.onTitleUpdate?(title, sid)
    }
    view.onHoverUrlChange = { [weak self] url in
      self?.onHoverUrlUpdate?(url)
    }
    view.onBell = { [weak self] in
      self?.onBell?(sid)
    }
    addSubview(view)
    terminalViews[sessionID] = view
  }
}
