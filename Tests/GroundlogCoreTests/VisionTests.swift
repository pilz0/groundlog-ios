import Foundation
import XCTest

@testable import GroundlogCore

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private struct ProviderStub: HTTPTransport {
    let run: @Sendable (URLRequest) throws -> HTTPResult
    func send(_ request: URLRequest, limit: Int) async throws -> HTTPResult { try run(request) }
}

final class VisionTests: XCTestCase {
    let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 0xff, 0xd9])

    func testAllThreeProviderContractsAndEvidence() async throws {
        let label =
            #"{"substance":{"value":"Example","evidence":"Example 20 mg/tablet"},"dose":{"value":"20 mg/tablet","evidence":"Example 20 mg/tablet"},"brand":{"value":"Unprinted","evidence":"Example"}}"#
        for provider in VisionProvider.allCases {
            let endpoint = try Endpoint(provider.defaultBaseURL)
            let profile = VisionProfile(provider: provider, baseURL: endpoint, model: "fixture")
            let stub = ProviderStub { request in
                let body = try XCTUnwrap(request.httpBody)
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(request.url?.host, endpoint.url.host)
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertNil(request.url?.query)
                XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("fixture-key"))
                let response: [String: Any]
                switch provider {
                case .gemini:
                    XCTAssertEqual(request.url?.path, "/v1beta/models/fixture:generateContent")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "fixture-key")
                    let contents = try XCTUnwrap(json["contents"] as? [[String: Any]])
                    let parts = try XCTUnwrap(contents.first?["parts"] as? [[String: Any]])
                    XCTAssertEqual((parts.last?["inlineData"] as? [String: String])?["data"], "/9j/4P/Z")
                    response = [
                        "candidates": [
                            ["content": ["parts": [["thought": true, "text": "skip"], ["text": label]]]]
                        ]
                    ]
                case .anthropic:
                    XCTAssertEqual(request.url?.path, "/v1/messages")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "fixture-key")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
                    let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
                    let parts = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
                    XCTAssertEqual((parts.first?["source"] as? [String: String])?["data"], "/9j/4P/Z")
                    response = ["content": [["type": "text", "text": label]]]
                case .compatible:
                    XCTAssertEqual(request.url?.path, "/v1/chat/completions")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
                    let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
                    let parts = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
                    XCTAssertEqual(
                        (parts.last?["image_url"] as? [String: String])?["url"], "data:image/jpeg;base64,/9j/4P/Z")
                    response = ["choices": [["message": ["content": "```json\n" + label + "\n```"]]]]
                }
                return HTTPResult(status: 200, body: try JSONSerialization.data(withJSONObject: response))
            }
            let api = VisionClient(
                profile: profile, credentials: .init(endpoint: endpoint, key: "fixture-key"), transport: stub)
            let output = try await api.readLabel(jpeg: jpeg)
            XCTAssertEqual(output.substance?.value, "Example")
            XCTAssertEqual(output.dose?.value, "20 mg/tablet")
            XCTAssertNil(output.brand)
        }
    }

    func testDifferentEndpointCannotReuseKey() async throws {
        let endpoint = try Endpoint("https://new.example/v1")
        let oldEndpoint = try Endpoint("https://old.example/v1")
        let profile = VisionProfile(provider: .compatible, baseURL: endpoint, model: "fixture")
        let stub = ProviderStub { _ in
            XCTFail("Credential would have been disclosed")
            throw GroundlogError.invalidResponse
        }
        let client = VisionClient(
            profile: profile, credentials: .init(endpoint: oldEndpoint, key: "fixture"), transport: stub)
        do {
            _ = try await client.readLabel(jpeg: jpeg)
            XCTFail("Bound key accepted")
        } catch let error as GroundlogError { XCTAssertEqual(error, .mismatchedEndpoint) }
    }

    func testUnreadableLabelsAndProviderFailures() async throws {
        let endpoint = try Endpoint("https://vision.example/v1")
        let profile = VisionProfile(provider: .compatible, baseURL: endpoint, model: "fixture")
        let responses: [(Int, String, GroundlogError)] = [
            (401, "a secret provider diagnostic", .http(401)),
            (200, "not json", .invalidResponse),
            (
                200, #"{"choices":[{"message":{"content":"{\"substance\":null,\"dose\":null,\"brand\":null}"}}]}"#,
                .unreadableLabel
            ),
        ]
        for (status, body, expected) in responses {
            let stub = ProviderStub { _ in HTTPResult(status: status, body: Data(body.utf8)) }
            let client = VisionClient(
                profile: profile, credentials: .init(endpoint: endpoint, key: "fixture"), transport: stub)
            do {
                _ = try await client.readLabel(jpeg: jpeg)
                XCTFail("Unexpected success")
            } catch let error as GroundlogError { XCTAssertEqual(error, expected) }
        }
    }
}

