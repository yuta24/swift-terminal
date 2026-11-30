import AppKit
import Combine
import Foundation
import Mods
import Observation

/// Watches the common directory once. Each window starts its own runtimes from the resulting scripts.
@MainActor
@Observable
final class ModLibrary {
  struct KeyBinding: Identifiable, Equatable {
    struct BindingID: Hashable {
      let mod: String
      let key: String
    }

    let id: BindingID
    let title: String
    let shortcut: MenuShortcut

    func deliver(to window: WindowModel?) {
      window?.modHost.key(modID: id.mod, keyID: id.key)
    }
  }

  struct KeyConflict: Identifiable, Equatable {
    let id: KeyBinding.BindingID
    let message: String
  }

  private(set) var keyBindings: [KeyBinding] = []
  private(set) var keyConflicts: [KeyConflict] = []
  private(set) var snapshot: ModLoader.Snapshot?
  private let directory: URL
  private let saveSettings: (SettingsSnapshot) -> Void
  @ObservationIgnored private weak var settings: AppSettings?
  @ObservationIgnored private var loader: ModLoader?
  @ObservationIgnored private var monitor: Task<Void, Never>?
  @ObservationIgnored private var menuObserver: AnyCancellable?
  @ObservationIgnored private var menuRefresh: Task<Void, Never>?
  @ObservationIgnored private var installedShortcuts: Set<MenuShortcut> = []

  init(directory: URL, saveSettings: @escaping (SettingsSnapshot) -> Void = { SettingsStore.save($0) }) {
    self.directory = directory
    self.saveSettings = saveSettings
  }

  isolated deinit {
    stopMonitoring()
  }

  func setEnabled(_ enabled: Bool, settings: AppSettings? = nil) {
    self.settings = settings
    if enabled {
      guard loader == nil else { return }
      let loader = ModLoader(directory: directory)
      self.loader = loader
      observeMenu()
      monitor = Task { [weak self] in
        await loader.reload()
        for await snapshot in loader.snapshots {
          guard let self, self.loader === loader else { return }
          apply(snapshot)
        }
      }
    } else {
      stopMonitoring()
      apply(nil)
    }
  }

  func apply(_ snapshot: ModLoader.Snapshot?) {
    if let snapshot, let settings,
       settings.reconcileExecDeclarations(snapshot.scripts.map(\.manifest), installedIDs: snapshot.installedIDs) {
      saveSettings(settings.snapshot())
    }
    self.snapshot = snapshot
    resolveKeys()
  }

  private func observeMenu() {
    let center = NotificationCenter.default
    menuObserver = Publishers.Merge3(
      center.publisher(for: NSMenu.didAddItemNotification),
      center.publisher(for: NSMenu.didChangeItemNotification),
      center.publisher(for: NSMenu.didRemoveItemNotification)
    ).sink { @Sendable [weak self] notification in
      guard let menu = notification.object as? NSMenu else { return }
      let menuID = ObjectIdentifier(menu)
      Task { @MainActor [weak self] in
        guard let self, loader != nil, let mainMenu = NSApp?.mainMenu,
              Self.menuTree(mainMenu, contains: menuID) else { return }
        scheduleMenuRefresh()
      }
    }
    scheduleMenuRefresh()
  }

  static func menuTree(_ root: NSMenu, contains id: ObjectIdentifier) -> Bool {
    if ObjectIdentifier(root) == id { return true }
    return root.items.contains { item in
      guard let submenu = item.submenu else { return false }
      return menuTree(submenu, contains: id)
    }
  }

  private func scheduleMenuRefresh() {
    guard menuRefresh == nil else { return }
    menuRefresh = Task { [weak self] in
      guard let self, !Task.isCancelled else { return }
      menuRefresh = nil
      let shortcuts = (NSApp?.mainMenu).map(MenuShortcut.installed(in:)) ?? []
      guard shortcuts != installedShortcuts else { return }
      installedShortcuts = shortcuts
      resolveKeys()
    }
  }

  private func resolveKeys() {
    let appShortcuts = Set(AppMenuShortcut.allCases.map(\.value)).union(installedShortcuts)
    var winners: [MenuShortcut: KeyBinding.BindingID] = [:]
    var bindings: [KeyBinding] = []
    var conflicts: [KeyConflict] = []
    let scripts = snapshot?.scripts.sorted { $0.manifest.id < $1.manifest.id } ?? []
    for script in scripts {
      for key in script.manifest.keys {
        let id = KeyBinding.BindingID(mod: script.manifest.id, key: key.id)
        let shortcut = MenuShortcut(key.key)
        let source: String
        if appShortcuts.contains(shortcut) {
          source = "an app menu shortcut"
        } else if let winner = winners[shortcut] {
          source = "key '\(winner.key)' in '\(winner.mod)'"
        } else {
          winners[shortcut] = id
          bindings.append(KeyBinding(id: id, title: key.title, shortcut: shortcut))
          continue
        }
        conflicts.append(KeyConflict(id: id, message: "\(key.title) (\(key.key.spelling)) conflicts with \(source)."))
      }
    }
    if keyBindings != bindings { keyBindings = bindings }
    if keyConflicts != conflicts { keyConflicts = conflicts }
  }

  private func stopMonitoring() {
    menuObserver = nil
    menuRefresh?.cancel()
    menuRefresh = nil
    monitor?.cancel()
    monitor = nil
    if let loader { Task { await loader.close() } }
    loader = nil
  }

  func reload() {
    if let loader { Task { await loader.reload() } }
  }
}
