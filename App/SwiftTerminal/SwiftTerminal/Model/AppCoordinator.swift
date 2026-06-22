import Foundation
import Terminal

/// アプリケーション全体のウィンドウとセッションを管理するコーディネーター。
///
/// 複数ウィンドウの作成・削除、セッション番号の採番、
/// ウィンドウ間のタブ転送を統括する。
@Observable
final class AppCoordinator {
  /// ウィンドウ ID をキーとするウィンドウモデルの辞書。
  private(set) var windowModels: [UUID: WindowModel] = [:]

  private var containers: [UUID: WeakRef<TerminalContainerView>] = [:]
  private var pendingTransfers: [UUID: TerminalView] = [:]

  /// 新しいウィンドウモデルを作成し、管理下に追加する。
  /// - Returns: 作成された ``WindowModel``。
  @discardableResult
  func createWindow(id: UUID = UUID()) -> WindowModel {
    if let existing = windowModels[id] { return existing }
    let model = WindowModel(id: id)
    windowModels[model.id] = model
    return model
  }

  /// 指定されたウィンドウを管理から除去する。
  /// - Parameter id: 除去するウィンドウの ID。
  func removeWindow(_ id: UUID) {
    containers.removeValue(forKey: id)
    guard let model = windowModels.removeValue(forKey: id) else { return }
    let sessionIDs = Set(model.sessions.map(\.id))
    for sessionID in sessionIDs {
      if let view = pendingTransfers.removeValue(forKey: sessionID) {
        view.teardown()
      }
    }
  }

  /// 指定された ID のウィンドウモデルを返す。
  func windowModel(for id: UUID) -> WindowModel? {
    windowModels[id]
  }

  /// 指定されたセッションを含むウィンドウモデルを検索して返す。
  func windowModel(containingSession sessionID: UUID) -> WindowModel? {
    windowModels.values.first { model in
      model.sessions.contains(where: { $0.id == sessionID })
    }
  }

  /// ターミナルコンテナビューをウィンドウ ID に紐づけて登録する。
  func registerContainer(_ container: TerminalContainerView, for windowID: UUID) {
    containers[windowID] = WeakRef(container)
  }

  /// 保留中のビュー転送を消費して返す。
  /// - Parameter sessionID: 対象セッションの ID。
  /// - Returns: 転送対象の ``TerminalView``。保留がなければ `nil`。
  func consumePendingTransfer(for sessionID: UUID) -> TerminalView? {
    pendingTransfers.removeValue(forKey: sessionID)
  }

  /// セッションを別のウィンドウに転送、または同一ウィンドウ内で並び替える。
  /// - Parameters:
  ///   - sessionID: 転送するセッションの ID。
  ///   - sourceWindowID: 転送元ウィンドウの ID。
  ///   - destWindowID: 転送先ウィンドウの ID。
  ///   - index: 転送先での挿入位置。
  func transferSession(
    _ sessionID: UUID,
    from sourceWindowID: UUID,
    to destWindowID: UUID,
    at index: Int
  ) {
    guard let sourceModel = windowModels[sourceWindowID],
          let destModel = windowModels[destWindowID]
    else { return }

    if let sourceContainer = containers[sourceWindowID]?.value,
       let view = sourceContainer.detachView(for: sessionID) {
      pendingTransfers[sessionID] = view
    }

    var adjustedIndex = index
    if sourceWindowID == destWindowID,
       let sourceIndex = sourceModel.sessions.firstIndex(where: { $0.id == sessionID }),
       sourceIndex < index {
      adjustedIndex -= 1
    }

    guard let session = sourceModel.detachSession(sessionID) else {
      if let view = pendingTransfers.removeValue(forKey: sessionID) {
        view.teardown()
      }
      return
    }

    destModel.attachSession(session, at: adjustedIndex)
  }
}

/// オブジェクトへの弱参照を保持するラッパー。
private final class WeakRef<T: AnyObject> {
  weak var value: T?
  init(_ value: T) {
    self.value = value
  }
}
