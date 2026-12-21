import Foundation
import MRUTabsShared

public struct NativeMessagingHostManifest: Codable, Equatable {
    public let name: String
    public let description: String
    public let path: String
    public let type: String
    public let allowedOrigins: [String]

    enum CodingKeys: String, CodingKey {
        case name
        case description
        case path
        case type
        case allowedOrigins = "allowed_origins"
    }

    public init(
        name: String,
        description: String,
        path: String,
        type: String,
        allowedOrigins: [String]
    ) {
        self.name = name
        self.description = description
        self.path = path
        self.type = type
        self.allowedOrigins = allowedOrigins
    }
}

public enum NativeMessagingHostInstaller {
    public static let chromeWebStoreExtensionId = "kbphindbgliclgmhkiebmdlfnofhkjdj"

    public static let browserRelativeBaseDirs: [String] = [
        "Library/Application Support/BraveSoftware/Brave-Browser",
        "Library/Application Support/BraveSoftware/Brave-Browser-Beta",
        "Library/Application Support/BraveSoftware/Brave-Browser-Nightly",
        "Library/Application Support/Google/Chrome",
        "Library/Application Support/Google/Chrome Beta",
        "Library/Application Support/Google/Chrome Dev",
        "Library/Application Support/Google/Chrome Canary",
    ]

    public static func origin(forExtensionId extensionId: String) -> String {
        "chrome-extension://\(extensionId)/"
    }

    public static func bundledExtraExtensionIds(bundle: Bundle = .main) -> [String] {
        guard let extId = bundle.object(forInfoDictionaryKey: "MRUTabsExtensionId") as? String else {
            return []
        }
        let trimmed = extId.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? [] : [trimmed]
    }

    /// Writes `com.mrutabs.relay.json` to each installed browser's `NativeMessagingHosts`
    /// directory when `mrutabs-relay` exists next to the running executable inside `MRUTabs.app`.
    @discardableResult
    public static func installIfBundled(
        executableURL: URL? = Bundle.main.executableURL,
        extraExtensionIds: [String] = bundledExtraExtensionIds(),
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> [URL] {
        guard let executableURL else { return [] }
        let relayURL = executableURL.deletingLastPathComponent().appendingPathComponent("mrutabs-relay")
        guard fileManager.isExecutableFile(atPath: relayURL.path) else {
            return []
        }
        return try install(
            relayPath: relayURL.path,
            extraExtensionIds: extraExtensionIds,
            homeDirectoryURL: homeDirectoryURL,
            fileManager: fileManager
        )
    }

    @discardableResult
    public static func install(
        relayPath: String,
        extraExtensionIds: [String] = [],
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> [URL] {
        let baseURLs = browserRelativeBaseDirs.map {
            homeDirectoryURL.appendingPathComponent($0, isDirectory: true)
        }

        var targetBaseURLs = baseURLs.filter { baseURL in
            var isDir: ObjCBool = false
            return fileManager.fileExists(atPath: baseURL.path, isDirectory: &isDir) && isDir.boolValue
        }

        if targetBaseURLs.isEmpty, let defaultBrave = baseURLs.first {
            targetBaseURLs = [defaultBrave]
        }

        let defaultOrigins = ([chromeWebStoreExtensionId] + extraExtensionIds).map(origin(forExtensionId:))
        var writtenURLs: [URL] = []

        for baseURL in targetBaseURLs {
            let hostDir = baseURL.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
            let manifestURL = hostDir.appendingPathComponent("\(MRUTabsConstants.nativeHostName).json", isDirectory: false)

            let existingOrigins = readAllowedOrigins(at: manifestURL, fileManager: fileManager)
            let mergedOrigins = mergeOrigins(defaultOrigins: defaultOrigins, existingOrigins: existingOrigins)

            let manifest = NativeMessagingHostManifest(
                name: MRUTabsConstants.nativeHostName,
                description: "MRU Tabs native messaging relay",
                path: relayPath,
                type: "stdio",
                allowedOrigins: mergedOrigins
            )

            try fileManager.createDirectory(at: hostDir, withIntermediateDirectories: true)
            let data = try encodeManifest(manifest)
            if let existingData = fileManager.contents(atPath: manifestURL.path), existingData == data {
                continue
            }
            try data.write(to: manifestURL, options: .atomic)
            writtenURLs.append(manifestURL)
        }

        return writtenURLs
    }

    private static func readAllowedOrigins(at url: URL, fileManager: FileManager) -> [String] {
        guard let data = fileManager.contents(atPath: url.path),
              let existing = try? JSONDecoder().decode(NativeMessagingHostManifest.self, from: data)
        else {
            return []
        }
        return existing.allowedOrigins
    }

    private static func mergeOrigins(defaultOrigins: [String], existingOrigins: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for origin in defaultOrigins + existingOrigins where !origin.isEmpty {
            if seen.insert(origin).inserted {
                result.append(origin)
            }
        }
        return result
    }

    private static func encodeManifest(_ manifest: NativeMessagingHostManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(manifest)
        data.append(0x0A)
        return data
    }
}
