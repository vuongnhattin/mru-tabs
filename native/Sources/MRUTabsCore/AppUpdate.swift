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

public struct AppRelease: Equatable, Sendable {
    public let version: AppVersion
    public let tagName: String
    public let name: String?
    public let htmlURL: URL
    public let body: String?
    public let publishedAt: Date?

    public init(
        version: AppVersion,
        tagName: String,
        name: String? = nil,
        htmlURL: URL,
        body: String? = nil,
        publishedAt: Date? = nil
    ) {
        self.version = version
        self.tagName = tagName
        self.name = name
        self.htmlURL = htmlURL
        self.body = body
        self.publishedAt = publishedAt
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

    private struct RawRelease: Decodable {
        let tagName: String
        let name: String?
        let htmlURL: String?
        let body: String?
        let draft: Bool?
        let prerelease: Bool?
        let publishedAt: String?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case htmlURL = "html_url"
            case body
            case draft
            case prerelease
            case publishedAt = "published_at"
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

        return AppRelease(
            version: version,
            tagName: raw.tagName,
            name: raw.name,
            htmlURL: url,
            body: body,
            publishedAt: publishedAt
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
