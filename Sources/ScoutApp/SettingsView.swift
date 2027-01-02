import SwiftUI

struct SettingsView: View {
    @ObservedObject var viewModel: SearchViewModel
    @ObservedObject var settings: ScoutSettings
    @ObservedObject var updater: AppUpdaterController
    var onOpenUpdatePrompt: () -> Void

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

    private var isUpdateFailure: Bool {
        if case .failed = updater.state {
            return true
        }
        return false
    }

    private var autoUpdateCaption: String {
        if !updater.automaticallyInstallUpdates {
            return "Off: prompts you in Scout when a new release is available so you can affirm or decline."
        }
        if updater.canAutoInstallSilently {
            return "On: silently installs in place when idle; permissions are preserved."
        }
        if !updater.isBundledApp {
            return "On: requires running Scout from a .app bundle to install updates silently."
        }
        return "On: stable signing is required for silent auto-install so permissions are not reset."
    }

    private var updaterVersionHeadline: String {
        "v\(updater.currentVersion.description) · \(updater.statusText)"
    }

    private var updaterLastCheckedText: String? {
        switch updater.state {
        case .available, .upToDate:
            return updater.lastCheckedText
        default:
            return nil
        }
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

            Section("Updates") {
                VStack(alignment: .leading, spacing: 3) {
                    Toggle("Automatically install updates", isOn: $updater.automaticallyInstallUpdates)
                    Text(autoUpdateCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Circle()
                        .fill(updater.signingInfo.preservesPermissionsAcrossUpdates ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(updater.signingInfo.displayLabel)
                        .font(.caption)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    if updater.signingInfo.preservesPermissionsAcrossUpdates {
                        Text("Permissions preserved")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 8) {
                    if updater.isBusy {
                        ProgressView()
                            .controlSize(.small)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(updaterVersionHeadline)
                            .font(.caption)
                            .foregroundStyle(isUpdateFailure ? .red : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let checked = updaterLastCheckedText {
                            Text(checked)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)

                    if let release = updater.availableRelease {
                        Button("Review v\(release.version.description)…") {
                            onOpenUpdatePrompt()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    Button(updater.isBusy ? updater.checkButtonTitle : "Check Now") {
                        updater.checkForUpdates(userInitiated: true)
                    }
                    .controlSize(.small)
                    .disabled(updater.isBusy)
                }

                if let skipped = updater.skippedVersion {
                    HStack(spacing: 8) {
                        Text("Skipped v\(skipped)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Button("Reset") {
                            updater.resetSkippedVersion()
                        }
                        .controlSize(.small)
                    }
                }

                if updater.availableRelease != nil && !updater.isBundledApp {
                    Text("Install Scout.app to update in place.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
