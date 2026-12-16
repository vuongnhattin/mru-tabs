import AppKit
import Darwin
import Foundation
import MRUTabsShared
import os

private let logger = Logger(subsystem: "com.mrutabs", category: "relay")

@main
struct MRUTabsRelayMain {
    static func main() {
        signal(SIGPIPE, SIG_IGN)

        let socketPath = MRUTabsConstants.socketURL().path
        guard let fd = connectWithAutoLaunch(socketPath: socketPath) else {
            sendErrorToExtension("app_not_running")
            exit(1)
        }

        let stdoutLock = NSLock()

        // Thread 1: socket -> stdout (NDJSON -> Native Messaging framing)
        let socketToStdout = Thread {
            runSocketToStdout(fd: fd, stdoutLock: stdoutLock)
        }
        socketToStdout.name = "com.mrutabs.relay.socket-to-stdout"
        socketToStdout.start()

        // Main thread: stdin -> socket (Native Messaging framing -> NDJSON)
        runStdinToSocket(fd: fd)
    }

    private static func connectUnixSocket(path: String) -> Int32? {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)

        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < maxPathLen else {
            Darwin.close(fd)
            logger.error("Socket path too long: \(path, privacy: .public)")
            return nil
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
            raw[pathBytes.count] = 0
        }

        let addrLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + pathBytes.count + 1)
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(fd, saPtr, addrLen)
            }
        }

        if result != 0 {
            Darwin.close(fd)
            return nil
        }

        return fd
    }

    private static func connectWithAutoLaunch(socketPath: String) -> Int32? {
        if let fd = connectUnixSocket(path: socketPath) {
            return fd
        }

        logger.info("Initial socket connect failed; attempting to launch MRUTabs.app")
        launchParentApp()

        // Retry every 200 ms for up to 5 seconds
        let attempts = 25
        for _ in 0..<attempts {
            usleep(200_000)
            if let fd = connectUnixSocket(path: socketPath) {
                return fd
            }
        }

        logger.error("Failed to connect to MRUTabs.app socket after retries")
        return nil
    }

    private static func launchParentApp() {
        // Walk up from MRUTabs.app/Contents/MacOS/mrutabs-relay to MRUTabs.app
        if let execURL = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            var candidate = execURL.deletingLastPathComponent()
            for _ in 0..<4 {
                if candidate.pathExtension == "app" {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = false
                    let sem = DispatchSemaphore(value: 0)
                    NSWorkspace.shared.openApplication(at: candidate, configuration: config) { _, err in
                        if let err {
                            logger.error("openApplication failed: \(err.localizedDescription, privacy: .public)")
                        }
                        sem.signal()
                    }
                    _ = sem.wait(timeout: .now() + 2.0)
                    return
                }
                candidate = candidate.deletingLastPathComponent()
            }
        }

        // Fallback: open by bundle identifier
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", "-b", MRUTabsConstants.bundleIdentifier]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    private static func runStdinToSocket(fd: Int32) {
        var decoder = NativeMessagingDecoder(maxMessageBytes: MRUTabsConstants.maxBrowserToHostMessageBytes)
        var buf = [UInt8](repeating: 0, count: 16_384)

        while true {
            let n = Darwin.read(STDIN_FILENO, &buf, buf.count)
            if n == 0 {
                // Browser closed native messaging port
                Darwin.close(fd)
                exit(0)
            }
            if n < 0 {
                if errno == EINTR { continue }
                logger.error("stdin read error: \(errno)")
                Darwin.close(fd)
                exit(0)
            }

            let chunk = Data(buf[0..<n])
            do {
                let messages = try decoder.append(chunk)
                for msg in messages {
                    let line = NDJSONFraming.encode(msg)
                    if !writeAll(fd: fd, data: line) {
                        Darwin.close(fd)
                        exit(0)
                    }
                }
            } catch {
                logger.error("stdin frame decode error: \(String(describing: error), privacy: .public)")
                Darwin.close(fd)
                exit(1)
            }
        }
    }

    private static func runSocketToStdout(fd: Int32, stdoutLock: NSLock) {
        var decoder = NDJSONDecoder(maxLineBytes: MRUTabsConstants.maxHostToBrowserMessageBytes)
        var buf = [UInt8](repeating: 0, count: 16_384)

        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n == 0 {
                // App closed socket; exit so extension reconnects
                exit(0)
            }
            if n < 0 {
                if errno == EINTR { continue }
                logger.error("socket read error: \(errno)")
                exit(0)
            }

            let chunk = Data(buf[0..<n])
            do {
                let lines = try decoder.append(chunk)
                for line in lines {
                    do {
                        let frame = try NativeMessagingFraming.encode(
                            line,
                            maxBytes: MRUTabsConstants.maxHostToBrowserMessageBytes
                        )
                        stdoutLock.lock()
                        let ok = writeAll(fd: STDOUT_FILENO, data: frame)
                        stdoutLock.unlock()
                        if !ok {
                            exit(0)
                        }
                    } catch {
                        logger.error("Dropping oversize host->browser message: \(line.count) bytes")
                    }
                }
            } catch {
                logger.error("socket NDJSON decode error: \(String(describing: error), privacy: .public)")
                exit(0)
            }
        }
    }

    private static func sendErrorToExtension(_ message: String) {
        let errMsg = AppMessage.error(sessionId: nil, message: message)
        guard let json = try? JSONEncoder().encode(errMsg),
              let frame = try? NativeMessagingFraming.encode(json) else {
            return
        }
        _ = writeAll(fd: STDOUT_FILENO, data: frame)
    }

    private static func writeAll(fd: Int32, data: Data) -> Bool {
        return data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return true }
            var remaining = data.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(fd, base.advanced(by: offset), remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if written == 0 {
                    return false
                }
                offset += written
                remaining -= written
            }
            return true
        }
    }
}
