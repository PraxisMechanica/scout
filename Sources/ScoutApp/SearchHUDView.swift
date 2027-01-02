import AppKit
import ScoutCore
import SwiftUI

struct SearchHUDView: View {
    @ObservedObject var viewModel: SearchViewModel
    var onRegisterSearchField: ((NSTextField) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            searchBar

            if let banner = viewModel.activeBanner {
                hairline
                bannerView(banner)
            }

            switch viewModel.activeTab {
            case let .external(launcher):
                hairline
                externalLauncherCard(launcher)
            case .spotlight:
                hairline
                spotlightHandoffCard
            case .scout:
                if !viewModel.matches.isEmpty {
                    hairline
                    resultsList
                } else if !trimmedQuery.isEmpty {
                    hairline
                    emptyState
                }
            }

            hairline
            footerBar
        }
        .frame(width: SearchHUDLayout.panelWidth)
    }

    private var trimmedQuery: String {
        viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchPlaceholder: String {
        switch viewModel.activeTab {
        case .scout:
            return "Search apps & files…"
        case .spotlight:
            return "Type query for Spotlight…"
        case let .external(launcher):
            return "Type query for \(launcher.displayName)…"
        }
    }

    // MARK: - Search Bar

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(.secondary)

            SearchInputField(
                text: $viewModel.query,
                placeholder: searchPlaceholder,
                focusRequestToken: viewModel.focusRequestToken,
                onRegisterField: onRegisterSearchField
            )
            .frame(maxWidth: .infinity)

            if !viewModel.query.isEmpty {
                Button {
                    viewModel.clearQuery()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }

            if viewModel.activeTab == .scout {
                statusPill
            }

            tabStrip
        }
        .padding(.horizontal, 18)
        .frame(height: SearchHUDLayout.searchBarHeight)
    }

    @ViewBuilder
    private var tabStrip: some View {
        let strip = HStack(spacing: 2) {
            ForEach(viewModel.availableTabs) { tab in
                let isActive = viewModel.activeTab == tab
                let label = tab == .scout ? tab.displayName : "\(tab.displayName) ↗"
                Button {
                    viewModel.selectTab(tab)
                } label: {
                    Text(label)
                        .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isActive ? Color.primary.opacity(0.14) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )

        if viewModel.availableTabs.count > 3 {
            ScrollView(.horizontal, showsIndicators: false) {
                strip
            }
            .frame(maxWidth: 280)
        } else {
            strip
        }
    }

    @ViewBuilder
    private var statusPill: some View {
        switch viewModel.indexStatus {
        case let .crawling(discovered):
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                if discovered > 0 {
                    Text(SearchViewModel.compactCount(discovered))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        case let .embedding(completed, total):
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                Text("\(completed)/\(total)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        case let .failed(message):
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
                .help(message)
        case .idle, .watching:
            if viewModel.totalIndexed > 0 {
                Text(SearchViewModel.compactCount(viewModel.totalIndexed))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
        }
    }

    // MARK: - Optional Banner

    @ViewBuilder
    private func bannerView(_ banner: SearchHUDBanner) -> some View {
        HStack(spacing: 8) {
            switch banner {
            case .spotlight:
                Image(systemName: "command")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(viewModel.hotkeyState.isFallbackRegistered
                    ? "Press ⌥Space anytime, or click Use ⌘Space to replace Spotlight"
                    : "Click Use ⌘Space to replace Spotlight")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Button("Use ⌘Space") {
                    viewModel.takeOverCmdSpace()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)

                Button("Settings") {
                    viewModel.openKeyboardShortcutsSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button {
                    viewModel.dismissSpotlightBannerAction()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Dismiss")

            case .fullDiskAccess:
                Image(systemName: "lock.shield")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("Some folders need Full Disk Access")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Button("Open Settings") {
                    viewModel.openFullDiskAccessSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button {
                    viewModel.dismissAccessBannerAction()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Dismiss")

            case let .updateAvailable(version):
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                (
                    Text("Scout ")
                    + Text("v\(version)").fontWeight(.semibold)
                    + Text(" is available · updates in place")
                )
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Button("Review…") {
                    viewModel.reviewUpdateAction()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)

                Button("Later") {
                    viewModel.deferUpdateAction()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button {
                    viewModel.skipUpdateAction()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Skip v\(version)")
            }
        }
        .padding(.horizontal, 18)
        .frame(height: SearchHUDLayout.bannerHeight)
        .background(Color.primary.opacity(0.03))
    }

    // MARK: - Results List

    private var resultsList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                let entries = Array(viewModel.matches.enumerated()).map { index, match in
                    IndexedSearchMatch(
                        rowID: "\(index):\(match.id)",
                        index: index,
                        match: match
                    )
                }
                LazyVStack(spacing: SearchHUDLayout.rowSpacing) {
                    ForEach(entries) { entry in
                        SearchResultRow(
                            match: entry.match,
                            index: entry.index,
                            isSelected: entry.index == viewModel.selectedIndex,
                            icon: viewModel.iconCache.icon(for: entry.match.item)
                        )
                        .id(entry.rowID)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            viewModel.selectMatch(at: entry.index)
                        }
                        .simultaneousGesture(
                            TapGesture(count: 2).onEnded {
                                viewModel.openMatch(at: entry.index)
                            }
                        )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, SearchHUDLayout.listVerticalPadding)
            }
            .frame(maxHeight: SearchHUDLayout.maxListHeight)
            .onChange(of: viewModel.selectedIndex) { _, newIndex in
                guard viewModel.matches.indices.contains(newIndex) else { return }
                let rowID = "\(newIndex):\(viewModel.matches[newIndex].id)"
                proxy.scrollTo(rowID)
            }
        }
    }

    private var emptyState: some View {
        Text("No matching files or apps")
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: SearchHUDLayout.emptyStateHeight)
    }

    private var spotlightHandoffCard: some View {
        let queryText = trimmedQuery
        let needsAccess = !viewModel.isSpotlightAccessibilityTrusted
        let triggerUnavailable = !needsAccess && viewModel.spotlightTriggerUnavailable

        let title: String
        let subtitle: String
        if needsAccess {
            title = "Switch to real macOS Spotlight"
            subtitle = "Grant Accessibility access once so Scout can open native Spotlight directly."
        } else if triggerUnavailable {
            title = "Spotlight menu bar icon or shortcut needed"
            subtitle = "Enable Spotlight in Menu Bar settings or assign a secondary Spotlight shortcut."
        } else {
            title = queryText.isEmpty
                ? "Open Spotlight"
                : "Open Spotlight with \"\(queryText)\""
            subtitle = queryText.isEmpty
                ? "Hides Scout and opens real macOS Spotlight."
                : "Hides Scout, opens real macOS Spotlight, and transfers your query."
        }

        return HStack(spacing: 14) {
            if FileManager.default.fileExists(atPath: MacOSSpotlightHandoff.spotlightAppPath) {
                Image(nsImage: viewModel.iconCache.icon(forPath: MacOSSpotlightHandoff.spotlightAppPath))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 40, height: 40)
            } else {
                Image(systemName: "magnifyingglass.circle.fill")
                    .font(.system(size: 32, weight: .regular))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 40, height: 40)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 10)

            if needsAccess {
                HStack(spacing: 6) {
                    Button {
                        viewModel.openSpotlightAccessibilitySettings()
                    } label: {
                        Text("Grant Accessibility…")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.accentColor))
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)

                    Button {
                        viewModel.openInFinderSpotlight()
                    } label: {
                        Text("Finder Search ⌘⇧F")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.primary.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                }
            } else if triggerUnavailable {
                HStack(spacing: 6) {
                    Button {
                        viewModel.openSpotlightMenuBarSettings()
                    } label: {
                        Text("Menu Bar Settings…")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.accentColor))
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)

                    Button {
                        viewModel.openInFinderSpotlight()
                    } label: {
                        Text("Finder Search ⌘⇧F")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.primary.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                }
            } else {
                Button {
                    viewModel.openRealSpotlight()
                } label: {
                    Text("Open Spotlight ↩")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.accentColor))
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity)
        .frame(height: SearchHUDLayout.externalLauncherCardHeight)
    }

    private func externalLauncherCard(_ launcher: ExternalLauncher) -> some View {
        let queryText = trimmedQuery
        let title = queryText.isEmpty
            ? "Open \(launcher.displayName)"
            : "Open \(launcher.displayName) with \"\(queryText)\""
        let subtitle = queryText.isEmpty
            ? "Hides Scout and opens \(launcher.displayName)."
            : "Hides Scout, opens \(launcher.displayName), and copies your query for instant ⌘V."

        return HStack(spacing: 14) {
            if let appURL = ExternalLauncherHelper.installedURL(for: launcher) {
                Image(nsImage: viewModel.iconCache.icon(forPath: appURL.path))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 40, height: 40)
            } else {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 10)

            Button {
                viewModel.launchExternalLauncher(launcher)
            } label: {
                Text("↩ Open \(launcher.displayName)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.accentColor))
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity)
        .frame(height: SearchHUDLayout.externalLauncherCardHeight)
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 12) {
            if let toast = viewModel.toastMessage {
                Text(toast)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            } else {
                Text(footerLeftText)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(footerRightText)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 18)
        .frame(height: SearchHUDLayout.footerHeight)
    }

    private var footerLeftText: String {
        switch viewModel.activeTab {
        case let .external(launcher):
            return "Tab Switch  ·  ↩ Open \(launcher.displayName)  ·  Esc Hide"
        case .spotlight:
            if !viewModel.isSpotlightAccessibilityTrusted {
                return "Tab Switch  ·  ↩ Grant Accessibility  ·  ⌘⇧F Finder  ·  Esc Hide"
            }
            if viewModel.spotlightTriggerUnavailable {
                return "Tab Switch  ·  ↩ Retry Spotlight  ·  ⌘⇧F Finder  ·  Esc Hide"
            }
            return "Tab Switch  ·  ↩ Open Spotlight  ·  ⌘⇧F Finder  ·  Esc Hide"
        case .scout:
            break
        }
        let toggle = viewModel.activeShortcutLabel == "None" ? "No Shortcut" : "\(viewModel.activeShortcutLabel) Toggle"
        if viewModel.matches.indices.contains(viewModel.selectedIndex),
           viewModel.matches[viewModel.selectedIndex].matchSource == .systemSetting
        {
            return "\(toggle)  ·  Tab Switch  ·  ↩ Open  ·  ⌥↩ Copy URL  ·  Esc Hide"
        }
        return "\(toggle)  ·  Tab Switch  ·  ↩ Open  ·  ⌘↩ Finder  ·  ⌘⇧F Spotlight  ·  ⌘Y QuickLook"
    }

    private var footerRightText: String {
        if case let .external(launcher) = viewModel.activeTab {
            return "\(launcher.displayName) ↗"
        }

        if viewModel.activeTab == .spotlight {
            return "Spotlight ↗"
        }

        if !trimmedQuery.isEmpty {
            let formattedMs = String(format: "%.1f ms", viewModel.elapsedMilliseconds)
            let count = viewModel.matches.count
            let hitLabel = count == 1 ? "1 hit" : "\(count) hits"
            return "\(hitLabel) · \(formattedMs)"
        }

        switch viewModel.indexStatus {
        case let .crawling(discovered):
            return "Indexing \(SearchViewModel.compactCount(discovered))…"
        case let .embedding(completed, total):
            return "Embedding \(completed)/\(total)"
        case .failed:
            return "Index error"
        case let .watching(totalItems, _, _), let .idle(totalItems, _):
            return totalItems > 0 ? "Indexed \(SearchViewModel.compactCount(totalItems))" : "Ready"
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 1)
    }
}

// MARK: - Row

private struct IndexedSearchMatch: Identifiable {
    let rowID: String
    let index: Int
    let match: SearchMatch

    var id: String { rowID }
}

private struct SearchResultRow: View {
    let match: SearchMatch
    let index: Int
    let isSelected: Bool
    let icon: NSImage

    private var normalizedSnippet: String? {
        guard let raw = match.snippet else { return nil }
        let collapsed = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.isEmpty ? nil : collapsed
    }

    var body: some View {
        HStack(spacing: 11) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 1) {
                Text(Self.highlightedName(match.item.name, ranges: match.matchedRanges, isSelected: isSelected))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(
                    match.matchSource == .systemSetting
                        ? "System Settings"
                        : Self.abbreviatedParentPath(for: match.item.path)
                )
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let snippet = normalizedSnippet {
                    Text(snippet)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if let badge = Self.sourceBadgeTitle(match.matchSource) {
                    Text(badge)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                }

                if index < 9 {
                    Text("⌘\(index + 1)")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(isSelected ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                        .frame(minWidth: 22, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: SearchHUDLayout.rowHeight(for: match))
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor.opacity(0.28) : Color.clear,
                    lineWidth: 0.75
                )
        )
    }

    private static func sourceBadgeTitle(_ source: MatchSource) -> String? {
        switch source {
        case .semanticFilename:
            return "semantic"
        case .fileContent:
            return "content"
        case .systemSetting:
            return "settings"
        case .application, .filename:
            return nil
        }
    }

    private static func abbreviatedParentPath(for path: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        guard !parent.isEmpty else { return "/" }
        return (parent as NSString).abbreviatingWithTildeInPath
    }

    private static func highlightedName(
        _ name: String,
        ranges: [MatchedRange],
        isSelected: Bool
    ) -> AttributedString {
        let chars = Array(name)
        guard !chars.isEmpty else { return AttributedString() }

        var isHighlighted = Array(repeating: false, count: chars.count)
        for range in ranges {
            let lower = max(0, min(chars.count, range.lowerBound))
            let upper = max(lower, min(chars.count, range.upperBound))
            if lower < upper {
                for idx in lower..<upper {
                    isHighlighted[idx] = true
                }
            }
        }

        var result = AttributedString()
        var index = 0
        while index < chars.count {
            let flag = isHighlighted[index]
            var end = index + 1
            while end < chars.count && isHighlighted[end] == flag {
                end += 1
            }

            var segment = AttributedString(String(chars[index..<end]))
            segment.font = .system(size: 13.5, weight: flag ? .semibold : .regular)
            if flag {
                segment.foregroundColor = isSelected ? .primary : .accentColor
            } else {
                segment.foregroundColor = .primary
            }
            result.append(segment)
            index = end
        }
        return result
    }
}

// MARK: - AppKit Text Field Wrapper

private struct SearchInputField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusRequestToken: Int
    var onRegisterField: ((NSTextField) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 20, weight: .regular)
        field.textColor = .labelColor
        field.placeholderAttributedString = Self.makePlaceholder(placeholder)
        context.coordinator.lastPlaceholder = placeholder
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingHead
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.cell?.sendsActionOnEndEditing = false
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.stringValue = text
        onRegisterField?(field)
        return field
    }

    func updateNSView(_ textField: NSTextField, context: Context) {
        context.coordinator.parent = self
        onRegisterField?(textField)

        if context.coordinator.lastPlaceholder != placeholder {
            context.coordinator.lastPlaceholder = placeholder
            textField.placeholderAttributedString = Self.makePlaceholder(placeholder)
        }

        if textField.stringValue != text {
            textField.stringValue = text
        }

        if context.coordinator.lastFocusToken != focusRequestToken,
           let window = textField.window,
           window.isKeyWindow
        {
            context.coordinator.lastFocusToken = focusRequestToken
            if window.firstResponder !== textField && window.firstResponder !== textField.currentEditor() {
                window.makeFirstResponder(textField)
                if !textField.stringValue.isEmpty {
                    textField.currentEditor()?.selectAll(nil)
                }
            }
        }
    }

    private static func makePlaceholder(_ placeholder: String) -> NSAttributedString {
        NSAttributedString(
            string: placeholder,
            attributes: [
                .font: NSFont.systemFont(ofSize: 16.5, weight: .regular),
                .foregroundColor: NSColor.placeholderTextColor,
            ]
        )
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchInputField
        var lastFocusToken: Int = -1
        var lastPlaceholder: String?

        init(_ parent: SearchInputField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            let updated = field.stringValue
            if parent.text != updated {
                parent.text = updated
            }
        }
    }
}
