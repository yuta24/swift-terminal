import AppKit

/// 検索バーのイベントを受け取るデリゲートプロトコル。
protocol SearchBarDelegate: AnyObject {
  /// 検索クエリが変更されたときに呼ばれる。
  func searchBar(_ searchBar: SearchBarView, didChangeQuery query: String)
  /// 「次を検索」がリクエストされたときに呼ばれる。
  func searchBarDidNavigateNext(_ searchBar: SearchBarView)
  /// 「前を検索」がリクエストされたときに呼ばれる。
  func searchBarDidNavigatePrevious(_ searchBar: SearchBarView)
  /// 検索バーの閉じるがリクエストされたときに呼ばれる。
  func searchBarDidClose(_ searchBar: SearchBarView)
}

/// ターミナル内検索用の検索バー UI。
///
/// 検索フィールド・前後ナビゲーションボタン・結果ラベル・閉じるボタンを
/// `NSVisualEffectView` 上に配置する。短い入力にはデバウンスを適用する。
final class SearchBarView: NSView, NSSearchFieldDelegate {
  /// 検索イベントを受け取るデリゲート。
  weak var delegate: SearchBarDelegate?

  private let effectView: NSVisualEffectView = {
    let v = NSVisualEffectView()
    v.translatesAutoresizingMaskIntoConstraints = false
    v.material = .popover
    v.blendingMode = .withinWindow
    v.state = .active
    v.wantsLayer = true
    v.layer?.cornerRadius = 8
    return v
  }()

  private let searchField: NSSearchField = {
    let f = NSSearchField()
    f.translatesAutoresizingMaskIntoConstraints = false
    f.placeholderString = "Search"
    f.sendsSearchStringImmediately = true
    f.controlSize = .small
    f.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    return f
  }()

  private let resultLabel: NSTextField = {
    let l = NSTextField(labelWithString: "")
    l.translatesAutoresizingMaskIntoConstraints = false
    l.font = .monospacedDigitSystemFont(
      ofSize: NSFont.smallSystemFontSize, weight: .regular
    )
    l.textColor = .secondaryLabelColor
    l.setContentHuggingPriority(.required, for: .horizontal)
    return l
  }()

  private lazy var prevButton: NSButton = makeButton(
    symbolName: "chevron.up", action: #selector(navigatePrevious)
  )
  private lazy var nextButton: NSButton = makeButton(
    symbolName: "chevron.down", action: #selector(navigateNext)
  )
  private lazy var closeButton: NSButton = makeButton(
    symbolName: "xmark", action: #selector(closeSearch)
  )

  private var debounceWorkItem: DispatchWorkItem?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setup()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }

  private func setup() {
    translatesAutoresizingMaskIntoConstraints = false

    addSubview(effectView)
    NSLayoutConstraint.activate([
      effectView.topAnchor.constraint(equalTo: topAnchor),
      effectView.bottomAnchor.constraint(equalTo: bottomAnchor),
      effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
      effectView.trailingAnchor.constraint(equalTo: trailingAnchor)
    ])

    searchField.delegate = self

    let stack = NSStackView(views: [
      searchField, resultLabel, prevButton, nextButton, closeButton
    ])
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.spacing = 4
    stack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
    effectView.addSubview(stack)

    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: effectView.topAnchor),
      stack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
      searchField.widthAnchor.constraint(equalToConstant: 180)
    ])
  }

  private func makeButton(symbolName: String, action: Selector) -> NSButton {
    let button = NSButton(
      image: NSImage(
        systemSymbolName: symbolName,
        accessibilityDescription: nil
      )!,
      target: self,
      action: action
    )
    button.translatesAutoresizingMaskIntoConstraints = false
    button.bezelStyle = .inline
    button.isBordered = false
    return button
  }

  /// 検索フィールドにキーボードフォーカスを設定する。
  func focusSearchField() {
    window?.makeFirstResponder(searchField)
  }

  /// 検索結果の件数表示を更新する。
  /// - Parameters:
  ///   - total: 検索結果の合計件数。`nil` の場合はラベルをクリアする。
  ///   - selected: 現在選択されている結果のインデックス（0始まり）。
  func updateResults(total: Int?, selected: Int?) {
    if let selected, let total {
      resultLabel.stringValue = "\(selected + 1)/\(total)"
    } else if let total {
      resultLabel.stringValue = "-/\(total)"
    } else {
      resultLabel.stringValue = ""
    }
  }

  /// 検索フィールドの現在のテキスト。
  var needle: String {
    get { searchField.stringValue }
    set { searchField.stringValue = newValue }
  }

  /// 結果ラベルに表示されている文字列。
  var resultLabelValue: String {
    resultLabel.stringValue
  }

  // MARK: - NSSearchFieldDelegate

  func controlTextDidChange(_ notification: Notification) {
    let query = searchField.stringValue
    debounceWorkItem?.cancel()
    if query.isEmpty || query.count >= 3 {
      delegate?.searchBar(self, didChangeQuery: query)
    } else {
      let workItem = DispatchWorkItem { [weak self] in
        guard let self else { return }
        delegate?.searchBar(self, didChangeQuery: query)
      }
      debounceWorkItem = workItem
      DispatchQueue.main.asyncAfter(
        deadline: .now() + .milliseconds(300), execute: workItem
      )
    }
  }

  func control(
    _ control: NSControl, textView: NSTextView,
    doCommandBy commandSelector: Selector
  ) -> Bool {
    if commandSelector == #selector(insertNewline(_:)) {
      if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
        delegate?.searchBarDidNavigatePrevious(self)
      } else {
        delegate?.searchBarDidNavigateNext(self)
      }
      return true
    }
    if commandSelector == #selector(cancelOperation(_:)) {
      delegate?.searchBarDidClose(self)
      return true
    }
    return false
  }

  @objc private func navigatePrevious() {
    delegate?.searchBarDidNavigatePrevious(self)
  }

  @objc private func navigateNext() {
    delegate?.searchBarDidNavigateNext(self)
  }

  @objc private func closeSearch() {
    delegate?.searchBarDidClose(self)
  }
}
