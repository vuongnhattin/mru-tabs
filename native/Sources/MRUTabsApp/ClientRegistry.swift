import Foundation
import os

public struct ClientInfo: Sendable {
    public let clientId: Int
    public var focused: Bool
    public var lastFocusChange: Date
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
            info.helloReceived = true
            info.extVersion = extVersion
            info.focused = focused
            info.windowId = windowId
            if focused {
                info.lastFocusChange = Date()
            }
            clients[clientId] = info
        }
    }

    public func handleFocus(clientId: Int, focused: Bool, windowId: Int?) {
        lock.withLock {
            guard var info = clients[clientId] else { return }
            info.focused = focused
            info.windowId = windowId
            info.lastFocusChange = Date()
            clients[clientId] = info
        }
    }

    /// Returns the clientId with `focused == true` and the most recent `lastFocusChange`.
    public func targetClientId() -> Int? {
        lock.withLock {
            clients.values
                .filter { $0.focused }
                .max(by: { $0.lastFocusChange < $1.lastFocusChange })?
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
