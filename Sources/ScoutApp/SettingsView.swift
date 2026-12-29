import SwiftUI

struct SettingsView: View {
    @ObservedObject var viewModel: SearchViewModel
    @ObservedObject var settings: ScoutSettings

    private var useCmdSpaceBinding: Binding<Bool> {
        Binding(
            get: { viewModel.isCmdSpaceRegistered },
            set: { viewModel.setCmdSpaceEnabled($0) }
        )
    }

    private var optionSpaceBinding: Binding<Bool> {
        Binding(
            get: { viewModel.hotkeyState.isFallbackRegistered },
            set: { viewModel.setOptionSpaceFallback($0) }
        )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { viewModel.launchAtLoginEnabled },
            set: { viewModel.setLaunchAtLogin($0) }
        )
    }

    private var cmdSpaceDescription: String {
        if viewModel.hotkeyState.ownsSpotlightDisable {
            return settings.restoreSpotlightOnQuit
                ? "Scout disabled Spotlight for ⌘ + Space and restores it when turned off or on quit."
                : "Scout disabled Spotlight for ⌘ + Space and restores it only when turned off."
        }
        if viewModel.isCmdSpaceRegistered {
            return "Using ⌘ + Space directly without changing Spotlight settings."
        }
        return "Disables Spotlight on ⌘ + Space only when turned on, or uses it directly if already disabled."
    }

    private var shortcutStatusText: String {
        let spotlightLabel: String
        switch viewModel.spotlightState {
        case .enabledCmdSpace:
            spotlightLabel = "Spotlight owns ⌘ + Space"
        case .disabled:
            spotlightLabel = "Spotlight disabled"
        case .rebound:
            spotlightLabel = "Spotlight rebound"
        }
        return "Active: \(viewModel.activeShortcutLabel) · \(spotlightLabel)"
    }

    private var cmdSpaceStatusColor: Color {
        viewModel.isCmdSpaceRegistered ? .green : .secondary
    }

    var body: some View {
        Form {
            Section("Shortcuts") {
                VStack(alignment: .leading, spacing: 3) {
                    Toggle("Use ⌘ + Space for Scout", isOn: useCmdSpaceBinding)
                    Text(cmdSpaceDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Toggle("Also bind ⌥ + Space", isOn: optionSpaceBinding)
                    .disabled(!viewModel.isCmdSpaceRegistered)

                Toggle("Restore Spotlight when Scout quits", isOn: $settings.restoreSpotlightOnQuit)

                HStack(spacing: 8) {
                    Circle()
                        .fill(cmdSpaceStatusColor)
                        .frame(width: 7, height: 7)
                    Text(shortcutStatusText)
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
