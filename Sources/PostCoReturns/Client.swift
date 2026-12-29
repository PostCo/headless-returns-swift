import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Talks to `/headless/v1` with a public app key. It stores nothing and never retries.
public struct ReturnsClient: Sendable, CustomStringConvertible, CustomReflectable {
    /// Your store's web return center, for every step the app cannot do. The API never sends it.
    public let returnCenterURL: URL
    let transport: Transport

    /// - Parameters:
    ///   - apiURL: The API address PostCo gives you, with or without `/headless/v1`.
    ///   - appKey: The public app key, which starts with `pk_`. A secret server key is refused.
    ///   - sessionConfiguration: Override for proxies or tests. Cookies, caching and redirects stay off.
    public init(
        apiURL: URL,
        appKey: String,
        returnCenterURL: URL,
        sessionConfiguration: URLSessionConfiguration = .ephemeral,
        timeout: TimeInterval = 30
    ) throws {
        guard appKey.hasPrefix("pk_"), appKey.count > 3, appKey.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else {
            throw ReturnsError.invalidInput(field: "app_key")
        }
        guard Self.isPlainHTTPS(apiURL), ["", "/", "/headless/v1", "/headless/v1/"].contains(apiURL.path),
              var components = URLComponents(url: apiURL, resolvingAgainstBaseURL: false)
        else { throw ReturnsError.invalidInput(field: "api_url") }
        components.path = "/headless/v1"
        guard let base = components.url else { throw ReturnsError.invalidInput(field: "api_url") }
        guard returnCenterURL.scheme?.lowercased() == "https", returnCenterURL.host != nil else {
            throw ReturnsError.invalidInput(field: "return_center_url")
        }
        self.returnCenterURL = returnCenterURL
        self.transport = Transport(baseURL: base, appKey: appKey, configuration: sessionConfiguration, timeout: timeout)
    }

    /// The store's public settings. Read it once when the returns screen opens.
    public func storeConfiguration() async throws -> StoreConfiguration {
        let envelope: ConfigurationEnvelope = try await transport.send(.get, ["configuration"])
        return envelope.configuration
    }

    /// Verifies the customer against an order and opens a 30 minute session.
    public func lookUp(order: String, emailOrPhone: String) async throws -> Lookup {
        let body = LookupBody(
            order: try Input.lookup(order, max: 64, field: "order"),
            emailOrPhone: try Input.lookup(emailOrPhone, max: 254, field: "email_or_phone")
        )
        let answer: LookupEnvelope = try await transport.send(.post, ["sessions"], body: body, isWrite: false)
        return Lookup(
            orderName: answer.order.name,
            hasWithdrawalConflict: answer.conflict == "eu_withdrawal",
            existingReturn: answer.return,
            session: ReturnsSession(transport: transport, token: answer.session.token, expiresAt: answer.session.expiresAt)
        )
    }

    public var description: String { "ReturnsClient(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    private static func isPlainHTTPS(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil
            && url.password == nil && url.query == nil && url.fragment == nil
    }
}

public struct Lookup: Sendable, CustomStringConvertible, CustomReflectable {
    public var description: String { "Lookup(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public let orderName: String
    /// The order has a live EU withdrawal. Do not start a return; open the web return center.
    public let hasWithdrawalConflict: Bool
    /// A return already in progress. Call `session.startReturn()` to reopen a draft.
    public let existingReturn: Return?
    public let session: ReturnsSession
}
