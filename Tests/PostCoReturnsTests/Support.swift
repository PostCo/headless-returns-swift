import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import PostCoReturns

final class StubProtocol: URLProtocol {
    struct Reply {
        var status: Int
        var body: Data
        var headers: [String: String] = [:]
        var failure: URLError.Code?
    }

    struct Seen {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data?

        var json: [String: Any] {
            body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
    }

    private static let lock = NSLock()
    private static var replies: [Reply] = []
    private static var requests: [Seen] = []

    static var seen: [Seen] { lock.withLock { requests } }

    static func script(_ newReplies: [Reply]) {
        lock.withLock {
            replies = newReplies
            requests = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let seen = Seen(method: request.httpMethod ?? "", url: request.url!,
                        headers: request.allHTTPHeaderFields ?? [:], body: request.bodyData)
        let reply: Reply? = Self.lock.withLock {
            Self.requests.append(seen)
            return Self.replies.isEmpty ? nil : Self.replies.removeFirst()
        }
        guard let reply, reply.failure == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(reply?.failure ?? .resourceUnavailable))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: reply.headers)!
        if (300..<400).contains(reply.status), let location = reply.headers["Location"] {
            var next = request
            next.url = URL(string: location)
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private extension URLRequest {
    var bodyData: Data? {
        guard let stream = httpBodyStream else { return httpBody }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(buffer, count: count)
        }
        return data
    }
}

func makeClient() throws -> ReturnsClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    return try ReturnsClient(
        apiURL: URL(string: "https://api.example.test")!,
        appKey: "pk_test_key",
        returnCenterURL: URL(string: "https://returns.example.test")!,
        sessionConfiguration: configuration
    )
}

func assertThrows(
    _ expression: @autoclosure () async throws -> Any, file: StaticString = #filePath, line: UInt = #line
) async -> ReturnsError? {
    do {
        _ = try await expression()
        XCTFail("Expected an error", file: file, line: line)
    } catch let error as ReturnsError {
        return error
    } catch {
        XCTFail("Unexpected \(type(of: error))", file: file, line: line)
    }
    return nil
}
