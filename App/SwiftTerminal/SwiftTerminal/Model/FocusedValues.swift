import SwiftUI

/// フォーカスされたウィンドウの ``WindowModel`` を取得するためのキー。
struct FocusedWindowModelKey: FocusedValueKey {
  typealias Value = WindowModel
}

extension FocusedValues {
  /// 現在フォーカスされているウィンドウの ``WindowModel``。
  var windowModel: WindowModel? {
    get { self[FocusedWindowModelKey.self] }
    set { self[FocusedWindowModelKey.self] = newValue }
  }
}
