import Darwin
import XCTest
@testable import ModelBar

private final class GatewayBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

private final class GatewaySignal: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)

    func signal() {
        semaphore.signal()
    }

    func wait(timeout: TimeInterval) -> Bool {
        semaphore.wait(timeout: .now() + timeout) == .success
    }
}

private final class StubUpstream: @unchecked Sendable {
    let port: Int
    private let listenerFD: Int32
    private let queue = DispatchQueue(label: "test.stub-upstream")
    private var source: DispatchSourceRead?
    private let handler: @Sendable (Int32) -> Void

    init(handler: @escaping @Sendable (Int32) -> Void) throws {
        self.handler = handler
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: "StubUpstream", code: 1) }
        listenerFD = fd
        configureNoSigPipe(fd)
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 32) == 0 else {
            close(fd)
            throw NSError(domain: "StubUpstream", code: Int(errno))
        }
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                getsockname(fd, sockaddrPointer, &length)
            }
        }
        port = Int(UInt16(bigEndian: local.sin_port))

        let newSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        newSource.setCancelHandler { close(fd) }
        newSource.setEventHandler { [weak self] in
            self?.acceptConnections()
        }
        source = newSource
        newSource.resume()
    }

    func stop() {
        source?.cancel()
        queue.sync {}
    }

    private func acceptConnections() {
        while true {
            let clientFD = accept(listenerFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                return
            }
            configureNoSigPipe(clientFD)
            let flags = fcntl(clientFD, F_GETFL, 0)
            if flags >= 0 { _ = fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK) }
            DispatchQueue.global().async { [handler] in
                handler(clientFD)
                close(clientFD)
            }
        }
    }
}

private func configureNoSigPipe(_ fd: Int32) {
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
}

private func connectSocket(port: Int, receiveTimeout: TimeInterval = 5) -> Int32 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return -1 }
    configureNoSigPipe(fd)
    var timeout = timeval(tv_sec: Int(receiveTimeout), tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(UInt16(port).bigEndian)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
            Darwin.connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    if result != 0 {
        close(fd)
        return -1
    }
    return fd
}

private func sendRaw(_ fd: Int32, _ text: String) {
    let data = Data(text.utf8)
    _ = data.withUnsafeBytes { raw -> Int in
        var sent = 0
        while sent < raw.count {
            let n = Darwin.send(fd, raw.baseAddress!.advanced(by: sent), raw.count - sent, 0)
            if n > 0 { sent += n } else if n < 0 && errno == EINTR { continue } else { break }
        }
        return sent
    }
}

private func readSome(_ fd: Int32) -> Data? {
    var buffer = [UInt8](repeating: 0, count: 32 * 1024)
    let count = buffer.withUnsafeMutableBytes { raw -> Int in
        recv(fd, raw.baseAddress, raw.count, 0)
    }
    guard count > 0 else { return nil }
    return Data(buffer[0..<count])
}

private func httpRequest(port: Int, raw: String) -> (status: Int?, body: Data, raw: Data) {
    let fd = connectSocket(port: port)
    guard fd >= 0 else { return (nil, Data(), Data()) }
    defer { close(fd) }
    sendRaw(fd, raw)
    var response = Data()
    while let chunk = readSome(fd) {
        response.append(chunk)
    }
    let text = String(data: response, encoding: .utf8) ?? ""
    let firstLine = text.components(separatedBy: "\r\n").first ?? ""
    let parts = firstLine.split(separator: " ")
    let status = parts.count >= 2 ? Int(parts[1]) : nil
    let body = response.range(of: Data([13, 10, 13, 10])).map { response.subdata(in: $0.upperBound..<response.count) } ?? Data()
    return (status, body, response)
}

private func readUpstreamRequest(_ fd: Int32) -> Data {
    var request = Data()
    let delimiter = Data([13, 10, 13, 10])
    while request.range(of: delimiter) == nil {
        guard let chunk = readSome(fd) else { break }
        request.append(chunk)
    }
    guard let range = request.range(of: delimiter) else { return request }
    let head = String(data: request.subdata(in: 0..<range.lowerBound), encoding: .utf8) ?? ""
    var contentLength = 0
    for line in head.components(separatedBy: "\r\n") where line.lowercased().hasPrefix("content-length:") {
        contentLength = Int(line.split(separator: ":").dropFirst().joined().trimmingCharacters(in: .whitespaces)) ?? 0
    }
    while request.count < range.upperBound + contentLength {
        guard let chunk = readSome(fd) else { break }
        request.append(chunk)
    }
    return request
}

