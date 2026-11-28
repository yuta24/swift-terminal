import AppKit
import Terminal

/// 最小限の Rex セッション選択 UI。ローカル Rex サーバーのセッション一覧から 1 つ選ぶ。
@MainActor
enum RexSessionPicker {
  /// 選択されたセッション。キャンセル・失敗時は `nil`。
  static func pick() async -> RemotePaneReference? {
    let sessions: [RemotePaneReference]
    do {
      sessions = try await RexSessionBrowser.listSessions()
    } catch {
      let alert = NSAlert()
      alert.messageText = "Rex に接続できません"
      alert.informativeText = String(describing: error)
      alert.runModal()
      return nil
    }
    guard !sessions.isEmpty else {
      let alert = NSAlert()
      alert.messageText = "Rex セッションがありません"
      alert.runModal()
      return nil
    }
    let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26), pullsDown: false)
    popup.addItems(withTitles: sessions.map(\.label))
    let alert = NSAlert()
    alert.messageText = "Rex セッションを開く"
    alert.informativeText = "選んだセッションのフォーカス中のターミナルを新しいタブに表示します。"
    alert.accessoryView = popup
    alert.addButton(withTitle: "開く")
    alert.addButton(withTitle: "キャンセル")
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    return sessions[max(0, popup.indexOfSelectedItem)]
  }
}
