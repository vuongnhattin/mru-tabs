import AppKit
import Foundation
import MRUTabsCore
import os

private let logger = Logger(subsystem: "com.mrutabs", category: "update-installer")

public enum UpdateInstallState: Equatable {
    case idle
    case downloading(progress: Double?, receivedBytes: Int64, totalBytes: Int64?)
    case verifying
    case extracting
    case installing
    case failed(String)

    public var isInProgress: Bool {
        switch self {
        case .downloading, .verifying, .extracting, .installing:
            return true
        case .idle, .failed:
            return false
        }
    }
}

public enum UpdateInstallError: Error, LocalizedError {
    case missingZipAsset
    case notRunningFromAppBundle
    case destinationNotWritable(String)
    case downloadFailed(String)
    case checksumDownloadFailed(String)
    case checksumEntryMissing(String)
    case checksumMismatch
    case extractionFailed(String)
    case codeSignatureInvalid(String)
    case helperLaunchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingZipAsset:
            return "This release does not include a downloadable .zip archive."
        case .notRunningFromAppBundle:
            return "In-app updates require running from an installed .app bundle."
        case let .destinationNotWritable(path):
            return "Cannot write to \(path). Please update manually or via Homebrew."
        case let .downloadFailed(detail):
            return "Download failed: \(detail)"
        case let .checksumDownloadFailed(detail):
            return "Could not download SHA256SUMS.txt: \(detail)"
        case let .checksumEntryMissing(filename):
            return "SHA256SUMS.txt does not contain a checksum for \(filename)."
        case .checksumMismatch:
            return "Downloaded archive failed SHA-256 integrity verification."
        case let .extractionFailed(detail):
            return "Could not extract update archive: \(detail)"
        case let .codeSignatureInvalid(detail):
            return "Downloaded app failed code signature verification: \(detail)"
        case let .helperLaunchFailed(detail):
            return "Could not launch update helper: \(detail)"
        }
    }
}

@MainActor
public final class UpdateInstaller: ObservableObject {
    @Published public private(set) var state: UpdateInstallState = .idle

    private var activeTask: Task<Void, Never>?
    private var activeDownload: ActiveDownload?

    public init() {}

    public func reset() {
        cancel()
        state = .idle
    }

    public func cancel() {
        activeDownload?.cancel()
        activeDownload = nil
        activeTask?.cancel()
        activeTask = nil
        if state.isInProgress {
            state = .idle
        }
    }

