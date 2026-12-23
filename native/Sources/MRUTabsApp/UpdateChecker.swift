import Foundation
import MRUTabsCore
import MRUTabsShared
import os

private let logger = Logger(subsystem: "com.mrutabs", category: "updates")

public enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case updateAvailable(AppRelease)
    case failed(String)
}

public enum UpdateCheckOutcome: Equatable {
    case upToDate
    case updateAvailable(AppRelease)
    case failed(String)
}

@MainActor
public final class UpdateChecker: ObservableObject {
    public static let startupDelaySeconds: TimeInterval = 5.0
    public static let minimumAutomaticCheckInterval: TimeInterval = 6 * 60 * 60
    public static let periodicCheckInterval: TimeInterval = 24 * 60 * 60

    @Published public private(set) var state: UpdateState = .idle
    @Published public private(set) var lastCheckedAt: Date?

    public let currentVersion: String
    public var onAutomaticUpdateFound: ((AppRelease) -> Void)?
    public var onStateChanged: (() -> Void)?

    private let settings: AppSettings
    private let session: URLSession
    private let apiURL: URL
    private var startupTask: Task<Void, Never>?
    private var periodicTimer: Timer?
    private var inFlightTask: Task<UpdateCheckOutcome, Never>?

    public init(
        settings: AppSettings,
        currentVersion: String = UpdateChecker.bundleShortVersion(),
        session: URLSession = .shared,
        apiURL: URL = UpdateChecker.defaultAPIURL()
    ) {
        self.settings = settings
        self.currentVersion = currentVersion
        self.session = session
        self.apiURL = apiURL
        self.lastCheckedAt = settings.lastUpdateCheckDate
    }

    nonisolated public static func defaultAPIURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let raw = environment["MRUTABS_UPDATE_API_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let url = URL(string: raw) {
            return url
        }
        return GitHubReleaseParser.latestReleaseAPIURL
    }

    nonisolated public static func hasCustomFeedOverride(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if let raw = environment["MRUTABS_UPDATE_API_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           URL(string: raw) != nil {
            return true
        }
        return false
    }

    nonisolated public static func bundleShortVersion(bundle: Bundle = .main) -> String {
        if let v = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
           !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return v
        }
        return "0.1.0"
    }

    public var isChecking: Bool {
        if case .checking = state { return true }
        return false
    }

    public var availableRelease: AppRelease? {
        if case let .updateAvailable(release) = state {
            return release
        }
        return nil
    }

    public var hasUnacknowledgedUpdate: Bool {
        guard let release = availableRelease else { return false }
        return settings.skippedUpdateVersion != release.version.description
    }

    public func startAutomaticChecks() {
        stopAutomaticChecks()

        if Permissions.isDeveloperBuild && !Self.hasCustomFeedOverride() {
            logger.info("Skipping automatic update checks in Developer build")
            return
        }

        startupTask = Task { [weak self] in
            let nanos = UInt64(Self.startupDelaySeconds * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            guard self.settings.automaticallyChecksForUpdates else { return }
            if let lastCheck = self.settings.lastUpdateCheckDate,
               Date().timeIntervalSince(lastCheck) < Self.minimumAutomaticCheckInterval {
                return
            }
            _ = await self.checkForUpdates(userInitiated: false)
        }

        periodicTimer = Timer.scheduledTimer(
            withTimeInterval: Self.periodicCheckInterval,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.settings.automaticallyChecksForUpdates else { return }
                _ = await self.checkForUpdates(userInitiated: false)
            }
        }
    }

    public func stopAutomaticChecks() {
        startupTask?.cancel()
        startupTask = nil
        periodicTimer?.invalidate()
        periodicTimer = nil
    }

    public func skipVersion(_ version: AppVersion) {
        settings.skippedUpdateVersion = version.description
        objectWillChange.send()
        onStateChanged?()
    }

    public func markNotified(_ version: AppVersion) {
        settings.lastNotifiedUpdateVersion = version.description
    }

    @discardableResult
    public func checkForUpdates(userInitiated: Bool) async -> UpdateCheckOutcome {
        if let existing = inFlightTask {
            return await existing.value
        }

        let previousRelease = availableRelease
        state = .checking
        onStateChanged?()

        let task = Task<UpdateCheckOutcome, Never> { [weak self] in
            guard let self else { return .failed("Cancelled") }
            return await self.performCheck(
                userInitiated: userInitiated,
                previousRelease: previousRelease
            )
        }
        inFlightTask = task
        let outcome = await task.value
        inFlightTask = nil
        return outcome
    }

    private func performCheck(
        userInitiated: Bool,
        previousRelease: AppRelease?
    ) async -> UpdateCheckOutcome {
        var request = URLRequest(url: apiURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MRUTabs/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return finishWithError("Unexpected response from update server.", userInitiated: userInitiated, previousRelease: previousRelease)
            }

            if http.statusCode == 404 {
                // Repository has no published release yet.
                let now = Date()
                settings.lastUpdateCheckDate = now
                lastCheckedAt = now
                state = .upToDate(checkedAt: now)
                onStateChanged?()
                return .upToDate
            }

            if http.statusCode == 403 || http.statusCode == 429 {
                return finishWithError(
                    "GitHub rate limit reached. Please try again later.",
                    userInitiated: userInitiated,
                    previousRelease: previousRelease
                )
            }

            guard (200...299).contains(http.statusCode) else {
                return finishWithError(
                    "Update check failed (HTTP \(http.statusCode)).",
                    userInitiated: userInitiated,
                    previousRelease: previousRelease
                )
            }

            let release = try GitHubReleaseParser.parseLatestRelease(from: data)
            let now = Date()
            settings.lastUpdateCheckDate = now
            lastCheckedAt = now

            switch UpdateDecision.evaluate(currentVersionString: currentVersion, latestRelease: release) {
            case .upToDate:
                state = .upToDate(checkedAt: now)
                onStateChanged?()
                logger.info("Update check complete: up to date (\(self.currentVersion, privacy: .public))")
                return .upToDate

            case let .updateAvailable(foundRelease):
                state = .updateAvailable(foundRelease)
                onStateChanged?()
                logger.info("Update available: \(foundRelease.version.description, privacy: .public) (current: \(self.currentVersion, privacy: .public))")

                if !userInitiated,
                   UpdateDecision.shouldNotifyAutomatically(
                       release: foundRelease,
                       skippedVersion: settings.skippedUpdateVersion,
                       lastNotifiedVersion: settings.lastNotifiedUpdateVersion
                   ) {
                    settings.lastNotifiedUpdateVersion = foundRelease.version.description
                    onAutomaticUpdateFound?(foundRelease)
                }

                return .updateAvailable(foundRelease)
            }
        } catch {
            logger.error("Update check failed: \(error.localizedDescription, privacy: .public)")
            return finishWithError(
                "Could not check for updates: \(error.localizedDescription)",
                userInitiated: userInitiated,
                previousRelease: previousRelease
            )
        }
    }

    private func finishWithError(
        _ message: String,
        userInitiated: Bool,
        previousRelease: AppRelease?
    ) -> UpdateCheckOutcome {
        if !userInitiated, let previousRelease {
            state = .updateAvailable(previousRelease)
        } else if !userInitiated {
            state = .idle
        } else {
            state = .failed(message)
        }
        onStateChanged?()
        return .failed(message)
    }
}
