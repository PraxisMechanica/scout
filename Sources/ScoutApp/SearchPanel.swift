import AppKit
import Quartz
import SwiftUI

@MainActor
final class SearchPanel: NSPanel {
    private static let minimumHeight: CGFloat = 58

    var onResignKey: (() -> Void)?
    var shouldIgnoreResignKey: (() -> Bool)?

    weak var searchTextField: NSTextField?
    weak var quickLookController: QuickLookController?

    private let effectView: HairlineVisualEffectView
    private var hostingView: NSView?

    init(contentRect: NSRect = NSRect(x: 0, y: 0, width: 680, height: 64)) {
        effectView = HairlineVisualEffectView(frame: NSRect(origin: .zero, size: contentRect.size))

        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        isReleasedWhenClosed = false

        effectView.material = .hudWindow
        effectView.blendingMode = .withinWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 14
        effectView.layer?.cornerCurve = .continuous
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1
        effectView.updateBorderColor()

        contentView = effectView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        if shouldIgnoreResignKey?() == true {
            return
        }
        onResignKey?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else {
            return super.performKeyEquivalent(with: event)
        }

        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .intersection([.command, .option, .control, .shift])

        let action: Selector?
        switch (modifiers, event.charactersIgnoringModifiers?.lowercased()) {
        case (.command, "a"):
            action = #selector(NSText.selectAll(_:))
        case (.command, "c"):
            action = #selector(NSText.copy(_:))
        case (.command, "v"):
            action = #selector(NSText.paste(_:))
        case (.command, "x"):
            action = #selector(NSText.cut(_:))
        case (.command, "z"):
            action = Selector(("undo:"))
        case ([.command, .shift], "z"):
            action = Selector(("redo:"))
        default:
            action = nil
        }

        if let action {
            if let editor = searchTextField?.currentEditor(), editor.tryToPerform(action, with: self) {
                return true
            }
            if NSApp.sendAction(action, to: nil, from: self) {
                return true
            }
        }

        return super.performKeyEquivalent(with: event)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated {
            quickLookController != nil
        }
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            quickLookController?.beginPreviewPanelControl(panel)
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            quickLookController?.endPreviewPanelControl(panel)
        }
    }

    func focusSearchField(selectAll: Bool = false) {
        guard let searchTextField else { return }
        makeFirstResponder(searchTextField)
        if selectAll, !searchTextField.stringValue.isEmpty {
            searchTextField.currentEditor()?.selectAll(nil)
        }
    }

    func setRootView<Content: View>(_ view: Content) {
        hostingView?.removeFromSuperview()

        let hosting = NSHostingView(rootView: view)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.sizingOptions = []

        effectView.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.topAnchor.constraint(equalTo: effectView.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),
            hosting.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
        ])

        hostingView = hosting
    }

    func showOnActiveScreen(desiredHeight: CGFloat? = nil) {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        if let screen {
            let visibleFrame = screen.visibleFrame
            let panelWidth = frame.width
            let maxHeight = max(Self.minimumHeight, visibleFrame.height - 40)
            let targetHeight = max(Self.minimumHeight, min(desiredHeight ?? frame.height, maxHeight))

            let rawX = visibleFrame.midX - panelWidth / 2
            let maxX = max(visibleFrame.minX, visibleFrame.maxX - panelWidth)
            let originX = min(max(rawX, visibleFrame.minX), maxX)

            let rawY = visibleFrame.maxY - targetHeight - visibleFrame.height * 0.16
            let maxY = max(visibleFrame.minY, visibleFrame.maxY - targetHeight)
            let originY = min(max(rawY, visibleFrame.minY), maxY)

            setFrame(NSRect(x: originX, y: originY, width: panelWidth, height: targetHeight), display: true)
        } else if let desiredHeight {
            let targetHeight = max(Self.minimumHeight, desiredHeight)
            setFrame(NSRect(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: targetHeight), display: true)
        }

        orderFrontRegardless()
        makeKey()
        focusSearchField(selectAll: true)
        invalidateShadow()
    }

    func hidePanel() {
        orderOut(nil)
    }

    func updatePanelHeight(_ height: CGFloat) {
        let clamped = max(Self.minimumHeight, height)

        guard isVisible else {
            guard abs(frame.height - clamped) >= 0.5 else {
                return
            }
            setFrame(
                NSRect(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: clamped),
                display: false
            )
            return
        }

        let topY = frame.maxY
        var targetHeight = clamped

        if let screen = screen ?? NSScreen.main ?? NSScreen.screens.first {
            let maxHeightBelowTop = max(1, topY - screen.visibleFrame.minY)
            targetHeight = min(targetHeight, maxHeightBelowTop)
        }

        guard abs(frame.height - targetHeight) >= 0.5 else {
            return
        }

        let newFrame = NSRect(
            x: frame.origin.x,
            y: topY - targetHeight,
            width: frame.width,
            height: targetHeight
        )
        setFrame(newFrame, display: true)
        invalidateShadow()
    }
}

private final class HairlineVisualEffectView: NSVisualEffectView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorderColor()
    }

    func updateBorderColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
        }
    }
}
