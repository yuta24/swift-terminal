import SwiftUI

/// アプリケーション設定画面。
///
/// macOS 標準の Settings ウィンドウ（Cmd+,）で表示される。
/// `TabView` でカテゴリごとにタブを分割する。
struct SettingsView: View {
  @Bindable var settings: AppSettings

  var body: some View {
    TabView {
      Tab("General", systemImage: "gear") {
        GeneralTab(settings: settings)
      }
      Tab("Appearance", systemImage: "paintbrush") {
        AppearanceTab(settings: settings)
      }
    }
    .frame(width: 500, height: 300)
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
    }
    .formStyle(.grouped)
    .onChange(of: settings.command) { _, _ in settings.saveAndApply() }
    .onChange(of: settings.restoreSession) { _, _ in settings.saveOnly() }
  }

  private var commandBinding: Binding<String> {
    Binding(
      get: { settings.command ?? "" },
      set: { settings.command = $0.isEmpty ? nil : $0 }
    )
  }
}

// MARK: - Appearance

private struct AppearanceTab: View {
  @Bindable var settings: AppSettings
  @State private var showingResetConfirmation = false

  var body: some View {
    Form {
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
      Section("Theme") {
        TextField("Name", text: $settings.theme, prompt: Text("Default"))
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
  }

  private var fontSizeStepperBinding: Binding<Double> {
    Binding(
      get: { settings.fontSize ?? 13 },
      set: { settings.fontSize = $0 }
    )
  }
}
