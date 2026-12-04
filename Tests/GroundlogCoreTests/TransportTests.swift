import Foundation
import XCTest

@testable import GroundlogCore

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    static let started = Notification.Name("groundlog.transport.fixture.started")
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "groundlog.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        if url.path.hasPrefix("/wait") {
            NotificationCenter.default.post(name: Self.started, object: nil, userInfo: ["url": url])
            return
        }
        var headers = ["Content-Type": "application/octet-stream"]
        if url.path == "/declared" { headers["Content-Length"] = "5000" }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let payload = Data(url.lastPathComponent.utf8)
        client.urlProtocol(self, didLoad: payload)
        client.urlProtocol(self, didLoad: payload)
        client.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class TransportTests: XCTestCase {
    private func transport() -> PrivateTransport {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        return PrivateTransport(configuration: config)
    }

    private func request(_ path: String) throws -> URLRequest {
        URLRequest(url: try XCTUnwrap(URL(string: "https://groundlog.test/" + path)))
    }

    func testOneSessionSeparatesConcurrentBodiesAndByteLimits() async throws {
        let client = transport()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<18 {
                let key = "entry-\(index)"
                let query = try request(key)
                group.addTask {
                    let limited = index.isMultiple(of: 3)
                    do {
                        let result = try await client.send(query, limit: limited ? key.utf8.count : 64)
                        XCTAssertFalse(limited)
                        XCTAssertEqual(String(decoding: result.body, as: UTF8.self), key + key)
                    } catch let error as GroundlogError {
                        XCTAssertTrue(limited)
                        XCTAssertEqual(error, .responseTooLarge)
                    }
                }
            }
            try await group.waitForAll()
        }
        do {
            _ = try await client.send(request("declared"), limit: 32)
            XCTFail("Accepted an oversized declared length")
        } catch let error as GroundlogError { XCTAssertEqual(error, .responseTooLarge) }
    }

    func testCancellationOnlyStopsTheSelectedRequest() async throws {
        let client = transport()
        let waiting = try request("wait-" + UUID().uuidString)
        let started = expectation(description: "started request")
        let observer = NotificationCenter.default.addObserver(
            forName: FixtureProtocol.started, object: nil, queue: nil
        ) { note in
            if (note.userInfo?["url"] as? URL) == waiting.url { started.fulfill() }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let task = Task { try await client.send(waiting, limit: 10) }
        await fulfillment(of: [started], timeout: 3)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled transfer succeeded")
        } catch is CancellationError {}
        let result = try await client.send(request("ok"), limit: 4)
        XCTAssertEqual(result.body, Data("okok".utf8))
    }
}
