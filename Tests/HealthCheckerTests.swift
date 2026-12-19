import XCTest
@testable import ModelBar

private final class MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var statusCode = 200
    nonisolated(unsafe) static var responseDelay: TimeInterval = 0
    nonisolated(unsafe) static var lastRequest: URLRequest?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lastRequest = request
        let delay = Self.responseDelay
        let respond = { [weak self] in
            guard let self else { return }
            let response = HTTPURLResponse(
                url: self.request.url!,
                statusCode: Self.statusCode,
                httpVersion: nil,
                headerFields: nil
            )!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data())
            self.client?.urlProtocolDidFinishLoading(self)
        }
        if delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: respond)
        } else {
            respond()
        }
    }

    override func stopLoading() {}
}

final class HealthCheckerTests: XCTestCase {
    private var session: URLSession!

    override func setUp() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        session = URLSession(configuration: config)
        MockURLProtocol.statusCode = 200
        MockURLProtocol.responseDelay = 0
        MockURLProtocol.lastRequest = nil
    }

    override func tearDown() {
        session.invalidateAndCancel()
        session = nil
    }

    private var baseURL: URL { URL(string: "http://127.0.0.1:9")! }

    func testIsReadyTrueForSuccessStatus() async {
        MockURLProtocol.statusCode = 200
        let checker = HealthChecker(session: session)
        let ready = await checker.isReady(baseURL: baseURL)
        XCTAssertTrue(ready)
    }

    func testIsReadyFalseForServerError() async {
        MockURLProtocol.statusCode = 500
        let checker = HealthChecker(session: session)
        let ready = await checker.isReady(baseURL: baseURL)
        XCTAssertFalse(ready)
    }

    func testIsReadySendsAuthorizationHeaderWhenKeyProvided() async {
        let checker = HealthChecker(session: session)
        _ = await checker.isReady(baseURL: baseURL, apiKey: "modelbar_secret")
        XCTAssertEqual(MockURLProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer modelbar_secret")
    }

    func testIsReadyOmitsAuthorizationHeaderWithoutKey() async {
        let checker = HealthChecker(session: session)
        _ = await checker.isReady(baseURL: baseURL)
        XCTAssertNil(MockURLProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization"))
    }

    func testWaitUntilReadyReturnsWhenServerResponds() async throws {
        let checker = HealthChecker(session: session)
        try await checker.waitUntilReady(
            baseURL: baseURL,
            timeout: .seconds(2),
            pollInterval: .milliseconds(10)
        )
    }

    func testWaitUntilReadyThrowsTimeoutWhenNeverReady() async {
        MockURLProtocol.statusCode = 503
        let checker = HealthChecker(session: session)
        do {
            try await checker.waitUntilReady(
                baseURL: baseURL,
                timeout: .milliseconds(200),
                pollInterval: .milliseconds(20)
            )
            XCTFail("Expected timeout")
        } catch {
            XCTAssertTrue(error is HealthChecker.HealthCheckError)
        }
    }
}
