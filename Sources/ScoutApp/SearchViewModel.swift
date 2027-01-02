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
    case updateAvailable(String)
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
    @Published private(set) var isSpotlightAccessibilityTrusted: Bool = false
    @Published private(set) var spotlightTriggerUnavailable: Bool = false
    @Published private(set) var hotkeyState: HotkeyCoordinatorState
    @Published var inaccessibleRoots: [String] = []
    @Published var dismissedSpotlightBanner: Bool = false
    @Published var dismissedAccessBanner: Bool = false
    @Published private(set) var availableUpdateVersion: String?
    @Published var toastMessage: String?
    @Published var focusRequestToken: Int = 0
    @Published var launchAtLoginEnabled: Bool = false
    @Published var settingsErrorMessage: String?

    var spotlightState: SpotlightHotKeyState {
        hotkeyState.spotlightState
    }

    var isCmdSpaceRegistered: Bool {
        hotkeyState.isPrimaryRegistered
    }

    var activeShortcutLabel: String {
        hotkeyState.activeShortcutLabel
    }

    let engine: SearchEngine
    let settings: ScoutSettings
    let hotkeyCoordinator: ScoutHotkeyCoordinator
    let iconCache: IconCache
    private let spotlightHandoff: any SpotlightHandoffPerforming
    private let availableTabsProvider: () -> [SearchTab]
    private let openURL: (URL) -> Bool
    private let revealURLs: ([URL]) -> Void
    private let copyText: (String) -> Void

    var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    var onHidePanel: (() -> Void)?
    var onSelectionChanged: ((URL?) -> Void)?
    var onDesiredHeightChanged: ((CGFloat) -> Void)?
    var onFocusSearchField: ((Bool) -> Void)?
    var onReviewUpdate: (() -> Void)?
    var onDeferUpdate: (() -> Void)?
    var onSkipUpdate: (() -> Void)?

    private var searchTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var reindexTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private let statusSequence = StatusSequence()
    private var latestStatusSequence: UInt64 = 0
    private var hasStarted = false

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
        hotkeyCoordinator: ScoutHotkeyCoordinator,
        iconCache: IconCache? = nil,
        spotlightHandoff: any SpotlightHandoffPerforming = MacOSSpotlightHandoff(),
        availableTabsProvider: @escaping () -> [SearchTab] = { ExternalLauncherHelper.availableTabs() },
        openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
        revealURLs: @escaping ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) },
        copyText: @escaping (String) -> Void = {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString($0, forType: .string)
        }
    ) {
        self.engine = engine
        let resolvedSettings = settings ?? ScoutSettings()
        self.settings = resolvedSettings
        self.hotkeyCoordinator = hotkeyCoordinator
        self.hotkeyState = hotkeyCoordinator.state
        self.iconCache = iconCache ?? IconCache()
        self.spotlightHandoff = spotlightHandoff
        self.availableTabsProvider = availableTabsProvider
        self.openURL = openURL
        self.revealURLs = revealURLs
        self.copyText = copyText
        self.availableTabs = availableTabsProvider()
        self.isSpotlightAccessibilityTrusted = spotlightHandoff.isAccessibilityTrusted
        self.launchAtLoginEnabled = Bundle.main.bundleURL.pathExtension == "app"
            && SMAppService.mainApp.status == .enabled

        hotkeyCoordinator.onStateChanged = { [weak self] updated in
            self?.hotkeyState = updated
            self?.settingsErrorMessage = updated.lastError
            self?.notifyDesiredHeight()
        }
    }

    var selectedURL: URL? {
        guard activeTab == .scout, matches.indices.contains(selectedIndex) else {
            return nil
        }
        let match = matches[selectedIndex]
        guard match.matchSource != .systemSetting else {
            return nil
        }
        return URL(fileURLWithPath: match.item.path)
    }

    var activeBanner: SearchHUDBanner? {
        if spotlightState == .enabledCmdSpace && !isCmdSpaceRegistered && !dismissedSpotlightBanner {
            return .spotlight
        }
        if !inaccessibleRoots.isEmpty && !dismissedAccessBanner {
            return .fullDiskAccess
        }
        if let availableUpdateVersion {
            return .updateAvailable(availableUpdateVersion)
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
        case .external, .spotlight:
            height += SearchHUDLayout.hairlineHeight + SearchHUDLayout.externalLauncherCardHeight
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
        hotkeyCoordinator.start()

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
        toastTask?.cancel()
        toastTask = nil
        engine.stop()
    }

    func prepareForShow() {
        hotkeyCoordinator.refreshState()
        availableTabs = availableTabsProvider()
        isSpotlightAccessibilityTrusted = spotlightHandoff.isAccessibilityTrusted
        spotlightTriggerUnavailable = false
        focusRequestToken &+= 1
        let wasOnOtherTab = activeTab != .scout
        if wasOnOtherTab {
            searchTask?.cancel()
            searchTask = nil
            activeTab = .scout
            resetResults()
            scheduleSearch(for: query)
        } else if matches.isEmpty {
            scheduleSearch(for: query)
        }
        notifyDesiredHeight()
    }

    func selectTab(_ tab: SearchTab, fromTabCycle: Bool = false) {
        guard availableTabs.contains(tab) else { return }
        if tab == .spotlight {
            isSpotlightAccessibilityTrusted = spotlightHandoff.isAccessibilityTrusted
            let canInstantSwitch = !fromTabCycle || availableTabs.count == 2
            if activeTab == .scout && canInstantSwitch && isSpotlightAccessibilityTrusted {
                if openRealSpotlight() {
                    return
                }
            }
        }
        guard activeTab != tab else {
            onFocusSearchField?(false)
            return
        }

        searchTask?.cancel()
        searchTask = nil
        activeTab = tab
        if tab != .spotlight {
            spotlightTriggerUnavailable = false
        }
        resetResults()

        switch tab {
        case .external, .spotlight:
            notifyDesiredHeight()
        case .scout:
            scheduleSearch(for: query)
        }

        onFocusSearchField?(false)
    }

    func cycleTab(reverse: Bool = false) {
        guard availableTabs.count > 1 else { return }
        let currentIndex = availableTabs.firstIndex(of: activeTab) ?? 0
        let count = availableTabs.count
        let nextIndex = reverse ? (currentIndex - 1 + count) % count : (currentIndex + 1) % count
        selectTab(availableTabs[nextIndex], fromTabCycle: true)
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
        switch activeTab {
        case let .external(launcher):
            launchExternalLauncher(launcher)
            return
        case .spotlight:
            if isSpotlightAccessibilityTrusted {
                _ = openRealSpotlight()
            } else {
                openSpotlightAccessibilitySettings()
            }
            return
        case .scout:
            break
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

    @discardableResult
    func openRealSpotlight() -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = spotlightHandoff.openRealSpotlight(query: trimmed) { [weak self] in
            self?.onHidePanel?()
        }
        switch result {
        case .openedRealSpotlight:
            spotlightTriggerUnavailable = false
            isSpotlightAccessibilityTrusted = true
            return true
        case .needsAccessibilityPermission:
            isSpotlightAccessibilityTrusted = false
            spotlightTriggerUnavailable = false
            showSpotlightHandoffCard()
            return false
        case .spotlightTriggerUnavailable:
            isSpotlightAccessibilityTrusted = spotlightHandoff.isAccessibilityTrusted
            spotlightTriggerUnavailable = true
            showSpotlightHandoffCard()
            return false
        }
    }

    func openSpotlightAccessibilitySettings() {
        spotlightHandoff.openAccessibilitySettings()
    }

    func openSpotlightMenuBarSettings() {
        spotlightHandoff.openMenuBarSettings()
    }

    func openInFinderSpotlight() {
        spotlightHandoff.openFinderSpotlight(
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

    func setCmdSpaceEnabled(_ enabled: Bool) {
        if enabled {
            takeOverCmdSpace()
        } else {
            restoreSpotlightCmdSpace()
        }
    }

    func setOptionSpaceFallback(_ enabled: Bool) {
        hotkeyCoordinator.setOptionSpaceFallback(enabled)
    }

    func refreshSettingsState() {
        hotkeyCoordinator.refreshState()
        launchAtLoginEnabled = isBundledApp && SMAppService.mainApp.status == .enabled
        settingsErrorMessage = hotkeyState.lastError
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
            settingsErrorMessage = hotkeyState.lastError
        } catch {
            settingsErrorMessage = error.localizedDescription
            showToast(error.localizedDescription, duration: 2.5)
        }
        launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
    }

    func takeOverCmdSpace() {
        dismissedSpotlightBanner = false
        let updated = hotkeyCoordinator.enableCmdSpace()
        if let error = updated.lastError {
            showToast(error, duration: 3.0)
        } else if updated.ownsSpotlightDisable {
            showToast("⌘ + Space bound to Scout (Spotlight disabled)")
        } else if updated.isPrimaryRegistered {
            showToast("⌘ + Space bound to Scout")
        }
    }

    func restoreSpotlightCmdSpace() {
        let updated = hotkeyCoordinator.disableCmdSpace()
        if let error = updated.lastError {
            showToast(error, duration: 3.0)
        } else if updated.spotlightState == .enabledCmdSpace {
            showToast("Spotlight restored on ⌘ + Space (use ⌥ + Space for Scout)", duration: 2.5)
        } else {
            showToast("Using ⌥ + Space for Scout", duration: 2.5)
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

    func setAvailableUpdateVersion(_ version: String?) {
        guard availableUpdateVersion != version else { return }
        let previousBanner = activeBanner
        availableUpdateVersion = version
        if activeBanner != previousBanner {
            notifyDesiredHeight()
        }
    }

    func reviewUpdateAction() {
        onReviewUpdate?()
    }

    func deferUpdateAction() {
        onDeferUpdate?()
        onFocusSearchField?(false)
    }

    func skipUpdateAction() {
        onSkipUpdate?()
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

    private func showSpotlightHandoffCard() {
        searchTask?.cancel()
        searchTask = nil
        activeTab = .spotlight
        resetResults()
        notifyDesiredHeight()
        onFocusSearchField?(false)
    }

    private func resetResults() {
        matches = []
        resultsQuery = ""
        selectedIndex = 0
        elapsedMilliseconds = 0
        onSelectionChanged?(nil)
    }

    private func scheduleSearch(for rawQuery: String) {
        searchTask?.cancel()
        searchTask = nil

        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if activeTab != .scout || trimmed.isEmpty {
            resetResults()
            notifyDesiredHeight()
            return
        }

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
            self.onSelectionChanged?(self.selectedURL)
            self.notifyDesiredHeight()
        }
    }

    private func applyStatus(_ status: IndexStatus, sequence: UInt64) {
        guard sequence > latestStatusSequence else {
            return
        }
        latestStatusSequence = sequence

        let previousBanner = activeBanner
        indexStatus = status

        switch status {
        case let .idle(totalItems, vectorItems):
            totalIndexed = totalItems
            vectorIndexed = vectorItems
        case let .crawling(discovered):
            totalIndexed = discovered
        case let .embedding(completed, _):
            vectorIndexed = max(vectorIndexed, completed)
        case let .watching(totalItems, vectorItems, inaccessible):
            totalIndexed = totalItems
            vectorIndexed = vectorItems
            inaccessibleRoots = inaccessible
        case .failed:
            break
        }

        if activeBanner != previousBanner {
            notifyDesiredHeight()
        }
    }
}
