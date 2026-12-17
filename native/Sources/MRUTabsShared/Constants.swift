import Foundation

public enum MRUTabsConstants {
    #if MRUTABS_DEV
    public static let appDisplayName = "MRU Tabs (Developer)"
    public static let bundleIdentifier = "com.mrutabs.app.dev"
    public static let nativeHostName = "com.mrutabs.relay.dev"
    public static let socketRelativeDirectory = "Library/Application Support/MRUTabs-Dev"
    #else
    public static let appDisplayName = "MRU Tabs"
    public static let bundleIdentifier = "com.mrutabs.app"
    public static let nativeHostName = "com.mrutabs.relay"
    public static let socketRelativeDirectory = "Library/Application Support/MRUTabs"
    #endif
    public static let protocolVersion = 1
    public static let maxHostToBrowserMessageBytes = 1_048_576
    public static let maxBrowserToHostMessageBytes = 64 * 1024 * 1024
    public static let socketFilename = "ipc.sock"

    public static func socketDirectoryURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(socketRelativeDirectory, isDirectory: true)
    }

    public static func socketURL() -> URL {
        socketDirectoryURL().appendingPathComponent(socketFilename, isDirectory: false)
    }
}
