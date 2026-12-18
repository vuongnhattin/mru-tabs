import Foundation

public struct TabItem: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let tabId: Int
    public let windowId: Int
    public let title: String
    public let url: String

    public var id: Int { tabId }

    public init(tabId: Int, windowId: Int, title: String, url: String) {
        self.tabId = tabId
        self.windowId = windowId
        self.title = title
        self.url = url
    }

    public var displayDomain: String {
        guard let parsed = URL(string: url) else { return url }
        if let host = parsed.host, !host.isEmpty {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        if let scheme = parsed.scheme, !scheme.isEmpty {
            return "\(scheme)://\(parsed.path)"
        }
        return url
    }
}

public enum ExtensionMessage: Equatable, Sendable {
    case hello(protocolVersion: Int, extVersion: String, focused: Bool, windowId: Int?, incognitoAllowed: Bool? = nil)
    case focus(focused: Bool, windowId: Int?)
    case tabs(sessionId: Int, tabs: [TabItem])
    case icons(sessionId: Int, icons: [String: String])
    case checkPermission
    case error(sessionId: Int?, message: String)
}

extension ExtensionMessage: Codable {
    private enum CodingKeys: String, CodingKey {
        case type
        case `protocol`
        case extVersion
        case focused
        case windowId
        case sessionId
        case tabs
        case icons
        case message
        case incognitoAllowed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)

        switch type {
        case "hello":
            let proto = try container.decode(Int.self, forKey: .protocol)
            let extVersion = try container.decode(String.self, forKey: .extVersion)
            let focused = try container.decode(Bool.self, forKey: .focused)
            let windowId = try container.decodeIfPresent(Int.self, forKey: .windowId)
            let incognitoAllowed = try container.decodeIfPresent(Bool.self, forKey: .incognitoAllowed)
            self = .hello(
                protocolVersion: proto,
                extVersion: extVersion,
                focused: focused,
                windowId: windowId,
                incognitoAllowed: incognitoAllowed
            )
        case "focus":
            let focused = try container.decode(Bool.self, forKey: .focused)
            let windowId = try container.decodeIfPresent(Int.self, forKey: .windowId)
            self = .focus(focused: focused, windowId: windowId)
        case "tabs":
            let sessionId = try container.decode(Int.self, forKey: .sessionId)
            let tabs = try container.decode([TabItem].self, forKey: .tabs)
            self = .tabs(sessionId: sessionId, tabs: tabs)
        case "icons":
            let sessionId = try container.decode(Int.self, forKey: .sessionId)
            let icons = try container.decode([String: String].self, forKey: .icons)
            self = .icons(sessionId: sessionId, icons: icons)
        case "check_permission":
            self = .checkPermission
        case "error":
            let sessionId = try container.decodeIfPresent(Int.self, forKey: .sessionId)
            let message = try container.decode(String.self, forKey: .message)
            self = .error(sessionId: sessionId, message: message)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown ExtensionMessage type: \(type)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .hello(proto, extVersion, focused, windowId, incognitoAllowed):
            try container.encode("hello", forKey: .type)
            try container.encode(proto, forKey: .protocol)
            try container.encode(extVersion, forKey: .extVersion)
            try container.encode(focused, forKey: .focused)
            try container.encode(windowId, forKey: .windowId)
            try container.encodeIfPresent(incognitoAllowed, forKey: .incognitoAllowed)
        case let .focus(focused, windowId):
            try container.encode("focus", forKey: .type)
            try container.encode(focused, forKey: .focused)
            try container.encode(windowId, forKey: .windowId)
        case let .tabs(sessionId, tabs):
            try container.encode("tabs", forKey: .type)
            try container.encode(sessionId, forKey: .sessionId)
            try container.encode(tabs, forKey: .tabs)
        case let .icons(sessionId, icons):
            try container.encode("icons", forKey: .type)
            try container.encode(sessionId, forKey: .sessionId)
            try container.encode(icons, forKey: .icons)
        case .checkPermission:
            try container.encode("check_permission", forKey: .type)
        case let .error(sessionId, message):
            try container.encode("error", forKey: .type)
            try container.encodeIfPresent(sessionId, forKey: .sessionId)
            try container.encode(message, forKey: .message)
        }
    }
}

public enum AppMessage: Equatable, Sendable {
    case begin(sessionId: Int)
    case commit(sessionId: Int, presses: Int)
    case closeTab(sessionId: Int, tabId: Int)
    case cancel(sessionId: Int)
    case permissionStatus(granted: Bool, message: String?)
    case error(sessionId: Int?, message: String)
    case hostReady
}

extension AppMessage: Codable {
    private enum CodingKeys: String, CodingKey {
        case type
        case sessionId
        case presses
        case tabId
        case granted
        case message
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)

        switch type {
        case "begin":
            let sessionId = try container.decode(Int.self, forKey: .sessionId)
            self = .begin(sessionId: sessionId)
        case "commit":
            let sessionId = try container.decode(Int.self, forKey: .sessionId)
            let presses = try container.decode(Int.self, forKey: .presses)
            self = .commit(sessionId: sessionId, presses: presses)
        case "closeTab":
            let sessionId = try container.decode(Int.self, forKey: .sessionId)
            let tabId = try container.decode(Int.self, forKey: .tabId)
            self = .closeTab(sessionId: sessionId, tabId: tabId)
        case "cancel":
            let sessionId = try container.decode(Int.self, forKey: .sessionId)
            self = .cancel(sessionId: sessionId)
        case "permission_status":
            let granted = try container.decode(Bool.self, forKey: .granted)
            let message = try container.decodeIfPresent(String.self, forKey: .message)
            self = .permissionStatus(granted: granted, message: message)
        case "error":
            let sessionId = try container.decodeIfPresent(Int.self, forKey: .sessionId)
            let message = try container.decode(String.self, forKey: .message)
            self = .error(sessionId: sessionId, message: message)
        case "host_ready":
            self = .hostReady
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown AppMessage type: \(type)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .begin(sessionId):
            try container.encode("begin", forKey: .type)
            try container.encode(sessionId, forKey: .sessionId)
        case let .commit(sessionId, presses):
            try container.encode("commit", forKey: .type)
            try container.encode(sessionId, forKey: .sessionId)
            try container.encode(presses, forKey: .presses)
        case let .closeTab(sessionId, tabId):
            try container.encode("closeTab", forKey: .type)
            try container.encode(sessionId, forKey: .sessionId)
            try container.encode(tabId, forKey: .tabId)
        case let .cancel(sessionId):
            try container.encode("cancel", forKey: .type)
            try container.encode(sessionId, forKey: .sessionId)
        case let .permissionStatus(granted, message):
            try container.encode("permission_status", forKey: .type)
            try container.encode(granted, forKey: .granted)
            try container.encodeIfPresent(message, forKey: .message)
        case let .error(sessionId, message):
            try container.encode("error", forKey: .type)
            try container.encodeIfPresent(sessionId, forKey: .sessionId)
            try container.encode(message, forKey: .message)
        case .hostReady:
            try container.encode("host_ready", forKey: .type)
        }
    }
}
