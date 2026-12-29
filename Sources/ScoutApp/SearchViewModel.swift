import AppKit
import Combine
import Foundation
import ScoutCore
import ServiceManagement

enum SearchHUDLayout {
    static let panelWidth: CGFloat = 660
    static let searchBarHeight: CGFloat = 58
    static let hairlineHeight: CGFloat = 1
    static let bannerHeight: CGFloat = 34
    static let rowHeight: CGFloat = 48
    static let snippetRowHeight: CGFloat = 64
    static let rowSpacing: CGFloat = 2
    static let listVerticalPadding: CGFloat = 6
    static let maxListHeight: CGFloat = 392
    static let emptyStateHeight: CGFloat = 72
    static let externalLauncherCardHeight: CGFloat = 88
    static let footerHeight: CGFloat = 28

    static func hasVisibleSnippet(_ match: SearchMatch) -> Bool {
        guard let snippet = match.snippet else { return false }
        return !snippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func rowHeight(for match: SearchMatch) -> CGFloat {
        hasVisibleSnippet(match) ? snippetRowHeight : rowHeight
    }
}

enum SearchHUDBanner: Equatable {
    case spotlight
    case fullDiskAccess
}

@MainActor
final class SearchViewModel: ObservableObject {
    @Published var query: String = "" {
        didSet {
            guard query != oldValue else { return }
            scheduleSearch(for: query)
        }
    }

    @Published var matches: [SearchMatch] = []
    private(set) var resultsQuery: String = ""
    @Published var selectedIndex: Int = 0
    @Published var elapsedMilliseconds: Double = 0
    @Published var totalIndexed: Int = 0
    @Published var vectorIndexed: Int = 0
    @Published var indexStatus: IndexStatus = .idle(totalItems: 0, vectorItems: 0)
    @Published var activeTab: SearchTab = .scout
    @Published private(set) var availableTabs: [SearchTab] = [.scout, .spotlight]
    @Published private(set) var isSearchingSpotlight: Bool = false
    @Published var spotlightState: SpotlightShortcutState = .spotlightOwnsCmdSpace
    @Published var inaccessibleRoots: [String] = []
    @Published var dismissedSpotlightBanner: Bool = false
    @Published var dismissedAccessBanner: Bool = false
    @Published var toastMessage: String?
    @Published var focusRequestToken: Int = 0
    @Published var launchAtLoginEnabled: Bool = false
    @Published var settingsErrorMessage: String?

    let engine: SearchEngine
    let settings: ScoutSettings
    let iconCache: IconCache
    private let spotlightSource: SpotlightSearchSource
    private let systemSettingsSource: SystemSettingsSearchSource
    private let openURL: (URL) -> Bool
    private let revealURLs: ([URL]) -> Void
    private let copyText: (String) -> Void

    var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    var onHidePanel: (() -> Void)?
    var onSelectionChanged: ((URL?) -> Void)?
    var onDesiredHeightChanged: ((CGFloat) -> Void)?
    var onHotkeysChanged: (() -> Void)?
    var onFocusSearchField: ((Bool) -> Void)?

    private var searchTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var reindexTask: Task<Void, Never>?
    private var hotkeyTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private let statusSequence = StatusSequence()
    private var latestStatusSequence: UInt64 = 0
    private var hasStarted = false
    private var hasSeededInitialResults = false

    private final class StatusSequence: @unchecked Sendable {
        private let lock = NSLock()
        private var current: UInt64 = 0

        func next() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            current &+= 1
            return current
        }
    }

