import Darwin
import Foundation
import OSLog

/// A small HTTP/1.1 reverse proxy that gives every runtime one stable
/// client-facing address and API key. Requests are validated and streamed
/// byte-for-byte to whichever backend is currently active.
final class LocalGateway: @unchecked Sendable {
    struct Target: Equatable, Sendable {
        let host: String
        let port: Int
    }

    enum GatewayError: LocalizedError {
        case invalidHost(String)
        case socketUnavailable
        case bindFailed(host: String, port: Int, code: Int32)

        var errorDescription: String? {
            switch self {
            case .invalidHost(let host):
                "Invalid gateway host: \(host)"
            case .socketUnavailable:
                "Could not open a listening socket for the gateway"
            case .bindFailed(let host, let port, let code):
                "Could not bind gateway on \(host):\(port): \(String(cString: strerror(code)))"
            }
        }
    }

    private let logger = Logger(subsystem: "ai.modelbar", category: "Gateway")
    private let listenerQueue = DispatchQueue(label: "ai.modelbar.gateway.listener")
    private let connectionQueue = DispatchQueue(label: "ai.modelbar.gateway.connections", attributes: .concurrent)
    private let lock = NSLock()

    private var listenerFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var target: Target?
    private var apiKey: String?
    private var boundPortValue: Int?

    private static let maxHeadBytes = 64 * 1024
    private static let headDelimiter = Data([13, 10, 13, 10])

    var boundPort: Int? {
        lock.lock()
        defer { lock.unlock() }
        return boundPortValue
    }

    var currentTarget: Target? {
        lock.lock()
        defer { lock.unlock() }
        return target
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return listenerFD >= 0
    }

    @discardableResult
    func start(host: String, port: Int, apiKey: String?) throws -> Int {
        stop()

        guard let address = Self.ipv4Address(for: host) else {
            throw GatewayError.invalidHost(host)
        }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw GatewayError.socketUnavailable }
        configureSocket(fd)

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var localAddress = sockaddr_in()
        localAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        localAddress.sin_family = sa_family_t(AF_INET)
        localAddress.sin_port = in_port_t(UInt16(truncatingIfNeeded: port).bigEndian)
        localAddress.sin_addr = address

