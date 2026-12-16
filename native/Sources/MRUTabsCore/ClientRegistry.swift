import Foundation
import os

public struct ClientInfo: Sendable {
    public let clientId: Int
    public let browserPid: pid_t?
    public let browserBundleId: String?
    public var focused: Bool
    public var lastFocusChange: Date
    public var lastFocusedAt: Date
    public var helloReceived: Bool
    public var extVersion: String?
    public var windowId: Int?
}

public struct ClientRegistrySummary: Sendable {
    public let totalClients: Int
    public let focusedClientId: Int?
    public let focusedBrowserBundleId: String?
}

/// Thread-safe registry of connected extension clients (one per browser profile).
public final class ClientRegistry: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var clients: [Int: ClientInfo] = [:]

    public init() {}

    public func register(
        clientId: Int,
        browserPid: pid_t? = nil,
        browserBundleId: String? = nil
    ) {
        lock.withLock {
            clients[clientId] = ClientInfo(
                clientId: clientId,
                browserPid: browserPid,
                browserBundleId: browserBundleId,
                focused: false,
                lastFocusChange: .distantPast,
                lastFocusedAt: .distantPast,
                helloReceived: false,
                extVersion: nil,
                windowId: nil
            )
        }
    }

    public func unregister(clientId: Int) {
        lock.withLock {
            _ = clients.removeValue(forKey: clientId)
        }
    }

    public func handleHello(clientId: Int, extVersion: String, focused: Bool, windowId: Int?) {
        lock.withLock {
            guard var info = clients[clientId] else { return }
            let now = Date()
            info.helloReceived = true
            info.extVersion = extVersion
            info.focused = focused
            info.windowId = windowId
            if focused {
                info.lastFocusChange = now
                info.lastFocusedAt = now
            }
            clients[clientId] = info
        }
    }

    public func handleFocus(clientId: Int, focused: Bool, windowId: Int?) {
        lock.withLock {
            guard var info = clients[clientId] else { return }
            let now = Date()
            info.focused = focused
            info.windowId = windowId
            info.lastFocusChange = now
            if focused {
                info.lastFocusedAt = now
            }
            clients[clientId] = info
        }
    }

    /// Returns the best target client for the specified browser (or across all clients if unspecified):
    /// 1. Client with `focused == true` and the most recent `lastFocusChange`.
    /// 2. If none currently reports `focused == true` (e.g. transient macOS WINDOW_ID_NONE),
    ///    falls back to the sole connected client for that browser (or the most recently focused one).
    /// Never routes to a client known to belong to a different browser.
    public func targetClientId(forBrowserPid browserPid: pid_t? = nil, bundleId: String? = nil) -> Int? {
        lock.withLock {
            let candidates = Self.candidateClients(
                from: Array(clients.values),
                forBrowserPid: browserPid,
                bundleId: bundleId
            )
            guard !candidates.isEmpty else { return nil }

            if let focused = candidates
                .filter({ $0.focused })
                .max(by: { $0.lastFocusChange < $1.lastFocusChange }) {
                return focused.clientId
            }
            if candidates.count == 1 {
                return candidates[0].clientId
            }
            return candidates
                .max(by: { $0.lastFocusedAt < $1.lastFocusedAt })?
                .clientId
        }
    }

    public func hasTargetClient(forBrowserPid browserPid: pid_t? = nil, bundleId: String? = nil) -> Bool {
        targetClientId(forBrowserPid: browserPid, bundleId: bundleId) != nil
    }

    public var hasTargetClient: Bool {
        targetClientId() != nil
    }

    public func summary() -> ClientRegistrySummary {
        lock.withLock {
            let focused = clients.values
                .filter { $0.focused }
                .max(by: { $0.lastFocusChange < $1.lastFocusChange })
            return ClientRegistrySummary(
                totalClients: clients.count,
                focusedClientId: focused?.clientId,
                focusedBrowserBundleId: focused?.browserBundleId
            )
        }
    }

    private static func candidateClients(
        from allClients: [ClientInfo],
        forBrowserPid browserPid: pid_t?,
        bundleId: String?
    ) -> [ClientInfo] {
        if browserPid == nil && bundleId == nil {
            return allClients
        }
        if let browserPid {
            let pidMatches = allClients.filter { $0.browserPid == browserPid }
            if !pidMatches.isEmpty {
                return pidMatches
            }
        }
        if let bundleId, !bundleId.isEmpty {
            let bundleMatches = allClients.filter { $0.browserBundleId == bundleId }
            if !bundleMatches.isEmpty {
                return bundleMatches
            }
        }
        // Only fall back to unattributed clients; never cross-route to another browser.
        return allClients.filter { $0.browserPid == nil && $0.browserBundleId == nil }
    }
}
