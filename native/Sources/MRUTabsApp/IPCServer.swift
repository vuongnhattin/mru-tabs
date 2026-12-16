import AppKit
import Darwin
import Foundation
import MRUTabsShared
import os

private let logger = Logger(subsystem: "com.mrutabs", category: "ipc")

public final class IPCServer {
    public var onConnect: ((Int, pid_t?, String?) -> Void)?
    public var onDisconnect: ((Int) -> Void)?
    public var onMessage: ((Int, ExtensionMessage) -> Void)?

    private let socketURL: URL
    private let targetBundleIds: Set<String>
    private let queue = DispatchQueue(label: "com.mrutabs.ipc.server")
    private var listenFd: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var nextClientId: Int = 1
    private var clients: [Int: ClientConnection] = [:]

    public init(
        socketURL: URL = MRUTabsConstants.socketURL(),
        targetBundleIds: Set<String> = Set(AppSettings.defaultTargetBundleIds)
    ) {
        self.socketURL = socketURL
        self.targetBundleIds = targetBundleIds
    }

    deinit {
        stop()
    }

    public func start() throws {
        signal(SIGPIPE, SIG_IGN)

        let dirURL = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dirURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = Darwin.chmod(dirURL.path, 0o700)

        // Remove stale socket if present
        Darwin.unlink(socketURL.path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        // Non-blocking listen socket
        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketURL.path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else {
            Darwin.close(fd)
            throw POSIXError(.ENAMETOOLONG)
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
            raw[pathBytes.count] = 0
        }

        let addrLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + pathBytes.count + 1)
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, addrLen)
            }
        }
        guard bindRes == 0 else {
            let err = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EADDRINUSE)
        }

        _ = Darwin.chmod(socketURL.path, 0o600)

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }

        listenFd = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        acceptSource = source
        source.resume()

        logger.info("IPC server listening on \(self.socketURL.path, privacy: .public)")
    }

    public func stop() {
        queue.sync {
            for (_, conn) in clients {
                conn.close()
            }
            clients.removeAll()
            acceptSource?.cancel()
            acceptSource = nil
            listenFd = -1
            Darwin.unlink(socketURL.path)
        }
    }

    public func send(_ message: AppMessage, to clientId: Int) {
        queue.async { [weak self] in
            guard let self, let conn = self.clients[clientId] else { return }
            do {
                let json = try JSONEncoder().encode(message)
                let frame = NDJSONFraming.encode(json)
                conn.write(frame)
            } catch {
                logger.error("Failed to encode AppMessage: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func acceptPendingConnections() {
        while true {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    Darwin.accept(listenFd, saPtr, &clientLen)
                }
            }

            if clientFd < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    break
                }
                if errno == EINTR {
                    continue
                }
                logger.error("accept() failed with errno \(errno)")
                break
            }

            // Set non-blocking on client socket
            let flags = Darwin.fcntl(clientFd, F_GETFL, 0)
            _ = Darwin.fcntl(clientFd, F_SETFL, flags | O_NONBLOCK)

            let clientId = nextClientId
            nextClientId += 1

            let (browserPid, browserBundleId) = Self.resolvePeerBrowser(
                fd: clientFd,
                targetBundleIds: targetBundleIds
            )

            let conn = ClientConnection(
                clientId: clientId,
                fd: clientFd,
                serverQueue: queue,
                onMessage: { [weak self] msg in
                    self?.onMessage?(clientId, msg)
                },
                onClose: { [weak self] in
                    self?.removeClient(clientId)
                }
            )
            clients[clientId] = conn
            logger.info("Client #\(clientId) connected (browser=\(browserBundleId ?? "unknown", privacy: .public), pid=\(browserPid ?? -1))")
            onConnect?(clientId, browserPid, browserBundleId)
            conn.start()
        }
    }

    private static func resolvePeerBrowser(
        fd: Int32,
        targetBundleIds: Set<String>
    ) -> (pid_t?, String?) {
        var peerPid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard Darwin.getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peerPid, &size) == 0, peerPid > 1 else {
            return (nil, nil)
        }

        // Start from the relay's parent process so mrutabs-relay's own MRUTabs.app bundle is never matched.
        guard var currentPid = parentPid(of: peerPid), currentPid > 1 else {
            return (nil, nil)
        }

        var fallback: (pid_t, String)? = nil
        for _ in 0..<8 {
            guard currentPid > 1 else { break }
            let bundleId = NSRunningApplication(processIdentifier: currentPid)?.bundleIdentifier
                ?? bundleIdentifierFromExecutablePath(pid: currentPid)
            if let bundleId,
               !bundleId.isEmpty,
               bundleId != MRUTabsConstants.bundleIdentifier {
                if targetBundleIds.contains(bundleId) {
                    return (currentPid, bundleId)
                }
                if fallback == nil {
                    fallback = (currentPid, bundleId)
                }
            }
            guard let ppid = parentPid(of: currentPid), ppid != currentPid else {
                break
            }
            currentPid = ppid
        }
        return fallback.map { ($0.0, $0.1) } ?? (nil, nil)
    }

    private static func parentPid(of pid: pid_t) -> pid_t? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        let res = Darwin.sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        guard res == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    private static func bundleIdentifierFromExecutablePath(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard len > 0 else { return nil }
        let path = String(cString: buffer)
        var url = URL(fileURLWithPath: path)
        for _ in 0..<6 {
            if url.pathExtension == "app" {
                return Bundle(url: url)?.bundleIdentifier
            }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return nil
    }

    private func removeClient(_ clientId: Int) {
        guard clients.removeValue(forKey: clientId) != nil else { return }
        logger.info("Client #\(clientId) disconnected")
        onDisconnect?(clientId)
    }
}

