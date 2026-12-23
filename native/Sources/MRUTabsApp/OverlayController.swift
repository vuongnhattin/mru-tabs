import AppKit
import MRUTabsShared
import os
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
    private let frameLock = OSAllocatedUnfairLock<CGRect?>(initialState: nil)
    private var globalMouseMonitor: Any?

    public var onRowClicked: ((Int) -> Void)?
    public var onCloseTab: ((Int) -> Void)?
    public var onOutsideClick: (() -> Void)?
    public var onOpenExtensions: ((String?) -> Void)?
    public var onDismissNotice: (() -> Void)?
    public var isShowingPrivateNotice: Bool {
        viewModel.privateBlockedBundleId != nil
    }

    private static let cornerRadius: CGFloat = 12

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
        panel.acceptsMouseMovedEvents = true

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.roundedMaskImage(cornerRadius: Self.cornerRadius)
        effect.wantsLayer = true
        effect.layer?.cornerRadius = Self.cornerRadius
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true

        self.panel = panel
        self.visualEffectView = effect

        var onSelect: ((Int) -> Void)?
        var onClose: ((Int) -> Void)?
        var onOpenExt: ((String?) -> Void)?
        var onDismiss: (() -> Void)?
        let rootView = OverlayView(
            model: viewModel,
            onSelectRow: { idx in
                onSelect?(idx)
            },
            onCloseTab: { tabId in
                onClose?(tabId)
            },
            onOpenExtensions: { bundleId in
                onOpenExt?(bundleId)
            },
            onDismissNotice: {
                onDismiss?()
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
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
        onClose = { [weak self] tabId in
            self?.onCloseTab?(tabId)
        }
        onOpenExt = { [weak self] bundleId in
            self?.onOpenExtensions?(bundleId)
        }
        onDismiss = { [weak self] in
            self?.onDismissNotice?()
        }
    }

    private static func roundedMaskImage(cornerRadius: CGFloat) -> NSImage {
        let edgeLength = 2.0 * cornerRadius + 1.0
        let size = NSSize(width: edgeLength, height: edgeLength)
        let image = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.capInsets = NSEdgeInsets(
            top: cornerRadius,
            left: cornerRadius,
            bottom: cornerRadius,
            right: cornerRadius
        )
        image.resizingMode = .stretch
        return image
    }

    public func resetForNewSession() {
        viewModel.reset()
        resizeAndCenter()
    }

    public func showPrivateWindowBlocked(browserBundleId: String?) {
        viewModel.reset()
        viewModel.isLoading = false
        viewModel.privateBlockedBundleId = browserBundleId ?? ""
        show()
    }

    public func setTabs(_ tabs: [TabItem], selectedIndex: Int?) {
        viewModel.tabs = tabs
        viewModel.selectedIndex = selectedIndex
        viewModel.hoveredTabId = nil
        viewModel.isLoading = false
        resizeAndCenter()
    }

    public func updateSelection(_ index: Int?) {
        viewModel.selectedIndex = index
    }

    public func removeTab(tabId: Int, selectedIndex: Int?) {
        viewModel.tabs.removeAll { $0.tabId == tabId }
        viewModel.icons.removeValue(forKey: tabId)
        if viewModel.hoveredTabId == tabId {
            viewModel.hoveredTabId = nil
        }
        viewModel.selectedIndex = selectedIndex
        resizeAndCenter()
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

    nonisolated public func isPointOutsideVisibleOverlay(quartzPoint: CGPoint) -> Bool {
        frameLock.withLock { frame in
            guard let frame else { return false }
            return !frame.contains(quartzPoint)
        }
    }

    nonisolated static func quartzRect(fromCocoaRect rect: NSRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - rect.maxY,
            width: rect.size.width,
            height: rect.size.height
        )
    }

    public func show() {
        resizeAndCenter()
        panel.orderFrontRegardless()
        syncVisibleFrame()
        startGlobalMouseMonitor()
    }

    public func hide() {
        stopGlobalMouseMonitor()
        viewModel.hoveredTabId = nil
        panel.orderOut(nil)
        frameLock.withLock { $0 = nil }
    }

    private func syncVisibleFrame() {
        guard panel.isVisible else {
            frameLock.withLock { $0 = nil }
            return
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        let quartzFrame = Self.quartzRect(fromCocoaRect: panel.frame, primaryScreenHeight: primaryHeight)
        frameLock.withLock { $0 = quartzFrame }
    }

    private func startGlobalMouseMonitor() {
        guard globalMouseMonitor == nil else { return }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard event.modifierFlags.contains(.control) else { return }
            let mouseLocation = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self,
                      self.panel.isVisible,
                      !self.panel.frame.contains(mouseLocation) else {
                    return
                }
                self.onOutsideClick?()
            }
        }
    }

    private func stopGlobalMouseMonitor() {
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
    }

    private func resizeAndCenter() {
        let size = OverlayView.preferredSize(
            tabCount: viewModel.tabs.count,
            isLoading: viewModel.isLoading,
            isPrivateBlocked: viewModel.privateBlockedBundleId != nil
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
        hostingView.layoutSubtreeIfNeeded()
        panel.invalidateShadow()
        syncVisibleFrame()
    }
}
