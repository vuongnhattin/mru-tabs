import Darwin
import Dispatch
import Foundation
import MRUTabsShared
import os

private let logger = Logger(subsystem: "com.mrutabs", category: "relay")

/// Thread-safe holder for the active Unix socket file descriptor.
private final class SocketState: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32?

    func currentFd() -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        return fd
    }

    func setFd(_ newFd: Int32) {
        lock.lock()
        let old = fd
        fd = newFd
        lock.unlock()
        if let old, old != newFd {
            Darwin.close(old)
        }
    }

    func clearFd(matching targetFd: Int32? = nil) {
        lock.lock()
        let toClose: Int32?
        if let targetFd {
            if fd == targetFd {
                toClose = fd
                fd = nil
            } else {
                toClose = nil
            }
        } else {
            toClose = fd
            fd = nil
        }
        lock.unlock()
        if let toClose {
            Darwin.close(toClose)
        }
    }
}

@main
struct MRUTabsRelayMain {
    static func main() {
        signal(SIGPIPE, SIG_IGN)

        let socketPath = MRUTabsConstants.socketURL().path
        let socketState = SocketState()
        let stdoutLock = NSLock()

        // Background thread: stdin -> active socket (exits process immediately on browser EOF)
        let stdinThread = Thread {
            runStdinToSocket(socketState: socketState)
        }
        stdinThread.name = "com.mrutabs.relay.stdin-to-socket"
        stdinThread.start()

        // Main thread: connect to MRUTabs.app socket, bridge socket -> stdout,
        // and sleep event-driven when MRUTabs.app is not running.
        runRelayLoop(socketPath: socketPath, socketState: socketState, stdoutLock: stdoutLock)
    }

    private static func runRelayLoop(
        socketPath: String,
        socketState: SocketState,
        stdoutLock: NSLock
    ) -> Never {
        var notifiedNotRunning = false
        var isFirstConnect = true

        while true {
            if let fd = connectWithBriefRetry(socketPath: socketPath, attempts: notifiedNotRunning ? 5 : 1) {
                socketState.setFd(fd)
                if notifiedNotRunning || isFirstConnect {
                    sendAppMessage(.hostReady, stdoutLock: stdoutLock)
                    notifiedNotRunning = false
                    isFirstConnect = false
                }
                runSocketToStdout(fd: fd, stdoutLock: stdoutLock)
                socketState.clearFd(matching: fd)
                continue
            }

            isFirstConnect = false
            if !notifiedNotRunning {
                sendAppMessage(.error(sessionId: nil, message: "app_not_running"), stdoutLock: stdoutLock)
                notifiedNotRunning = true
            }

            waitForSocketAvailability(socketPath: socketPath)
        }
    }

    private static func connectWithBriefRetry(socketPath: String, attempts: Int) -> Int32? {
        for attempt in 0..<max(1, attempts) {
            if let fd = connectUnixSocket(path: socketPath) {
                return fd
            }
            if attempt + 1 < attempts {
                usleep(20_000) // 20ms between bind and listen during app startup
            }
        }
        return nil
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

    /// Event-driven wait (0% CPU) on the socket directory until `MRUTabs.app` creates `ipc.sock`.
    private static func waitForSocketAvailability(socketPath: String) {
        let dirURL = MRUTabsConstants.socketDirectoryURL()
        try? FileManager.default.createDirectory(
            at: dirURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let dirFd = Darwin.open(dirURL.path, O_EVTONLY)
        guard dirFd >= 0 else {
            usleep(500_000)
            return
        }

        let sem = DispatchSemaphore(value: 0)
        let queue = DispatchQueue(label: "com.mrutabs.relay.socket-watch", qos: .utility)
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: dirFd,
            eventMask: [.write, .rename, .link, .extend],
            queue: queue
        )

        source.setEventHandler {
            sem.signal()
        }
        source.setCancelHandler {
            Darwin.close(dirFd)
        }
        source.resume()

        // Re-check after arming the watch to close the race window if the app just bound the socket.
        if let testFd = connectUnixSocket(path: socketPath) {
            Darwin.close(testFd)
            source.cancel()
            return
        }

        _ = sem.wait(timeout: .distantFuture)
        source.cancel()
    }

    private static func runStdinToSocket(socketState: SocketState) -> Never {
        var decoder = NativeMessagingDecoder(maxMessageBytes: MRUTabsConstants.maxBrowserToHostMessageBytes)
        var buf = [UInt8](repeating: 0, count: 16_384)

        while true {
            let n = Darwin.read(STDIN_FILENO, &buf, buf.count)
            if n == 0 {
                // Browser closed native messaging port
                socketState.clearFd()
                exit(0)
            }
            if n < 0 {
                if errno == EINTR { continue }
                logger.error("stdin read error: \(errno)")
                socketState.clearFd()
                exit(0)
            }

            let chunk = Data(buf[0..<n])
            do {
                let messages = try decoder.append(chunk)
                guard let fd = socketState.currentFd() else {
                    // MRUTabs.app is not running; drop transient messages (fresh hello is sent on host_ready).
                    continue
                }
                for msg in messages {
                    let line = NDJSONFraming.encode(msg)
                    if !writeAll(fd: fd, data: line) {
                        socketState.clearFd(matching: fd)
                        break
                    }
                }
            } catch {
                logger.error("stdin frame decode error: \(String(describing: error), privacy: .public)")
                socketState.clearFd()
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
                // App closed socket; return to relay loop to notify extension and wait.
                return
            }
            if n < 0 {
                if errno == EINTR { continue }
                logger.error("socket read error: \(errno)")
                return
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
                return
            }
        }
    }

    private static func sendAppMessage(_ message: AppMessage, stdoutLock: NSLock) {
        guard let json = try? JSONEncoder().encode(message),
              let frame = try? NativeMessagingFraming.encode(json) else {
            return
        }
        stdoutLock.lock()
        _ = writeAll(fd: STDOUT_FILENO, data: frame)
        stdoutLock.unlock()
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
