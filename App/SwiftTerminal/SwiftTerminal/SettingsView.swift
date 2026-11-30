import AppKit
import Mods
import SwiftUI
import UserNotifications

/// アプリケーション設定画面。
///
/// macOS 標準の Settings ウィンドウ（Cmd+,）で表示される。
/// `TabView` でカテゴリごとにタブを分割する。
struct SettingsView: View {
  @Bindable var settings: AppSettings
  let modLibrary: ModLibrary
  let coordinator: AppCoordinator

  var body: some View {
    TabView {
      Tab("General", systemImage: "gear") {
        GeneralTab(settings: settings)
      }
      Tab("Appearance", systemImage: "paintbrush") {
        AppearanceTab(settings: settings)
      }
      Tab("Mods", systemImage: "puzzlepiece.extension") {
        ModsTab(settings: settings, library: modLibrary, coordinator: coordinator)
      }
    }
    .frame(width: 500, height: 300)
  }
}

private struct ModsTab: View {
  @Bindable var settings: AppSettings
  let library: ModLibrary
  let coordinator: AppCoordinator

  var body: some View {
    Form {
      Toggle("Load mods", isOn: $settings.loadMods)
      if let snapshot = library.snapshot {
        Section("Mods") {
          if snapshot.scripts.isEmpty, snapshot.issues.isEmpty {
            Text("No mods found").foregroundStyle(.secondary)
          }
          ForEach(snapshot.scripts, id: \.manifest.id) { script in
            ModSettingsRow(manifest: script.manifest, settings: settings)
            ForEach(coordinator.windowModels.values.sorted { $0.id.uuidString < $1.id.uuidString }) { window in
              if let error = window.modHost.error(for: script.manifest.id) {
                Text("\(window.activeTitle): \(error)")
                  .foregroundStyle(.red)
              }
            }
          }
          ForEach(library.keyConflicts) { conflict in
            Text("\(conflict.id.mod): \(conflict.message)")
              .foregroundStyle(.red)
          }
          ForEach(snapshot.issues) { issue in
            Text("\(issue.id): \(issue.message)")
              .foregroundStyle(.red)
          }
        }
      }
    }
    .formStyle(.grouped)
    .onChange(of: settings.loadMods) { _, _ in settings.saveOnly() }
  }
}

private struct ModSettingsRow: View {
  let manifest: ModManifest
  let settings: AppSettings

  var body: some View {
    let approved = settings.isExecApproved(manifest)
    HStack {
      VStack(alignment: .leading) {
        Text(manifest.name)
        if !manifest.exec.isEmpty {
          Text(manifest.exec.joined(separator: ", "))
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
        }
      }
      Spacer()
      if !manifest.exec.isEmpty {
        Button(approved ? "Revoke" : "Allow") {
          settings.setExecApproval(!approved, for: manifest)
          SettingsStore.save(settings.snapshot())
        }
      }
    }
  }
}

// MARK: - General

private struct GeneralTab: View {
  @Bindable var settings: AppSettings

  var body: some View {
    Form {
      Section("Shell") {
        TextField("Command", text: commandBinding, prompt: Text("Default login shell"))
      }
      Section("Startup") {
        Toggle("Restore previous session", isOn: $settings.restoreSession)
      }
      Section("Notifications") {
        Toggle("Notify after long-running commands", isOn: notifyToggle)
        if settings.notifyAfterSeconds != nil {
          HStack {
            TextField(
              "Threshold",
              value: notifyThresholdBinding,
              format: .number.precision(.fractionLength(0)),
              prompt: Text("10")
            )
            .multilineTextAlignment(.trailing)
            Text("seconds")
              .foregroundStyle(.secondary)
            Stepper("", value: notifyThresholdBinding, in: 1 ... 300, step: 5)
              .labelsHidden()
          }
        }
        Toggle("Notify when an agent needs attention", isOn: $settings.agentNotifications.enabled)
        if settings.agentNotifications.enabled {
          Toggle("Blocked", isOn: $settings.agentNotifications.blocked)
          Toggle("Error", isOn: $settings.agentNotifications.error)
          Toggle("Done", isOn: $settings.agentNotifications.done)
        }
        Toggle("Play sound", isOn: $settings.agentNotifications.playSound)
          .disabled(!settings.agentNotifications.enabled)
      }
    }
    .formStyle(.grouped)
    .onChange(of: settings.command) { _, _ in settings.saveAndApply() }
    .onChange(of: settings.restoreSession) { _, _ in settings.saveOnly() }
    .onChange(of: settings.notifyAfterSeconds) { _, _ in settings.saveOnly() }
    .onChange(of: settings.agentNotifications) { _, _ in settings.saveOnly() }
  }

  private var commandBinding: Binding<String> {
    Binding(
      get: { settings.command ?? "" },
      set: { settings.command = $0.isEmpty ? nil : $0 }
    )
  }

  private var notifyToggle: Binding<Bool> {
    Binding(
      get: { settings.notifyAfterSeconds != nil },
      set: { enabled in
        if enabled {
          settings.notifyAfterSeconds = 10
          CommandNotifier.requestPermission()
        } else {
          settings.notifyAfterSeconds = nil
        }
      }
    )
  }

  private var notifyThresholdBinding: Binding<Double> {
    Binding(
      get: { settings.notifyAfterSeconds ?? 10 },
      set: { settings.notifyAfterSeconds = max(1, $0) }
    )
  }
}

// MARK: - Appearance

private struct AppearanceTab: View {
  @Bindable var settings: AppSettings
  @State private var showingResetConfirmation = false

  private static let fontFamilies: [String] = NSFontManager.shared.availableFontFamilies.sorted()

  var body: some View {
    Form {
      Section("Font") {
        Picker("Family", selection: $settings.fontFamily) {
          Text("Default").tag("")
          Divider()
          ForEach(Self.fontFamilies, id: \.self) { family in
            Text(family).font(.custom(family, size: 13)).tag(family)
          }
        }
        HStack {
          TextField(
            "Size",
            value: $settings.fontSize,
            format: .number.precision(.fractionLength(0 ... 1)),
            prompt: Text("Default")
          )
          .multilineTextAlignment(.trailing)
          Stepper(
            "",
            value: fontSizeStepperBinding,
            in: 6 ... 72,
            step: 1
          )
          .labelsHidden()
        }
      }
      Section("Theme") {
        TextField("Name", text: $settings.theme, prompt: Text("Default"))
      }
      Section("Scrollbar") {
        Toggle("Show scrollbar", isOn: $settings.showScrollbar)
      }
    }
    .formStyle(.grouped)
    .safeAreaInset(edge: .bottom) {
      HStack {
        Spacer()
        Button("Reset to Defaults") {
          showingResetConfirmation = true
        }
        .controlSize(.small)
        .disabled(!settings.hasCustomAppearance)
        .confirmationDialog(
          "Reset appearance settings to their default values?",
          isPresented: $showingResetConfirmation
        ) {
          Button("Reset", role: .destructive) {
            settings.resetAppearance()
          }
        }
      }
      .padding(.horizontal, 20)
      .padding(.bottom, 12)
    }
    .onChange(of: settings.fontFamily) { _, _ in settings.saveAndApply() }
    .onChange(of: settings.fontSize) { _, _ in settings.saveAndApply() }
    .onChange(of: settings.theme) { _, _ in settings.saveAndApply() }
    .onChange(of: settings.showScrollbar) { _, _ in settings.saveOnly() }
  }

  private var fontSizeStepperBinding: Binding<Double> {
    Binding(
      get: { settings.fontSize ?? 13 },
      set: { settings.fontSize = $0 }
    )
  }
}
