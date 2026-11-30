import Mods
import SwiftUI
import Terminal
import UserNotifications

/// SwiftTerminal アプリケーションのエントリポイント。
///
/// マルチウィンドウ対応のターミナルアプリケーション。
/// `WindowGroup` でウィンドウごとに ``WindowModel`` を管理する。
@main struct SwiftTerminalApp: App {
  @NSApplicationDelegateAdaptor
  private var appDelegate: AppDelegate

  @State
  private var coordinator = AppCoordinator()

  @State
  private var settings = AppSettings.load()

  @State
  private var modLibrary = ModLibrary(directory: SettingsStore.modsDirectoryURL)

  @State
  private var didHandleLaunch = false

  @FocusedValue(\.windowModel)
  private var focusedWindowModel: WindowModel?

  @Environment(\.openWindow)
  private var openWindow

  var body: some Scene {
    WindowGroup(id: "terminal", for: UUID.self) { $windowID in
      if let model = coordinator.windowModel(for: windowID) {
        TerminalWindowView(model: model, modLibrary: modLibrary)
          .environment(\.coordinator, coordinator)
          .environment(\.appSettings, settings)
      } else {
        Color.clear.onAppear {
          if !didHandleLaunch {
            didHandleLaunch = true
            settings.applyToGhostty()
            CommandNotifier.requestPermission()
            coordinator.sessionPersistenceEnabled = settings.restoreSession
            let coord = coordinator
            let sett = settings
            appDelegate.onTerminate = {
              sett.flushPendingSave()
              coord.beginTermination()
              for window in coord.windowModels.values {
                window.modHost.close()
              }
            }
            if settings.restoreSession, var adjusted = SessionStore.load() {
              adjusted.windows.removeAll { $0.sessions.isEmpty }
              if !adjusted.windows.isEmpty {
                adjusted.windows[0].id = windowID
                let restoredIDs = coordinator.restore(from: adjusted)
                for id in restoredIDs.dropFirst() {
                  openWindow(id: "terminal", value: id)
                }
                return
              }
            }
          }
          coordinator.createWindow(id: windowID)
        }
      }
    } defaultValue: {
      UUID()
    }
    .onChange(of: settings.restoreSession) { _, newValue in
      coordinator.sessionPersistenceEnabled = newValue
      coordinator.saveState()
    }
    .onChange(of: settings.loadMods, initial: true) { _, enabled in
      modLibrary.setEnabled(enabled, settings: settings)
    }
    .commands {
      CommandGroup(replacing: .newItem) {
        Button("New Window") {
          let model = coordinator.createWindow()
          openWindow(id: "terminal", value: model.id)
        }
        .keyboardShortcut(AppMenuShortcut.newWindow.shortcut)

        Button("New Tab") {
          focusedWindowModel?.runModCommand(.newTab)
        }
        .keyboardShortcut(AppMenuShortcut.newTab.shortcut)

        Button("Close Tab") {
          if let model = focusedWindowModel,
             let sessionID = model.selectedSessionID {
            let leafID = model.focusedLeaf(for: sessionID)
            model.closeSplitLeaf(leafID)
          }
        }
        .keyboardShortcut(AppMenuShortcut.closeTab.shortcut)
        .disabled(focusedWindowModel?.selectedSessionID == nil)

        Divider()

        Button("Show Next Tab") {
          focusedWindowModel?.selectNext()
        }
        .keyboardShortcut(AppMenuShortcut.nextTab.shortcut)

        Button("Show Previous Tab") {
          focusedWindowModel?.selectPrevious()
        }
        .keyboardShortcut(AppMenuShortcut.previousTab.shortcut)

        Divider()

        Button("Split Right") {
          focusedWindowModel?.runModCommand(.splitPane, args: ["direction": "right"])
        }
        .keyboardShortcut(AppMenuShortcut.splitRight.shortcut)

        Button("Split Down") {
          focusedWindowModel?.runModCommand(.splitPane, args: ["direction": "down"])
        }
        .keyboardShortcut(AppMenuShortcut.splitDown.shortcut)

        Divider()

        Button("Focus Pane Left") {
          focusedWindowModel?.runModCommand(.focusPane, args: ["direction": "left"])
        }
        .keyboardShortcut(AppMenuShortcut.focusLeft.shortcut)

        Button("Focus Pane Right") {
          focusedWindowModel?.runModCommand(.focusPane, args: ["direction": "right"])
        }
        .keyboardShortcut(AppMenuShortcut.focusRight.shortcut)

        Button("Focus Pane Up") {
          focusedWindowModel?.runModCommand(.focusPane, args: ["direction": "up"])
        }
        .keyboardShortcut(AppMenuShortcut.focusUp.shortcut)

        Button("Focus Pane Down") {
          focusedWindowModel?.runModCommand(.focusPane, args: ["direction": "down"])
        }
        .keyboardShortcut(AppMenuShortcut.focusDown.shortcut)
      }
      CommandGroup(after: .appSettings) {
        Button("Reload Mods") { modLibrary.reload() }
          .disabled(!settings.loadMods)
      }
      ModCommands(library: modLibrary, coordinator: coordinator)
      RexCommands(coordinator: coordinator)
      HerdrCoreCommands()
      CommandGroup(replacing: .pasteboard) {
        Button("Copy") {
          NSApp.sendAction(#selector(TerminalView.copy(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(AppMenuShortcut.copy.shortcut)

        Button("Paste") {
          NSApp.sendAction(#selector(TerminalView.paste(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(AppMenuShortcut.paste.shortcut)

        Button("Select All") {
          NSApp.sendAction(#selector(TerminalView.selectAll(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(AppMenuShortcut.selectAll.shortcut)
      }
      CommandGroup(after: .toolbar) {
        Button("Zoom In") {
          NSApp.sendAction(#selector(TerminalView.increaseFontSize(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(AppMenuShortcut.zoomIn.shortcut)

        Button("Zoom Out") {
          NSApp.sendAction(#selector(TerminalView.decreaseFontSize(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(AppMenuShortcut.zoomOut.shortcut)

        Button("Actual Size") {
          NSApp.sendAction(#selector(TerminalView.resetFontSize(_:)), to: nil, from: nil)
        }
        .keyboardShortcut(AppMenuShortcut.actualSize.shortcut)
      }
      CommandGroup(after: .textEditing) {
        Divider()
        Button("Find...") {
          NSApp.sendAction(
            #selector(TerminalView.showSearchBar(_:)), to: nil, from: nil
          )
        }
        .keyboardShortcut(AppMenuShortcut.find.shortcut)
        Button("Find Next") {
          NSApp.sendAction(
            #selector(TerminalView.findNext(_:)), to: nil, from: nil
          )
        }
        .keyboardShortcut(AppMenuShortcut.findNext.shortcut)
        Button("Find Previous") {
          NSApp.sendAction(
            #selector(TerminalView.findPrevious(_:)), to: nil, from: nil
          )
        }
        .keyboardShortcut(AppMenuShortcut.findPrevious.shortcut)
      }
    }

    Settings {
      SettingsView(settings: settings, modLibrary: modLibrary, coordinator: coordinator)
    }
  }
}

/// アプリケーション終了時にウィンドウ閉鎖前の状態を保存するデリゲート。
class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
  var onTerminate: (() -> Void)?
  private var isTerminating = false

  func applicationDidFinishLaunching(_ notification: Notification) {
    UNUserNotificationCenter.current().delegate = self
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard !isTerminating else { return .terminateLater }
    isTerminating = true
    onTerminate?()
    ModTermination.waitForCleanup(
      shutdown: { await ModProcessRunner.shutdownAppProcesses() },
      reply: { sender.reply(toApplicationShouldTerminate: true) }
    )
    return .terminateLater
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    [.banner, .sound]
  }
}