private func writeUpstream(_ fd: Int32, status: String, headers: String, body: String) {
    let response = "HTTP/1.1 \(status)\r\n\(headers)Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
    sendRaw(fd, response)
}

final class LocalGatewayTests: XCTestCase {
    func testRejectsUnauthorizedRequestsAndReturns503WithoutTarget() throws {
        let gateway = LocalGateway()
        let port = try gateway.start(host: "127.0.0.1", port: 0, apiKey: "secret")
        addTeardownBlock { gateway.stop() }

        let noKey = httpRequest(port: port, raw: "GET /v1/models HTTP/1.1\r\nHost: x\r\nAccept-Encoding: gzip\r\n\r\n")
        XCTAssertEqual(noKey.status, 401)

        let wrongKey = httpRequest(port: port, raw: "GET /v1/models HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer nope\r\n\r\n")
        XCTAssertEqual(wrongKey.status, 401)

        let bearer = httpRequest(port: port, raw: "GET /v1/models HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer secret\r\n\r\n")
        XCTAssertEqual(bearer.status, 503)

        let xAPIKey = httpRequest(port: port, raw: "GET /v1/models HTTP/1.1\r\nHost: x\r\nx-api-key: secret\r\n\r\n")
        XCTAssertEqual(xAPIKey.status, 503)
    }

    func testURLSessionReceivesUnauthorizedResponse() async throws {
        let gateway = LocalGateway()
        let port = try gateway.start(host: "127.0.0.1", port: 0, apiKey: "secret")
        addTeardownBlock { gateway.stop() }

        let url = URL(string: "http://127.0.0.1:\(port)/v1/models")!
        let (_, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 401)
    }

