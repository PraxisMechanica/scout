import Carbon
import Foundation
import ScoutCore

/// Registers global Carbon hotkeys for Scout (`⌘ + Space` primary and optional `⌥ + Space` fallback)
/// and forwards triggers onto the main actor.
@MainActor
public final class HotKeyManager: HotKeyRegistering {
    private nonisolated static let hotKeySignature: OSType = 0x5343_4F54 // "SCOT"
    private nonisolated static let primaryHotKeyID: UInt32 = 1
    private nonisolated static let fallbackHotKeyID: UInt32 = 2

    /// Invoked on the main actor when a registered Scout global hotkey is pressed.
    public var onTrigger: (() -> Void)?

    /// Whether the primary `⌘ + Space` hotkey is currently registered.
    public private(set) var isPrimaryRegistered = false

    /// Whether the fallback `⌥ + Space` hotkey is currently registered.
    public private(set) var isFallbackRegistered = false

    private final class CallbackContext {
        weak var manager: HotKeyManager?

        init(manager: HotKeyManager) {
            self.manager = manager
        }
    }

    private struct CarbonHandles: @unchecked Sendable {
        let primary: EventHotKeyRef?
        let fallback: EventHotKeyRef?
        let handler: EventHandlerRef?
        let context: CallbackContext?

        func release() {
            if let primary {
                UnregisterEventHotKey(primary)
            }
            if let fallback {
                UnregisterEventHotKey(fallback)
            }
            if let handler {
                RemoveEventHandler(handler)
            }
        }
    }

    private nonisolated(unsafe) var primaryHotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var fallbackHotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?
    private nonisolated(unsafe) var callbackContext: CallbackContext?

    public init() {}

    deinit {
        let handles = CarbonHandles(
            primary: primaryHotKeyRef,
            fallback: fallbackHotKeyRef,
            handler: eventHandlerRef,
            context: callbackContext
        )
        if Thread.isMainThread {
            handles.release()
        } else {
            DispatchQueue.main.async {
                handles.release()
            }
        }
    }

    /// Installs the Carbon keyboard event handler (if needed) and registers the primary
    /// `⌘ + Space` hotkey (exclusively) and optional `⌥ + Space` fallback hotkey.
    @discardableResult
    public func register(enablePrimary: Bool = true, enableFallback: Bool = true) -> HotKeyRegistrationResult {
        unregisterAll()

        guard enablePrimary || enableFallback else {
            return .none
        }

        let handlerStatus = installEventHandler()
        guard handlerStatus == noErr else {
            return HotKeyRegistrationResult(
                isPrimaryRegistered: false,
                isFallbackRegistered: false,
                primaryStatus: enablePrimary ? Int32(handlerStatus) : 0,
                fallbackStatus: enableFallback ? Int32(handlerStatus) : 0
            )
        }

        var primaryStatus: OSStatus = 0
        if enablePrimary {
            let primaryID = EventHotKeyID(
                signature: Self.hotKeySignature,
                id: Self.primaryHotKeyID
            )
            var newPrimaryRef: EventHotKeyRef?
            primaryStatus = RegisterEventHotKey(
                UInt32(kVK_Space),
                UInt32(cmdKey),
                primaryID,
                GetApplicationEventTarget(),
                OptionBits(kEventHotKeyExclusive),
                &newPrimaryRef
            )
            if primaryStatus == noErr, let newPrimaryRef {
                primaryHotKeyRef = newPrimaryRef
                isPrimaryRegistered = true
            }
        }

        var fallbackStatus: OSStatus = 0
        if enableFallback {
            let fallbackID = EventHotKeyID(
                signature: Self.hotKeySignature,
                id: Self.fallbackHotKeyID
            )
            var newFallbackRef: EventHotKeyRef?
            fallbackStatus = RegisterEventHotKey(
                UInt32(kVK_Space),
                UInt32(optionKey),
                fallbackID,
                GetApplicationEventTarget(),
                0,
                &newFallbackRef
            )
            if fallbackStatus == noErr, let newFallbackRef {
                fallbackHotKeyRef = newFallbackRef
                isFallbackRegistered = true
            }
        }

        return HotKeyRegistrationResult(
            isPrimaryRegistered: isPrimaryRegistered,
            isFallbackRegistered: isFallbackRegistered,
            primaryStatus: Int32(primaryStatus),
            fallbackStatus: Int32(fallbackStatus)
        )
    }

    /// Unregisters all registered hotkeys and removes the Carbon event handler.
    public func unregisterAll() {
        if let ref = primaryHotKeyRef {
            UnregisterEventHotKey(ref)
            primaryHotKeyRef = nil
        }
        isPrimaryRegistered = false

        if let ref = fallbackHotKeyRef {
            UnregisterEventHotKey(ref)
            fallbackHotKeyRef = nil
        }
        isFallbackRegistered = false

        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
        callbackContext = nil
    }

    // MARK: - Private helpers

    private func installEventHandler() -> OSStatus {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else {
                return OSStatus(eventNotHandledErr)
            }

            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr else {
                return status
            }

            guard hotKeyID.signature == HotKeyManager.hotKeySignature,
                  hotKeyID.id == HotKeyManager.primaryHotKeyID
                      || hotKeyID.id == HotKeyManager.fallbackHotKeyID
            else {
                return OSStatus(eventNotHandledErr)
            }

            // Carbon delivers application event target callbacks on the main thread.
            MainActor.assumeIsolated {
                let context = Unmanaged<CallbackContext>.fromOpaque(userData).takeUnretainedValue()
                context.manager?.onTrigger?()
            }
            return noErr
        }

        let context = CallbackContext(manager: self)
        var newHandlerRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            Unmanaged.passUnretained(context).toOpaque(),
            &newHandlerRef
        )
        if status == noErr, let newHandlerRef {
            callbackContext = context
            eventHandlerRef = newHandlerRef
        }
        return status
    }
}
