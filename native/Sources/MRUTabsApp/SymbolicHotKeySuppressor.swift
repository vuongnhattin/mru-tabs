import Carbon.HIToolbox
import CoreGraphics
import Darwin
import Foundation
import os

private let logger = Logger(subsystem: "com.mrutabs", category: "hotkeys")

/// Temporarily disables macOS WindowServer symbolic hotkeys bound to Ctrl+Up / Ctrl+Down
/// (e.g. Mission Control / Application Windows) ONLY while the MRU switcher session is active,
/// and restores them immediately when the session ends or the app terminates.
/// Uses a write-ahead UserDefaults marker so hotkeys are also restored on next launch after a crash.
public final class SymbolicHotKeySuppressor {
    private typealias SetEnabledFn = @convention(c) (Int32, Bool) -> CGError
    private typealias IsEnabledFn = @convention(c) (Int32) -> Bool
    private typealias GetValueFn =
        @convention(c) (Int32, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>) -> CGError

    private static let defaultsKey = "suppressedSymbolicHotKeyIds"
    private static let scanRange: Range<Int32> = 0..<512
    private static let unassignedKeyCode: UInt32 = 0xFFFF

    private static let maskControl: UInt32 = 0x40000
    private static let maskAlternate: UInt32 = 0x80000
    private static let maskCommand: UInt32 = 0x100000

    private static let setEnabled: SetEnabledFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSSetSymbolicHotKeyEnabled") else {
            return nil
        }
        return unsafeBitCast(sym, to: SetEnabledFn.self)
    }()

    private static let isEnabled: IsEnabledFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSIsSymbolicHotKeyEnabled") else {
            return nil
        }
        return unsafeBitCast(sym, to: IsEnabledFn.self)
    }()

    private static let getValue: GetValueFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSGetSymbolicHotKeyValue") else {
            return nil
        }
        return unsafeBitCast(sym, to: GetValueFn.self)
    }()

    private let lock = NSLock()
    private var suppressedIds: Set<Int32> = []
    private var cachedCandidateIds: [Int32]?

    public init() {}

    /// Restores any symbolic hotkeys left suppressed by a previous abnormal exit.
    public func recoverOnLaunch() {
        lock.lock()
        defer { lock.unlock() }

        guard let saved = UserDefaults.standard.array(forKey: Self.defaultsKey) as? [Int],
              !saved.isEmpty else {
            return
        }
        if let setEnabled = Self.setEnabled {
            for raw in saved {
                let id = Int32(raw)
                _ = setEnabled(id, true)
            }
            logger.info("Recovered \(saved.count) previously suppressed symbolic hotkey(s)")
        }
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }

    /// Suppresses currently-enabled symbolic hotkeys bound to Ctrl+Up / Ctrl+Down.
    public func suppressCtrlArrows() {
        lock.lock()
        defer { lock.unlock() }

        guard suppressedIds.isEmpty else { return }
        guard let setEnabled = Self.setEnabled,
              let isEnabled = Self.isEnabled,
              let getValue = Self.getValue else {
            return
        }

        let candidates = resolveCandidateIds(getValue: getValue)
        let activeToSuppress = candidates.filter { isEnabled($0) }
        guard !activeToSuppress.isEmpty else { return }

        // Write-ahead marker before mutating WindowServer state
        UserDefaults.standard.set(activeToSuppress.map(Int.init), forKey: Self.defaultsKey)

        var disabled: Set<Int32> = []
        for id in activeToSuppress {
            if setEnabled(id, false) == .success {
                disabled.insert(id)
            }
        }

        if disabled.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
        } else {
            suppressedIds = disabled
            UserDefaults.standard.set(disabled.map(Int.init).sorted(), forKey: Self.defaultsKey)
            logger.debug("Temporarily suppressed symbolic hotkeys: \(disabled.sorted(), privacy: .public)")
        }
    }

    /// Restores all symbolic hotkeys suppressed by this instance.
    public func restore() {
        lock.lock()
        defer { lock.unlock() }

        guard !suppressedIds.isEmpty else { return }
        if let setEnabled = Self.setEnabled {
            for id in suppressedIds {
                _ = setEnabled(id, true)
            }
            logger.debug("Restored symbolic hotkeys: \(self.suppressedIds.sorted(), privacy: .public)")
        }
        suppressedIds.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }

    private func resolveCandidateIds(getValue: GetValueFn) -> [Int32] {
        if let cached = cachedCandidateIds {
            return cached
        }
        var found: [Int32] = []
        let upCode = UInt32(kVK_UpArrow)
        let downCode = UInt32(kVK_DownArrow)

        for id in Self.scanRange {
            var char: UInt32 = 0
            var keyCode: UInt32 = 0
            var modifiers: UInt32 = 0
            guard getValue(id, &char, &keyCode, &modifiers) == .success,
                  keyCode != Self.unassignedKeyCode else {
                continue
            }
            guard keyCode == upCode || keyCode == downCode else { continue }
            let hasControl = (modifiers & Self.maskControl) != 0
            let hasCommand = (modifiers & Self.maskCommand) != 0
            let hasAlternate = (modifiers & Self.maskAlternate) != 0
            if hasControl && !hasCommand && !hasAlternate {
                found.append(id)
            }
        }
        cachedCandidateIds = found
        return found
    }
}
