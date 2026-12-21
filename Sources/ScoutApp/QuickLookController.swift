import AppKit
import Quartz

@MainActor
final class QuickLookController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private(set) var previewURL: URL?

    deinit {
        guard Thread.isMainThread else {
            return
        }
        MainActor.assumeIsolated {
            if QLPreviewPanel.sharedPreviewPanelExists(),
               let panel = QLPreviewPanel.shared(),
               panel.dataSource === self
            {
                panel.dataSource = nil
                panel.delegate = nil
            }
        }
    }

    var isPreviewVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        guard let panel else { return }
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
            panel.reloadData()
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        guard let panel else { return }
        MainActor.assumeIsolated {
            if panel.dataSource === self {
                panel.dataSource = nil
            }
            if panel.delegate === self {
                panel.delegate = nil
            }
        }
    }

    func togglePreview(for url: URL?) {
        if isPreviewVisible, url == nil || url == previewURL {
            QLPreviewPanel.shared().orderOut(nil)
            return
        }

        guard let url else {
            return
        }

        previewURL = url
        guard let panel = QLPreviewPanel.shared() else {
            return
        }
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()
        panel.orderFront(nil)
    }

    func updatePreviewIfVisible(for url: URL?) {
        guard isPreviewVisible, url != previewURL else {
            return
        }
        previewURL = url
        QLPreviewPanel.shared()?.reloadData()
    }

    func closePreviewIfVisible() {
        if isPreviewVisible {
            QLPreviewPanel.shared()?.orderOut(nil)
        }
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated {
            previewURL == nil ? 0 : 1
        }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let url: URL? = MainActor.assumeIsolated {
            guard index == 0 else {
                return nil
            }
            return previewURL
        }
        return url.map { $0 as NSURL }
    }
}
