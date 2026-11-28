import Foundation
import Terminal
import TerminalSession

/// Windows → ウィンドウモデルからの操作を Rex タブへ中継するためのインターフェース。
@MainActor
protocol RemoteTabHandling: AnyObject {
  func remoteSplit(tab: UUID, leaf: UUID, direction: SplitNode.Direction, placeNewAfter: Bool)
  func remoteMoveFocus(tab: UUID, from leaf: UUID, move: RemoteFocusMove)
  func remoteFocus(tab: UUID, leaf: UUID)
  func remoteClose(tab: UUID, leaf: UUID)
  func remoteUndoClose(tab: UUID)
  func remoteToggleZoom(tab: UUID, leaf: UUID)
  func remoteSetRatio(tab: UUID, split: SplitNode.Split, ratio: CGFloat)
  func remoteTabClosed(_ tab: UUID)
}

enum RemoteFocusMove {
  case next, previous, left, right, up, down
}

/// Rex タブ 1 枚分のコントローラー。サーバーの `session.view` を `RexWindowLayout` に変換して
/// ウィンドウモデルへ渡し、分割・ズーム・フォーカス・クローズ・比率変更はサーバーへ送る。
/// レイアウトをローカルで変更することはなく、サーバーが返した結果だけを描画する。
@MainActor
final class RexTabController {
  let tabID: UUID
  private let link: RexSessionLink
  private var subscription: Int?
  private(set) var layout: RexWindowLayout?
  private var stopped = false
  private var ratioInFlight = false
  private var pendingRatio: RatioRequest?

  private struct RatioRequest {
    var direction: RexSessionLink.SplitDirection
    var before: String
    var after: String
    var ratio: Double
  }

  /// 新しいレイアウトが届いた。
  var onLayout: ((UUID, RexWindowLayout) -> Void)?
  /// セッションが無くなった（または表示できるウィンドウが無い）。タブを静かに閉じる。
  var onEnded: ((UUID) -> Void)?

  init(tabID: UUID, remote: RemotePaneReference) {
    self.tabID = tabID
    link = RexLinkRegistry.shared.link(sessionID: remote.sessionID)
    subscription = link.subscribe { [weak self] event in
      Task { @MainActor in self?.handle(event) }
    }
  }

  func start() {
    Task { @MainActor in
      do {
        let view = try await link.connect()
        apply(link.view ?? view)
      } catch {
        if Self.isSessionGone(error) {
          end()
        } else {
          NSLog("Rex tab: %@", String(describing: error))
        }
      }
    }
  }

  func stop() {
    guard !stopped else { return }
    stopped = true
    if let subscription { link.unsubscribe(subscription) }
    link.release()
  }

  static func isSessionGone(_ error: Error) -> Bool {
    guard case let RexError.remote(code, status, _) = error else { return false }
    return code == "session_not_found" || status == 404
  }

  private func handle(_ event: RexSessionLink.Event) {
    guard !stopped else { return }
    switch event {
    case let .view(view): apply(view)
    case .sessionDestroyed: end()
    default: break
    }
  }

  private func apply(_ view: RexSessionView) {
    guard !stopped else { return }
    guard let next = RexWindowLayout.make(from: view) else {
      end()
      return
    }
    layout = next
    onLayout?(tabID, next)
  }

  private func end() {
    guard !stopped else { return }
    onEnded?(tabID)
  }

  // MARK: - Operations (all go to the server)

  private func block(for leaf: UUID) -> String? {
    layout?.blockIDs[leaf]
  }

  private func run(_ what: String, _ operation: @escaping @Sendable (RexSessionLink) async throws -> Void) {
    let link = link
    Task {
      do { try await operation(link) } catch { NSLog("Rex %@: %@", what, String(describing: error)) }
    }
  }

  func split(leaf: UUID, direction: SplitNode.Direction, placeNewAfter: Bool) {
    guard let block = block(for: leaf) else { return }
    // 新しいペインは元のペインの作業ディレクトリで開く（Rex が知らなければ既定の場所）。
    run("split") {
      try await $0.splitInheritingDirectory(
        block: block, direction: direction == .vertical ? .vertical : .horizontal,
        side: placeNewAfter ? .after : .before
      )
    }
  }

  func moveFocus(from leaf: UUID, move: RemoteFocusMove) {
    run("focus") { link in
      switch move {
      case .next: try await link.focusNext()
      case .previous: try await link.focusPrevious()
      case .left: try await link.focus(direction: .left)
      case .right: try await link.focus(direction: .right)
      case .up: try await link.focus(direction: .up)
      case .down: try await link.focus(direction: .down)
      }
    }
  }

  /// The user clicked a pane. Nothing to send if the server already has it focused.
  func focus(leaf: UUID) {
    guard let block = block(for: leaf), layout?.focusedLeaf != leaf else { return }
    run("focus") { try await $0.focus(block: block) }
  }

  /// サーバー側で取り消し可能なクローズ（約 1 分間ブロックが保持される）。
  func close(leaf: UUID) {
    guard let block = block(for: leaf) else { return }
    run("close") { try await $0.close(block: block, undoable: true) }
  }

  /// 直前に閉じたペインを元の位置に戻す（`client.undo_close`）。戻ったペインは次の view で現れる。
  func undoClose() {
    run("undo close") { link in
      if try await link.undoClose() == nil { NSLog("Rex undo close: nothing to reopen") }
    }
  }

  func toggleZoom(leaf: UUID) {
    guard let block = block(for: leaf) else { return }
    run("zoom") { try await $0.zoom(block: block) }
  }

  /// A divider drag: the newest ratio goes to the server, one request at a time. The divider
  /// moves when the server's new view arrives.
  func setRatio(split: SplitNode.Split, ratio: CGFloat) {
    guard let tree = layout?.tree, let leaves = tree.borderLeaves(of: split),
          let before = block(for: leaves.before), let after = block(for: leaves.after) else { return }
    pendingRatio = RatioRequest(
      direction: split.direction == .vertical ? .vertical : .horizontal,
      before: before, after: after, ratio: Double(ratio)
    )
    flushRatio()
  }

  private func flushRatio() {
    guard !ratioInFlight, let request = pendingRatio else { return }
    pendingRatio = nil
    ratioInFlight = true
    let link = link
    Task { @MainActor in
      do {
        try await link.resizePane(
          direction: request.direction, before: request.before, after: request.after, ratio: request.ratio
        )
      } catch {
        NSLog("Rex resize_pane: %@", String(describing: error))
      }
      ratioInFlight = false
      flushRatio()
    }
  }
}
