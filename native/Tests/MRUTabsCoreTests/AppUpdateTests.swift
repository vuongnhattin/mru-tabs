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

    func testParseReleaseAssetsAndSelection() throws {
        let json = """
        {
          "tag_name": "v0.3.0",
          "name": "v0.3.0",
          "html_url": "https://github.com/vuongnhattin/mru-tabs/releases/tag/v0.3.0",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "MRUTabs-0.3.0.zip",
              "browser_download_url": "https://github.com/vuongnhattin/mru-tabs/releases/download/v0.3.0/MRUTabs-0.3.0.zip",
              "size": 1234567
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://github.com/vuongnhattin/mru-tabs/releases/download/v0.3.0/SHA256SUMS.txt",
              "size": 92
            }
          ]
        }
        """.data(using: .utf8)!

        let release = try XCTUnwrap(GitHubReleaseParser.parseLatestRelease(from: json))
        XCTAssertEqual(release.assets.count, 2)
        XCTAssertEqual(release.zipAsset?.name, "MRUTabs-0.3.0.zip")
        XCTAssertEqual(release.zipAsset?.size, 1_234_567)
        XCTAssertEqual(release.checksumsAsset?.name, "SHA256SUMS.txt")
    }

    func testSHA256ChecksumsParsingAndFileHashing() throws {
        let text = """
        # comment line
        A68291B104EF9A838C0BDAE265FEF523BAB02F75FF531267DF30134006950689  MRUTabs-0.2.0.zip
        0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef *./other.zip
        not-a-valid-hash  ignored.zip
        """

        XCTAssertEqual(
            SHA256Checksums.expectedHash(forFilename: "MRUTabs-0.2.0.zip", in: text),
            "a68291b104ef9a838c0bdae265fef523bab02f75ff531267df30134006950689"
        )
        XCTAssertEqual(
            SHA256Checksums.expectedHash(forFilename: "other.zip", in: text),
            "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        )
        XCTAssertNil(SHA256Checksums.expectedHash(forFilename: "missing.zip", in: text))

        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("mrutabs-sha-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpFile) }
        try Data("hello world".utf8).write(to: tmpFile)

        // sha256("hello world")
        XCTAssertEqual(
            try SHA256Checksums.sha256Hex(of: tmpFile),
            "b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9"
        )
    }

    func testUpdateBundleValidator() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mrutabs-bundle-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }

        let macosxJunk = root.appendingPathComponent("__MACOSX/MRUTabs.app", isDirectory: true)
        try fm.createDirectory(at: macosxJunk, withIntermediateDirectories: true)

        let appURL = root.appendingPathComponent("MRUTabs (Developer).app", isDirectory: true)
        let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.mrutabs.app.dev",
            "CFBundleExecutable": "MRUTabsDeveloper",
            "CFBundleShortVersionString": "9.9.9"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: appURL.appendingPathComponent("Contents/Info.plist"))

        let execURL = macOSDir.appendingPathComponent("MRUTabsDeveloper")
        try Data("#!/bin/sh\n".utf8).write(to: execURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)

        XCTAssertEqual(
            UpdateBundleValidator.findAppBundle(in: root)?.resolvingSymlinksInPath(),
            appURL.resolvingSymlinksInPath()
        )

        let validated = try UpdateBundleValidator.validateExtractedApp(
            at: appURL,
            expectedBundleIdentifier: "com.mrutabs.app.dev"
        )
        XCTAssertEqual(validated.bundleIdentifier, "com.mrutabs.app.dev")
        XCTAssertEqual(validated.executableName, "MRUTabsDeveloper")
        XCTAssertEqual(validated.shortVersion, "9.9.9")

        // Rejects mismatched bundle ID (e.g., dev vs production)
        XCTAssertThrowsError(
            try UpdateBundleValidator.validateExtractedApp(
                at: appURL,
                expectedBundleIdentifier: "com.mrutabs.app"
            )
        ) { error in
            XCTAssertEqual(
                error as? UpdateBundleValidationError,
                .bundleIdentifierMismatch(expected: "com.mrutabs.app", actual: "com.mrutabs.app.dev")
            )
        }

        // Rejects missing executable
        try fm.removeItem(at: execURL)
        XCTAssertThrowsError(
            try UpdateBundleValidator.validateExtractedApp(
                at: appURL,
                expectedBundleIdentifier: "com.mrutabs.app.dev"
            )
        ) { error in
            XCTAssertEqual(
                error as? UpdateBundleValidationError,
                .missingExecutable("MRUTabsDeveloper")
            )
        }
    }

    func testReleaseNotesMarkdownParsing() {
        let input = """
        ## What's New in v0.2.2\r
        \r
        ### Features\r
        - **In-app auto-updater:** Downloads and verifies `SHA256SUMS.txt`.\r
          - Supports automatic relaunch.\r
        * Click outside to dismiss overlay.\r
        \r
        1. First step\r
        2. Second step\r
        \r
        ---\r
        \r
        ```sh\r
        brew upgrade --cask mru-tabs\r
        ```\r
        \r
        Thanks for using MRU Tabs!\r
        """

        let blocks = ReleaseNotesMarkdown.parse(input)
        XCTAssertEqual(blocks, [
            .heading(level: 2, text: "What's New in v0.2.2"),
            .heading(level: 3, text: "Features"),
            .bullet(indent: 0, text: "**In-app auto-updater:** Downloads and verifies `SHA256SUMS.txt`."),
            .bullet(indent: 1, text: "Supports automatic relaunch."),
            .bullet(indent: 0, text: "Click outside to dismiss overlay."),
            .numbered(marker: "1.", indent: 0, text: "First step"),
            .numbered(marker: "2.", indent: 0, text: "Second step"),
            .divider,
            .codeBlock("brew upgrade --cask mru-tabs"),
            .paragraph("Thanks for using MRU Tabs!")
        ])
    }
}
