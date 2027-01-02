import AppKit
import ScoutCore
import SwiftUI

struct UpdatePromptView: View {
    @ObservedObject var updater: AppUpdaterController
    var onClose: () -> Void

    private var failureMessage: String? {
        if case .failed(let message) = updater.state {
            return message
        }
        return nil
    }

    private var installingStage: UpdateInstallStage? {
        if case .installing(let stage) = updater.state {
            return stage
        }
        return nil
    }

    private var subtitlePrimaryLine: String {
        if updater.signingInfo.preservesPermissionsAcrossUpdates {
            return "Current: v\(updater.currentVersion.description) · Updates in place without reinstalling"
        }
        let kind = updater.signingInfo == .unsigned ? "Unsigned" : "Ad-hoc signed"
        return "Current: v\(updater.currentVersion.description) · \(kind)"
    }

    private var subtitleSecondaryLine: String {
        if updater.signingInfo.preservesPermissionsAcrossUpdates {
            return "Permissions preserved"
        }
        return "Full Disk Access will need re-enabling after update"
    }

    private func stageLabel(for stage: UpdateInstallStage, release: ReleaseInfo) -> String {
        switch stage {
        case .downloading:
            "Downloading \(release.zipAssetName)…"
        case .verifying:
            "Verifying SHA-256 and signature…"
        case .installing:
            "Replacing Scout.app atomically…"
        case .relaunching:
            "Relaunching Scout…"
        }
    }

    var body: some View {
        Group {
            if let release = updater.availableRelease {
                promptBody(for: release)
            } else {
                upToDateBody
            }
        }
        .padding(20)
        .frame(width: 460, height: 320)
    }

    private func promptBody(for release: ReleaseInfo) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Scout v\(release.version.description) is ready to install")
                        .font(.headline)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(subtitlePrimaryLine)
                        Text(subtitleSecondaryLine)
                    }
                    .font(.caption)
                    .foregroundStyle(updater.signingInfo.preservesPermissionsAcrossUpdates ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let stage = installingStage {
                VStack(alignment: .leading, spacing: 8) {
                    Text(stageLabel(for: stage, release: release))
                        .font(.subheadline.weight(.medium))

                    ProgressView()
                        .progressViewStyle(.linear)

                    Text("Updates in place without a DMG or manual reinstall.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Spacer()
                        Button("Cancel") {
                            updater.cancelInstall()
                        }
                        .disabled(!updater.canCancelInstall)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("What's new in v\(release.version.description)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open on GitHub") {
                            updater.openReleaseNotes()
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }

                    ScrollView {
                        let notes = release.releaseNotes.trimmingCharacters(in: .whitespacesAndNewlines)
                        Text(notes.isEmpty ? "No release notes were provided for this version." : notes)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }

                if let error = failureMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Open on GitHub") {
                            updater.openReleaseNotes()
                        }
                        .controlSize(.small)
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.red.opacity(0.08))
                    )
                }

                if !updater.isBundledApp {
                    Text("Install Scout.app to update in place.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    Button("Skip This Version") {
                        updater.skipAvailableUpdate()
                        onClose()
                    }

                    Spacer()

                    Button("Not Now") {
                        updater.deferUpdate()
                        onClose()
                    }

                    Button(failureMessage == nil ? "Update & Relaunch" : "Retry") {
                        updater.installAvailableUpdate()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!updater.isBundledApp)
                }
            }
        }
    }

    private var upToDateBody: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 56, height: 56)
            Text("You're up to date")
                .font(.headline)
            Text("Scout v\(updater.currentVersion.description) is the latest version available.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            HStack {
                Spacer()
                Button("Close") {
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}
