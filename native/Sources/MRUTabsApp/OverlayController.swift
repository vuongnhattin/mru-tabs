import AppKit
import MRUTabsShared
import SwiftUI

private final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
public final class OverlayController {
    private let viewModel = OverlayViewModel()
    private let faviconStore = FaviconStore()
    private let panel: NonActivatingPanel
    private let hostingView: NSHostingView<OverlayView>
    private let visualEffectView: NSVisualEffectView

    public var onRowClicked: ((Int) -> Void)?

    public init() {
        let panel = NonActivatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 80),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .transient,
            .ignoresCycle
        ]
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.ignoresMouseEvents = false

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true

        self.panel = panel
        self.visualEffectView = effect

        var onSelect: ((Int) -> Void)?
        let rootView = OverlayView(model: viewModel) { idx in
            onSelect?(idx)
        }
        let hosting = NSHostingView(rootView: rootView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        self.hostingView = hosting

        effect.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: effect.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: effect.bottomAnchor)
        ])

        panel.contentView = effect

        onSelect = { [weak self] idx in
            self?.onRowClicked?(idx)
        }
    }

    public func resetForNewSession() {
        viewModel.reset()
        resizeAndCenter()
    }

    public func setTabs(_ tabs: [TabItem], selectedIndex: Int?) {
        viewModel.tabs = tabs
        viewModel.selectedIndex = selectedIndex
        viewModel.isLoading = false
        resizeAndCenter()
    }

    public func updateSelection(_ index: Int?) {
        viewModel.selectedIndex = index
    }

    public func applyIcons(_ rawIcons: [String: String]) {
        var updated = viewModel.icons
        for (tabIdStr, dataUrl) in rawIcons {
            guard let tabId = Int(tabIdStr),
                  let image = faviconStore.image(forDataUrl: dataUrl) else {
                continue
            }
            updated[tabId] = image
        }
        viewModel.icons = updated
    }

    public func show() {
        resizeAndCenter()
        panel.orderFrontRegardless()
    }

    public func hide() {
        panel.orderOut(nil)
    }

    private func resizeAndCenter() {
        let fittingSize = hostingView.fittingSize
        let size = NSSize(
            width: max(560, fittingSize.width),
            height: max(64, fittingSize.height)
        )
        let screen = NSScreen.main ?? NSScreen.screens.first
        let frame: NSRect
        if let visible = screen?.visibleFrame {
            let x = visible.midX - size.width / 2.0
            let y = visible.midY - size.height / 2.0
            frame = NSRect(origin: NSPoint(x: round(x), y: round(y)), size: size)
        } else {
            frame = NSRect(origin: .zero, size: size)
        }
        panel.setFrame(frame, display: true)
    }
}