private final class ClientConnection {
    let clientId: Int
    private let fd: Int32
    private let serverQueue: DispatchQueue
    private let writeQueue: DispatchQueue
    private let onMessage: (ExtensionMessage) -> Void
    private let onClose: () -> Void

    private var readSource: DispatchSourceRead?
    private var decoder = NDJSONDecoder()
    private let jsonDecoder = JSONDecoder()
    private var closed = false

    init(
        clientId: Int,
        fd: Int32,
        serverQueue: DispatchQueue,
        onMessage: @escaping (ExtensionMessage) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.clientId = clientId
        self.fd = fd
        self.serverQueue = serverQueue
        self.writeQueue = DispatchQueue(label: "com.mrutabs.ipc.client.\(clientId).write")
        self.onMessage = onMessage
        self.onClose = onClose
    }

    func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: serverQueue)
        source.setEventHandler { [weak self] in
            self?.handleReadable()
        }
        source.setCancelHandler { [fd] in
            Darwin.close(fd)
        }
        readSource = source
        source.resume()
    }

    func write(_ data: Data) {
        writeQueue.async { [weak self] in
            guard let self, !self.closed else { return }
            let ok = data.withUnsafeBytes { rawBuffer -> Bool in
                guard let base = rawBuffer.baseAddress else { return true }
                var remaining = data.count
                var offset = 0
                while remaining > 0 {
                    let n = Darwin.write(self.fd, base.advanced(by: offset), remaining)
                    if n < 0 {
                        if errno == EINTR { continue }
                        if errno == EAGAIN || errno == EWOULDBLOCK {
                            usleep(1_000)
                            continue
                        }
                        return false
                    }
                    if n == 0 { return false }
                    offset += n
                    remaining -= n
                }
                return true
            }
            if !ok {
                self.serverQueue.async {
                    self.close()
                }
            }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        readSource?.cancel()
        readSource = nil
        onClose()
    }

    private func handleReadable() {
        var buf = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                let chunk = Data(buf[0..<n])
                do {
                    let lines = try decoder.append(chunk)
                    for line in lines {
                        do {
                            let msg = try jsonDecoder.decode(ExtensionMessage.self, from: line)
                            onMessage(msg)
                        } catch {
                            logger.warning("Client #\(self.clientId) invalid JSON: \(String(describing: error), privacy: .public)")
                        }
                    }
                } catch {
                    logger.error("Client #\(self.clientId) framing error: \(String(describing: error), privacy: .public)")
                    close()
                    return
                }
            } else if n == 0 {
                close()
                return
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                }
                if errno == EINTR {
                    continue
                }
                close()
                return
            }
        }
    }
}
