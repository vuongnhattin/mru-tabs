import AppKit
import MRUTabsShared
import SwiftUI

public final class OverlayViewModel: ObservableObject {
    @Published public var tabs: [TabItem] = []
    @Published public var selectedIndex: Int? = nil
    @Published public var hoveredTabId: Int? = nil
    @Published public var icons: [Int: NSImage] = [:]
    @Published public var isLoading: Bool = true
    @Published public var privateBlockedBundleId: String? = nil

    public init() {}

    public func reset() {
        tabs = []
        selectedIndex = nil
        hoveredTabId = nil
        icons = [:]
        isLoading = true
        privateBlockedBundleId = nil
    }
}

public struct OverlayView: View {
    @ObservedObject public var model: OverlayViewModel
    public let onSelectRow: (Int) -> Void
    public let onCloseTab: (Int) -> Void
    public let onOpenExtensions: (String?) -> Void
    public let onDismissNotice: () -> Void

    private static let rowContentHeight: CGFloat = 40
    private static let rowSpacing: CGFloat = 2
    private static let listPadding: CGFloat = 8
    private static let maxVisibleRows: Int = 12
    private static let panelWidth: CGFloat = 560
    private static let loadingHeight: CGFloat = 64
    private static let noticeHeight: CGFloat = 76
    private static let cornerRadius: CGFloat = 12

    public static func preferredSize(tabCount: Int, isLoading: Bool, isPrivateBlocked: Bool = false) -> NSSize {
        if isPrivateBlocked {
            return NSSize(width: panelWidth, height: noticeHeight)
        }
        if (isLoading || tabCount == 0) && tabCount == 0 {
            return NSSize(width: panelWidth, height: loadingHeight)
        }
        let visibleRows = min(max(tabCount, 1), maxVisibleRows)
        let scrollHeight = CGFloat(visibleRows) * rowContentHeight
            + CGFloat(max(visibleRows - 1, 0)) * rowSpacing
        return NSSize(width: panelWidth, height: scrollHeight + listPadding * 2)
    }

    private var scrollViewHeight: CGFloat {
        let visibleRows = min(max(model.tabs.count, 1), Self.maxVisibleRows)
        return CGFloat(visibleRows) * Self.rowContentHeight
            + CGFloat(max(visibleRows - 1, 0)) * Self.rowSpacing
    }

    public init(
        model: OverlayViewModel,
        onSelectRow: @escaping (Int) -> Void,
        onCloseTab: @escaping (Int) -> Void,
        onOpenExtensions: @escaping (String?) -> Void = { _ in },
        onDismissNotice: @escaping () -> Void = {}
    ) {
        self.model = model
        self.onSelectRow = onSelectRow
        self.onCloseTab = onCloseTab
        self.onOpenExtensions = onOpenExtensions
        self.onDismissNotice = onDismissNotice
    }

    public var body: some View {
        Group {
            if let bundleId = model.privateBlockedBundleId {
                HStack(spacing: 12) {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.orange)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Private window access disabled")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Enable \"Allow in Private\" / \"Allow in Incognito\" in Extensions settings.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Button("Open Extensions") {
                        onOpenExtensions(bundleId)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .fixedSize()

                    Button(action: onDismissNotice) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .frame(width: Self.panelWidth, height: Self.noticeHeight)
            } else if model.isLoading && model.tabs.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading tabs…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(width: Self.panelWidth, height: Self.loadingHeight)
            } else if model.tabs.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "macwindow")
                        .foregroundStyle(.secondary)
                    Text("No tabs available in this window")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(width: Self.panelWidth, height: Self.loadingHeight)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(spacing: Self.rowSpacing) {
                            ForEach(Array(model.tabs.enumerated()), id: \.element.tabId) { index, tab in
                                TabRowView(
                                    tab: tab,
                                    icon: model.icons[tab.tabId],
                                    isSelected: model.selectedIndex == index,
                                    isHovered: model.hoveredTabId == tab.tabId,
                                    onSelect: {
                                        onSelectRow(index)
                                    },
                                    onClose: {
                                        onCloseTab(tab.tabId)
                                    }
                                )
                                .onHover { hovering in
                                    if hovering {
                                        model.hoveredTabId = tab.tabId
                                    } else if model.hoveredTabId == tab.tabId {
                                        model.hoveredTabId = nil
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, Self.listPadding)
                    }
                    .frame(
                        width: Self.panelWidth,
                        height: scrollViewHeight
                    )
                    .padding(.vertical, Self.listPadding)
                    .onAppear {
                        DispatchQueue.main.async {
                            scrollToSelected(proxy: proxy, index: model.selectedIndex)
                        }
                    }
                    .onChange(of: model.selectedIndex) { _, newIndex in
                        scrollToSelected(proxy: proxy, index: newIndex)
                    }
                    .onChange(of: model.tabs.count) { _, _ in
                        scrollToSelected(proxy: proxy, index: model.selectedIndex)
                    }
                }
            }
        }
        .background(Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }

    private func scrollToSelected(proxy: ScrollViewProxy, index: Int?) {
        guard let idx = index, model.tabs.indices.contains(idx) else { return }
        let targetId = model.tabs[idx].tabId
        let anchor: UnitPoint
        if idx == 0 {
            anchor = .top
        } else if idx == model.tabs.count - 1 {
            anchor = .bottom
        } else {
            anchor = .center
        }
        proxy.scrollTo(targetId, anchor: anchor)
    }
}

private struct TabRowView: View {
    let tab: TabItem
    let icon: NSImage?
    let isSelected: Bool
    let isHovered: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var isCloseHovered: Bool = false

    private var rowFillColor: Color {
        if isSelected {
            return Color.accentColor.opacity(isHovered ? 0.34 : 0.28)
        }
        if isHovered {
            return Color.primary.opacity(0.08)
        }
        return Color.clear
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 10) {
                Group {
                    if let icon {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: "globe")
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .foregroundStyle(.secondary)
                            .padding(1)
                    }
                }
                .frame(width: 16, height: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text(tab.title.isEmpty ? tab.url : tab.title)
                        .font(.system(size: 13))
                        .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if !tab.displayDomain.isEmpty {
                        Text(tab.displayDomain)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                onSelect()
            }

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isCloseHovered ? Color.primary : Color.secondary)
                    .frame(width: 22, height: 22)
                    .background(
                        Circle()
                            .fill(isCloseHovered ? Color.primary.opacity(0.16) : Color.clear)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(isHovered || isSelected ? 1.0 : 0.45)
            .onHover { hovering in
                isCloseHovered = hovering
            }
            .help("Close tab (Ctrl+W)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .frame(height: 40)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(rowFillColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.65) : Color.clear, lineWidth: 1)
        )
    }
}
