import Foundation
import XCTest

@testable import GroundlogCore

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private actor Recorder: HTTPTransport {
    private let result: HTTPResult
    private var requests: [URLRequest] = []

    init(_ body: String, status: Int = 200) { result = HTTPResult(status: status, body: Data(body.utf8)) }

    func send(_ request: URLRequest, limit: Int) async throws -> HTTPResult {
        requests.append(request)
        return result
    }

    var history: [URLRequest] { requests }
}

final class ClientTests: XCTestCase {
    let token = String(repeating: "A", count: 43)
    let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 0xff, 0xd9])

    func testEndpointValidationAndRoundTrip() throws {
        let endpoint = try Endpoint(" HTTPS://Example.Org:443/api/ ")
        XCTAssertEqual(endpoint.absoluteString, "https://example.org/api")
        XCTAssertEqual(try JSONDecoder().decode(Endpoint.self, from: JSONEncoder().encode(endpoint)), endpoint)
        for text in [
            "http://example.org", "https://alice@example.org", "https://example.org?p=1",
            "https://example.org/#server", "file:///etc/hosts", "https://example.org/api/..",
            "https://example.org/a%2Fb",
        ] {
            XCTAssertThrowsError(try Endpoint(text), text)
        }
    }

    func testRefusesCrossServerCredentialsBeforeMakingRequest() async throws {
        let old = try Endpoint("https://a.example")
        let new = try Endpoint("https://b.example")
        let recorder = Recorder("{}")
        let credentials = DeviceCredentials(server: old, username: "alice", token: token)
        let client = FindsClient(server: new, credentials: credentials, transport: recorder)
        do {
            _ = try await client.me()
            XCTFail("Unexpected request")
        } catch let err as GroundlogError { XCTAssertEqual(err, .mismatchedEndpoint) }
        let history = await recorder.history
        XCTAssertTrue(history.isEmpty)
    }

    func testRequiredCredentialsFailBeforeSubmission() async throws {
        let recorder = Recorder("{}")
        let client = FindsClient(server: try Endpoint("https://a.example"), credentials: nil, transport: recorder)
        var draft = FindDraft()
        draft.substance = "Unknown"
        do {
            _ = try await client.publish(draft)
            XCTFail("Unexpected submit")
        } catch let err as GroundlogError { XCTAssertEqual(err, .credentialsRequired) }
        let history = await recorder.history
        XCTAssertTrue(history.isEmpty)
    }

    func testSubmissionRetryAndPhotoPatch() async throws {
        let server = try Endpoint("https://finds.example")
        let recorder = Recorder(#"{"id":7}"#)
        let credentials = DeviceCredentials(server: server, username: "alice", token: token)
        let client = FindsClient(server: server, credentials: credentials, transport: recorder)
        var draft = FindDraft()
        draft.substance = " Unknown "
        draft.photo = jpeg
        _ = try await client.publish(draft)
        _ = try await client.publish(draft)
        draft.photo = nil
        draft.removePhoto = true
        _ = try await client.publish(draft)
        draft.removePhoto = false
        _ = try await client.publish(draft, editing: 7)
        draft.removePhoto = true
        _ = try await client.publish(draft, editing: 7)
        draft.latitude = 48.2
        draft.longitude = 16.37
        _ = try await client.publish(draft, editing: 7)
        let requests = await recorder.history
        let located = try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(requests[5].httpBody)) as? [String: Any])
        XCTAssertEqual(located["latitude"] as? Double, 48.2)
        XCTAssertEqual(located["longitude"] as? Double, 16.37)
        XCTAssertEqual(requests.map(\.httpMethod), ["POST", "POST", "POST", "PATCH", "PATCH", "PATCH"])
        XCTAssertEqual(requests[3].url?.path, "/v1/finds/7")
        XCTAssertEqual(
            requests[0].value(forHTTPHeaderField: "Authorization"),
            "Basic " + Data("alice:\(token)".utf8).base64EncodedString())
        let bodies = try requests.prefix(5).map {
            try JSONDecoder().decode([String: String].self, from: XCTUnwrap($0.httpBody))
        }
        XCTAssertEqual(bodies[0]["requestId"], bodies[1]["requestId"])
        XCTAssertEqual(bodies[0]["photo"], jpeg.base64EncodedString())
        XCTAssertEqual(bodies[0]["substance"], "Unknown")
        XCTAssertNil(bodies[2]["photo"])
        XCTAssertNil(bodies[3]["photo"])
        XCTAssertEqual(bodies[4]["photo"], "")
    }

    func testFindsDecodeDatesWithOrWithoutSubseconds() async throws {
        let server = try Endpoint("https://finds.example")
        for date in ["2026-03-19T13:42:00.123456Z", "2026-03-19T13:42:00Z"] {
            let item =
                #"{"id":7,"username":"alice","substance":"Unknown","dose":"","brand":"","location":"","source":"","createdAt":"\#(date)","hasPhoto":true}"#
            let recorder = Recorder("[" + item + "]")
            let client = FindsClient(server: server, credentials: nil, transport: recorder)
            let items = try await client.list(photosOnly: true, mine: false, before: 12)
            XCTAssertEqual(items.first?.id, 7)
            let requests = await recorder.history
            XCTAssertEqual(requests.first?.url?.absoluteString, "https://finds.example/v1/finds?photos=1&before=12")
            XCTAssertNil(requests.first?.value(forHTTPHeaderField: "Authorization"))
        }
    }

    func testMalformedFindIsReported() async throws {
        let client = FindsClient(
            server: try Endpoint("https://finds.example"), credentials: nil,
            transport: Recorder(#"{"id":1}"#))
        do {
            _ = try await client.find(id: 1)
            XCTFail("Malformed entry accepted")
        } catch let err as GroundlogError { XCTAssertEqual(err, .invalidResponse) }
    }

    func testAutocompleteCountsUnicodeScalarsAtBothBoundaries() async throws {
        let recorder = Recorder(#"["Match"]"#)
        let client = FindsClient(
            server: try Endpoint("https://finds.example"), credentials: nil, transport: recorder)
        let source = try Endpoint(anodyneSource: "https://catalogue.example")
        // A decomposed single grapheme has two scalars, and each Greek letter occupies two UTF-8 bytes.
        let lower = "e\u{0301}"
        let upper = String(repeating: "β", count: 120)
        for query in [lower, upper] {
            let hits = try await client.suggestions(query: query, source: source)
            XCTAssertEqual(hits, ["Match"])
        }
        for query in ["β", upper + "β"] {
            let hits = try await client.suggestions(query: query, source: source)
            XCTAssertTrue(hits.isEmpty)
        }
        let history = await recorder.history
        let sentQueries = history.map { request in
            request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first(where: { $0.name == "q" })?.value
        }
        XCTAssertEqual(sentQueries, [lower, upper])
    }

    func testCanonicalAutocompleteHonorsCustomSource() async throws {
        let recorder = Recorder(#"["One","Two"]"#)
        let client = FindsClient(
            server: try Endpoint("https://finds.example"), credentials: nil, transport: recorder)
        let source = try Endpoint("https://catalogue.example/wiki")
        let results = try await client.suggestions(query: "a&b", source: source)
        XCTAssertEqual(results, ["One", "Two"])
        let requests = await recorder.history
        let request = try XCTUnwrap(requests.first)
        let url = try XCTUnwrap(request.url)
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.host, "finds.example")
        XCTAssertEqual(
            parts.queryItems, [.init(name: "q", value: "a&b"), .init(name: "source", value: source.absoluteString)])
    }
}

extension ClientTests {
    func testCatalogueAndServerPortsAndQueryEncoding() throws {
        let custom = try Endpoint("https://found.example:8443")
        XCTAssertEqual(custom.url.port, 8443)
        XCTAssertThrowsError(try Endpoint(anodyneSource: custom.absoluteString))
        XCTAssertEqual(
            try Endpoint(anodyneSource: "https://a.example:443/catalogue/").absoluteString,
            "https://a.example/catalogue")
        let long = "https://a.example/" + String(repeating: "a", count: 223)
        XCTAssertEqual(long.count, 241)
        XCTAssertThrowsError(try Endpoint(anodyneSource: long))
        let exact = try Endpoint(anodyneSource: String(long.dropLast()))
        XCTAssertEqual(exact.absoluteString.count, 240)
        let url = try custom.appending(["v1", "substances"], query: [.init(name: "q", value: "A+B + C")])
        XCTAssertEqual(url.query, "q=A%2BB%20%2B%20C")
    }

    func testInvalidControlCharactersAndCatalogueRejectedBeforeBothWrites() async throws {
        let server = try Endpoint("https://finds.example")
        let recorder = Recorder(#"{"id":7}"#)
        let credentials = DeviceCredentials(server: server, username: "alice", token: token)
        let client = FindsClient(server: server, credentials: credentials, transport: recorder)
        var draft = FindDraft()
        draft.substance = "Unknown"
        for id: Int? in [nil, 7] {
            for bad in ["\t20 mg", "20\u{0000} mg", "2\u{0080}0 mg", "20 mg\n"] {
                draft.dose = bad
                do {
                    _ = try await client.publish(draft, editing: id)
                    XCTFail("Accepted control characters")
                } catch let error as GroundlogError { XCTAssertEqual(error, .invalidField("dose")) }
            }
        }
        draft.dose = ""
        draft.source = "https://catalogue.example:8443"
        do {
            _ = try await client.publish(draft)
            XCTFail("Bad source accepted")
        } catch let error as GroundlogError { XCTAssertEqual(error, .invalidCatalogue) }
        let history = await recorder.history
        XCTAssertTrue(history.isEmpty)
    }

    func testMissingDetailRetainsHTTPStatus() async throws {
        let client = FindsClient(
            server: try Endpoint("https://finds.example"), credentials: nil,
            transport: Recorder(#"{"error":"Entry not found."}"#, status: 404))
        do {
            _ = try await client.find(id: 1)
            XCTFail("Missing record accepted")
        } catch let error as GroundlogError { XCTAssertEqual(error, .http(404)) }
    }

    func testSiteErrorLimitsModerationActionsAndJPEGValidation() async throws {
        let server = try Endpoint("https://finds.example")
        let credentials = DeviceCredentials(server: server, username: "alice", token: token)

        let shortErrorClient = FindsClient(
            server: server, credentials: nil, transport: Recorder(#"{"error":"Bad request"}"#, status: 400))
        do {
            _ = try await shortErrorClient.find(id: 1)
            XCTFail("Expected server error")
        } catch let error as GroundlogError { XCTAssertEqual(error, .server("Bad request")) }

        let longError = String(repeating: "x", count: 201)
        let longErrorClient = FindsClient(
            server: server, credentials: nil, transport: Recorder(#"{"error":"\#(longError)"}"#, status: 400))
        do {
            _ = try await longErrorClient.find(id: 1)
            XCTFail("Expected HTTP status fallback")
        } catch let error as GroundlogError { XCTAssertEqual(error, .http(400)) }

        let recorder = Recorder("{}")
        let client = FindsClient(server: server, credentials: credentials, transport: recorder)
        try await client.delete(id: 7)
        try await client.report(id: 7)
        try await client.block(username: "bob")
        let requests = await recorder.history
        XCTAssertEqual(requests.map(\.httpMethod), ["DELETE", "POST", "POST"])
        XCTAssertEqual(requests.map { $0.url?.path }, ["/v1/finds/7", "/v1/finds/7/report", "/v1/blocks"])
        let blockBody = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(requests[2].httpBody))
        XCTAssertEqual(blockBody, ["username": "bob"])

        var badDraft = FindDraft()
        badDraft.substance = "Unknown"
        badDraft.photo = Data("not a jpeg".utf8)
        do {
            _ = try await client.publish(badDraft)
            XCTFail("Accepted non-JPEG upload")
        } catch let error as GroundlogError { XCTAssertEqual(error, .invalidPhoto) }
        let afterBadDraft = await recorder.history
        XCTAssertEqual(afterBadDraft.count, 3)

        let badPhotoClient = FindsClient(
            server: server, credentials: nil, transport: Recorder("not a jpeg", status: 200))
        do {
            _ = try await badPhotoClient.photo(id: 7)
            XCTFail("Accepted non-JPEG download")
        } catch let error as GroundlogError { XCTAssertEqual(error, .invalidPhoto) }
    }
}
