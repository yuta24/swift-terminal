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
  private var didHandleLaunch = false

  @FocusedValue(\.windowModel)
  private var focusedWindowModel: WindowModel?

  @Environment(\.openWindow)
  private var openWindow

  var body: some Scene {
    WindowGroup(id: "terminal", for: UUID.self) { $windowID in
      if let model = coordinator.windowModel(for: windowID) {
        TerminalWindowView(model: model)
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
    .commands {
      CommandGroup(replacing: .newItem) {
        Button("New Window") {
          let model = coordinator.createWindow()
          openWindow(id: "terminal", value: model.id)
        }
        .keyboardShortcut("n", modifiers: .command)

        Button("New Tab") {
          focusedWindowModel?.addSession()
        }
        .keyboardShortcut("t", modifiers: .command)

        Button("Open Rex Session…") {
          let model = focusedWindowModel
          Task { @MainActor in
            if let remote = await RexSessionPicker.pick() { model?.addRemoteSession(remote) }
          }
        }
        .keyboardShortcut("o", modifiers: [.command, .shift])
        .disabled(focusedWindowModel == nil)

        Button("Close Tab") {
          if let model = focusedWindowModel,
             let sessionID = model.selectedSessionID {
            let leafID = model.focusedLeaf(for: sessionID)
            model.closeSplitLeaf(leafID)
          }
        }
        .keyboardShortcut("w", modifiers: .command)
        .disabled(focusedWindowModel?.selectedSessionID == nil)

        Divider()

        Button("Show Next Tab") {
          focusedWindowModel?.selectNext()
        }
        .keyboardShortcut("]", modifiers: [.command, .shift])

        Button("Show Previous Tab") {
          focusedWindowModel?.selectPrevious()
        }
        .keyboardShortcut("[", modifiers: [.command, .shift])

        Divider()

        Button("Split Right") {
          if let model = focusedWindowModel,
             let sessionID = model.selectedSessionID {
            let leafID = model.focusedLeaf(for: sessionID)
            model.splitLeaf(leafID, direction: GHOSTTY_SPLIT_DIRECTION_RIGHT)
          }
        }
        .keyboardShortcut("d", modifiers: .command)

        Button("Split Down") {
          if let model = focusedWindowModel,
             let sessionID = model.selectedSessionID {
            let leafID = model.focusedLeaf(for: sessionID)
            model.splitLeaf(leafID, direction: GHOSTTY_SPLIT_DIRECTION_DOWN)
          }
        }
        .keyboardShortcut("d", modifiers: [.command, .shift])

        Divider()

        Button("Focus Pane Left") {
          if let model = focusedWindowModel,
             let sessionID = model.selectedSessionID {
            let leafID = model.focusedLeaf(for: sessionID)
            model.gotoSplit(from: leafID, direction: GHOSTTY_GOTO_SPLIT_LEFT)
          }
        }
        .keyboardShortcut(.leftArrow, modifiers: [.command, .option])

        Button("Focus Pane Right") {
          if let model = focusedWindowModel,
             let sessionID = model.selectedSessionID {
            let leafID = model.focusedLeaf(for: sessionID)
            model.gotoSplit(from: leafID, direction: GHOSTTY_GOTO_SPLIT_RIGHT)
          }
        }
        .keyboardShortcut(.rightArrow, modifiers: [.command, .option])

        Button("Focus Pane Up") {
          if let model = focusedWindowModel,
             let sessionID = model.selectedSessionID {
            let leafID = model.focusedLeaf(for: sessionID)
            model.gotoSplit(from: leafID, direction: GHOSTTY_GOTO_SPLIT_UP)
          }
        }
        .keyboardShortcut(.upArrow, modifiers: [.command, .option])

        Button("Focus Pane Down") {
          if let model = focusedWindowModel,
             let sessionID = model.selectedSessionID {
            let leafID = model.focusedLeaf(for: sessionID)
            model.gotoSplit(from: leafID, direction: GHOSTTY_GOTO_SPLIT_DOWN)
          }
        }
        .keyboardShortcut(.downArrow, modifiers: [.command, .option])
      }
      CommandGroup(replacing: .pasteboard) {
        Button("Copy") {
          NSApp.sendAction(#selector(TerminalView.copy(_:)), to: nil, from: nil)
        }
        .keyboardShortcut("c", modifiers: .command)

        Button("Paste") {
          NSApp.sendAction(#selector(TerminalView.paste(_:)), to: nil, from: nil)
        }
        .keyboardShortcut("v", modifiers: .command)

        Button("Select All") {
          NSApp.sendAction(#selector(TerminalView.selectAll(_:)), to: nil, from: nil)
        }
        .keyboardShortcut("a", modifiers: .command)
      }
      CommandGroup(after: .toolbar) {
        Button("Zoom In") {
          NSApp.sendAction(#selector(TerminalView.increaseFontSize(_:)), to: nil, from: nil)
        }
        .keyboardShortcut("+", modifiers: .command)

        Button("Zoom Out") {
          NSApp.sendAction(#selector(TerminalView.decreaseFontSize(_:)), to: nil, from: nil)
        }
        .keyboardShortcut("-", modifiers: .command)

        Button("Actual Size") {
          NSApp.sendAction(#selector(TerminalView.resetFontSize(_:)), to: nil, from: nil)
        }
        .keyboardShortcut("0", modifiers: .command)
      }
      CommandGroup(after: .textEditing) {
        Divider()
        Button("Find...") {
          NSApp.sendAction(
            #selector(TerminalView.showSearchBar(_:)), to: nil, from: nil
          )
        }
        .keyboardShortcut("f", modifiers: .command)
        Button("Find Next") {
          NSApp.sendAction(
            #selector(TerminalView.findNext(_:)), to: nil, from: nil
          )
        }
        .keyboardShortcut("g", modifiers: .command)
        Button("Find Previous") {
          NSApp.sendAction(
            #selector(TerminalView.findPrevious(_:)), to: nil, from: nil
          )
        }
        .keyboardShortcut("g", modifiers: [.command, .shift])
      }
    }

    Settings {
      SettingsView(settings: settings)
    }
  }
}

/// アプリケーション終了時にウィンドウ閉鎖前の状態を保存するデリゲート。
class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
  var onTerminate: (() -> Void)?

  func applicationDidFinishLaunching(_ notification: Notification) {
    UNUserNotificationCenter.current().delegate = self
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    onTerminate?()
    return .terminateNow
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    [.banner, .sound]
  }
}
