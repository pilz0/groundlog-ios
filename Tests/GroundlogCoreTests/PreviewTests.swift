import Foundation
import XCTest
@testable import GroundlogCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private actor PreviewTransport: HTTPTransport {
    let status: Int
    let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 0xff, 0xd9])
    private(set) var paths: [String] = []

    init(_ status: Int) { self.status = status }

    func send(_ request: URLRequest, limit: Int) async throws -> HTTPResult {
        let path = try XCTUnwrap(request.url?.path)
        paths.append(path)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "image/jpeg")
        if path.hasSuffix("/photo") { return HTTPResult(status: 200, body: jpeg) }
        return HTTPResult(status: status, body: status == 200 ? jpeg : Data())
    }
}

final class PreviewTests: XCTestCase {
    func testPreviewUsesThumbnailOrFallsBackToOriginal() async throws {
        for status in [200, 404, 405, 501, 204] {
            let stub = PreviewTransport(status)
            let client = FindsClient(server: try Endpoint("https://example.org"), credentials: nil, transport: stub)
            let result = try await client.preview(id: 42)
            let paths = await stub.paths
            XCTAssertEqual(result.isThumbnail, status == 200)
            XCTAssertEqual(paths, ["/v1/finds/42/thumbnail"] + (status == 200 ? [] : ["/v1/finds/42/photo"]))
        }
    }

    func testRefusalOrRateLimitDoesNotTriggerFallback() async throws {
        for status in [401, 403, 429] {
            let stub = PreviewTransport(status)
            let client = FindsClient(server: try Endpoint("https://example.org"), credentials: nil, transport: stub)
            do {
                _ = try await client.preview(id: 42)
                XCTFail("Expected HTTP error")
            } catch let error as GroundlogError {
                XCTAssertEqual(error, .http(status))
            }
            let paths = await stub.paths
            XCTAssertEqual(paths, ["/v1/finds/42/thumbnail"])
        }
    }
}
