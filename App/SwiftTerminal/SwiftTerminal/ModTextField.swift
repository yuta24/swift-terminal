import AppKit
import Mods
import SwiftUI

struct ModInputView: NSViewRepresentable {
  let input: ModNode.Input
  let actions: ModNodeActions

  func makeCoordinator() -> Coordinator {
    Coordinator(input: input, actions: actions)
  }

  func makeNSView(context: Context) -> ModTextField {
    let field = ModTextField(string: input.value)
    let cell = ModTextFieldCell(textCell: input.value)
    cell.isBezeled = true
    cell.bezelStyle = .roundedBezel
    cell.drawsBackground = true
    cell.isEditable = true
    cell.isSelectable = true
    cell.usesSingleLineMode = true
    field.cell = cell
    field.delegate = context.coordinator
    field.lineBreakMode = .byClipping
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
  }

  func updateNSView(_ field: ModTextField, context: Context) {
    let coordinator = context.coordinator
    coordinator.actions = actions
    coordinator.update(input, field: field)
    field.overlayID = actions.overlayID
    field.placeholderString = input.placeholder
    field.wantsAutofocus = input.autofocus && actions.overlayID != nil
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var actions: ModNodeActions
    private var input: ModNode.Input
    private var lastCommitted: String
    private var revision: UInt64
    private var previousPane: ModHost.Pane?

    init(input: ModNode.Input, actions: ModNodeActions) {
      self.input = input
      self.actions = actions
      lastCommitted = input.value
      revision = input.revision
    }

    func update(_ input: ModNode.Input, field: NSTextField) {
      self.input = input
      let editor = field.currentEditor() as? NSTextView
      guard input.revision >= revision, editor?.hasMarkedText() != true else { return }
      revision = input.revision
      lastCommitted = input.value
      if let editor, editor.string != input.value {
        let selection = editor.selectedRange()
        editor.string = input.value
        let length = (input.value as NSString).length
        let start = min(selection.location, length)
        editor.setSelectedRange(NSRange(location: start, length: min(selection.length, length - start)))
      } else if editor == nil, field.stringValue != input.value {
        field.stringValue = input.value
      }
    }

    func beginEditing() {
      previousPane = actions.focusedPane()
    }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField,
            let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
      commit(editor)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      switch command {
      case #selector(NSResponder.insertNewline(_:)):
        commit(textView)
        send(.submit, text: lastCommitted)
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        actions.escape(previousPane ?? actions.focusedPane())
        return true
      default:
        return false
      }
    }

    func commit(_ editor: NSTextView) {
      guard !editor.hasMarkedText() else { return }
      let value = ModLimits.clampInput(editor.string)
      if editor.string != value {
        editor.string = value
        editor.setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
      }
      guard lastCommitted != value else { return }
      lastCommitted = value
      send(.change, text: value)
    }

    private func send(_ action: ModNode.InputAction, text: String) {
      revision += 1
      actions.send(.input(action, path: input.path, text: text, revision: revision, overlayID: actions.overlayID))
    }
  }
}

final class ModTextField: NSTextField {
  var overlayID: UUID?
  var wantsAutofocus = false {
    didSet { scheduleAutofocus() }
  }

  private var attemptedAutofocus = false

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    scheduleAutofocus()
  }

  private func scheduleAutofocus() {
    guard wantsAutofocus, window != nil, !attemptedAutofocus else { return }
    attemptedAutofocus = true
    DispatchQueue.main.async { [weak self] in
      guard let self, wantsAutofocus, let window, let overlayID else { return }
      if let editor = window.firstResponder as? ModFieldEditor, editor.field?.overlayID == overlayID {
        return
      }
      window.makeFirstResponder(self)
    }
  }
}

private final class ModTextFieldCell: NSTextFieldCell {
  private var editor: ModFieldEditor?

  override func fieldEditor(for controlView: NSView) -> NSTextView? {
    guard let field = controlView as? ModTextField else { return super.fieldEditor(for: controlView) }
    if let editor, editor.field === field { return editor }
    let editor = ModFieldEditor(frame: .zero)
    editor.isFieldEditor = true
    editor.field = field
    self.editor = editor
    return editor
  }
}

final class ModFieldEditor: NSTextView {
  weak var field: ModTextField?

  override func becomeFirstResponder() -> Bool {
    let accepted = super.becomeFirstResponder()
    if accepted { (field?.delegate as? ModInputView.Coordinator)?.beginEditing() }
    return accepted
  }

  override func unmarkText() {
    let wasMarked = hasMarkedText()
    super.unmarkText()
    if wasMarked {
      DispatchQueue.main.async { [weak self] in
        guard let self, let field, field.currentEditor() === self else { return }
        (field.delegate as? ModInputView.Coordinator)?.commit(self)
      }
    }
  }
}
