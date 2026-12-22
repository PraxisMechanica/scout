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
    static let raycastCardHeight: CGFloat = 88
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
    @Published var selectedIndex: Int = 0
    @Published var elapsedMilliseconds: Double = 0
    @Published var activeTab: SearchTab = .scout
    @Published private(set) var availableTabs: [SearchTab] = [.scout, .spotlight]
    @Published private(set) var isSearchingSpotlight: Bool = false
    @Published var totalIndexed: Int = 0
    @Published var vectorIndexed: Int = 0
    @Published var indexStatus: IndexStatus = .idle(totalItems: 0, vectorItems: 0)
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
        spotlightSource: SpotlightSearchSource = SpotlightSearchSource()
    ) {
        self.engine = engine
        self.settings = settings ?? ScoutSettings()
        self.iconCache = iconCache ?? IconCache()
        self.spotlightSource = spotlightSource
        self.availableTabs = ExternalLauncherHelper.isRaycastInstalled ? [.scout, .spotlight, .raycast] : [.scout, .spotlight]
        self.spotlightState = SpotlightHotkeyHelper.currentState()
        self.launchAtLoginEnabled = Bundle.main.bundleURL.pathExtension == "app"
            && SMAppService.mainApp.status == .enabled
    }

    var selectedURL: URL? {
        guard matches.indices.contains(selectedIndex) else {
            return nil
        }
        let item = matches[selectedIndex].item
        if item.kind == .calculator || item.kind == .systemSetting {
            return nil
        }
        return URL(fileURLWithPath: item.path)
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
        case .raycast:
            height += SearchHUDLayout.hairlineHeight + SearchHUDLayout.raycastCardHeight
        case .spotlight:
            if !matches.isEmpty {
                let rowsHeight = matches.reduce(CGFloat(0)) { partial, match in
                    partial + SearchHUDLayout.rowHeight(for: match)
                }
                let gaps = CGFloat(max(0, matches.count - 1))
                let rawListHeight = rowsHeight
                    + gaps * SearchHUDLayout.rowSpacing
                    + SearchHUDLayout.listVerticalPadding * 2
                height += SearchHUDLayout.hairlineHeight + min(rawListHeight, SearchHUDLayout.maxListHeight)
            } else {
                height += SearchHUDLayout.hairlineHeight + SearchHUDLayout.emptyStateHeight
            }
        case .scout:
            if !matches.isEmpty {
                let rowsHeight = matches.reduce(CGFloat(0)) { partial, match in
                    partial + SearchHUDLayout.rowHeight(for: match)
                }
                let gaps = CGFloat(max(0, matches.count - 1))
                let rawListHeight = rowsHeight
                    + gaps * SearchHUDLayout.rowSpacing
                    + SearchHUDLayout.listVerticalPadding * 2
                height += SearchHUDLayout.hairlineHeight + min(rawListHeight, SearchHUDLayout.maxListHeight)
            } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                height += SearchHUDLayout.hairlineHeight + SearchHUDLayout.emptyStateHeight
            }
        }

        return height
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
        let previousTab = activeTab
        spotlightState = SpotlightHotkeyHelper.currentState()
        refreshAvailableTabs()
        activeTab = .scout
        isSearchingSpotlight = false
        focusRequestToken &+= 1
        if previousTab != .scout || matches.isEmpty {
            scheduleSearch(for: query)
        }
        notifyDesiredHeight()
    }

    func selectTab(_ tab: SearchTab) {
        guard availableTabs.contains(tab) else { return }
        guard tab != activeTab else {
            onFocusSearchField?(false)
            return
        }

        searchTask?.cancel()
        searchTask = nil
        activeTab = tab
        selectedIndex = 0

        if tab == .raycast {
            matches = []
            elapsedMilliseconds = 0
            isSearchingSpotlight = false
            onSelectionChanged?(nil)
            notifyDesiredHeight()
            onFocusSearchField?(false)
        } else {
            if tab == .spotlight {
                matches = []
                elapsedMilliseconds = 0
                onSelectionChanged?(nil)
            } else {
                isSearchingSpotlight = false
            }
            onFocusSearchField?(false)
            scheduleSearch(for: query)
        }
    }

    func cycleTab(reverse: Bool = false) {
        guard availableTabs.count > 1 else { return }
        let currentIndex = availableTabs.firstIndex(of: activeTab) ?? 0
        let step = reverse ? -1 : 1
        let nextIndex = (currentIndex + step + availableTabs.count) % availableTabs.count
        selectTab(availableTabs[nextIndex])
    }

    func launchRaycastWithCurrentQuery() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        ExternalLauncherHelper.openRaycast(copyingQuery: trimmed)
        onHidePanel?()
    }

    func openInFinderSpotlight() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        ExternalLauncherHelper.openFinderSpotlight(query: trimmed)
        onHidePanel?()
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
        if activeTab == .raycast {
            launchRaycastWithCurrentQuery()
            return
        }
        guard let target = resolveIndex(index) else { return }
        let match = matches[target]
        if let copyValue = match.copyValue {
            copyToPasteboard(copyValue)
            showToast("Copied \(copyValue)")
            return
        }
        if let urlString = match.actionURL, let url = URL(string: urlString) {
            engine.recordSelection(query: query, item: match.item)
            NSWorkspace.shared.open(url)
            onHidePanel?()
            return
        }
        engine.recordSelection(query: query, item: match.item)
        NSWorkspace.shared.open(URL(fileURLWithPath: match.item.path))
        onHidePanel?()
    }

    func revealInFinder(at index: Int? = nil) {
        guard let target = resolveIndex(index) else { return }
        let match = matches[target]
        if match.item.kind == .calculator {
            copyPath(at: target)
            return
        }
        if match.item.kind == .systemSetting,
           let urlString = match.actionURL,
           let url = URL(string: urlString)
        {
            engine.recordSelection(query: query, item: match.item)
            NSWorkspace.shared.open(url)
            onHidePanel?()
            return
        }
        engine.recordSelection(query: query, item: match.item)
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: match.item.path)])
        onHidePanel?()
    }

    func copyPath(at index: Int? = nil) {
        guard let target = resolveIndex(index) else { return }
        let match = matches[target]
        if let copyValue = match.copyValue {
            copyToPasteboard(copyValue)
            showToast("Copied \(copyValue)")
        } else if let urlString = match.actionURL {
            copyToPasteboard(urlString)
            showToast("Copied settings URL")
        } else {
            copyToPasteboard(match.item.path)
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

    func setRebindSpotlightToOptionSpace(_ enabled: Bool) {
        settings.rebindSpotlightToOptionSpace = enabled
        settingsErrorMessage = nil
        if settings.replaceSpotlightCmdSpace {
            onHotkeysChanged?()
            takeOverCmdSpace()
        } else {
            onHotkeysChanged?()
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

        let shouldRebindToOption = settings.rebindSpotlightToOptionSpace
        hotkeyTask?.cancel()
        hotkeyTask = Task { @MainActor [weak self] in
            do {
                if shouldRebindToOption {
                    try await SpotlightHotkeyHelper.swapSpotlightToOptionSpaceAsync()
                } else {
                    try await SpotlightHotkeyHelper.disableSpotlightCmdSpaceAsync()
                }
                guard !Task.isCancelled, let self else { return }
                self.spotlightState = SpotlightHotkeyHelper.currentState()
                self.onHotkeysChanged?()
                self.notifyDesiredHeight()
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.spotlightState = SpotlightHotkeyHelper.currentState()
                self.notifyDesiredHeight()
            }
        }
    }

    func takeOverCmdSpace() {
        settings.replaceSpotlightCmdSpace = true
        dismissedSpotlightBanner = false
        settingsErrorMessage = nil
        let shouldRebindToOption = settings.rebindSpotlightToOptionSpace
        if shouldRebindToOption {
            onHotkeysChanged?()
        }
        hotkeyTask?.cancel()
        hotkeyTask = Task { @MainActor [weak self] in
            do {
                if shouldRebindToOption {
                    try await SpotlightHotkeyHelper.swapSpotlightToOptionSpaceAsync()
                } else {
                    try await SpotlightHotkeyHelper.disableSpotlightCmdSpaceAsync()
                }
                guard !Task.isCancelled, let self else { return }
                self.spotlightState = SpotlightHotkeyHelper.currentState()
                self.onHotkeysChanged?()
                self.notifyDesiredHeight()
                let toast = shouldRebindToOption
                    ? "⌘Space → Scout · ⌥Space → Spotlight"
                    : "⌘ + Space bound to Scout"
                self.showToast(toast, duration: 2.0)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.spotlightState = SpotlightHotkeyHelper.currentState()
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
                self.showToast("⌘Space → Spotlight · ⌥Space → Scout", duration: 2.5)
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

    private func refreshAvailableTabs() {
        availableTabs = ExternalLauncherHelper.isRaycastInstalled
            ? [.scout, .spotlight, .raycast]
            : [.scout, .spotlight]
    }

    private func copyToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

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
        case .raycast:
            isSearchingSpotlight = false
            matches = []
            selectedIndex = 0
            notifyDesiredHeight()

        case .spotlight:
            let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                matches = []
                selectedIndex = 0
                elapsedMilliseconds = 0
                isSearchingSpotlight = false
                onSelectionChanged?(nil)
                notifyDesiredHeight()
                return
            }

            isSearchingSpotlight = true
            notifyDesiredHeight()
            let spotlightSource = self.spotlightSource
            searchTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled,
                      let self,
                      self.activeTab == .spotlight,
                      self.query == rawQuery
                else {
                    return
                }

                let clock = ContinuousClock()
                let start = clock.now
                let results = await spotlightSource.search(query: ParsedQuery(rawQuery), limit: 25)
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
                self.elapsedMilliseconds = elapsedMs
                self.isSearchingSpotlight = false
                self.selectedIndex = 0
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