    func testURLSessionDirectToStub() async throws {
        let received = GatewayBox(Data())
        let upstream = try StubUpstream { fd in
            let request = readUpstreamRequest(fd)
            received.set(request)
            writeUpstream(fd, status: "200 OK", headers: "Content-Type: application/json\r\n", body: "{\"ok\":true}")
        }
        addTeardownBlock { upstream.stop() }

        let url = URL(string: "http://127.0.0.1:\(upstream.port)/v1/models")!
        let (data, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(String(data: data, encoding: .utf8), "{\"ok\":true}")
    }

    func testURLSessionThroughGatewayToStub() async throws {
        let received = GatewayBox(Data())
        let upstream = try StubUpstream { fd in
            let request = readUpstreamRequest(fd)
            received.set(request)
            writeUpstream(fd, status: "200 OK", headers: "Content-Type: application/json\r\n", body: "{\"ok\":true}")
        }
        addTeardownBlock { upstream.stop() }

        let gateway = LocalGateway()
        let port = try gateway.start(host: "127.0.0.1", port: 0, apiKey: nil)
        addTeardownBlock { gateway.stop() }
        gateway.setTarget(.init(host: "127.0.0.1", port: upstream.port))

        let url = URL(string: "http://127.0.0.1:\(port)/v1/models")!
        let (data, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(String(data: data, encoding: .utf8), "{\"ok\":true}")
    }

    func testAllowsRequestsWhenNoKeyIsConfigured() throws {
        let gateway = LocalGateway()
        let port = try gateway.start(host: "127.0.0.1", port: 0, apiKey: nil)
        addTeardownBlock { gateway.stop() }

        let response = httpRequest(port: port, raw: "GET /v1/models HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertEqual(response.status, 503)
    }

    func testForwardsRequestAndRewritesHeaders() throws {
        let received = GatewayBox(Data())
        let upstream = try StubUpstream { fd in
            let request = readUpstreamRequest(fd)
            received.set(request)
            writeUpstream(fd, status: "200 OK", headers: "Content-Type: application/json\r\n", body: "{\"ok\":true}")
        }
        addTeardownBlock { upstream.stop() }

        let gateway = LocalGateway()
        let port = try gateway.start(host: "127.0.0.1", port: 0, apiKey: "secret")
        addTeardownBlock { gateway.stop() }
        gateway.setTarget(.init(host: "127.0.0.1", port: upstream.port))

        let body = "{\"hello\":\"world\"}"
        let request = "POST /v1/chat/completions?x=1 HTTP/1.1\r\nHost: gateway.local\r\nAuthorization: Bearer secret\r\nx-api-key: secret\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        let response = httpRequest(port: port, raw: request)
        XCTAssertEqual(response.status, 200)
        XCTAssertTrue(String(data: response.body, encoding: .utf8)?.contains("\"ok\":true") ?? false)

        let forwarded = String(data: received.get(), encoding: .utf8) ?? ""
        XCTAssertTrue(forwarded.contains("POST /v1/chat/completions?x=1 HTTP/1.1"))
        XCTAssertTrue(forwarded.contains("Host: 127.0.0.1:\(upstream.port)"))
        XCTAssertTrue(forwarded.contains("Authorization: Bearer secret"))
        XCTAssertTrue(forwarded.contains("Connection: close"))
        XCTAssertFalse(forwarded.contains("x-api-key"))
        XCTAssertTrue(forwarded.contains(body))
    }

    func testStreamsResponseChunksWithoutBuffering() throws {
        let releaseSecondChunk = GatewaySignal()
        let upstream = try StubUpstream { fd in
            _ = readUpstreamRequest(fd)
            sendRaw(fd, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n")
            sendRaw(fd, "data: one\n\n")
            _ = releaseSecondChunk.wait(timeout: 3)
            sendRaw(fd, "data: two\n\n")
        }
        addTeardownBlock { upstream.stop() }

        let gateway = LocalGateway()
        let port = try gateway.start(host: "127.0.0.1", port: 0, apiKey: "secret")
        addTeardownBlock { gateway.stop() }
        gateway.setTarget(.init(host: "127.0.0.1", port: upstream.port))

        let fd = connectSocket(port: port, receiveTimeout: 2)
        XCTAssertGreaterThanOrEqual(fd, 0)
        addTeardownBlock { close(fd) }

        sendRaw(fd, "GET /v1/models HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer secret\r\n\r\n")
        var received = Data()
        var sawFirstChunk = false
        while !sawFirstChunk {
            guard let chunk = readSome(fd) else { break }
            received.append(chunk)
            if String(data: received, encoding: .utf8)?.contains("data: one") == true {
                sawFirstChunk = true
            }
        }
        XCTAssertTrue(sawFirstChunk, "First SSE chunk should arrive before the upstream finishes")
        releaseSecondChunk.signal()

        while let chunk = readSome(fd) {
            received.append(chunk)
        }
        let text = String(data: received, encoding: .utf8) ?? ""
        XCTAssertTrue(text.contains("data: one"))
        XCTAssertTrue(text.contains("data: two"))
    }

    func testSwitchesTargetBetweenRequests() throws {
        let first = try StubUpstream { fd in
            _ = readUpstreamRequest(fd)
            writeUpstream(fd, status: "200 OK", headers: "", body: "first")
        }
        let second = try StubUpstream { fd in
            _ = readUpstreamRequest(fd)
            writeUpstream(fd, status: "200 OK", headers: "", body: "second")
        }
        addTeardownBlock {
            first.stop()
            second.stop()
        }

        let gateway = LocalGateway()
        let port = try gateway.start(host: "127.0.0.1", port: 0, apiKey: nil)
        addTeardownBlock { gateway.stop() }

        gateway.setTarget(.init(host: "127.0.0.1", port: first.port))
        let firstResponse = httpRequest(port: port, raw: "GET /v1/models HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertEqual(String(data: firstResponse.body, encoding: .utf8), "first")

        gateway.setTarget(.init(host: "127.0.0.1", port: second.port))
        let secondResponse = httpRequest(port: port, raw: "GET /v1/models HTTP/1.1\r\nHost: x\r\n\r\n")
        XCTAssertEqual(String(data: secondResponse.body, encoding: .utf8), "second")
    }
}
