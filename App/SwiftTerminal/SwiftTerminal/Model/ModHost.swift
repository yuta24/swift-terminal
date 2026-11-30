import Foundation
import Mods
import Observation

@MainActor
@Observable
final class ModHost {
  @Observable
  final class Panel: Identifiable {
    nonisolated let id: String
    let manifest: ModManifest
    let generation: UUID
    fileprivate(set) var node: ModNode?
    fileprivate(set) var error: String?
    fileprivate var dismissedOverlay: UUID?

    init(manifest: ModManifest, generation: UUID) {
      id = manifest.id
      self.manifest = manifest
      self.generation = generation
    }
  }

  struct Overlay: Equatable {
    let modID: String
    let content: ModOverlay
  }

  struct Pane: Equatable {
    let tab: UUID
    let leaf: UUID
  }

  private struct Entry {
    let runtime: ModRuntime
    let input: ModInputBuffer
    let tasks: [Task<Void, Never>]
  }

  private(set) var panels: [Panel] = []
  private(set) var overlay: Overlay?
  private var mods: [String: Panel] = [:]
  private(set) var toast: String?
  private(set) var execNotice: String?
  private weak var model: WindowModel?
  private let timeLimit: Duration
  private let runner: ModProcessRunner
  @ObservationIgnored var suspendTerminalFocus: (() -> Void)?
  @ObservationIgnored var restoreTerminalFocus: ((Pane) -> Void)?
  @ObservationIgnored private(set) var capturesFocus = false
  @ObservationIgnored private var entries: [String: Entry] = [:]
  @ObservationIgnored private var generation = UUID()
  @ObservationIgnored private var stateTask: Task<Void, Never>?
  @ObservationIgnored private var execNoticeTask: Task<Void, Never>?
  @ObservationIgnored private var toastTask: Task<Void, Never>?

  init(model: WindowModel, timeLimit: Duration = ModLimits.time, runner: ModProcessRunner = ModProcessRunner()) {
    self.model = model
    self.timeLimit = timeLimit
    self.runner = runner
  }

  isolated deinit {
    stopWork()
  }

  func apply(_ snapshot: ModLoader.Snapshot?, settings: AppSettings? = nil) {
    reset(restoringFocus: true)
    guard let model, let snapshot, !snapshot.scripts.isEmpty else { return }
    let all = snapshot.scripts.map { Panel(manifest: $0.manifest, generation: generation) }
    mods = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    panels = all.filter { $0.manifest.place != .none }
    let state = observeState(generation: generation, model: model)
    for (script, panel) in zip(snapshot.scripts, all) {
      start(script, panel: panel, state: state, approval: settings?.modExecGate)
    }
    if let settings, let message = settings.takeExecNotice(for: all.map(\.manifest)) {
      showExecNotice(message)
      SettingsStore.save(settings.snapshot())
    }
  }

  func close() {
    reset(restoringFocus: false)
  }

  private func reset(restoringFocus: Bool) {
    if overlay != nil { hideOverlay(restoringFocus: restoringFocus) }
    generation = UUID()
    stopWork()
    toast = nil
    execNotice = nil
    panels.removeAll()
    mods.removeAll()
  }

  private func stopWork() {
    stateTask?.cancel()
    stateTask = nil
    toastTask?.cancel()
    toastTask = nil
    execNoticeTask?.cancel()
    execNoticeTask = nil
    for entry in entries.values {
      entry.input.finish()
      entry.tasks.forEach { $0.cancel() }
      let runtime = entry.runtime
      Task { await runtime.close() }
    }
    entries.removeAll()
  }

  func click(_ handler: UInt64, panel: Panel) {
    guard panel.generation == generation else { return }
    entries[panel.id]?.input.send(.click(handler))
  }

  func commandFinished(exitCode: Int16, duration: UInt64, pane: UUID) {
    guard !entries.isEmpty else { return }
    let event = ModEvent.commandFinished(
      paneId: pane.uuidString,
      exitCode: exitCode,
      durationMs: Double(duration) / 1e6
    )
    for entry in entries.values {
      entry.input.send(.event(event))
    }
  }

  private func start(
    _ script: ModLoader.Script, panel: Panel, state: ModState, approval: ModExecApprovalGate?
  ) {
    let id = panel.id
    let generation = panel.generation
    let manifest = script.manifest
    let isApproved: @Sendable () -> Bool = { approval?.allows(manifest) == true }
    let exec = ModExec(programs: manifest.exec, isApproved: isApproved, run: { [weak model, runner] request in
      let cwd = await model?.modWorkingDirectory
      return try await runner.run(request, defaultWorkingDirectory: cwd, isApproved: isApproved)
    })
    let runtime = ModRuntime(modID: id, state: state, timeLimit: timeLimit, exec: exec)
    let input = ModInputBuffer()
    let inputTask = Task {
      guard !Task.isCancelled else { return }
      await runtime.start(source: script.source, filename: "\(id)/main.js")
      for await _ in input.changes {
        while let next = input.next() {
          guard !Task.isCancelled else { return }
          switch next {
          case let .state(state): await runtime.updateState(state)
          case let .event(event): await runtime.deliver(event)
          case let .click(handler): await runtime.click(handler)
          case let .input(action, path, text, revision, overlayID):
            await runtime.input(action, path: path, text: text, revision: revision, overlayID: overlayID)
          case let .dismissOverlay(id): await runtime.dismissOverlay(id)
          }
        }
      }
    }
    let updates = Task { [weak self, weak panel] in
      for await _ in runtime.updates.changes {
        while let update = runtime.updates.next() {
          guard let self, self.generation == generation, let panel else { return }
          switch update {
          case let .presentation(presentation): apply(presentation, to: panel)
          case let .effect(effect): apply(effect)
          }
        }
      }
    }
    entries[id] = Entry(runtime: runtime, input: input, tasks: [inputTask, updates])
  }