    public func install(release: AppRelease) {
        guard !state.isInProgress else { return }

        guard let zipAsset = release.zipAsset else {
            state = .failed(UpdateInstallError.missingZipAsset.localizedDescription)
            return
        }

        let targetAppURL = Bundle.main.bundleURL
        let expectedBundleID = Bundle.main.bundleIdentifier ?? ""

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.runInstallPipeline(
                release: release,
                zipAsset: zipAsset,
                targetAppURL: targetAppURL,
                expectedBundleID: expectedBundleID
            )
        }
    }

    private func runInstallPipeline(
        release: AppRelease,
        zipAsset: AppReleaseAsset,
        targetAppURL: URL,
        expectedBundleID: String
    ) async {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent(
            "mrutabs-update-\(UUID().uuidString)",
            isDirectory: true
        )
        var handoffSucceeded = false
        defer {
            activeDownload = nil
            activeTask = nil
            if !handoffSucceeded {
                try? fm.removeItem(at: stagingDir)
            }
        }

        do {
            guard targetAppURL.pathExtension.lowercased() == "app" else {
                throw UpdateInstallError.notRunningFromAppBundle
            }

            let parentDir = targetAppURL.deletingLastPathComponent()
            guard fm.isWritableFile(atPath: parentDir.path),
                  fm.isWritableFile(atPath: targetAppURL.path) else {
                throw UpdateInstallError.destinationNotWritable(targetAppURL.path)
            }

            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

            let zipDestination = stagingDir.appendingPathComponent(zipAsset.name)
            state = .downloading(progress: 0, receivedBytes: 0, totalBytes: zipAsset.size)

            try await downloadFile(
                from: zipAsset.downloadURL,
                to: zipDestination,
                fallbackTotalBytes: zipAsset.size
            )
            try Task.checkCancellation()

            state = .verifying
            if let checksumsAsset = release.checksumsAsset {
                try await verifyChecksum(
                    zipURL: zipDestination,
                    zipFilename: zipAsset.name,
                    checksumsURL: checksumsAsset.downloadURL
                )
            }
            try Task.checkCancellation()

            state = .extracting
            let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
            try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

            try await Self.runProcess(
                executableURL: URL(fileURLWithPath: "/usr/bin/ditto"),
                arguments: ["-x", "-k", zipDestination.path, extractDir.path],
                errorMapper: { UpdateInstallError.extractionFailed($0) }
            )
            try Task.checkCancellation()

            guard let extractedAppURL = UpdateBundleValidator.findAppBundle(in: extractDir) else {
                throw UpdateBundleValidationError.appBundleNotFound
            }

            let validated = try UpdateBundleValidator.validateExtractedApp(
                at: extractedAppURL,
                expectedBundleIdentifier: expectedBundleID
            )

            // Best-effort strip quarantine before verifying signature
            _ = try? await Self.runProcess(
                executableURL: URL(fileURLWithPath: "/usr/bin/xattr"),
                arguments: ["-dr", "com.apple.quarantine", validated.appURL.path],
                errorMapper: { UpdateInstallError.extractionFailed($0) }
            )

            try await Self.runProcess(
                executableURL: URL(fileURLWithPath: "/usr/bin/codesign"),
                arguments: ["--verify", "--deep", "--strict", validated.appURL.path],
                errorMapper: { UpdateInstallError.codeSignatureInvalid($0) }
            )
            try Task.checkCancellation()

            state = .installing
            try launchSwapHelperAndQuit(
                sourceAppURL: validated.appURL,
                targetAppURL: targetAppURL,
                stagingDir: stagingDir
            )
            handoffSucceeded = true
        } catch is CancellationError {
            logger.info("Update installation cancelled")
            state = .idle
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            logger.error("Update installation failed: \(message, privacy: .public)")
            state = .failed(message)
        }
    }

    private func downloadFile(
        from url: URL,
        to destinationURL: URL,
        fallbackTotalBytes: Int64?
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let download = ActiveDownload(
                url: url,
                destinationURL: destinationURL,
                fallbackTotalBytes: fallbackTotalBytes,
                onProgress: { [weak self] received, total in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        let progress: Double? = if let total, total > 0 {
                            min(max(Double(received) / Double(total), 0), 1)
                        } else {
                            nil
                        }
                        self.state = .downloading(
                            progress: progress,
                            receivedBytes: received,
                            totalBytes: total
                        )
                    }
                },
                onCompletion: { result in
                    continuation.resume(with: result)
                }
            )
            self.activeDownload = download
            download.start()
        }
    }

    private func verifyChecksum(
        zipURL: URL,
        zipFilename: String,
        checksumsURL: URL
    ) async throws {
        var request = URLRequest(url: checksumsURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw UpdateInstallError.checksumDownloadFailed(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw UpdateInstallError.checksumDownloadFailed("HTTP \(http.statusCode)")
        }

        guard let text = String(data: data, encoding: .utf8),
              let expectedHash = SHA256Checksums.expectedHash(forFilename: zipFilename, in: text) else {
            throw UpdateInstallError.checksumEntryMissing(zipFilename)
        }

        let actualHash = try await Task.detached(priority: .userInitiated) {
            try SHA256Checksums.sha256Hex(of: zipURL)
        }.value

        guard actualHash.lowercased() == expectedHash.lowercased() else {
            throw UpdateInstallError.checksumMismatch
        }
    }

    private func launchSwapHelperAndQuit(
        sourceAppURL: URL,
        targetAppURL: URL,
        stagingDir: URL
    ) throws {
        let scriptURL = stagingDir.appendingPathComponent("apply-update.sh")
        let script = """
        #!/bin/sh
        set -eu

        OLD_PID="$1"
        SOURCE_APP="$2"
        TARGET_APP="$3"
        STAGING_DIR="$4"
        BACKUP_APP="${TARGET_APP}.mrutabs-backup.$$"

        i=0
        while kill -0 "$OLD_PID" 2>/dev/null; do
          i=$((i + 1))
          if [ "$i" -ge 150 ]; then
            break
          fi
          sleep 0.1
        done

        rm -rf "$BACKUP_APP"
        mv "$TARGET_APP" "$BACKUP_APP"

        if mv "$SOURCE_APP" "$TARGET_APP"; then
          rm -rf "$BACKUP_APP"
        else
          mv "$BACKUP_APP" "$TARGET_APP" 2>/dev/null || true
          rm -rf "$STAGING_DIR"
          exit 1
        fi

        /usr/bin/xattr -dr com.apple.quarantine "$TARGET_APP" 2>/dev/null || true
        /usr/bin/open "$TARGET_APP"
        rm -rf "$STAGING_DIR"
        """

        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: scriptURL.path
            )
        } catch {
            throw UpdateInstallError.helperLaunchFailed(error.localizedDescription)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            scriptURL.path,
            String(ProcessInfo.processInfo.processIdentifier),
            sourceAppURL.path,
            targetAppURL.path,
            stagingDir.path
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw UpdateInstallError.helperLaunchFailed(error.localizedDescription)
        }

        logger.notice("Launched update swap helper (pid=\(process.processIdentifier)); terminating current app")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NSApp.terminate(nil)
        }
    }

    private nonisolated static func runProcess(
        executableURL: URL,
        arguments: [String],
        errorMapper: @escaping (String) -> Error
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments

            let stderrPipe = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = stderrPipe

            try process.run()
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            if process.terminationStatus != 0 {
                let errText = String(data: errData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let detail = errText.isEmpty ? "exit status \(process.terminationStatus)" : errText
                throw errorMapper(detail)
            }
        }.value
    }
}

