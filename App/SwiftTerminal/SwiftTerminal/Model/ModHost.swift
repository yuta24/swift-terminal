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
    fileprivate var presentation: ModRuntime.Presentation?

    init(manifest: ModManifest, generation: UUID) {
      id = manifest.id
      self.manifest = manifest
      self.generation = generation
    }

    var node: ModNode? {
      presentation?.node
    }

    var error: String? {
      presentation?.error
    }
  }

  private struct Entry {
    let runtime: ModRuntime
    let input: ModInputBuffer
    let tasks: [Task<Void, Never>]
  }

  private(set) var panels: [Panel] = []
  private(set) var toast: String?
  private weak var model: WindowModel?
  private let timeLimit: Duration
  @ObservationIgnored private var entries: [String: Entry] = [:]
  @ObservationIgnored private var generation = UUID()
  @ObservationIgnored private var stateTask: Task<Void, Never>?
  @ObservationIgnored private var toastTask: Task<Void, Never>?

  init(model: WindowModel, timeLimit: Duration = ModLimits.time) {
    self.model = model
    self.timeLimit = timeLimit
  }

  isolated deinit {
    stopWork()
  }

  func apply(_ snapshot: ModLoader.Snapshot?) {
    close()
    guard let model, let snapshot, !snapshot.scripts.isEmpty else { return }
    panels = snapshot.scripts.map { Panel(manifest: $0.manifest, generation: generation) }
    let state = observeState(generation: generation, model: model)
    for (script, panel) in zip(snapshot.scripts, panels) {
      start(script, panel: panel, state: state)
    }
  }

  func close() {
    generation = UUID()
    stopWork()
    toast = nil
    panels.removeAll()
  }

  private func stopWork() {
    stateTask?.cancel()
    stateTask = nil
    toastTask?.cancel()
    toastTask = nil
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

  private func start(_ script: ModLoader.Script, panel: Panel, state: ModState) {
    let id = panel.id
    let generation = panel.generation
    let runtime = ModRuntime(modID: id, state: state, timeLimit: timeLimit)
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
          }
        }
      }
    }
    let presentations = Task { [weak self, weak panel] in
      for await presentation in runtime.presentations {
        guard self?.generation == generation, let panel else { return }
        panel.presentation = presentation
      }
    }
    let effects = Task { [weak self] in
      for await effect in runtime.effects {
        guard let self, self.generation == generation else { return }
        apply(effect)
      }
    }
    entries[id] = Entry(runtime: runtime, input: input, tasks: [inputTask, presentations, effects])
  }

  private func apply(_ effect: ModEffect) {
    switch effect {
    case let .run(command, args):
      model?.runModCommand(command, args: args)
    case .error:
      break // The presentation stream orders errors with successful renders.
    case let .toast(message):
      toast = message
      toastTask?.cancel()
      toastTask = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        self?.toast = nil
      }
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