    init(
        engine: SearchEngine,
        settings: ScoutSettings? = nil,
        iconCache: IconCache? = nil,
        spotlightSource: SpotlightSearchSource = SpotlightSearchSource(),
        systemSettingsSource: SystemSettingsSearchSource? = nil,
        openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
        revealURLs: @escaping ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) },
        copyText: @escaping (String) -> Void = {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString($0, forType: .string)
        }
    ) {
        self.engine = engine
        self.settings = settings ?? ScoutSettings()
        self.iconCache = iconCache ?? IconCache()
        self.spotlightSource = spotlightSource
        self.systemSettingsSource = systemSettingsSource
            ?? engine.systemSettingsSource
            ?? SystemSettingsSearchSource(database: engine.database)
        self.openURL = openURL
        self.revealURLs = revealURLs
        self.copyText = copyText
        self.availableTabs = ExternalLauncherHelper.availableTabs()
        self.spotlightState = SpotlightHotkeyHelper.currentState()
        self.launchAtLoginEnabled = Bundle.main.bundleURL.pathExtension == "app"
            && SMAppService.mainApp.status == .enabled
    }

    var selectedURL: URL? {
        guard !activeTab.isExternal, matches.indices.contains(selectedIndex) else {
            return nil
        }
        let match = matches[selectedIndex]
        guard match.matchSource != .systemSetting else {
            return nil
        }
        return URL(fileURLWithPath: match.item.path)
    }

    var activeBanner: SearchHUDBanner? {
        if spotlightState == .spotlightOwnsCmdSpace && !dismissedSpotlightBanner {
            return .spotlight
        }
        if !inaccessibleRoots.isEmpty && !dismissedAccessBanner {
            return .fullDiskAccess
        }
        return nil
    }

    var desiredPanelHeight: CGFloat {
        var height = SearchHUDLayout.searchBarHeight
            + SearchHUDLayout.hairlineHeight
            + SearchHUDLayout.footerHeight
        if activeBanner != nil {
            height += SearchHUDLayout.hairlineHeight + SearchHUDLayout.bannerHeight
        }

        switch activeTab {
        case .external:
            height += SearchHUDLayout.hairlineHeight + SearchHUDLayout.externalLauncherCardHeight
        case .spotlight:
            if !matches.isEmpty {
                height += SearchHUDLayout.hairlineHeight + resultsListHeight
            } else {
                height += SearchHUDLayout.hairlineHeight + SearchHUDLayout.emptyStateHeight
            }
        case .scout:
            if !matches.isEmpty {
                height += SearchHUDLayout.hairlineHeight + resultsListHeight
            } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                height += SearchHUDLayout.hairlineHeight + SearchHUDLayout.emptyStateHeight
            }
        }

        return height
    }

    private var resultsListHeight: CGFloat {
        let rowsHeight = matches.reduce(CGFloat(0)) { partial, match in
            partial + SearchHUDLayout.rowHeight(for: match)
        }
        let gaps = CGFloat(max(0, matches.count - 1))
        let rawListHeight = rowsHeight
            + gaps * SearchHUDLayout.rowSpacing
            + SearchHUDLayout.listVerticalPadding * 2
        return min(rawListHeight, SearchHUDLayout.maxListHeight)
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        spotlightState = SpotlightHotkeyHelper.currentState()

        let statusSequence = self.statusSequence
        engine.setStatusHandler { [weak self] status in
            let sequence = statusSequence.next()
            Task { @MainActor [weak self] in
                self?.applyStatus(status, sequence: sequence)
            }
        }

        let engine = self.engine
        startTask = Task {
            await engine.start()
        }
    }

    func stop() {
        searchTask?.cancel()
        searchTask = nil
        startTask?.cancel()
        startTask = nil
        reindexTask?.cancel()
        reindexTask = nil
        hotkeyTask?.cancel()
        hotkeyTask = nil
        toastTask?.cancel()
        toastTask = nil
        engine.stop()
    }

    func prepareForShow() {
        spotlightState = SpotlightHotkeyHelper.currentState()
        availableTabs = ExternalLauncherHelper.availableTabs()
        focusRequestToken &+= 1
        let wasOnOtherTab = activeTab != .scout
        if wasOnOtherTab {
            searchTask?.cancel()
            searchTask = nil
            activeTab = .scout
            isSearchingSpotlight = false
            selectedIndex = 0
            matches = []
            resultsQuery = ""
            onSelectionChanged?(nil)
            scheduleSearch(for: query)
        } else if matches.isEmpty {
            scheduleSearch(for: query)
        }
        notifyDesiredHeight()
    }

    func selectTab(_ tab: SearchTab) {
        guard availableTabs.contains(tab) else { return }
        guard activeTab != tab else {
            onFocusSearchField?(false)
            return
        }

        searchTask?.cancel()
        searchTask = nil
        activeTab = tab
        selectedIndex = 0
        isSearchingSpotlight = false
        matches = []
        resultsQuery = ""
        onSelectionChanged?(nil)

        switch tab {
        case .external:
            notifyDesiredHeight()
        case .scout, .spotlight:
            scheduleSearch(for: query)
        }

        onFocusSearchField?(false)
    }

    func cycleTab(reverse: Bool = false) {
        guard availableTabs.count > 1 else { return }
        let currentIndex = availableTabs.firstIndex(of: activeTab) ?? 0
        let count = availableTabs.count
        let nextIndex = reverse ? (currentIndex - 1 + count) % count : (currentIndex + 1) % count
        selectTab(availableTabs[nextIndex])
    }

    func clearQuery() {
        query = ""
        onFocusSearchField?(false)
    }

    func moveSelection(delta: Int) {
        guard !matches.isEmpty else { return }
        let clamped = max(0, min(matches.count - 1, selectedIndex + delta))
        guard clamped != selectedIndex else { return }
        selectedIndex = clamped
        onSelectionChanged?(selectedURL)
    }

    func selectMatch(at index: Int) {
        guard matches.indices.contains(index), index != selectedIndex else { return }
        selectedIndex = index
        onSelectionChanged?(selectedURL)
    }

    func openMatch(at index: Int? = nil) {
        if case let .external(launcher) = activeTab {
            launchExternalLauncher(launcher)
            return
        }
        guard let target = resolveIndex(index) else { return }
        let match = matches[target]
        let opened: Bool
        if let rawURL = match.actionURL, let url = URL(string: rawURL) {
            opened = openURL(url)
        } else {
            opened = openURL(URL(fileURLWithPath: match.item.path))
        }
        if opened {
            engine.recordSelection(query: resultsQuery, match: match)
        }
        onHidePanel?()
    }

    func launchExternalLauncher(_ launcher: ExternalLauncher) {
        ExternalLauncherHelper.openLauncher(
            launcher,
            copyingQuery: query.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        onHidePanel?()
    }

    func openInFinderSpotlight() {
        ExternalLauncherHelper.openFinderSpotlight(
            query: query.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        onHidePanel?()
    }

    func revealInFinder(at index: Int? = nil) {
        guard let target = resolveIndex(index) else { return }
        let match = matches[target]
        if match.matchSource == .systemSetting {
            if let rawURL = match.actionURL, let url = URL(string: rawURL) {
                _ = openURL(url)
                onHidePanel?()
            }
            return
        }
        revealURLs([URL(fileURLWithPath: match.item.path)])
        onHidePanel?()
    }

    func copyPath(at index: Int? = nil) {
        guard let target = resolveIndex(index) else { return }
        let match = matches[target]
        engine.recordSelection(query: resultsQuery, match: match)
        if let rawURL = match.actionURL {
            copyText(rawURL)
            showToast("Copied settings URL")
        } else {
            copyText(match.item.path)
            showToast("Copied path")
        }
    }

    func setReplaceSpotlightCmdSpace(_ enabled: Bool) {
        if enabled {
            takeOverCmdSpace()
        } else {
            restoreSpotlightCmdSpace()
        }
    }

    func setOptionSpaceFallback(_ enabled: Bool) {
        settings.enableOptionSpaceFallback = enabled
        settingsErrorMessage = nil
        onHotkeysChanged?()
    }

    func refreshSettingsState() {
        spotlightState = SpotlightHotkeyHelper.currentState()
        launchAtLoginEnabled = isBundledApp && SMAppService.mainApp.status == .enabled
        settingsErrorMessage = nil
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard isBundledApp else {
            launchAtLoginEnabled = false
            return
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            settingsErrorMessage = nil
        } catch {
            settingsErrorMessage = error.localizedDescription
            showToast(error.localizedDescription, duration: 2.5)
        }
        launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
    }

    func performLaunchSpotlightTakeoverIfNeeded() {
        guard settings.replaceSpotlightCmdSpace else { return }
        guard SpotlightHotkeyHelper.currentState() == .spotlightOwnsCmdSpace else { return }

        hotkeyTask?.cancel()
        hotkeyTask = Task { @MainActor [weak self] in
            do {
                try await SpotlightHotkeyHelper.disableSpotlightCmdSpaceAsync()
                guard !Task.isCancelled, let self else { return }
                self.spotlightState = SpotlightHotkeyHelper.currentState()
                self.onHotkeysChanged?()
                self.notifyDesiredHeight()
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.spotlightState = .spotlightOwnsCmdSpace
                self.notifyDesiredHeight()
            }
        }
    }

    func takeOverCmdSpace() {
        settings.replaceSpotlightCmdSpace = true
        dismissedSpotlightBanner = false
        settingsErrorMessage = nil
        hotkeyTask?.cancel()
        hotkeyTask = Task { @MainActor [weak self] in
            do {
                try await SpotlightHotkeyHelper.disableSpotlightCmdSpaceAsync()
                guard !Task.isCancelled, let self else { return }
                self.spotlightState = SpotlightHotkeyHelper.currentState()
                self.onHotkeysChanged?()
                self.notifyDesiredHeight()
                self.showToast("⌘ + Space bound to Scout")
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.spotlightState = .spotlightOwnsCmdSpace
                self.settingsErrorMessage = error.localizedDescription
                self.onHotkeysChanged?()
                self.notifyDesiredHeight()
                self.showToast(error.localizedDescription, duration: 2.5)
            }
        }
    }

    func restoreSpotlightCmdSpace() {
        settings.replaceSpotlightCmdSpace = false
        settingsErrorMessage = nil
        onHotkeysChanged?()
        hotkeyTask?.cancel()
        hotkeyTask = Task { @MainActor [weak self] in
            do {
                try await SpotlightHotkeyHelper.restoreSpotlightCmdSpaceAsync()
                guard !Task.isCancelled, let self else { return }
                self.spotlightState = SpotlightHotkeyHelper.currentState()
                self.onHotkeysChanged?()
                self.notifyDesiredHeight()
                self.showToast("Spotlight restored on ⌘ + Space (use ⌥ + Space for Scout)", duration: 2.5)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.spotlightState = SpotlightHotkeyHelper.currentState()
                self.settingsErrorMessage = error.localizedDescription
                self.notifyDesiredHeight()
                self.showToast(error.localizedDescription, duration: 2.5)
            }
        }
    }

    func openKeyboardShortcutsSettings() {
        SpotlightHotkeyHelper.openKeyboardShortcutsSettings()
    }

    func openFullDiskAccessSettings() {
        SpotlightHotkeyHelper.openFullDiskAccessSettings()
    }

    func dismissSpotlightBannerAction() {
        dismissedSpotlightBanner = true
        notifyDesiredHeight()
        onFocusSearchField?(false)
    }

    func dismissAccessBannerAction() {
        dismissedAccessBanner = true
        notifyDesiredHeight()
        onFocusSearchField?(false)
    }

    func reindexNow() {
        reindexTask?.cancel()
        let engine = self.engine
        reindexTask = Task {
            await engine.reindexNow()
        }
    }

    func showToast(_ message: String, duration: TimeInterval = 1.2) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task { @MainActor [weak self] in
            let nanos = UInt64(max(0, duration) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    static func compactCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fk", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    // MARK: - Private helpers

    private func resolveIndex(_ index: Int?) -> Int? {
        let target = index ?? selectedIndex
        guard matches.indices.contains(target) else { return nil }
        return target
    }

    private func notifyDesiredHeight() {
        onDesiredHeightChanged?(desiredPanelHeight)
    }

    private func scheduleSearch(for rawQuery: String) {
        searchTask?.cancel()
        searchTask = nil

        switch activeTab {
        case .external:
            isSearchingSpotlight = false
            matches = []
            resultsQuery = ""
            selectedIndex = 0
            onSelectionChanged?(nil)
            notifyDesiredHeight()

        case .spotlight:
            let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                isSearchingSpotlight = false
                matches = []
                resultsQuery = ""
                selectedIndex = 0
                elapsedMilliseconds = 0
                onSelectionChanged?(nil)
                notifyDesiredHeight()
                return
            }

            isSearchingSpotlight = true
            matches = []
            resultsQuery = ""
            selectedIndex = 0
            onSelectionChanged?(nil)
            notifyDesiredHeight()

            let spotlightSource = self.spotlightSource
            let systemSettingsSource = self.systemSettingsSource
            searchTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled,
                      let self,
                      self.activeTab == .spotlight,
                      self.query == rawQuery
                else {
                    return
                }

                let clock = ContinuousClock()
                let start = clock.now
                let parsed = ParsedQuery(rawQuery)
                async let spotlightHits = spotlightSource.search(query: parsed, limit: 25)
                async let settingsHits = systemSettingsSource.search(query: parsed, limit: 25)
                let results = HybridRanker.merge(
                    sourceMatches: [await settingsHits, await spotlightHits],
                    limit: 25,
                    kindFilter: parsed.kindFilter
                )
                let duration = start.duration(to: clock.now)
                let elapsedMs = Double(duration.components.seconds) * 1_000.0
                    + Double(duration.components.attoseconds) / 1_000_000_000_000_000.0

                guard !Task.isCancelled,
                      self.activeTab == .spotlight,
                      self.query == rawQuery
                else {
                    return
                }

                self.matches = results
                self.resultsQuery = rawQuery
                self.selectedIndex = 0
                self.elapsedMilliseconds = elapsedMs
                self.isSearchingSpotlight = false
                self.onSelectionChanged?(self.selectedURL)
                self.notifyDesiredHeight()
            }

        case .scout:
            isSearchingSpotlight = false
            let engine = self.engine
            searchTask = Task { @MainActor [weak self] in
                let response = await engine.search(rawQuery, limit: 25)
                guard !Task.isCancelled,
                      let self,
                      self.activeTab == .scout,
                      self.query == rawQuery
                else {
                    return
                }
                self.matches = response.matches
                self.resultsQuery = rawQuery
                self.selectedIndex = 0
                self.elapsedMilliseconds = response.elapsedMilliseconds
                self.totalIndexed = response.totalIndexed
                self.vectorIndexed = response.vectorIndexed
                if !response.matches.isEmpty {
                    self.hasSeededInitialResults = true
                }
                self.onSelectionChanged?(self.selectedURL)
                self.notifyDesiredHeight()
            }
        }
    }

    private func applyStatus(_ status: IndexStatus, sequence: UInt64) {
        guard sequence > latestStatusSequence else {
            return
        }
        latestStatusSequence = sequence

        let previousBanner = activeBanner
        indexStatus = status

        var indexedNow = totalIndexed
        switch status {
        case let .idle(totalItems, vectorItems):
            totalIndexed = totalItems
            vectorIndexed = vectorItems
            indexedNow = totalItems
        case let .crawling(discovered):
            totalIndexed = discovered
            indexedNow = discovered
        case let .embedding(completed, _):
            vectorIndexed = max(vectorIndexed, completed)
        case let .watching(totalItems, vectorItems, inaccessible):
            totalIndexed = totalItems
            vectorIndexed = vectorItems
            inaccessibleRoots = inaccessible
            indexedNow = totalItems
        case .failed:
            break
        }

        if activeTab == .scout && !hasSeededInitialResults && indexedNow > 0 && matches.isEmpty && query.isEmpty {
            hasSeededInitialResults = true
            scheduleSearch(for: "")
        }

        if activeBanner != previousBanner {
            notifyDesiredHeight()
        }
    }
}