private final class ActiveDownload: NSObject, URLSessionDownloadDelegate {
    private let url: URL
    private let destinationURL: URL
    private let fallbackTotalBytes: Int64?
    private let onProgress: (Int64, Int64?) -> Void
    private let lock = NSLock()
    private var onCompletion: ((Result<Void, Error>) -> Void)?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var isCancelled = false

    init(
        url: URL,
        destinationURL: URL,
        fallbackTotalBytes: Int64?,
        onProgress: @escaping (Int64, Int64?) -> Void,
        onCompletion: @escaping (Result<Void, Error>) -> Void
    ) {
        self.url = url
        self.destinationURL = destinationURL
        self.fallbackTotalBytes = fallbackTotalBytes
        self.onProgress = onProgress
        self.onCompletion = onCompletion
    }

    func start() {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let task = session.downloadTask(with: request)

        lock.lock()
        self.session = session
        self.task = task
        let cancelled = self.isCancelled
        lock.unlock()

        if cancelled {
            session.invalidateAndCancel()
            finish(.failure(CancellationError()))
            return
        }

        task.resume()
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let task = self.task
        let session = self.session
        lock.unlock()

        task?.cancel()
        session?.invalidateAndCancel()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        let completion = onCompletion
        onCompletion = nil
        let session = self.session
        self.session = nil
        self.task = nil
        lock.unlock()

        session?.finishTasksAndInvalidate()
        completion?(result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let total: Int64? = totalBytesExpectedToWrite > 0
            ? totalBytesExpectedToWrite
            : fallbackTotalBytes
        onProgress(totalBytesWritten, total)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            finish(.failure(UpdateInstallError.downloadFailed("HTTP \(http.statusCode)")))
            return
        }

        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            finish(.success(()))
        } catch {
            finish(.failure(UpdateInstallError.downloadFailed(error.localizedDescription)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            finish(.failure(CancellationError()))
        } else {
            finish(.failure(UpdateInstallError.downloadFailed(error.localizedDescription)))
        }
    }
}
