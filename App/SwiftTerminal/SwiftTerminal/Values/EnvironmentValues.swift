import SwiftUI

/// ``AppCoordinator`` を SwiftUI Environment 経由で受け渡すためのキー。
struct AppCoordinatorKey: EnvironmentKey {
  typealias Value = AppCoordinator

  static let defaultValue: AppCoordinator = .init()
}

/// ``AppSettings`` を SwiftUI Environment 経由で受け渡すためのキー。
struct AppSettingsKey: EnvironmentKey {
  typealias Value = AppSettings

  static let defaultValue: AppSettings = .init()
}

extension EnvironmentValues {
  /// 現在のウィンドウ・セッション管理を統括する ``AppCoordinator``。
  var coordinator: AppCoordinator {
    get { self[AppCoordinatorKey.self] }
    set { self[AppCoordinatorKey.self] = newValue }
  }

  /// アプリケーション全体の設定。
  var appSettings: AppSettings {
    get { self[AppSettingsKey.self] }
    set { self[AppSettingsKey.self] = newValue }
  }
}
