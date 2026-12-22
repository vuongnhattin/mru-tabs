import AppKit
import MRUTabsCore
import MRUTabsShared
import SwiftUI

private struct UpdateAvailableView: View {
    let release: AppRelease
    let currentVersion: String
    let onDownload: () -> Void
    let onSkip: () -> Void
    let onLater: () -> Void

    @State private var copiedBrewCommand = false

    private let brewUpgradeCommand = "brew upgrade --cask mru-tabs && xattr -cr /Applications/MRUTabs.app"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 52, height: 52)

                VStack(alignment: .leading, spacing: 4) {
                    Text("A New Version of \(MRUTabsConstants.appDisplayName) is Available")
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("\(MRUTabsConstants.appDisplayName) \(release.version.description) is now available — you have \(currentVersion).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let notes = release.body, !notes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Release Notes")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize()

                    ScrollView {
                        Text(notes)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 110)
                    .padding(10)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                    )
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Update via Homebrew")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()

                HStack(spacing: 8) {
                    Text(brewUpgradeCommand)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)

                    Spacer(minLength: 4)

                    Button(copiedBrewCommand ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(brewUpgradeCommand, forType: .string)
                        copiedBrewCommand = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            copiedBrewCommand = false
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                )
            }

            HStack(spacing: 8) {
                Button("Skip This Version") {
                    onSkip()
                }
                .buttonStyle(.bordered)
                .fixedSize()

                Spacer()

                Button("Later") {
                    onLater()
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.bordered)
                .fixedSize()

                Button("Download Release") {
                    onDownload()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .fixedSize()
            }
        }
        .padding(20)
        .frame(width: 470)
    }
}

@MainActor
public final class UpdateWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let onDidClose: () -> Void

    public var isVisible: Bool {
        window?.isVisible == true
    }

    public init(onDidClose: @escaping () -> Void = {}) {
        self.onDidClose = onDidClose
        super.init()
    }

    public func show(
        release: AppRelease,
        currentVersion: String,
        onSkip: @escaping () -> Void
    ) {
        NSApp.setActivationPolicy(.regular)

        let view = UpdateAvailableView(
            release: release,
            currentVersion: currentVersion,
            onDownload: { [weak self] in
                NSWorkspace.shared.open(release.htmlURL)
                self?.close()
            },
            onSkip: { [weak self] in
                onSkip()
                self?.close()
            },
            onLater: { [weak self] in
                self?.close()
            }
        )

        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]

        if let window {
            window.contentViewController = hosting
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let win = NSWindow(contentViewController: hosting)
        win.title = "Software Update"
        win.styleMask = [.titled, .closable]
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
    }

    public func close() {
        window?.close()
    }

    public func windowWillClose(_ notification: Notification) {
        onDidClose()
    }
}
