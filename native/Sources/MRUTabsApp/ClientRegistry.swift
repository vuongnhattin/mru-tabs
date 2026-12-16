import Foundation
import os

public struct ClientInfo: Sendable {
    public let clientId: Int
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
}

/// Thread-safe registry of connected extension clients (one per Brave profile).
public final class ClientRegistry: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var clients: [Int: ClientInfo] = [:]

    public init() {}

    public func register(clientId: Int) {
        lock.withLock {
            clients[clientId] = ClientInfo(
                clientId: clientId,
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

    /// Returns the best target client:
    /// 1. Client with `focused == true` and the most recent `lastFocusChange`.
    /// 2. If none currently reports `focused == true` (e.g. transient macOS WINDOW_ID_NONE),
    ///    falls back to the client that was most recently focused (or the sole connected client).
    public func targetClientId() -> Int? {
        lock.withLock {
            if let focused = clients.values
                .filter({ $0.focused })
                .max(by: { $0.lastFocusChange < $1.lastFocusChange }) {
                return focused.clientId
            }
            if clients.count == 1 {
                return clients.values.first?.clientId
            }
            return clients.values
                .max(by: { $0.lastFocusedAt < $1.lastFocusedAt })?
                .clientId
        }
    }

    public var hasTargetClient: Bool {
        targetClientId() != nil
    }

    public func summary() -> ClientRegistrySummary {
        lock.withLock {
            let focused = clients.values
                .filter { $0.focused }
                .max(by: { $0.lastFocusChange < $1.lastFocusChange })?
                .clientId
            return ClientRegistrySummary(
                totalClients: clients.count,
                focusedClientId: focused
            )
        }
    }
}
