import AppKit
import MRUTabsCore
import MRUTabsShared
import SwiftUI

private struct UpdateAvailableView: View {
    let release: AppRelease
    let currentVersion: String
    let isDevBuildBlocked: Bool
    @ObservedObject var installer: UpdateInstaller
    let onInstall: () -> Void
    let onCancelInstall: () -> Void
    let onOpenReleasePage: () -> Void
    let onSkip: () -> Void
    let onLater: () -> Void

    @State private var copiedBrewCommand = false
    @State private var showManualOptions = false

    private let brewUpgradeCommand = "brew update && brew upgrade --cask mru-tabs && xattr -cr /Applications/MRUTabs.app"

    private var canInstallInApp: Bool {
        release.zipAsset != nil && !isDevBuildBlocked
    }

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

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

            if isDevBuildBlocked {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "hammer.fill")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                    Text("Developer build: in-app install is disabled for production releases. Update via `./scripts/install.sh --dev`, or set `MRUTABS_UPDATE_API_URL` to test local updates.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                )
            }

            installStatusSection

            if !installer.state.isInProgress {
                DisclosureGroup(isExpanded: $showManualOptions) {
                    VStack(alignment: .leading, spacing: 8) {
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

                        Button("Open Release Page on GitHub…") {
                            onOpenReleasePage()
                        }
                        .buttonStyle(.link)
                        .controlSize(.small)
                        .fixedSize()
                    }
                    .padding(.top, 6)
                } label: {
                    Text("Manual & Homebrew Options")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }

            actionButtons
        }
        .padding(20)
        .frame(width: 480)
    }

    @ViewBuilder
    private var installStatusSection: some View {
        switch installer.state {
        case .idle:
            EmptyView()

        case let .downloading(progress, receivedBytes, totalBytes):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Downloading \(release.zipAsset?.name ?? "update")…")
                        .font(.caption.weight(.medium))
                        .fixedSize()
                    Spacer()
                    Text(downloadSizeLabel(received: receivedBytes, total: totalBytes))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                if let progress {
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }

        case .verifying:
            progressRow(title: "Verifying SHA-256 checksum…")

        case .extracting:
            progressRow(title: "Extracting and verifying app bundle…")

        case .installing:
            progressRow(title: "Installing update and relaunching…")

        case let .failed(message):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.red.opacity(0.25), lineWidth: 1)
            )
        }
    }

    private func progressRow(title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.medium))
                .fixedSize()
            ProgressView()
                .progressViewStyle(.linear)
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        if installer.state.isInProgress {
            HStack(spacing: 8) {
                Spacer()
                if case .downloading = installer.state {
                    Button("Cancel") {
                        onCancelInstall()
                    }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.bordered)
                    .fixedSize()
                }
            }
        } else {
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

                if canInstallInApp {
                    if case .failed = installer.state {
                        Button("Download Manually") {
                            onOpenReleasePage()
                        }
                        .buttonStyle(.bordered)
                        .fixedSize()

                        Button("Retry") {
                            onInstall()
                        }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
                    } else {
                        Button("Install & Relaunch") {
                            onInstall()
                        }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
                    }
                } else {
                    Button("Download Release") {
                        onOpenReleasePage()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .fixedSize()
                }
            }
        }
    }

    private func downloadSizeLabel(received: Int64, total: Int64?) -> String {
        let receivedText = Self.byteFormatter.string(fromByteCount: received)
        if let total, total > 0 {
            let totalText = Self.byteFormatter.string(fromByteCount: total)
            return "\(receivedText) / \(totalText)"
        }
        return receivedText
    }
}

@MainActor
public final class UpdateWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let installer = UpdateInstaller()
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

        if !installer.state.isInProgress {
            installer.reset()
        }

        let isDevBuildBlocked = Permissions.isDeveloperBuild && !UpdateChecker.hasCustomFeedOverride()

        let view = UpdateAvailableView(
            release: release,
            currentVersion: currentVersion,
            isDevBuildBlocked: isDevBuildBlocked,
            installer: installer,
            onInstall: { [weak self] in
                self?.installer.install(release: release)
            },
            onCancelInstall: { [weak self] in
                self?.installer.cancel()
            },
            onOpenReleasePage: { [weak self] in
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
        installer.cancel()
        onDidClose()
    }
}
