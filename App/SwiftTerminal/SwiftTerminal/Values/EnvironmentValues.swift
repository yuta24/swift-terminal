import SwiftUI

/// ``AppCoordinator`` を SwiftUI Environment 経由で受け渡すためのキー。
struct AppCoordinatorKey: EnvironmentKey {
  typealias Value = AppCoordinator

  static let defaultValue: AppCoordinator = .init()
}

extension EnvironmentValues {
  /// 現在のウィンドウ・セッション管理を統括する ``AppCoordinator``。
  var coordinator: AppCoordinator {
    get { self[AppCoordinatorKey.self] }
    set { self[AppCoordinatorKey.self] = newValue }
  }
}
