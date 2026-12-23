import CryptoKit
import Foundation

public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease?.isEmpty == true ? nil : prerelease
    }

    public init?(string: String) {
        var trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }

        // Strip SemVer build metadata (+...)
        if let plusIndex = trimmed.firstIndex(of: "+") {
            trimmed = String(trimmed[..<plusIndex])
        }

        let corePart: String
        let prereleasePart: String?
        if let dashIndex = trimmed.firstIndex(of: "-") {
            corePart = String(trimmed[..<dashIndex])
            let pre = String(trimmed[trimmed.index(after: dashIndex)...])
            guard !pre.isEmpty else { return nil }
            prereleasePart = pre
        } else {
            corePart = trimmed
            prereleasePart = nil
        }

        let components = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard !components.isEmpty, components.count <= 3 else { return nil }

        var nums: [Int] = []
        for component in components {
            guard !component.isEmpty,
                  component.allSatisfy(\.isASCII),
                  component.allSatisfy(\.isNumber),
                  let value = Int(component),
                  value >= 0 else {
                return nil
            }
            nums.append(value)
        }

        self.major = nums[0]
        self.minor = nums.count > 1 ? nums[1] : 0
        self.patch = nums.count > 2 ? nums[2] : 0
        self.prerelease = prereleasePart
    }

    public var description: String {
        let base = "\(major).\(minor).\(patch)"
        if let prerelease {
            return "\(base)-\(prerelease)"
        }
        return base
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        case let (.some(lPre), .some(rPre)):
            return comparePrerelease(lPre, rPre)
        }
    }

    private static func comparePrerelease(_ lhs: String, _ rhs: String) -> Bool {
        let lParts = lhs.split(separator: ".", omittingEmptySubsequences: false)
        let rParts = rhs.split(separator: ".", omittingEmptySubsequences: false)
        for (lPart, rPart) in zip(lParts, rParts) {
            if lPart == rPart { continue }
            let lInt = Int(lPart)
            let rInt = Int(rPart)
            switch (lInt, rInt) {
            case let (.some(li), .some(ri)):
                return li < ri
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            case (nil, nil):
                return lPart < rPart
            }
        }
        return lParts.count < rParts.count
    }
}

public struct AppReleaseAsset: Equatable, Sendable {
    public let name: String
    public let downloadURL: URL
    public let size: Int64?

    public init(name: String, downloadURL: URL, size: Int64? = nil) {
        self.name = name
        self.downloadURL = downloadURL
        self.size = size
    }
}

public struct AppRelease: Equatable, Sendable {
    public let version: AppVersion
    public let tagName: String
    public let name: String?
    public let htmlURL: URL
    public let body: String?
    public let publishedAt: Date?
    public let assets: [AppReleaseAsset]

    public init(
        version: AppVersion,
        tagName: String,
        name: String? = nil,
        htmlURL: URL,
        body: String? = nil,
        publishedAt: Date? = nil,
        assets: [AppReleaseAsset] = []
    ) {
        self.version = version
        self.tagName = tagName
        self.name = name
        self.htmlURL = htmlURL
        self.body = body
        self.publishedAt = publishedAt
        self.assets = assets
    }

    public var zipAsset: AppReleaseAsset? {
        let zips = assets.filter { $0.name.lowercased().hasSuffix(".zip") }
        if let preferred = zips.first(where: { $0.name.lowercased().contains("mrutabs") }) {
            return preferred
        }
        return zips.first
    }

    public var checksumsAsset: AppReleaseAsset? {
        if let exact = assets.first(where: { $0.name.caseInsensitiveCompare("SHA256SUMS.txt") == .orderedSame }) {
            return exact
        }
        return assets.first(where: {
            let lower = $0.name.lowercased()
            return lower.contains("sha256") && lower.hasSuffix(".txt")
        })
    }
}

public enum GitHubReleaseParserError: Error, LocalizedError, Equatable {
    case invalidJSON
    case invalidVersionTag(String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "Could not decode release information."
        case let .invalidVersionTag(tag):
            return "Invalid release version tag: \(tag)"
        }
    }
}

public enum GitHubReleaseParser {
    public static let latestReleaseAPIURL = URL(
        string: "https://api.github.com/repos/vuongnhattin/mru-tabs/releases/latest"
    )!
    public static let releasesPageURL = URL(
        string: "https://github.com/vuongnhattin/mru-tabs/releases/latest"
    )!

    private struct RawAsset: Decodable {
        let name: String
        let browserDownloadURL: String
        let size: Int64?

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }

    private struct RawRelease: Decodable {
        let tagName: String
        let name: String?
        let htmlURL: String?
        let body: String?
        let draft: Bool?
        let prerelease: Bool?
        let publishedAt: String?
        let assets: [RawAsset]?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case htmlURL = "html_url"
            case body
            case draft
            case prerelease
            case publishedAt = "published_at"
            case assets
        }
    }

    public static func parseLatestRelease(from data: Data) throws -> AppRelease? {
        let raw: RawRelease
        do {
            raw = try JSONDecoder().decode(RawRelease.self, from: data)
        } catch {
            throw GitHubReleaseParserError.invalidJSON
        }

        if raw.draft == true || raw.prerelease == true {
            return nil
        }

        guard let version = AppVersion(string: raw.tagName) else {
            throw GitHubReleaseParserError.invalidVersionTag(raw.tagName)
        }

        let url = raw.htmlURL.flatMap(URL.init(string:)) ?? releasesPageURL
        let trimmedBody = raw.body?.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = (trimmedBody?.isEmpty == false) ? trimmedBody : nil
        let publishedAt = raw.publishedAt.flatMap { ISO8601DateFormatter().date(from: $0) }

        let assets: [AppReleaseAsset] = (raw.assets ?? []).compactMap { asset in
            guard let downloadURL = URL(string: asset.browserDownloadURL) else { return nil }
            return AppReleaseAsset(name: asset.name, downloadURL: downloadURL, size: asset.size)
        }

        return AppRelease(
            version: version,
            tagName: raw.tagName,
            name: raw.name,
            htmlURL: url,
            body: body,
            publishedAt: publishedAt,
            assets: assets
        )
    }
}

