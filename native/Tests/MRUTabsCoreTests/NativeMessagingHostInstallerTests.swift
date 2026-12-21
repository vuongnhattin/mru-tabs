import Foundation
import XCTest
@testable import MRUTabsCore

final class NativeMessagingHostInstallerTests: XCTestCase {
    private var tempHome: URL!

    override func setUpWithError() throws {
        tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("mrutabs-installer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempHome {
            try? FileManager.default.removeItem(at: tempHome)
        }
    }

    func testDefaultsToBraveWhenNoBrowsersInstalled() throws {
        let written = try NativeMessagingHostInstaller.install(
            relayPath: "/Applications/MRUTabs.app/Contents/MacOS/mrutabs-relay",
            homeDirectoryURL: tempHome
        )

        XCTAssertEqual(written.count, 1)
        let expectedPath = tempHome
            .appendingPathComponent("Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts/com.mrutabs.relay.json")
        XCTAssertEqual(written.first?.standardizedFileURL, expectedPath.standardizedFileURL)

        let data = try Data(contentsOf: expectedPath)
        let manifest = try JSONDecoder().decode(NativeMessagingHostManifest.self, from: data)
        XCTAssertEqual(manifest.name, "com.mrutabs.relay")
        XCTAssertEqual(manifest.path, "/Applications/MRUTabs.app/Contents/MacOS/mrutabs-relay")
        XCTAssertEqual(manifest.type, "stdio")
        XCTAssertEqual(manifest.allowedOrigins, [
            "chrome-extension://kbphindbgliclgmhkiebmdlfnofhkjdj/",
        ])
    }

    func testPreservesExistingLocalOriginsAndUpdatesRelayPath() throws {
        let chromeDir = tempHome.appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true)
        let hostDir = chromeDir.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
        try FileManager.default.createDirectory(at: hostDir, withIntermediateDirectories: true)

        let manifestURL = hostDir.appendingPathComponent("com.mrutabs.relay.json")
        let oldManifest = NativeMessagingHostManifest(
            name: "com.mrutabs.relay",
            description: "MRU Tabs native messaging relay",
            path: "/Users/old/Applications/MRUTabs.app/Contents/MacOS/mrutabs-relay",
            type: "stdio",
            allowedOrigins: [
                "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/",
                "chrome-extension://kbphindbgliclgmhkiebmdlfnofhkjdj/",
            ]
        )
        try JSONEncoder().encode(oldManifest).write(to: manifestURL)

        let written = try NativeMessagingHostInstaller.install(
            relayPath: "/Applications/MRUTabs.app/Contents/MacOS/mrutabs-relay",
            homeDirectoryURL: tempHome
        )
        XCTAssertEqual(written.count, 1)

        let updatedData = try Data(contentsOf: manifestURL)
        let updated = try JSONDecoder().decode(NativeMessagingHostManifest.self, from: updatedData)
        XCTAssertEqual(updated.path, "/Applications/MRUTabs.app/Contents/MacOS/mrutabs-relay")
        XCTAssertEqual(updated.allowedOrigins, [
            "chrome-extension://kbphindbgliclgmhkiebmdlfnofhkjdj/",
            "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/",
        ])

        // Second identical run should be a no-op
        let secondRun = try NativeMessagingHostInstaller.install(
            relayPath: "/Applications/MRUTabs.app/Contents/MacOS/mrutabs-relay",
            homeDirectoryURL: tempHome
        )
        XCTAssertTrue(secondRun.isEmpty)
    }

    func testInstallIfBundledSkipsWhenRelayMissing() throws {
        let fakeExecutable = tempHome.appendingPathComponent("MRUTabs")
        FileManager.default.createFile(atPath: fakeExecutable.path, contents: Data())

        let written = try NativeMessagingHostInstaller.installIfBundled(
            executableURL: fakeExecutable,
            homeDirectoryURL: tempHome
        )
        XCTAssertTrue(written.isEmpty)
    }

    func testInstallIfBundledIncludesExtraExtensionIds() throws {
        let binDir = tempHome.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)

        let fakeExecutable = binDir.appendingPathComponent("MRUTabsDeveloper")
        let fakeRelay = binDir.appendingPathComponent("mrutabs-relay")
        FileManager.default.createFile(
            atPath: fakeExecutable.path,
            contents: Data(),
            attributes: [.posixPermissions: 0o755]
        )
        FileManager.default.createFile(
            atPath: fakeRelay.path,
            contents: Data(),
            attributes: [.posixPermissions: 0o755]
        )

        let written = try NativeMessagingHostInstaller.installIfBundled(
            executableURL: fakeExecutable,
            extraExtensionIds: ["idgdlhaejiohbphgnfdhmggacakogdgp"],
            homeDirectoryURL: tempHome
        )

        XCTAssertEqual(written.count, 1)
        let data = try Data(contentsOf: written[0])
        let manifest = try JSONDecoder().decode(NativeMessagingHostManifest.self, from: data)
        XCTAssertEqual(manifest.allowedOrigins, [
            "chrome-extension://kbphindbgliclgmhkiebmdlfnofhkjdj/",
            "chrome-extension://idgdlhaejiohbphgnfdhmggacakogdgp/",
        ])
    }
}
