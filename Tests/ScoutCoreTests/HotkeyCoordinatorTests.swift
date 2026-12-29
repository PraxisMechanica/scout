import Foundation
import Testing
@testable import ScoutCore

@MainActor private final class FakeHotKeyRegistrar: HotKeyRegistering {
    var primaryResultStatus: Int32 = 0, fallbackResultStatus: Int32 = 0
    var installedPrimary = false, installedFallback = false, unregisterCount = 0
    var onEvent: ((String) -> Void)?

    func register(enablePrimary: Bool, enableFallback: Bool) -> HotKeyRegistrationResult {
        installedPrimary = false; installedFallback = false
        onEvent?("register:\(enablePrimary):\(enableFallback)")
        installedPrimary = enablePrimary && primaryResultStatus == 0
        installedFallback = enableFallback && fallbackResultStatus == 0
        return HotKeyRegistrationResult(
            isPrimaryRegistered: installedPrimary, isFallbackRegistered: installedFallback,
            primaryStatus: enablePrimary ? primaryResultStatus : 0, fallbackStatus: enableFallback ? fallbackResultStatus : 0
        )
    }
    func unregisterAll() { installedPrimary = false; installedFallback = false; unregisterCount += 1; onEvent?("unregisterAll") }
}

@MainActor private final class FakeSymbolicHotKeyStore: SymbolicHotKeyStoring {
    enum StoreError: LocalizedError {
        case readFailed, disableFailed, restoreFailed
        var errorDescription: String? { self == .readFailed ? "read failed" : (self == .disableFailed ? "activateSettings failed" : "restore failed") }
    }
    var entry: [String: Any]?, lastRestoredEntry: [String: Any]?
    var readError: Error?, disableError: Error?, restoreError: Error?
    var disableWritesBeforeError = false, restoredToNil = false
    var disableCount = 0, restoreCount = 0
    var totalWrites: Int { disableCount + restoreCount }
    var onEvent: ((String) -> Void)?

    init(entry: [String: Any]? = nil) { self.entry = entry }
    func currentSpotlightEntry() throws -> [String: Any]? { if let readError { throw readError }; return entry }
    func disableSpotlightCmdSpace() throws {
        if let disableError {
            if disableWritesBeforeError { entry = SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: false) }
            throw disableError
        }
        disableCount += 1; entry = SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: false)
    }
    func restoreSpotlightEntry(_ entry: [String: Any]?) throws {
        if let restoreError { throw restoreError }
        onEvent?("restore"); restoreCount += 1; lastRestoredEntry = entry; restoredToNil = (entry == nil); self.entry = entry
    }
}

@MainActor private final class FakeHotkeyPreferences: HotkeyPreferencesStoring {
    var cmdSpacePreference: CmdSpacePreference
    var enableOptionSpaceFallback, restoreSpotlightOnQuit: Bool
    var spotlightOwnership: SpotlightOwnershipRecord?
    init(preference: CmdSpacePreference = .automatic, fallback: Bool = true, restoreOnQuit: Bool = true) {
        self.cmdSpacePreference = preference; self.enableOptionSpaceFallback = fallback; self.restoreSpotlightOnQuit = restoreOnQuit
    }
}

@MainActor private struct Harness {
    let store: FakeSymbolicHotKeyStore
    let registrar: FakeHotKeyRegistrar
    let prefs: FakeHotkeyPreferences
    let coordinator: ScoutHotkeyCoordinator
    init(entry: [String: Any]?, preference: CmdSpacePreference = .automatic, fallback: Bool = true, restoreOnQuit: Bool = true, primaryStatus: Int32 = 0) {
        store = FakeSymbolicHotKeyStore(entry: entry); registrar = FakeHotKeyRegistrar()
        registrar.primaryResultStatus = primaryStatus
        prefs = FakeHotkeyPreferences(preference: preference, fallback: fallback, restoreOnQuit: restoreOnQuit)
        coordinator = ScoutHotkeyCoordinator(registrar: registrar, store: store, preferences: prefs)
    }
}

private func controlSpaceEntry(enabled: Bool) -> [String: Any] {
    ["enabled": enabled, "value": ["parameters": [32, 49, 262_144], "type": "standard"] as [String: Any]]
}