public enum UpdateDecision: Equatable, Sendable {
    case upToDate
    case updateAvailable(AppRelease)

    public static func evaluate(
        currentVersionString: String,
        latestRelease: AppRelease?
    ) -> UpdateDecision {
        guard let latestRelease,
              let currentVersion = AppVersion(string: currentVersionString) else {
            return .upToDate
        }
        return latestRelease.version > currentVersion
            ? .updateAvailable(latestRelease)
            : .upToDate
    }

    public static func shouldNotifyAutomatically(
        release: AppRelease,
        skippedVersion: String?,
        lastNotifiedVersion: String?
    ) -> Bool {
        let versionString = release.version.description
        if skippedVersion == versionString { return false }
        if lastNotifiedVersion == versionString { return false }
        return true
    }
}

public enum SHA256Checksums {
    public static func parse(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }

            guard let separatorIndex = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else {
                continue
            }

            let hashPart = String(line[..<separatorIndex]).lowercased()
            guard hashPart.count == 64, hashPart.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
                continue
            }

            var filenamePart = line[separatorIndex...].trimmingCharacters(in: .whitespaces)
            if filenamePart.hasPrefix("*") {
                filenamePart.removeFirst()
            }
            if filenamePart.hasPrefix("./") {
                filenamePart.removeFirst(2)
            }
            guard !filenamePart.isEmpty else { continue }
            result[filenamePart] = hashPart
        }
        return result
    }

    public static func expectedHash(forFilename filename: String, in text: String) -> String? {
        let map = parse(text)
        if let exact = map[filename] {
            return exact
        }
        let base = URL(fileURLWithPath: filename).lastPathComponent
        return map[base]
    }

    public static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

public struct ValidatedAppBundle: Equatable, Sendable {
    public let appURL: URL
    public let bundleIdentifier: String
    public let executableName: String
    public let shortVersion: String?

    public init(
        appURL: URL,
        bundleIdentifier: String,
        executableName: String,
        shortVersion: String?
    ) {
        self.appURL = appURL
        self.bundleIdentifier = bundleIdentifier
        self.executableName = executableName
        self.shortVersion = shortVersion
    }
}

public enum UpdateBundleValidationError: Error, LocalizedError, Equatable {
    case appBundleNotFound
    case missingInfoPlist
    case missingBundleIdentifier
    case bundleIdentifierMismatch(expected: String, actual: String)
    case missingExecutable(String)

    public var errorDescription: String? {
        switch self {
        case .appBundleNotFound:
            return "The downloaded archive does not contain an application bundle."
        case .missingInfoPlist:
            return "The downloaded application is missing Info.plist."
        case .missingBundleIdentifier:
            return "The downloaded application has no bundle identifier."
        case let .bundleIdentifierMismatch(expected, actual):
            return "Bundle identifier mismatch (expected \(expected), found \(actual))."
        case let .missingExecutable(name):
            return "The downloaded application is missing its executable (\(name))."
        }
    }
}

public enum UpdateBundleValidator {
    public static func findAppBundle(in directory: URL, fileManager: FileManager = .default) -> URL? {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if entry.lastPathComponent == "__MACOSX" { continue }
            if entry.pathExtension.lowercased() == "app" {
                return entry
            }
        }

        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if entry.lastPathComponent == "__MACOSX" { continue }
            let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            if let nested = try? fileManager.contentsOfDirectory(
                at: entry,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                if let found = nested.first(where: { $0.pathExtension.lowercased() == "app" }) {
                    return found
                }
            }
        }

        return nil
    }

    public static func validateExtractedApp(
        at appURL: URL,
        expectedBundleIdentifier: String,
        fileManager: FileManager = .default
    ) throws -> ValidatedAppBundle {
        var isDir: ObjCBool = false
        guard appURL.pathExtension.lowercased() == "app",
              fileManager.fileExists(atPath: appURL.path, isDirectory: &isDir),
              isDir.boolValue else {
            throw UpdateBundleValidationError.appBundleNotFound
        }

        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: infoPlistURL),
              let plistObject = try? PropertyListSerialization.propertyList(from: plistData, format: nil),
              let info = plistObject as? [String: Any] else {
            throw UpdateBundleValidationError.missingInfoPlist
        }

        guard let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty else {
            throw UpdateBundleValidationError.missingBundleIdentifier
        }

        guard bundleID == expectedBundleIdentifier else {
            throw UpdateBundleValidationError.bundleIdentifierMismatch(
                expected: expectedBundleIdentifier,
                actual: bundleID
            )
        }

        guard let executableName = info["CFBundleExecutable"] as? String, !executableName.isEmpty else {
            throw UpdateBundleValidationError.missingExecutable("CFBundleExecutable")
        }

        let executableURL = appURL
            .appendingPathComponent("Contents/MacOS", isDirectory: true)
            .appendingPathComponent(executableName)
        guard fileManager.isExecutableFile(atPath: executableURL.path) else {
            throw UpdateBundleValidationError.missingExecutable(executableName)
        }

        let shortVersion = info["CFBundleShortVersionString"] as? String
        return ValidatedAppBundle(
            appURL: appURL,
            bundleIdentifier: bundleID,
            executableName: executableName,
            shortVersion: shortVersion
        )
    }
}
