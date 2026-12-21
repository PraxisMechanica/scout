import SwiftUI

struct SettingsView: View {
    @ObservedObject var viewModel: SearchViewModel
    @ObservedObject var settings: ScoutSettings

    private var replaceSpotlightBinding: Binding<Bool> {
        Binding(
            get: { settings.replaceSpotlightCmdSpace },
            set: { viewModel.setReplaceSpotlightCmdSpace($0) }
        )
    }

    private var optionSpaceBinding: Binding<Bool> {
        Binding(
            get: { settings.shouldBindOptionSpace },
            set: { viewModel.setOptionSpaceFallback($0) }
        )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { viewModel.launchAtLoginEnabled },
            set: { viewModel.setLaunchAtLogin($0) }
        )
    }

    private var cmdSpaceStatusText: String {
        viewModel.spotlightState == .availableForScout
            ? "⌘ + Space: Scout"
            : "⌘ + Space: Spotlight"
    }

    private var cmdSpaceStatusColor: Color {
        viewModel.spotlightState == .availableForScout ? .green : .secondary
    }

    var body: some View {
        Form {
            Section("Shortcuts") {
                VStack(alignment: .leading, spacing: 3) {
                    Toggle("Replace Spotlight on ⌘ + Space", isOn: replaceSpotlightBinding)
                    Text("Takes over automatically on launch and restores Spotlight when turned off.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Toggle("Also bind ⌥ + Space", isOn: optionSpaceBinding)
                    .disabled(!settings.replaceSpotlightCmdSpace)

                Toggle("Restore Spotlight when Scout quits", isOn: $settings.restoreSpotlightOnQuit)

                HStack(spacing: 8) {
                    Circle()
                        .fill(cmdSpaceStatusColor)
                        .frame(width: 7, height: 7)
                    Text(cmdSpaceStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 8)

                    Button("Keyboard Shortcuts…") {
                        viewModel.openKeyboardShortcutsSettings()
                    }
                    .controlSize(.small)
                }
            }

            Section("System") {
                Toggle("Launch at Login", isOn: launchAtLoginBinding)
                    .disabled(!viewModel.isBundledApp)

                HStack(spacing: 8) {
                    Text("Full Disk Access")
                    Spacer(minLength: 8)
                    Button("Open Settings…") {
                        viewModel.openFullDiskAccessSettings()
                    }
                    .controlSize(.small)
                }

                if let error = viewModel.settingsErrorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            viewModel.refreshSettingsState()
        }
    }
}
