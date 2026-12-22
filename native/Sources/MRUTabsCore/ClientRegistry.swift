import Foundation
import os

public struct ClientInfo: Sendable {
    public let clientId: Int
    public let browserPid: pid_t?
    public let browserBundleId: String?
    public var focused: Bool
    public var hasExplicitFocus: Bool
    public var lastFocusChange: Date
    public var lastFocusedAt: Date
    public var helloReceived: Bool
    public var extVersion: String?
    public var windowId: Int?
    public var incognitoAllowed: Bool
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
                hasExplicitFocus: false,
                lastFocusChange: .distantPast,
                lastFocusedAt: .distantPast,
                helloReceived: false,
                extVersion: nil,
                windowId: nil,
                incognitoAllowed: true
            )
        }
    }

    public func unregister(clientId: Int) {
        lock.withLock {
            _ = clients.removeValue(forKey: clientId)
        }
    }

    public func handleHello(
        clientId: Int,
        extVersion: String,
        focused: Bool,
        windowId: Int?,
        incognitoAllowed: Bool? = nil
    ) {
        lock.withLock {
            guard var info = clients[clientId] else { return }
            let now = Date()
            info.helloReceived = true
            info.extVersion = extVersion
            info.focused = focused
            info.windowId = windowId
            if let incognitoAllowed {
                info.incognitoAllowed = incognitoAllowed
            }
            if focused {
                info.lastFocusChange = now
                info.lastFocusedAt = now
            }
            clients[clientId] = info
        }
    }

    public func hasIncognitoAccess(forBrowserPid browserPid: pid_t?, bundleId: String?) -> Bool {
        lock.withLock {
            let candidates = Self.candidateClients(
                from: Array(clients.values),
                forBrowserPid: browserPid,
                bundleId: bundleId
            )
            let ready = candidates.filter { $0.helloReceived }
            guard !ready.isEmpty else { return false }
            return ready.contains { $0.incognitoAllowed }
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
                info.hasExplicitFocus = true
                info.lastFocusedAt = now
                // Only one client per browser can hold explicit window focus at a time.
                for (otherId, var other) in clients where otherId != clientId {
                    if let pid = info.browserPid, other.browserPid == pid {
                        other.hasExplicitFocus = false
                        clients[otherId] = other
                    }
                }
            } else {
                info.hasExplicitFocus = false
            }
            clients[clientId] = info
        }
    }

    /// Returns the best target client(s) for the specified browser (or across all clients if unspecified):
    /// 1. If a client holds explicit focus (`handleFocus(focused: true)`), returns only that client.
    /// 2. Otherwise (e.g. during browser startup when multiple profiles may all report `focused == true`
    ///    in `hello`, or transient macOS WINDOW_ID_NONE), returns all candidate clients ordered by
    ///    readiness (`focused`, `helloReceived`, `lastFocusedAt`).
    /// Never routes to a client known to belong to a different browser.
    public func targetClientIds(forBrowserPid browserPid: pid_t? = nil, bundleId: String? = nil) -> [Int] {
        lock.withLock {
            let candidates = Self.candidateClients(
                from: Array(clients.values),
                forBrowserPid: browserPid,
                bundleId: bundleId
            )
            guard !candidates.isEmpty else { return [] }

            if let explicit = candidates
                .filter({ $0.hasExplicitFocus })
                .max(by: { $0.lastFocusChange < $1.lastFocusChange }) {
                return [explicit.clientId]
            }

            let focusedCandidates = candidates.filter { $0.focused }
            if focusedCandidates.count == 1 {
                return [focusedCandidates[0].clientId]
            }

            return candidates
                .sorted { lhs, rhs in
                    if lhs.focused != rhs.focused {
                        return lhs.focused && !rhs.focused
                    }
                    if lhs.helloReceived != rhs.helloReceived {
                        return lhs.helloReceived && !rhs.helloReceived
                    }
                    return lhs.lastFocusedAt > rhs.lastFocusedAt
                }
                .map(\.clientId)
        }
    }

    public func targetClientId(forBrowserPid browserPid: pid_t? = nil, bundleId: String? = nil) -> Int? {
        targetClientIds(forBrowserPid: browserPid, bundleId: bundleId).first
    }

    public func hasTargetClient(forBrowserPid browserPid: pid_t? = nil, bundleId: String? = nil) -> Bool {
        targetClientId(forBrowserPid: browserPid, bundleId: bundleId) != nil
    }

    public func hasFocusedClient(forBrowserPid browserPid: pid_t? = nil, bundleId: String? = nil) -> Bool {
        lock.withLock {
            let candidates = Self.candidateClients(
                from: Array(clients.values),
                forBrowserPid: browserPid,
                bundleId: bundleId
            )
            return candidates.contains { $0.focused || $0.hasExplicitFocus }
        }
    }

    public var hasTargetClient: Bool {
        targetClientId() != nil
    }

    public func clientInfo(for clientId: Int) -> ClientInfo? {
        lock.withLock {
            clients[clientId]
        }
    }

    public func allClients() -> [ClientInfo] {
        lock.withLock {
            Array(clients.values)
        }
    }

    public func connectedBrowserBundleIds() -> Set<String> {
        lock.withLock {
            Set(clients.values.compactMap { info -> String? in
                guard info.helloReceived, let bundleId = info.browserBundleId, !bundleId.isEmpty else {
                    return nil
                }
                return bundleId
            })
        }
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
