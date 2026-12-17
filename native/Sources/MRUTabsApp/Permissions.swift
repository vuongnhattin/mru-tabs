import AppKit
import ApplicationServices
import SwiftUI

public enum Permissions {
    /// macOS 27+ restricts global Accessibility to assistive apps and uses
    /// Privacy & Security → Override System & App Protections for per-app control.
    public static var usesPerAppProtectionOverride: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        )
    }

    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func openPermissionSettings() {
        let primary = usesPerAppProtectionOverride
            ? "x-apple.systempreferences:com.apple.preference.security?Privacy_AccessibilityApps"
            : "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        if let url = URL(string: primary), NSWorkspace.shared.open(url) {
            return
        }
        if let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            NSWorkspace.shared.open(fallback)
        }
    }
}

private struct OnboardingView: View {
    let usesPerAppOverride: Bool
    let onOpenSettings: () -> Void
    let onRecheck: () -> Void

    private var titleText: String {
        usesPerAppOverride
            ? "App Control Permission Required"
            : "Accessibility Permission Required"
    }

    private var subtitleText: String {
        usesPerAppOverride
            ? "MRU Tabs needs permission to intercept Ctrl+Tab in supported browsers (Brave, Chrome)."
            : "MRU Tabs needs Accessibility access to intercept Ctrl+Tab in supported browsers (Brave, Chrome)."
    }

    private var buttonTitle: String {
        usesPerAppOverride
            ? "Open Privacy & Security Settings"
            : "Open Accessibility Settings"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "rectangle.stack")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(.headline)
                    Text(subtitleText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                if usesPerAppOverride {
                    Text("1. Click \"\(buttonTitle)\" below.")
                    Text("2. In Override System & App Protections, add MRU Tabs and allow it to control Brave (or Chrome).")
                        .fixedSize(horizontal: false, vertical: true)
                    Text("3. Make sure your browser is running; this window will close automatically once granted.")
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("1. Click \"\(buttonTitle)\" below.")
                    Text("2. Enable MRU Tabs in Privacy & Security → Accessibility.")
                        .fixedSize(horizontal: false, vertical: true)
                    Text("3. This window will close automatically once granted.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout)

            HStack {
                Button(buttonTitle, action: onOpenSettings)
                    .keyboardShortcut(.defaultAction)
                Spacer()
                Button("Check Now", action: onRecheck)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

public final class OnboardingWindowController {
    private var window: NSWindow?

    public init() {}

    public func show(onRecheck: @escaping () -> Void) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = OnboardingView(
            usesPerAppOverride: Permissions.usesPerAppProtectionOverride,
            onOpenSettings: { Permissions.openPermissionSettings() },
            onRecheck: onRecheck
        )
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = "MRU Tabs Setup"
        win.styleMask = [.titled, .closable]
        win.isReleasedWhenClosed = false
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
    }

    public func close() {
        window?.close()
        window = nil
    }
}
