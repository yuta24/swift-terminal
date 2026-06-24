import SwiftUI

/// アプリケーション設定画面。
///
/// macOS 標準の Settings ウィンドウ（Cmd+,）で表示される。
struct SettingsView: View {
  @Bindable var settings: AppSettings
  @State private var showingResetConfirmation = false

  var body: some View {
    Form {
      fontSection
      appearanceSection
      shellSection
      Section {
        Button("Reset to Defaults") {
          showingResetConfirmation = true
        }
        .disabled(!settings.hasCustomValues)
        .confirmationDialog(
          "Reset all settings to their default values?",
          isPresented: $showingResetConfirmation
        ) {
          Button("Reset", role: .destructive) {
            settings.resetToDefaults()
          }
        }
      }
    }
    .formStyle(.grouped)
    .frame(width: 450, height: 350)
    .onChange(of: settings.fontFamily) { _, _ in settings.saveAndApply() }
    .onChange(of: settings.fontSize) { _, _ in settings.saveAndApply() }
    .onChange(of: settings.theme) { _, _ in settings.saveAndApply() }
    .onChange(of: settings.command) { _, _ in settings.saveAndApply() }
  }

  private var fontSection: some View {
    Section("Font") {
      TextField("Family", text: $settings.fontFamily, prompt: Text("Default"))
      HStack {
        TextField(
          "Size",
          value: $settings.fontSize,
          format: .number.precision(.fractionLength(0 ... 1)),
          prompt: Text("Default")
        )
        .frame(width: 80)
        Stepper(
          "",
          value: fontSizeStepperBinding,
          in: 6 ... 72,
          step: 1
        )
        .labelsHidden()
      }
    }
  }

  private var fontSizeStepperBinding: Binding<Double> {
    Binding(
      get: { settings.fontSize ?? 13 },
      set: { settings.fontSize = $0 }
    )
  }

  private var appearanceSection: some View {
    Section("Appearance") {
      TextField("Theme", text: $settings.theme, prompt: Text("Default"))
    }
  }

  private var shellSection: some View {
    Section("Shell") {
      TextField("Command", text: commandBinding, prompt: Text("Default login shell"))
    }
  }

  private var commandBinding: Binding<String> {
    Binding(
      get: { settings.command ?? "" },
      set: { settings.command = $0.isEmpty ? nil : $0 }
    )
  }
}
