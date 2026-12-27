import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum HTTPMethod: String {
    case get = "GET", post = "POST"
}

protocol ContractChecked {
    var satisfiesContract: Bool { get }
}

struct Transport: Sendable {
    static let apiVersion = "2027-01-01"

    let baseURL: URL
    private let appKey: String
    private let session: URLSession
    private let timeout: TimeInterval

    init(baseURL: URL, appKey: String, configuration: URLSessionConfiguration, timeout: TimeInterval) {
        let configuration = configuration.copy() as! URLSessionConfiguration
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        self.baseURL = baseURL
        self.appKey = appKey
        self.session = URLSession(configuration: configuration)
        self.timeout = timeout
    }

    func send<Response: Decodable & Sendable>(
        _ method: HTTPMethod,
        _ path: [String],
        query: [URLQueryItem] = [],
        sessionToken: String? = nil,
        body: (any Encodable & Sendable)? = nil,
        isWrite: Bool? = nil
    ) async throws -> Response {
        let isWrite = isWrite ?? (method != .get)
        let request = try makeRequest(method, path, query: query, sessionToken: sessionToken, body: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: RefuseRedirects())
        } catch {
            let code = (error as? URLError)?.code ?? (error is CancellationError ? .cancelled : .unknown)
            let neverSent: [URLError.Code] = [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
                                              .dnsLookupFailed, .secureConnectionFailed]
            throw ReturnsError.transport(code, writeMayHaveHappened: isWrite && !neverSent.contains(code))
        }

        guard let http = response as? HTTPURLResponse else {
            throw ReturnsError.badResponse(status: 0, writeMayHaveHappened: isWrite)
        }
        if (300..<400).contains(http.statusCode) {
            throw ReturnsError.redirectRefused(status: http.statusCode, writeMayHaveHappened: isWrite)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ReturnsError.api(APIFailure(response: http, data: data, isWrite: isWrite))
        }
        guard let answer = try? Self.decoder.decode(Response.self, from: data),
              (answer as? ContractChecked)?.satisfiesContract ?? true
        else { throw ReturnsError.badResponse(status: http.statusCode, writeMayHaveHappened: isWrite) }
        return answer
    }

    private func makeRequest(
        _ method: HTTPMethod,
        _ path: [String],
        query: [URLQueryItem],
        sessionToken: String?,
        body: (any Encodable & Sendable)?
    ) throws -> URLRequest {
        let segments = try path.map(Input.pathSegment)
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw ReturnsError.invalidInput(field: "api_url")
        }
        components.percentEncodedPath += "/" + segments.joined(separator: "/")
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw ReturnsError.invalidInput(field: "path") }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method.rawValue
        request.httpShouldHandleCookies = false
        request.setValue("Bearer \(appKey)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "X-Headless-Version")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let sessionToken {
            request.setValue(sessionToken, forHTTPHeaderField: "X-Headless-Session")
        }
        if let body {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            request.httpBody = try encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
