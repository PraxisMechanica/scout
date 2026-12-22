import AppKit
import ScoutCore
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var engine: SearchEngine?
    private var settings: ScoutSettings?
    private var viewModel: SearchViewModel?
    private var panel: SearchPanel?
    private var settingsWindow: NSWindow?
    private var quickLook: QuickLookController?
    private var hotKeyManager: HotKeyManager?
    private var statusItem: NSStatusItem?
    private var keyMonitor: Any?
    private var appActivationObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()

        let createdEngine: SearchEngine
        do {
            createdEngine = try SearchEngine(
                config: .default(),
                extraSources: [SystemSettingsSearchSource(), CalculatorSearchSource()]
            )
        } catch {
            fputs("Scout failed to initialize SearchEngine: \(error)\n", stderr)
            NSApp.terminate(nil)
            return
        }

        let createdSettings = ScoutSettings()
        let createdViewModel = SearchViewModel(engine: createdEngine, settings: createdSettings)
        let createdQuickLook = QuickLookController()
        let createdPanel = SearchPanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: SearchHUDLayout.panelWidth,
                height: createdViewModel.desiredPanelHeight
            )
        )
        let createdHotKeyManager = HotKeyManager()

        createdPanel.quickLookController = createdQuickLook
        createdPanel.setRootView(
            SearchHUDView(
                viewModel: createdViewModel,
                onRegisterSearchField: { [weak createdPanel] field in
                    createdPanel?.searchTextField = field
                }
            )
        )
        createdPanel.shouldIgnoreResignKey = { [weak createdQuickLook] in
            createdQuickLook?.isPreviewVisible == true
        }
        createdPanel.onResignKey = { [weak self] in
            self?.hidePanel()
        }

        createdViewModel.onHidePanel = { [weak self] in
            self?.hidePanel()
        }
        createdViewModel.onSelectionChanged = { [weak createdQuickLook] url in
            createdQuickLook?.updatePreviewIfVisible(for: url)
        }
        createdViewModel.onDesiredHeightChanged = { [weak createdPanel] height in
            createdPanel?.updatePanelHeight(height)
        }
        createdViewModel.onHotkeysChanged = { [weak self] in
            self?.refreshHotkeys()
        }
        createdViewModel.onFocusSearchField = { [weak createdPanel] selectAll in
            createdPanel?.focusSearchField(selectAll: selectAll)
        }

        createdHotKeyManager.onTrigger = { [weak self] in
            self?.togglePanel()
        }
        createdHotKeyManager.registerPrimaryAndFallback(
            enablePrimary: createdSettings.replaceSpotlightCmdSpace,
            enableFallback: createdSettings.shouldBindOptionSpace
        )

        engine = createdEngine
        settings = createdSettings
        viewModel = createdViewModel
        quickLook = createdQuickLook
        panel = createdPanel
        hotKeyManager = createdHotKeyManager

        setupStatusItem()
        installKeyMonitor()
        installAppActivationObserver()
        createdViewModel.start()
        createdViewModel.performLaunchSpotlightTakeoverIfNeeded()
        if !createdSettings.hasShownFirstLaunchHUD && !CommandLine.arguments.contains("--smoke-check") {
            createdSettings.hasShownFirstLaunchHUD = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.showPanel()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let settings, settings.replaceSpotlightCmdSpace, settings.restoreSpotlightOnQuit {
            try? SpotlightHotkeyHelper.restoreSpotlightCmdSpace()
        }
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let observer = appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appActivationObserver = nil
        }
        hotKeyManager?.unregisterAll()
        quickLook?.closePreviewIfVisible()
        viewModel?.stop()
    }

    // MARK: - Panel Visibility

    @objc private func togglePanel() {
        guard let panel else { return }
        if panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        guard let panel, let viewModel else { return }
        viewModel.prepareForShow()
        panel.showOnActiveScreen(desiredHeight: viewModel.desiredPanelHeight)
    }

    private func hidePanel() {
        quickLook?.closePreviewIfVisible()
        panel?.hidePanel()
    }

    private func refreshHotkeys() {
        guard let settings else { return }
        hotKeyManager?.registerPrimaryAndFallback(
            enablePrimary: settings.replaceSpotlightCmdSpace,
            enableFallback: settings.shouldBindOptionSpace
        )
    }

    private func openSettingsWindow() {
        guard let viewModel, let settings else { return }
        hidePanel()
        viewModel.refreshSettingsState()

        if settingsWindow == nil {
            let hostingController = NSHostingController(
                rootView: SettingsView(viewModel: viewModel, settings: settings)
            )
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 410, height: 340),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.title = "Scout Settings"
            window.isReleasedWhenClosed = false
            window.contentViewController = hostingController
            window.setContentSize(NSSize(width: 410, height: 340))
            window.center()
            settingsWindow = window
        }

        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "Settings…",
            action: #selector(openSettingsFromMenu),
            keyEquivalent: ","
        ).target = self
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Quit Scout",
            action: #selector(quitScout),
            keyEquivalent: "q"
        ).target = self
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    private func installAppActivationObserver() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let activatedPID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .processIdentifier
            guard activatedPID != ownPID else {
                return
            }
            MainActor.assumeIsolated {
                guard let self, self.panel?.isVisible == true || self.quickLook?.isPreviewVisible == true else {
                    return
                }
                self.hidePanel()
            }
        }
    }

    // MARK: - Status Item & Menu

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let symbol = NSImage(
                systemSymbolName: "magnifyingglass",
                accessibilityDescription: "Scout"
            )
            symbol?.isTemplate = true
            button.image = symbol
        }

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()

        let spotlightState = SpotlightHotkeyHelper.currentState()
        if let viewModel {
            viewModel.spotlightState = spotlightState
        }

        let scoutOwnsCmdSpace = spotlightState == .spotlightOnOptionSpace
            || (spotlightState == .availableForScout && (settings?.replaceSpotlightCmdSpace ?? false))
        let openItem = NSMenuItem(
            title: scoutOwnsCmdSpace ? "Open Scout (⌘Space)" : "Open Scout (⌥Space)",
            action: #selector(openScoutFromMenu),
            keyEquivalent: " "
        )
        openItem.keyEquivalentModifierMask = scoutOwnsCmdSpace ? .command : .option
        openItem.target = self
        menu.addItem(openItem)

        let total = viewModel?.totalIndexed ?? 0
        let vectors = viewModel?.vectorIndexed ?? 0
        let statsItem = NSMenuItem(
            title: "Indexed: \(Self.formatCount(total)) files · \(Self.formatCount(vectors)) vectors",
            action: nil,
            keyEquivalent: ""
        )
        statsItem.isEnabled = false
        menu.addItem(statsItem)

        let reindexItem = NSMenuItem(
            title: "Reindex Now",
            action: #selector(reindexFromMenu),
            keyEquivalent: ""
        )
        reindexItem.target = self
        menu.addItem(reindexItem)

        menu.addItem(.separator())

        let replaceSpotlightItem = NSMenuItem(
            title: "Use ⌘ + Space (Spotlight → ⌥ + Space)",
            action: #selector(toggleReplaceSpotlightFromMenu),
            keyEquivalent: ""
        )
        replaceSpotlightItem.target = self
        replaceSpotlightItem.state = (settings?.replaceSpotlightCmdSpace ?? false) ? .on : .off
        menu.addItem(replaceSpotlightItem)

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(openSettingsFromMenu),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let isBundledApp = Bundle.main.bundleURL.pathExtension == "app"
        let launchItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        launchItem.target = self
        if isBundledApp {
            launchItem.isEnabled = true
            launchItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        } else {
            launchItem.isEnabled = false
            launchItem.state = .off
        }
        menu.addItem(launchItem)

        let fdaSettingsItem = NSMenuItem(
            title: "Full Disk Access Settings…",
            action: #selector(openFullDiskAccessFromMenu),
            keyEquivalent: ""
        )
        fdaSettingsItem.target = self
        menu.addItem(fdaSettingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit Scout",
            action: #selector(quitScout),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func openScoutFromMenu() {
        DispatchQueue.main.async { [weak self] in
            self?.showPanel()
        }
    }

    @objc private func reindexFromMenu() {
        viewModel?.reindexNow()
    }

    @objc private func toggleReplaceSpotlightFromMenu() {
        guard let settings, let viewModel else { return }
        viewModel.setReplaceSpotlightCmdSpace(!settings.replaceSpotlightCmdSpace)
    }

    @objc private func openSettingsFromMenu() {
        DispatchQueue.main.async { [weak self] in
            self?.openSettingsWindow()
        }
    }

    @objc private func openFullDiskAccessFromMenu() {
        SpotlightHotkeyHelper.openFullDiskAccessSettings()
    }

    @objc private func toggleLaunchAtLogin() {
        guard let viewModel, viewModel.isBundledApp else { return }
        viewModel.setLaunchAtLogin(SMAppService.mainApp.status != .enabled)
    }

    @objc private func quitScout() {
        NSApp.terminate(nil)
    }

    // MARK: - Keyboard Handling

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let consumed = MainActor.assumeIsolated {
                self.handleKeyDown(event)
            }
            return consumed ? nil : event
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let panel, panel.isVisible, let viewModel else {
            return false
        }
        guard panel.isKeyWindow || quickLook?.isPreviewVisible == true else {
            return false
        }

        if let textView = panel.firstResponder as? NSTextView, textView.hasMarkedText() {
            return false
        }

        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .intersection([.command, .option, .control, .shift])

        switch event.keyCode {
        case 48: // Tab / Shift-Tab
            if modifiers.intersection([.command, .option, .control]).isEmpty {
                let isBacktab = modifiers.contains(.shift) || event.characters == "\u{19}"
                viewModel.cycleTab(reverse: isBacktab)
                return true
            }

        case 53: // Escape
            if quickLook?.isPreviewVisible == true {
                quickLook?.closePreviewIfVisible()
                panel.makeKey()
            } else {
                hidePanel()
            }
            return true

        case 125: // Down Arrow
            if modifiers.isEmpty {
                viewModel.moveSelection(delta: 1)
                return true
            }

        case 126: // Up Arrow
            if modifiers.isEmpty {
                viewModel.moveSelection(delta: -1)
                return true
            }

        case 36, 76: // Return / Numpad Enter
            if modifiers == .command {
                viewModel.revealInFinder()
                return true
            }
            if modifiers == .option {
                viewModel.copyPath()
                return true
            }
            if modifiers.isEmpty {
                viewModel.openMatch()
                return true
            }

        default:
            break
        }

        if modifiers == [.command, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "f"
        {
            viewModel.openInFinderSpotlight()
            return true
        }

        if modifiers == .command, event.charactersIgnoringModifiers == "," {
            openSettingsWindow()
            return true
        }

        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "y" {
            quickLook?.togglePreview(for: viewModel.selectedURL)
            return true
        }

        if modifiers == .control, let chars = event.charactersIgnoringModifiers?.lowercased() {
            if chars == "n" {
                viewModel.moveSelection(delta: 1)
                return true
            }
            if chars == "p" {
                viewModel.moveSelection(delta: -1)
                return true
            }
        }

        if modifiers == .command,
           let chars = event.charactersIgnoringModifiers,
           chars.count == 1,
           let digit = Int(chars),
           (1...9).contains(digit)
        {
            viewModel.openMatch(at: digit - 1)
            return true
        }

        return false
    }

    private static func formatCount(_ count: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: count)) ?? "\(count)"
    }
}
