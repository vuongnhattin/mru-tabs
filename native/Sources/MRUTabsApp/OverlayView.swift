import AppKit
import MRUTabsShared
import SwiftUI

public final class OverlayViewModel: ObservableObject {
    @Published public var tabs: [TabItem] = []
    @Published public var selectedIndex: Int? = nil
    @Published public var icons: [Int: NSImage] = [:]
    @Published public var isLoading: Bool = true

    public init() {}

    public func reset() {
        tabs = []
        selectedIndex = nil
        icons = [:]
        isLoading = true
    }
}

public struct OverlayView: View {
    @ObservedObject public var model: OverlayViewModel
    public let onSelectRow: (Int) -> Void

    private static let rowHeight: CGFloat = 42
    private static let maxVisibleRows: Int = 12
    private static let panelWidth: CGFloat = 560

    public init(model: OverlayViewModel, onSelectRow: @escaping (Int) -> Void) {
        self.model = model
        self.onSelectRow = onSelectRow
    }

    public var body: some View {
        Group {
            if model.isLoading && model.tabs.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading tabs…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(width: Self.panelWidth, height: 64)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: model.tabs.count > Self.maxVisibleRows) {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(model.tabs.enumerated()), id: \.element.tabId) { index, tab in
                                TabRowView(
                                    tab: tab,
                                    icon: model.icons[tab.tabId],
                                    isSelected: model.selectedIndex == index
                                )
                                .id(index)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    onSelectRow(index)
                                }
                            }
                        }
                        .padding(8)
                    }
                    .frame(
                        width: Self.panelWidth,
                        height: min(
                            CGFloat(max(model.tabs.count, 1)) * Self.rowHeight + 16,
                            CGFloat(Self.maxVisibleRows) * Self.rowHeight + 16
                        )
                    )
                    .onChange(of: model.selectedIndex) { newIndex in
                        guard let idx = newIndex else { return }
                        proxy.scrollTo(idx, anchor: nil)
                    }
                }
            }
        }
        .background(Color.clear)
    }
}

private struct TabRowView: View {
    let tab: TabItem
    let icon: NSImage?
    let isSelected: Bool

    var body: some View {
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
            .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(tab.title.isEmpty ? tab.url : tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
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
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(height: 40)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.28) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.65) : Color.clear, lineWidth: 1)
        )
    }
}
