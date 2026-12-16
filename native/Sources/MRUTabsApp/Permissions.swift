import AppKit
import ApplicationServices
import SwiftUI

public enum Permissions {
    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct OnboardingView: View {
    let onOpenSettings: () -> Void
    let onRecheck: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "rectangle.stack")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Accessibility Permission Required")
                        .font(.headline)
                    Text("MRU Tabs needs Accessibility access to intercept Ctrl+Tab in supported browsers (Brave, Chrome).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("1. Click \"Open Accessibility Settings\" below.")
                Text("2. Enable MRU Tabs in Privacy & Security → Accessibility.")
                Text("3. This window will close automatically once granted.")
            }
            .font(.callout)

            HStack {
                Button("Open Accessibility Settings", action: onOpenSettings)
                    .keyboardShortcut(.defaultAction)
                Spacer()
                Button("Check Now", action: onRecheck)
            }
        }
        .padding(20)
        .frame(width: 440)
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
            onOpenSettings: { Permissions.openAccessibilitySettings() },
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