        let bindResult = withUnsafePointer(to: &localAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let code = errno
            close(fd)
            throw GatewayError.bindFailed(host: host, port: port, code: code)
        }
        guard listen(fd, 128) == 0 else {
            let code = errno
            close(fd)
            throw GatewayError.bindFailed(host: host, port: port, code: code)
        }
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var boundAddress = sockaddr_in()
        var boundLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                getsockname(fd, sockaddrPointer, &boundLength)
            }
        }
        let actualPort = nameResult == 0 ? Int(UInt16(bigEndian: boundAddress.sin_port)) : port

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: listenerQueue)
        source.setCancelHandler {
            close(fd)
        }
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections(serverFD: fd)
        }

        lock.lock()
        listenerFD = fd
        acceptSource = source
        boundPortValue = actualPort
        self.apiKey = apiKey
        target = nil
        lock.unlock()

        source.resume()
        logger.info("Gateway listening on \(host, privacy: .public):\(actualPort)")
        return actualPort
    }

    func stop() {
        lock.lock()
        let source = acceptSource
        acceptSource = nil
        listenerFD = -1
        boundPortValue = nil
        target = nil
        apiKey = nil
        lock.unlock()
        source?.cancel()
        listenerQueue.sync {}
    }

    func setTarget(_ target: Target?) {
        lock.lock()
        self.target = target
        lock.unlock()
    }

    private func snapshotState() -> (target: Target?, apiKey: String?) {
        lock.lock()
        defer { lock.unlock() }
        return (target, apiKey)
    }

    private func configureSocket(_ fd: Int32) {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    private func acceptPendingConnections(serverFD: Int32) {
        while true {
            var address = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    accept(serverFD, sockaddrPointer, &length)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                return
            }
            configureAcceptedSocket(clientFD)
            connectionQueue.async { [weak self] in
                self?.handleConnection(clientFD)
            }
        }
    }

    private func configureAcceptedSocket(_ fd: Int32) {
        configureSocket(fd)
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        }
    }

    private func handleConnection(_ clientFD: Int32) {
        var buffer = Data()
        while buffer.range(of: Self.headDelimiter) == nil {
            if buffer.count > Self.maxHeadBytes {
                sendError(on: clientFD, status: 400, reason: "Bad Request", message: "Request headers are too large", type: "invalid_request_error")
                closeSocket(clientFD)
                return
            }
            guard let chunk = receiveChunk(from: clientFD) else {
                closeSocket(clientFD)
                return
            }
            buffer.append(chunk)
        }

        guard let delimiterRange = buffer.range(of: Self.headDelimiter) else {
            closeSocket(clientFD)
            return
        }
        let headData = buffer.subdata(in: 0..<delimiterRange.upperBound)
        let leftover = buffer.subdata(in: delimiterRange.upperBound..<buffer.count)
        guard let head = HTTPRequestHead(data: headData) else {
            sendError(on: clientFD, status: 400, reason: "Bad Request", message: "Malformed HTTP request", type: "invalid_request_error")
            closeSocket(clientFD)
            return
        }

        let state = snapshotState()
        if let key = state.apiKey, !key.isEmpty, !head.isAuthorized(key: key) {
            sendError(on: clientFD, status: 401, reason: "Unauthorized", message: "Invalid API key", type: "authentication_error")
            closeSocket(clientFD)
            return
        }
        guard let target = state.target else {
            sendError(on: clientFD, status: 503, reason: "Service Unavailable", message: "No model server is running", type: "service_unavailable")
            closeSocket(clientFD)
            return
        }

        guard let upstreamFD = connect(to: target) else {
            logger.debug("Gateway could not connect to backend \(target.host, privacy: .public):\(target.port)")
            sendError(on: clientFD, status: 503, reason: "Service Unavailable", message: "Model server is starting or unavailable", type: "service_unavailable")
            closeSocket(clientFD)
            return
        }
        configureSocket(upstreamFD)

        let rewrittenHead = head.rewrittenForUpstream(target: target, apiKey: state.apiKey)
        var forwarded = rewrittenHead
        forwarded.append(leftover)
        guard sendAll(on: upstreamFD, data: forwarded) else {
            closeSocket(upstreamFD)
            closeSocket(clientFD)
            return
        }

        let context = ConnectionContext(clientFD: clientFD, upstreamFD: upstreamFD)
        connectionQueue.async { [weak self] in
            guard let self else { return }
            self.pump(from: clientFD, to: upstreamFD)
            shutdown(upstreamFD, SHUT_WR)
            context.finishPump()
        }
        pump(from: upstreamFD, to: clientFD)
        shutdown(clientFD, SHUT_RDWR)
        shutdown(upstreamFD, SHUT_RDWR)
        context.finishPump()
    }

    private func pump(from source: Int32, to destination: Int32) {
        while let chunk = receiveChunk(from: source) {
            guard sendAll(on: destination, data: chunk) else { return }
        }
    }

    private func receiveChunk(from fd: Int32) -> Data? {
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return recv(fd, base, raw.count, 0)
            }
            if count > 0 {
                return Data(buffer[0..<count])
            }
            if count == 0 {
                return nil
            }
            if errno == EINTR { continue }
            return nil
        }
    }

    @discardableResult
    private func sendAll(on fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var sent = 0
            while sent < raw.count {
                let count = Darwin.send(fd, base.advanced(by: sent), raw.count - sent, 0)
                if count > 0 {
                    sent += count
                } else if count < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    private func connect(to target: Target) -> Int32? {
        guard let address = Self.ipv4Address(for: target.host) else { return nil }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        configureSocket(fd)

        var remote = sockaddr_in()
        remote.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        remote.sin_family = sa_family_t(AF_INET)
        remote.sin_port = in_port_t(UInt16(truncatingIfNeeded: target.port).bigEndian)
        remote.sin_addr = address
        let result = withUnsafePointer(to: &remote) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result != 0 {
            closeSocket(fd)
            return nil
        }
        return fd
    }

    private func closeSocket(_ fd: Int32) {
        if fd >= 0 {
            close(fd)
        }
    }

    private func sendError(on fd: Int32, status: Int, reason: String, message: String, type: String) {
        let escaped = message
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let body = "{\"error\":{\"message\":\"\(escaped)\",\"type\":\"\(type)\"}}"
        let response = "HTTP/1.1 \(status) \(reason)\r\n"
            + "Content-Type: application/json\r\n"
            + "Content-Length: \(body.utf8.count)\r\n"
            + "Connection: close\r\n"
            + "\r\n"
            + body
        sendAll(on: fd, data: Data(response.utf8))
    }

    private static func ipv4Address(for host: String) -> in_addr? {
        let normalized = host.lowercased() == "localhost" ? "127.0.0.1" : host
        var address = in_addr()
        if inet_pton(AF_INET, normalized, &address) == 1 {
            return address
        }
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let result else { return nil }
        defer { freeaddrinfo(result) }
        guard let sockaddr = result.pointee.ai_addr else { return nil }
        return sockaddr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
    }

    private final class ConnectionContext: @unchecked Sendable {
        private let clientFD: Int32
        private let upstreamFD: Int32
        private let lock = NSLock()
        private var remainingPumps = 2

        init(clientFD: Int32, upstreamFD: Int32) {
            self.clientFD = clientFD
            self.upstreamFD = upstreamFD
        }

        func finishPump() {
            lock.lock()
            remainingPumps -= 1
            let shouldClose = remainingPumps <= 0
            lock.unlock()
            guard shouldClose else { return }
            close(clientFD)
            close(upstreamFD)
        }
    }

    private struct HTTPRequestHead {
        struct Header {
            let raw: String
            let name: String
            let value: String
        }

        let method: String
        let path: String
        let version: String
        let headers: [Header]

        init?(data: Data) {
            guard let text = String(data: data, encoding: .utf8) else { return nil }
            let lines = text.components(separatedBy: "\r\n")
            guard let requestLine = lines.first, !requestLine.isEmpty else { return nil }
            let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2 else { return nil }
            method = parts[0]
            path = parts[1]
            version = parts.count > 2 ? parts[2] : "HTTP/1.1"

            var parsed: [Header] = []
            for line in lines.dropFirst() where !line.isEmpty {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                parsed.append(Header(raw: line, name: name, value: value))
            }
            headers = parsed
        }

        func isAuthorized(key: String) -> Bool {
            for header in headers {
                let name = header.name.lowercased()
                if name == "x-api-key" {
                    if Self.constantTimeEquals(header.value, key) { return true }
                } else if name == "authorization" {
                    let parts = header.value.split(separator: " ", maxSplits: 1).map(String.init)
                    if parts.count == 2, parts[0].lowercased() == "bearer",
                       Self.constantTimeEquals(parts[1].trimmingCharacters(in: .whitespaces), key) {
                        return true
                    }
                }
            }
            return false
        }

        func rewrittenForUpstream(target: Target, apiKey: String?) -> Data {
            let hostHeader = "\(target.host):\(target.port)"
            let skipped: Set<String> = [
                "host", "connection", "proxy-connection", "keep-alive",
                "authorization", "x-api-key",
            ]
            var out = "\(method) \(path) HTTP/1.1\r\n"
            out += "Host: \(hostHeader)\r\n"
            for header in headers where !skipped.contains(header.name.lowercased()) {
                out += header.raw + "\r\n"
            }
            if let apiKey, !apiKey.isEmpty {
                out += "Authorization: Bearer \(apiKey)\r\n"
            } else {
                for header in headers where ["authorization", "x-api-key"].contains(header.name.lowercased()) {
                    out += header.raw + "\r\n"
                }
            }
            out += "Connection: close\r\n\r\n"
            return Data(out.utf8)
        }

        private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
            let left = Array(lhs.utf8)
            let right = Array(rhs.utf8)
            guard left.count == right.count else { return false }
            var difference: UInt8 = 0
            for index in 0..<left.count {
                difference |= left[index] ^ right[index]
            }
            return difference == 0
        }
    }
}
