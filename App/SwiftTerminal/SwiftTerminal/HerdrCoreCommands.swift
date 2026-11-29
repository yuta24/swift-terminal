import SwiftUI
import TerminalSession

struct HerdrCoreCommands: Commands {
  @FocusedValue(\.windowModel)
  private var focusedWindowModel: WindowModel?

  var body: some Commands {
    CommandGroup(after: .newItem) {
      Button("New herdr-core Terminal") { openHerdrTerminal(create: true) }
        .disabled(focusedWindowModel == nil)

      Button("Open herdr-core Terminal…") { openHerdrTerminal(create: false) }
        .disabled(focusedWindowModel == nil)
    }
  }

  private func openHerdrTerminal(create: Bool) {
    guard let model = focusedWindowModel else { return }
    Task { @MainActor in
      do {
        let reference: HerdrCoreReference
        if create {
          reference = try await HerdrCoreBrowser.run()
        } else {
          let terminals = try await HerdrCoreBrowser.list()
          guard !terminals.isEmpty else { return showMessage("実行中の herdr-core 端末がありません") }
          let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26))
          popup.addItems(withTitles: terminals.map { "\($0.terminal)  \($0.label)" })
          let alert = NSAlert()
          alert.messageText = "herdr-core 端末を開く"
          alert.accessoryView = popup
          alert.addButton(withTitle: "開く")
          alert.addButton(withTitle: "キャンセル")
          guard alert.runModal() == .alertFirstButtonReturn else { return }
          reference = terminals[popup.indexOfSelectedItem]
        }
        model.attachSession(TerminalSession(title: reference.label, herdrCore: reference))
      } catch {
        showMessage(String(describing: error))
      }
    }
  }

  private func showMessage(_ text: String) {
    let alert = NSAlert()
    alert.messageText = text
    alert.runModal()
  }
}
