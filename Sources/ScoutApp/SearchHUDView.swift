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
            case .raycast:
                hairline
                raycastHandoffCard
            case .spotlight:
                if !viewModel.matches.isEmpty {
                    hairline
                    resultsList
                } else {
                    hairline
                    spotlightEmptyState
                }
            case .scout:
                if !viewModel.matches.isEmpty {
                    hairline
                    resultsList
                } else if !viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    hairline
                    emptyState
                }
            }

            hairline
            footerBar
        }
        .frame(width: SearchHUDLayout.panelWidth)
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

            searchTabStrip

            if viewModel.activeTab == .scout {
                statusPill
            }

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
        }
        .padding(.horizontal, 18)
        .frame(height: SearchHUDLayout.searchBarHeight)
    }

    private var searchPlaceholder: String {
        switch viewModel.activeTab {
        case .scout:
            return "Search apps, files, & settings…"
        case .spotlight:
            return "Search Spotlight…"
        case .raycast:
            return "Type a query for Raycast…"
        }
    }

    private var searchTabStrip: some View {
        HStack(spacing: 2) {
            ForEach(viewModel.availableTabs, id: \.self) { tab in
                let isActive = viewModel.activeTab == tab
                Button {
                    viewModel.selectTab(tab)
                } label: {
                    Text(tab == .raycast ? "Raycast ↗" : tab.displayName)
                        .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? Color.primary : Color.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule()
                                .fill(isActive ? Color.accentColor.opacity(0.22) : Color.clear)
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    isActive ? Color.accentColor.opacity(0.32) : Color.clear,
                                    lineWidth: 0.5
                                )
                        )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel(tab == .raycast ? "Raycast" : tab.displayName)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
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
                Text("⌥Space opens Scout · Swap ⌘Space to move Spotlight to ⌥Space")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Button("Swap ⌘Space") {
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

    @ViewBuilder
    private var spotlightEmptyState: some View {
        let trimmed = viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
        Group {
            if viewModel.isSearchingSpotlight && viewModel.matches.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Searching Spotlight…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            } else if trimmed.isEmpty {
                Text("Type to search macOS Spotlight index (files, contents, Mail)")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            } else {
                Text("No Spotlight matches — press ⌘⇧F to search in Finder")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: SearchHUDLayout.emptyStateHeight)
    }

    private var raycastHandoffCard: some View {
        let trimmed = viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? "Open Raycast" : "Open Raycast with \"\(trimmed)\""
        let subtitle = trimmed.isEmpty
            ? "Hides Scout and opens Raycast."
            : "Hides Scout, opens Raycast, and copies your query for instant ⌘V."

        return HStack(spacing: 14) {
            Image(systemName: "arrow.up.forward.app.fill")
                .font(.system(size: 24))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 10)

            Button {
                viewModel.launchRaycastWithCurrentQuery()
            } label: {
                Text("↩ Open Raycast")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.accentColor))
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity)
        .frame(height: SearchHUDLayout.raycastCardHeight)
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
        if viewModel.activeTab == .raycast {
            return "Tab Switch  ·  ↩ Open Raycast  ·  Esc Hide"
        }
        return "Tab Switch  ·  ↩ Open  ·  ⌘↩ Finder  ·  ⌘⇧F Spotlight  ·  ⌘Y QuickLook"
    }

    private var footerRightText: String {
        let trimmed = viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)

        switch viewModel.activeTab {
        case .raycast:
            return "Raycast ↗"

        case .spotlight:
            if !trimmed.isEmpty {
                if viewModel.isSearchingSpotlight && viewModel.matches.isEmpty {
                    return "Searching… · mds"
                }
                let formattedMs = String(format: "%.1f ms", viewModel.elapsedMilliseconds)
                let count = viewModel.matches.count
                let hitLabel = count == 1 ? "1 hit" : "\(count) hits"
                return "\(hitLabel) · \(formattedMs) · mds"
            }
            return "Spotlight · mds"

        case .scout:
            if !trimmed.isEmpty {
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

    private var subtitleText: String {
        switch match.item.kind {
        case .systemSetting, .calculator:
            return match.item.parentName
        case .application, .folder, .file:
            return Self.abbreviatedParentPath(for: match.item.path)
        }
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

                Text(subtitleText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(
                        match.item.kind == .systemSetting || match.item.kind == .calculator
                            ? .tail
                            : .middle
                    )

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
            return "setting"
        case .calculator:
            return "calc"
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
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .font: NSFont.systemFont(ofSize: 18, weight: .regular),
                .foregroundColor: NSColor.placeholderTextColor,
            ]
        )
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

        if textField.stringValue != text {
            textField.stringValue = text
        }

        if textField.placeholderAttributedString?.string != placeholder {
            textField.placeholderAttributedString = NSAttributedString(
                string: placeholder,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 18, weight: .regular),
                    .foregroundColor: NSColor.placeholderTextColor,
                ]
            )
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

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchInputField
        var lastFocusToken: Int = -1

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
