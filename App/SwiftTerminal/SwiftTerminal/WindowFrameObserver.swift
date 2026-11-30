import AppKit
import SwiftUI

/// ウィンドウフレーム（位置・サイズ）の変更を監視し報告する NSView。
final class WindowFrameObserverView: NSView {
  var onFrameChange: ((CGRect) -> Void)?
  var onWindowAttached: ((NSWindow) -> Void)?
  var savedFrame: CGRect?
  nonisolated(unsafe) private var observers: [any NSObjectProtocol] = []
  private var didRestoreFrame = false

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    removeObservers()
    guard let window else {
      didRestoreFrame = false
      return
    }

    if let saved = savedFrame, !didRestoreFrame {
      didRestoreFrame = true
      savedFrame = nil
      if isFrameVisible(saved) {
        window.setFrame(saved, display: true)
      }
    }

    onFrameChange?(window.frame)
    onWindowAttached?(window)

    for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
      let obs = NotificationCenter.default.addObserver(
        forName: name, object: window, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, let window = self.window else { return }
          self.onFrameChange?(window.frame)
        }
      }
      observers.append(obs)
    }
  }

  deinit {
    removeObservers()
  }

  nonisolated private func removeObservers() {
    for obs in observers {
      NotificationCenter.default.removeObserver(obs)
    }
    observers.removeAll()
  }

  private func isFrameVisible(_ frame: CGRect) -> Bool {
    NSScreen.screens.contains { screen in
      screen.visibleFrame.intersects(frame)
    }
  }
}

/// SwiftUI 用のウィンドウフレーム監視ビュー。
struct WindowFrameObserver: NSViewRepresentable {
  let windowID: UUID
  let coordinator: AppCoordinator

  func makeNSView(context: Context) -> WindowFrameObserverView {
    let view = WindowFrameObserverView()
    view.savedFrame = coordinator.consumeSavedFrame(for: windowID)
    view.onFrameChange = { [weak coordinator, windowID] frame in
      coordinator?.updateWindowFrame(frame, for: windowID)
    }
    view.onWindowAttached = { [weak coordinator, windowID] window in
      coordinator?.terminalWindowDidAttach(window, id: windowID)
    }
    return view
  }

  func updateNSView(_ nsView: WindowFrameObserverView, context: Context) {}
}