extension VisionTests {
    func testTextPartsSingleLineFencesAndFoldedEvidence() async throws {
        let endpoint = try Endpoint("https://vision.example/v1")
        let profile = VisionProfile(provider: .compatible, baseURL: endpoint, model: "fixture")
        let stub = ProviderStub { request in
            let payload = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(payload["max_tokens"] as? Int, 700)
            let label = #"{"dose":{"value":"20\t mg","evidence":"Example 20\nmg / tablet"}}"#
            let content = [
                ["type": "reasoning", "text": "disregard {}"], ["type": "image", "text": "{}"],
                ["type": "text", "text": "Here is the label. ```json"],
                ["type": "text", "text": label + "``` End."],
            ]
            let data = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
            return HTTPResult(status: 200, body: data)
        }
        let client = VisionClient(
            profile: profile, credentials: .init(endpoint: endpoint, key: "fixture"), transport: stub)
        let result = try await client.readLabel(jpeg: jpeg)
        XCTAssertEqual(result.dose?.value, "20 mg")
        XCTAssertEqual(result.dose?.evidence, "Example 20 mg / tablet")
    }

    func testEvidenceScalarLimitAndPrintedValueControls() async throws {
        let base = try Endpoint("https://vision.example/v1")
        let profile = VisionProfile(provider: .compatible, baseURL: base, model: "fixture")
        let maximum = "A e" + String(repeating: "\u{0301}", count: 397)
        XCTAssertEqual(maximum.unicodeScalars.count, 400)
        for (value, evidence, valid) in [
            ("A", maximum, true), ("A", maximum + "\u{0301}", false),
            ("A\u{0007}", "A\u{0007}", false),
        ] {
            let stub = ProviderStub { _ in
                let label = try JSONSerialization.data(withJSONObject: [
                    "brand": ["value": value, "evidence": evidence]
                ])
                let message = ["content": String(decoding: label, as: UTF8.self)]
                let data = try JSONSerialization.data(withJSONObject: ["choices": [["message": message]]])
                return HTTPResult(status: 200, body: data)
            }
            let client = VisionClient(
                profile: profile, credentials: .init(endpoint: base, key: "fixture"), transport: stub)
            do {
                let result = try await client.readLabel(jpeg: jpeg)
                XCTAssertTrue(valid)
                XCTAssertEqual(result.brand?.evidence, evidence)
            } catch let error as GroundlogError {
                XCTAssertFalse(valid)
                XCTAssertEqual(error, .unreadableLabel)
            }
        }
    }

    func testAmbiguousMultipleLabelObjectsAreRejected() async throws {
        let base = try Endpoint("https://vision.example/v1")
        let profile = VisionProfile(provider: .compatible, baseURL: base, model: "fixture")
        let stub = ProviderStub { _ in
            let data = try JSONSerialization.data(withJSONObject: [
                "choices": [["message": ["content": "first {} then {}"]]]
            ])
            return HTTPResult(status: 200, body: data)
        }
        let client = VisionClient(
            profile: profile, credentials: .init(endpoint: base, key: "fixture"), transport: stub)
        do {
            _ = try await client.readLabel(jpeg: jpeg)
            XCTFail("Ambiguous reply accepted")
        } catch let error as GroundlogError { XCTAssertEqual(error, .invalidResponse) }
    }
}
