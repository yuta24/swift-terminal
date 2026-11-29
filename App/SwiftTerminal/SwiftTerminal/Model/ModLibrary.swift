import Foundation
import Mods
import Observation

/// Watches the common directory once. Each window starts its own runtimes from the resulting scripts.
@MainActor
@Observable
final class ModLibrary {
  private(set) var snapshot: ModLoader.Snapshot?
  private let directory: URL
  @ObservationIgnored private var loader: ModLoader?
  @ObservationIgnored private var monitor: Task<Void, Never>?

  init(directory: URL) {
    self.directory = directory
  }

  isolated deinit {
    stopMonitoring()
  }

  func setEnabled(_ enabled: Bool) {
    if enabled {
      guard loader == nil else { return }
      let loader = ModLoader(directory: directory)
      self.loader = loader
      monitor = Task { [weak self] in
        await loader.reload()
        for await snapshot in loader.snapshots {
          guard let self, self.loader === loader else { return }
          self.snapshot = snapshot
        }
      }
    } else {
      stopMonitoring()
      snapshot = nil
    }
  }

  private func stopMonitoring() {
    monitor?.cancel()
    monitor = nil
    if let loader { Task { await loader.close() } }
    loader = nil
  }

  func reload() {
    if let loader { Task { await loader.reload() } }
  }
}
