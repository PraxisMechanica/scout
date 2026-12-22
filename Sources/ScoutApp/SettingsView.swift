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

    private var rebindSpotlightBinding: Binding<Bool> {
        Binding(
            get: { settings.rebindSpotlightToOptionSpace },
            set: { viewModel.setRebindSpotlightToOptionSpace($0) }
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

    private var shortcutStatusText: String {
        switch viewModel.spotlightState {
        case .spotlightOnOptionSpace:
            return "Scout: ⌘ + Space · Spotlight: ⌥ + Space"
        case .spotlightOwnsCmdSpace:
            return "Scout: ⌥ + Space · Spotlight: ⌘ + Space"
        case .availableForScout:
            if settings.replaceSpotlightCmdSpace {
                return settings.enableOptionSpaceFallback
                    ? "Scout: ⌘ + Space / ⌥ + Space · Spotlight: disabled"
                    : "Scout: ⌘ + Space · Spotlight: disabled"
            }
            return "Scout: ⌥ + Space · Spotlight: disabled / custom"
        }
    }

    private var shortcutStatusColor: Color {
        switch viewModel.spotlightState {
        case .spotlightOnOptionSpace, .availableForScout:
            return .green
        case .spotlightOwnsCmdSpace:
            return .secondary
        }
    }

    var body: some View {
        Form {
            Section("Shortcuts") {
                VStack(alignment: .leading, spacing: 3) {
                    Toggle("Use ⌘ + Space for Scout", isOn: replaceSpotlightBinding)
                    Text("Swaps ⌘ + Space with Spotlight cleanly and restores Spotlight when turned off.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if settings.replaceSpotlightCmdSpace {
                    VStack(alignment: .leading, spacing: 3) {
                        Toggle("Move Spotlight to ⌥ + Space", isOn: rebindSpotlightBinding)
                        Text("Keeps native Spotlight one chord away instead of disabling it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Toggle("Also bind ⌥ + Space for Scout", isOn: optionSpaceBinding)
                    .disabled(!settings.replaceSpotlightCmdSpace || settings.rebindSpotlightToOptionSpace)

                Toggle("Restore Spotlight on ⌘ + Space when Scout quits", isOn: $settings.restoreSpotlightOnQuit)

                HStack(spacing: 8) {
                    Circle()
                        .fill(shortcutStatusColor)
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