  private func apply(_ presentation: ModRuntime.Presentation, to panel: Panel) {
    if panel.node != presentation.node { panel.node = presentation.node }
    if panel.error != presentation.error { panel.error = presentation.error }
    updateOverlay(presentation.overlay, for: panel)
  }

  private func apply(_ effect: ModEffect) {
    switch effect {
    case let .run(command, args):
      model?.runModCommand(command, args: args)
    case .error:
      break // The presentation stream orders errors with successful renders.
    case let .toast(message):
      showToast(message)
    case let .open(target):
      ModFileOpener.perform(target)
    }
  }

  private func showToast(_ message: String) {
    toast = message
    toastTask?.cancel()
    toastTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(2)) } catch { return }
      self?.toast = nil
    }
  }

  private func observeState(generation: UUID, model: WindowModel) -> ModState {
    withObservationTracking {
      _ = model.structuralVersion
      return model.modState
    } onChange: { [weak self] in
      Task { @MainActor in self?.scheduleState(generation: generation) }
    }
  }

  private func scheduleState(generation: UUID) {
    // Observation is one-shot. Sample and rearm it at the end of the 100 ms window.
    guard self.generation == generation, stateTask == nil else { return }
    stateTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      guard let self, self.generation == generation, let model else { return }
      stateTask = nil
      let state = observeState(generation: generation, model: model)
      for entry in entries.values {
        entry.input.send(.state(state))
      }
    }
  }
}

extension ModHost {
  private func showExecNotice(_ message: String) {
    execNotice = message
    execNoticeTask?.cancel()
    execNoticeTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(6)) } catch { return }
      self?.execNotice = nil
    }
  }

  var focusedPane: Pane? {
    guard let model, let tab = model.selectedSessionID else { return nil }
    return Pane(tab: tab, leaf: model.focusedLeaf(for: tab))
  }

  func dismissPanelInput(returningTo pane: Pane?) {
    guard !capturesFocus else { return }
    if let pane, pane != focusedPane {
      model?.selectPane(pane.leaf)
      if focusedPane == pane { return }
    }
    if let focusedPane { restoreTerminalFocus?(focusedPane) }
  }

  func input(_ event: ModInputBuffer.Input, panel: Panel) {
    guard panel.generation == generation else { return }
    entries[panel.id]?.input.send(event)
  }

  func input(_ event: ModInputBuffer.Input, overlay id: UUID) {
    guard let overlay, overlay.content.id == id else { return }
    entries[overlay.modID]?.input.send(event)
  }

  func error(for modID: String) -> String? {
    mods[modID]?.error
  }

  func key(modID: String, keyID: String) {
    guard mods[modID]?.manifest.keys.contains(where: { $0.id == keyID }) == true else { return }
    entries[modID]?.input.send(.event(.key(id: keyID)))
  }

  func click(_ handler: UInt64, overlay id: UUID) {
    guard let overlay, overlay.content.id == id else { return }
    entries[overlay.modID]?.input.send(.click(handler))
  }

  func dismissOverlay(_ id: UUID) {
    guard let overlay, overlay.content.id == id else { return }
    dismiss(overlay)
    hideOverlay(restoringFocus: true)
  }

  private func updateOverlay(_ content: ModOverlay?, for panel: Panel) {
    guard let content else {
      if overlay?.modID == panel.id { hideOverlay(restoringFocus: true) }
      return
    }
    guard panel.dismissedOverlay != content.id else { return }
    if let overlay {
      if overlay.modID != panel.id { dismiss(overlay) }
    } else {
      capturesFocus = true
      suspendTerminalFocus?()
    }
    let next = Overlay(modID: panel.id, content: content)
    if overlay != next { overlay = next }
  }

  private func dismiss(_ overlay: Overlay) {
    let id = overlay.content.id
    mods[overlay.modID]?.dismissedOverlay = id
    entries[overlay.modID]?.input.send(.dismissOverlay(id))
  }

  private func hideOverlay(restoringFocus: Bool) {
    overlay = nil
    capturesFocus = false
    if restoringFocus, let focusedPane { restoreTerminalFocus?(focusedPane) }
  }
}
