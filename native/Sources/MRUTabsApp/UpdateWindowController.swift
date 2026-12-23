import AppKit
import MRUTabsCore
import MRUTabsShared
import SwiftUI

private struct ReleaseNotesMarkdownView: View {
    let blocks: [ReleaseNotesBlock]

    init(markdown: String) {
        self.blocks = ReleaseNotesMarkdown.parse(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                blockView(block, isFirst: index == 0)
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: ReleaseNotesBlock, isFirst: Bool) -> some View {
        switch block {
        case let .heading(level, text):
            inlineText(text)
                .font(headingFont(for: level))
                .foregroundStyle(level >= 3 ? .secondary : .primary)
                .padding(.top, isFirst ? 0 : 4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

        case let .bullet(indent, text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                inlineText(text)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(min(indent, 3)) * 12)

        case let .numbered(marker, indent, text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                inlineText(text)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(min(indent, 3)) * 12)

        case let .codeBlock(code):
            Text(code)
                .font(.caption.monospaced())
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
                .background(Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

        case .divider:
            Divider()
                .padding(.vertical, 2)

        case let .paragraph(text):
            inlineText(text)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1:
            return .subheadline.weight(.semibold)
        case 2:
            return .callout.weight(.semibold)
        default:
            return .caption.weight(.semibold)
        }
    }

    private func inlineText(_ raw: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let attributed = try? AttributedString(markdown: raw, options: options) {
            return Text(attributed)
        }
        return Text(raw)
    }
}

private struct UpdateAvailableView: View {
    let release: AppRelease
    let currentVersion: String
    let isDevBuildBlocked: Bool
    @ObservedObject var installer: UpdateInstaller
    let onInstall: () -> Void
    let onCancelInstall: () -> Void
    let onOpenReleasePage: () -> Void

    private var canInstallInApp: Bool {
        release.zipAsset != nil && !isDevBuildBlocked
    }

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(MRUTabsConstants.appDisplayName) \(release.version.description)")
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Version \(currentVersion) → \(release.version.description)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let notes = release.body, !notes.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Release Notes")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize()

                    ScrollView {
                        ReleaseNotesMarkdownView(markdown: notes)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                    .padding(8)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                    )
                }
            }

            if isDevBuildBlocked {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "hammer.fill")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    Text("Developer build: update via `./scripts/install.sh --dev`, or set `MRUTABS_UPDATE_API_URL` to test locally.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                )
            }

            installStatusSection

            actionButtons
        }
        .padding(16)
        .frame(width: 390)
    }

    @ViewBuilder
    private var installStatusSection: some View {
        switch installer.state {
        case .idle:
            EmptyView()

        case let .downloading(progress, receivedBytes, totalBytes):
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Downloading update…")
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
            progressRow(title: "Verifying checksum…")

        case .extracting:
            progressRow(title: "Extracting update…")

        case .installing:
            progressRow(title: "Installing and relaunching…")

        case let .failed(message):
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.caption)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(8)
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
        VStack(alignment: .leading, spacing: 5) {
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
            HStack {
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
                if canInstallInApp {
                    Button("GitHub Release") {
                        onOpenReleasePage()
                    }
                    .buttonStyle(.link)
                    .controlSize(.small)
                    .fixedSize()

                    Spacer()

                    if case .failed = installer.state {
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
                    Spacer()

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
        currentVersion: String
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
