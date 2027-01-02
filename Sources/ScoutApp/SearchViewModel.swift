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
    let activeTab: SearchTab = .scout
    @Published private(set) var availableTabs: [SearchTab] = [.scout, .spotlight]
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
    private let openExternalLauncher: (ExternalLauncher, String) -> Void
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
        openExternalLauncher: @escaping (ExternalLauncher, String) -> Void = {
            ExternalLauncherHelper.openLauncher($0, copyingQuery: $1)
        },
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
        self.openExternalLauncher = openExternalLauncher
        self.openURL = openURL
        self.revealURLs = revealURLs
        self.copyText = copyText
        self.availableTabs = availableTabsProvider()
        self.launchAtLoginEnabled = Bundle.main.bundleURL.pathExtension == "app"
            && SMAppService.mainApp.status == .enabled

        hotkeyCoordinator.onStateChanged = { [weak self] updated in
            self?.hotkeyState = updated
            self?.settingsErrorMessage = updated.lastError
            self?.notifyDesiredHeight()
        }
    }

    var selectedURL: URL? {
        guard matches.indices.contains(selectedIndex) else {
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

        if !matches.isEmpty {
            height += SearchHUDLayout.hairlineHeight + resultsListHeight
        } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            height += SearchHUDLayout.hairlineHeight + SearchHUDLayout.emptyStateHeight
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
        focusRequestToken &+= 1
        if matches.isEmpty {
            scheduleSearch(for: query)
        }
        notifyDesiredHeight()
    }

    func selectTab(_ tab: SearchTab) {
        guard availableTabs.contains(tab) else { return }
        switch tab {
        case .scout:
            onFocusSearchField?(false)
        case .spotlight:
            launchRealSpotlight()
        case let .external(launcher):
            launchExternalLauncher(launcher)
        }
    }

    func cycleTab() {
        selectTab(.spotlight)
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

    private func launchRealSpotlight() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard spotlightHandoff.isAccessibilityTrusted else {
            spotlightHandoff.requestAccessibilityAccess()
            showToast("Enable Accessibility for Scout to open Spotlight directly", duration: 2.5)
            onHidePanel?()
            return
        }

        let result = spotlightHandoff.openRealSpotlight(query: trimmed) { [weak self] in
            self?.onHidePanel?()
        }
        switch result {
        case .openedRealSpotlight:
            return
        case .needsAccessibilityPermission:
            spotlightHandoff.requestAccessibilityAccess()
            showToast("Enable Accessibility for Scout to open Spotlight directly", duration: 2.5)
            onHidePanel?()
        case .spotlightTriggerUnavailable:
            spotlightHandoff.openFinderSpotlight(query: trimmed)
            showToast("Opened Finder Spotlight (show Spotlight in Menu Bar for HUD)", duration: 2.5)
            onHidePanel?()
        }
    }

    private func launchExternalLauncher(_ launcher: ExternalLauncher) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        onHidePanel?()
        openExternalLauncher(launcher, trimmed)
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
        if trimmed.isEmpty {
            resetResults()
            notifyDesiredHeight()
            return
        }

        let engine = self.engine
        searchTask = Task { @MainActor [weak self] in
            let response = await engine.search(rawQuery, limit: 25)
            guard !Task.isCancelled,
                  let self,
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
