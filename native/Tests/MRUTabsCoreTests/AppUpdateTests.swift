import Foundation
import XCTest
@testable import MRUTabsCore

final class AppUpdateTests: XCTestCase {
    func testAppVersionParsingAndComparison() {
        XCTAssertEqual(AppVersion(string: "v0.1.0"), AppVersion(major: 0, minor: 1, patch: 0))
        XCTAssertEqual(AppVersion(string: "V1.2.3"), AppVersion(major: 1, minor: 2, patch: 3))
        XCTAssertEqual(AppVersion(string: "0.2"), AppVersion(major: 0, minor: 2, patch: 0))
        XCTAssertEqual(AppVersion(string: "1.2.3+build.42"), AppVersion(major: 1, minor: 2, patch: 3))
        XCTAssertEqual(AppVersion(string: "v0.2.0-beta.1")?.description, "0.2.0-beta.1")

        XCTAssertNil(AppVersion(string: ""))
        XCTAssertNil(AppVersion(string: "v"))
        XCTAssertNil(AppVersion(string: "abc"))
        XCTAssertNil(AppVersion(string: "1.2.3.4"))
        XCTAssertNil(AppVersion(string: "1.2-"))

        XCTAssertTrue(AppVersion(string: "0.1.0")! < AppVersion(string: "0.2.0")!)
        XCTAssertTrue(AppVersion(string: "0.2.0")! < AppVersion(string: "0.10.0")!)
        XCTAssertTrue(AppVersion(string: "0.9.9")! < AppVersion(string: "1.0.0")!)
        XCTAssertTrue(AppVersion(string: "0.2.0-beta.1")! < AppVersion(string: "0.2.0")!)
        XCTAssertTrue(AppVersion(string: "0.2.0-beta.2")! < AppVersion(string: "0.2.0-beta.10")!)
        XCTAssertFalse(AppVersion(string: "0.2.0")! < AppVersion(string: "0.2.0")!)
    }

    func testParseValidGitHubRelease() throws {
        let json = """
        {
          "tag_name": "v0.2.0",
          "name": "v0.2.0",
          "html_url": "https://github.com/vuongnhattin/mru-tabs/releases/tag/v0.2.0",
          "body": "Bug fixes and update notifications.",
          "draft": false,
          "prerelease": false,
          "published_at": "2026-12-22T09:00:00Z"
        }
        """.data(using: .utf8)!

        let release = try GitHubReleaseParser.parseLatestRelease(from: json)
        XCTAssertNotNil(release)
        XCTAssertEqual(release?.version, AppVersion(major: 0, minor: 2, patch: 0))
        XCTAssertEqual(release?.tagName, "v0.2.0")
        XCTAssertEqual(
            release?.htmlURL.absoluteString,
            "https://github.com/vuongnhattin/mru-tabs/releases/tag/v0.2.0"
        )
        XCTAssertEqual(release?.body, "Bug fixes and update notifications.")
        XCTAssertNotNil(release?.publishedAt)
    }

    func testParseSkipsDraftAndPrerelease() throws {
        let draftJSON = """
        { "tag_name": "v0.3.0", "draft": true, "prerelease": false }
        """.data(using: .utf8)!
        XCTAssertNil(try GitHubReleaseParser.parseLatestRelease(from: draftJSON))

        let prereleaseJSON = """
        { "tag_name": "v0.3.0-rc.1", "draft": false, "prerelease": true }
        """.data(using: .utf8)!
        XCTAssertNil(try GitHubReleaseParser.parseLatestRelease(from: prereleaseJSON))
    }

    func testParseRejectsInvalidTagAndInvalidJSON() {
        let badTag = """
        { "tag_name": "release-next", "draft": false, "prerelease": false }
        """.data(using: .utf8)!
        XCTAssertThrowsError(try GitHubReleaseParser.parseLatestRelease(from: badTag))

        let badJSON = "not json".data(using: .utf8)!
        XCTAssertThrowsError(try GitHubReleaseParser.parseLatestRelease(from: badJSON))
    }

    func testUpdateDecisionEvaluationAndAutoNotifyPolicy() {
        let v020 = AppRelease(
            version: AppVersion(major: 0, minor: 2, patch: 0),
            tagName: "v0.2.0",
            htmlURL: GitHubReleaseParser.releasesPageURL
        )

        XCTAssertEqual(
            UpdateDecision.evaluate(currentVersionString: "0.1.0", latestRelease: v020),
            .updateAvailable(v020)
        )
        XCTAssertEqual(
            UpdateDecision.evaluate(currentVersionString: "0.2.0", latestRelease: v020),
            .upToDate
        )
        XCTAssertEqual(
            UpdateDecision.evaluate(currentVersionString: "0.3.0", latestRelease: v020),
            .upToDate
        )
        XCTAssertEqual(
            UpdateDecision.evaluate(currentVersionString: "0.1.0", latestRelease: nil),
            .upToDate
        )

        XCTAssertTrue(
            UpdateDecision.shouldNotifyAutomatically(
                release: v020,
                skippedVersion: nil,
                lastNotifiedVersion: nil
            )
        )
        XCTAssertFalse(
            UpdateDecision.shouldNotifyAutomatically(
                release: v020,
                skippedVersion: "0.2.0",
                lastNotifiedVersion: nil
            )
        )
        XCTAssertFalse(
            UpdateDecision.shouldNotifyAutomatically(
                release: v020,
                skippedVersion: nil,
                lastNotifiedVersion: "0.2.0"
            )
        )
        XCTAssertTrue(
            UpdateDecision.shouldNotifyAutomatically(
                release: v020,
                skippedVersion: "0.1.5",
                lastNotifiedVersion: "0.1.5"
            )
        )
    }
}