@MainActor @Suite("ScoutHotkeyCoordinator & Spotlight Ownership")
struct HotkeyCoordinatorTests {
    @Test("Already-disabled Spotlight in automatic mode binds Cmd+Space with zero plist writes")
    func alreadyDisabledSpotlightAutomatic() {
        let h = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: false))
        let s = h.coordinator.start()
        #expect(s.isPrimaryRegistered && s.isFallbackRegistered && s.activeShortcutLabel == "⌘Space")
        #expect(s.spotlightState == .disabled && !s.ownsSpotlightDisable && h.prefs.spotlightOwnership == nil && h.store.totalWrites == 0)
        h.coordinator.handleTerminate()
        #expect(h.store.totalWrites == 0 && h.registrar.unregisterCount == 1)
    }

    @Test("Rebound Spotlight in automatic mode binds Cmd+Space directly with zero plist writes")
    func reboundSpotlightAutomatic() {
        let h = Harness(entry: controlSpaceEntry(enabled: true))
        let s = h.coordinator.start()
        #expect(s.isPrimaryRegistered && s.spotlightState == .rebound && !s.ownsSpotlightDisable)
        h.coordinator.handleTerminate(); #expect(h.store.totalWrites == 0)
    }

    @Test("Enabled Spotlight in automatic mode stays on Option+Space with zero plist writes")
    func enabledSpotlightAutomatic() {
        let h = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true))
        let s = h.coordinator.start()
        #expect(!s.isPrimaryRegistered && s.isFallbackRegistered && s.activeShortcutLabel == "⌥Space")
        #expect(s.spotlightState == .enabledCmdSpace && !s.ownsSpotlightDisable && s.lastError == nil)
        h.coordinator.handleTerminate(); #expect(h.store.totalWrites == 0)
    }

    @Test("Explicit takeover snapshots exact prior entry and restores it on quit")
    func explicitTakeoverRestoresExactPriorEntry() {
        var prior = SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true); prior["customMeta"] = "preserve-me"
        let h = Harness(entry: prior)
        #expect(!h.coordinator.start().isPrimaryRegistered && h.store.totalWrites == 0)
        let s = h.coordinator.enableCmdSpace()
        #expect(s.isPrimaryRegistered && s.ownsSpotlightDisable && s.spotlightState == .disabled && s.lastError == nil)
        #expect(h.prefs.cmdSpacePreference == .explicitlyEnabled && h.prefs.spotlightOwnership?.didScoutDisableSpotlight == true && h.store.disableCount == 1)
        h.coordinator.handleTerminate()
        #expect(h.store.restoreCount == 1 && h.prefs.spotlightOwnership == nil && h.store.lastRestoredEntry?["customMeta"] as? String == "preserve-me")
    }

    @Test("Explicit takeover from absent key 64 removes key 64 on disable/quit")
    func explicitTakeoverFromAbsentKeyRemovesOnRestore() {
        let h = Harness(entry: nil, preference: .explicitlyEnabled)
        let s = h.coordinator.start()
        #expect(s.isPrimaryRegistered && s.ownsSpotlightDisable && h.prefs.spotlightOwnership?.priorEntryData == nil && h.store.disableCount == 1)
        let d = h.coordinator.disableCmdSpace()
        #expect(!d.isPrimaryRegistered && d.isFallbackRegistered && !d.ownsSpotlightDisable && h.prefs.cmdSpacePreference == .explicitlyDisabled)
        #expect(h.store.restoreCount == 1 && h.store.restoredToNil && h.store.entry == nil && h.prefs.spotlightOwnership == nil)
    }

    @Test("Explicitly enabling when Spotlight is already disabled never writes plist")
    func explicitlyEnabledWhenAlreadyDisabledNeverWrites() {
        let h = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: false))
        let e = h.coordinator.enableCmdSpace()
        #expect(e.isPrimaryRegistered && !e.ownsSpotlightDisable && h.store.totalWrites == 0)
        let d = h.coordinator.disableCmdSpace()
        #expect(!d.isPrimaryRegistered && d.isFallbackRegistered)
        h.coordinator.handleTerminate(); #expect(h.store.totalWrites == 0)
    }

    @Test("External Spotlight re-enable drops ownership and resets preference without reclaiming")
    func externalReenableDropsOwnershipOnRefresh() {
        let h = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true))
        _ = h.coordinator.enableCmdSpace()
        h.store.entry = SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true)
        let r = h.coordinator.refreshState()
        #expect(!r.ownsSpotlightDisable && !r.isPrimaryRegistered && r.isFallbackRegistered && r.spotlightState == .enabledCmdSpace)
        #expect(h.prefs.spotlightOwnership == nil && h.prefs.cmdSpacePreference == .automatic)
        #expect(!h.coordinator.start().isPrimaryRegistered && h.store.disableCount == 1)
        h.coordinator.handleTerminate(); #expect(h.store.restoreCount == 0)
    }

    @Test("External Spotlight rebind to Control+Space drops ownership on quit with zero writes")
    func externalRebindDropsOwnershipOnQuit() {
        let h = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true))
        _ = h.coordinator.enableCmdSpace(); h.store.entry = controlSpaceEntry(enabled: true)
        h.coordinator.handleTerminate()
        #expect(h.store.restoreCount == 0 && h.prefs.spotlightOwnership == nil && SpotlightHotKeyPlist.classify(spotlightEntry: h.store.entry) == .rebound)
    }

    @Test("Carbon conflict during takeover rolls back Spotlight, clears ownership, and reports error")
    func takeoverConflictRollsBackSpotlight() {
        var prior = SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true); prior["tag"] = "original"
        let h = Harness(entry: prior, primaryStatus: HotKeyRegistrationResult.eventHotKeyExistsError)
        let s = h.coordinator.enableCmdSpace()
        #expect(!s.isPrimaryRegistered && s.isFallbackRegistered && s.activeShortcutLabel == "⌥Space" && !s.ownsSpotlightDisable)
        #expect(h.prefs.spotlightOwnership == nil && h.store.disableCount == 1 && h.store.restoreCount == 1)
        #expect(h.store.lastRestoredEntry?["tag"] as? String == "original" && s.lastError?.contains("restored") == true && h.prefs.cmdSpacePreference == .automatic)
    }

    @Test("Failed rollback after takeover conflict preserves ownership and avoids false restore text")
    func failedRollbackPreservesOwnership() {
        let h = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true), primaryStatus: HotKeyRegistrationResult.eventHotKeyExistsError)
        h.store.restoreError = FakeSymbolicHotKeyStore.StoreError.restoreFailed
        let s = h.coordinator.enableCmdSpace()
        #expect(!s.isPrimaryRegistered && s.isFallbackRegistered && s.ownsSpotlightDisable && h.prefs.spotlightOwnership?.didScoutDisableSpotlight == true)
        #expect(s.lastError?.contains("rollback failed") == true && s.lastError?.contains("was restored") == false && h.prefs.cmdSpacePreference == .automatic)
    }

    @Test("restoreSpotlightOnQuit=false skips quit restore and keeps ownership record")
    func restoreOnQuitDisabledPreservesOwnership() {
        let h = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true), restoreOnQuit: false)
        _ = h.coordinator.enableCmdSpace(); h.coordinator.handleTerminate()
        #expect(h.store.restoreCount == 0 && h.prefs.spotlightOwnership?.didScoutDisableSpotlight == true)
    }

    @Test("Option+Space fallback toggle updates binding while disableCmdSpace always restores fallback")
    func optionSpaceFallbackSafety() {
        let h = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: false))
        let s = h.coordinator.start(); #expect(s.isPrimaryRegistered && s.isFallbackRegistered)
        let noFallback = h.coordinator.setOptionSpaceFallback(false); #expect(noFallback.isPrimaryRegistered && !noFallback.isFallbackRegistered)
        let d = h.coordinator.disableCmdSpace(); #expect(!d.isPrimaryRegistered && d.isFallbackRegistered && d.activeShortcutLabel == "⌥Space")
    }

    @Test("Plist read error fails safe to Option+Space without writing or wiping ownership")
    func readErrorFailsSafe() {
        let h = Harness(entry: nil, preference: .explicitlyEnabled)
        h.store.readError = FakeSymbolicHotKeyStore.StoreError.readFailed
        let s = h.coordinator.start()
        #expect(!s.isPrimaryRegistered && s.isFallbackRegistered && s.lastError == "read failed")
        h.coordinator.handleTerminate(); #expect(h.store.totalWrites == 0)

        let h2 = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true))
        _ = h2.coordinator.enableCmdSpace(); h2.store.readError = FakeSymbolicHotKeyStore.StoreError.readFailed
        #expect(h2.coordinator.refreshState().ownsSpotlightDisable && h2.prefs.spotlightOwnership != nil)
        h2.store.readError = nil; h2.coordinator.handleTerminate(); #expect(h2.store.restoreCount == 1)
    }

    @Test("Automatic conflict when Spotlight is disabled falls back honestly without writing")
    func automaticConflictFallsBackHonestly() {
        let h = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: false), primaryStatus: HotKeyRegistrationResult.eventHotKeyExistsError)
        let s = h.coordinator.start()
        #expect(!s.isPrimaryRegistered && s.isFallbackRegistered && s.lastError?.contains("already in use") == true && h.store.totalWrites == 0)
    }

    @Test("Plist classification, exact ownership matching, malformed entry, legacy opt-out, and snapshot round-trip")
    func plistParsingAndSnapshotRoundTrip() throws {
        let defOff = SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: false)
        let defOn = SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true)
        #expect(SpotlightHotKeyPlist.classify(spotlightEntry: nil) == .enabledCmdSpace && SpotlightHotKeyPlist.classify(spotlightEntry: defOn) == .enabledCmdSpace)
        #expect(SpotlightHotKeyPlist.classify(spotlightEntry: defOff) == .disabled && SpotlightHotKeyPlist.classify(spotlightEntry: ["enabled": NSNumber(value: false)]) == .disabled)
        #expect(SpotlightHotKeyPlist.classify(spotlightEntry: controlSpaceEntry(enabled: true)) == .rebound)
        #expect(SpotlightHotKeyPlist.classify(spotlightEntry: ["enabled": true, "value": ["parameters": [32, 48, 1_048_576]]]) == .rebound)
        #expect(SpotlightHotKeyPlist.isScoutDisabledEntry(defOff) && !SpotlightHotKeyPlist.isScoutDisabledEntry(defOn))
        #expect(!SpotlightHotKeyPlist.isScoutDisabledEntry(controlSpaceEntry(enabled: false)) && !SpotlightHotKeyPlist.isScoutDisabledEntry(["enabled": false]))
        var extra = defOff; extra["externalMeta"] = true
        #expect(!SpotlightHotKeyPlist.isScoutDisabledEntry(extra) && !SpotlightHotKeyPlist.isScoutDisabledEntry(["enabled": false, "value": ["parameters": [32, 49, 1_048_576]]]))
        #expect(try SpotlightHotKeyPlist.extractSpotlightEntry(from: [:]) == nil)
        #expect(throws: (any Error).self) { try SpotlightHotKeyPlist.extractSpotlightEntry(from: ["64": "bad"]) }
        #expect(CmdSpacePreference.resolve(raw: nil, legacyReplaceSpotlight: false) == .explicitlyDisabled)
        #expect(CmdSpacePreference.resolve(raw: nil, legacyReplaceSpotlight: true) == .explicitlyEnabled)
        #expect(CmdSpacePreference.resolve(raw: nil, legacyReplaceSpotlight: nil) == .automatic)
        #expect(CmdSpacePreference.resolve(raw: "automatic", legacyReplaceSpotlight: true) == .automatic)
        var original = defOn; original["extraFlag"] = true
        let decoded = try SpotlightHotKeyPlist.decodeEntry(SpotlightHotKeyPlist.encodeEntry(original))
        #expect(decoded["extraFlag"] as? Bool == true && SpotlightHotKeyPlist.classify(spotlightEntry: decoded) == .enabledCmdSpace)
    }

    @Test("H1 activateSettings failure, H4 stale registration, M7 fallback failure, and release-before-restore order")
    func auditRegressions() {
        let h1 = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true))
        h1.store.disableError = FakeSymbolicHotKeyStore.StoreError.disableFailed; h1.store.disableWritesBeforeError = true
        let s1 = h1.coordinator.enableCmdSpace()
        #expect(s1.ownsSpotlightDisable && h1.prefs.spotlightOwnership != nil && h1.prefs.cmdSpacePreference == .automatic)
        h1.coordinator.handleTerminate(); #expect(h1.store.restoreCount == 1 && h1.prefs.spotlightOwnership == nil)

        let h1b = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true))
        h1b.store.disableError = FakeSymbolicHotKeyStore.StoreError.disableFailed
        #expect(!h1b.coordinator.enableCmdSpace().ownsSpotlightDisable && h1b.prefs.spotlightOwnership == nil)

        let h4 = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true), fallback: false)
        _ = h4.coordinator.start()
        h4.store.entry = SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: false)
        h4.registrar.primaryResultStatus = HotKeyRegistrationResult.eventHotKeyExistsError
        let s4 = h4.coordinator.refreshState()
        #expect(s4.isFallbackRegistered && h4.registrar.installedFallback && s4.activeShortcutLabel == "⌥Space")

        let h7 = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true))
        h7.registrar.fallbackResultStatus = HotKeyRegistrationResult.eventHotKeyExistsError
        let s7 = h7.coordinator.start()
        #expect(!s7.isFallbackRegistered && s7.activeShortcutLabel == "None" && s7.lastError?.contains("-9878") == true)

        var events: [String] = []
        let hOrd = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true))
        _ = hOrd.coordinator.enableCmdSpace()
        hOrd.registrar.onEvent = { events.append($0) }; hOrd.store.onEvent = { events.append($0) }
        _ = hOrd.coordinator.disableCmdSpace()
        #expect(events == ["register:false:true", "restore"])

        events.removeAll()
        let hQuit = Harness(entry: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true))
        _ = hQuit.coordinator.enableCmdSpace()
        hQuit.registrar.onEvent = { events.append($0) }; hQuit.store.onEvent = { events.append($0) }
        hQuit.coordinator.handleTerminate()
        #expect(events == ["unregisterAll", "restore"])
    }
}
