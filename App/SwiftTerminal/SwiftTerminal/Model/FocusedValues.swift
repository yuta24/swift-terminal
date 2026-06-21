import SwiftUI

struct FocusedWindowModelKey: FocusedValueKey {
  typealias Value = WindowModel
}

extension FocusedValues {
  var windowModel: WindowModel? {
    get { self[FocusedWindowModelKey.self] }
    set { self[FocusedWindowModelKey.self] = newValue }
  }
}
