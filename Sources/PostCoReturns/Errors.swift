import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Holds no key, session token, order number or name, contact, address or the API's free text.
public enum ReturnsError: Error, Sendable, CustomStringConvertible, CustomReflectable {
    /// Refused before anything was sent. `field` is the wire name.
    case invalidInput(field: String)
    case api(APIFailure)
    /// No answer arrived. If `writeMayHaveHappened`, read the return before doing anything else.
    case transport(URLError.Code, writeMayHaveHappened: Bool)
    case badResponse(status: Int, writeMayHaveHappened: Bool)
    case redirectRefused(status: Int, writeMayHaveHappened: Bool)

    public var writeMayHaveHappened: Bool {
        switch self {
        case .invalidInput: return false
        case .api(let failure): return failure.writeMayHaveHappened
        case .transport(_, let may), .badResponse(_, let may), .redirectRefused(_, let may): return may
        }
    }

    public var description: String {
        switch self {
        case .invalidInput(let field): return "invalidInput(\(field))"
        case .api(let failure): return failure.description
        case .transport(let code, _): return "transport(\(code.rawValue))"
        case .badResponse(let status, _): return "badResponse(\(status))"
        case .redirectRefused(let status, _): return "redirectRefused(\(status))"
        }
    }

    public var customMirror: Mirror { Mirror(self, children: ["error": description]) }
}

public enum Recovery: Equatable, Sendable {
    case lookUpAgain
    /// This order cannot be returned yet or at all. `APIFailure.reason` says why when the API does.
    case orderNotEligible
    case checkOrderDetails
    case openReturnCenter
    case reloadReturn
    case wait(seconds: Int)
    case tryLater
    /// Follow `APIFailure.nextStep`.
    case followNextStep
    case fixRequest
}

/// What a `stale_revision` leaves you to work with. Read `status(returnID:)` before writing again.
public struct StaleReturn: Equatable, Sendable {
    public let id: String
    public let revision: String
    public let state: String?
    public let nextStep: ReturnStep
}

public struct APIFailure: Sendable, CustomStringConvertible, CustomReflectable {
    public let status: Int
    /// The API's `error.code`, such as `stale_revision`. Nil when the answer was not an API error.
    public let code: String?
    public let type: String?
    public let param: String?
    /// With `order_not_eligible`: `cancelled`, `payment_not_captured` or `not_fulfilled`.
    public let reason: String?
    public let retryAfterSeconds: Int?
    public let requestID: String?
    public let nextStep: ReturnStep?
    public let currentReturn: StaleReturn?
    public let writeMayHaveHappened: Bool

    init(response: HTTPURLResponse, data: Data, isWrite: Bool) {
        let body = try? Transport.decoder.decode(ErrorEnvelope.self, from: data)
        status = response.statusCode
        code = Self.identifier(body?.error.code)
        type = Self.oneOf(body?.error.type, Self.types)
        param = Self.identifier(body?.error.param)
        reason = Self.oneOf(body?.error.reason, Self.reasons)
        retryAfterSeconds = response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init).map { max(0, $0) }
        requestID = Self.identifier(response.value(forHTTPHeaderField: "X-Request-Id"))
        nextStep = body?.error.nextAction.map(Self.safeStep)
        currentReturn = (try? Transport.decoder.decode(CurrentReturnEnvelope.self, from: data))?.error.return
            .flatMap(Self.staleReturn)
        writeMayHaveHappened = isWrite && (status >= 500 || status == 408 || status == 499)
    }

    public var recovery: Recovery {
        switch (status, code) {
        case (401, "invalid_session"): return .lookUpAgain
        case (401, _), (403, _), (_, "verification_required"): return .openReturnCenter
        case (_, "version_required"), (_, "version_not_supported"): return .openReturnCenter
        case (404, "order_not_verified"): return .checkOrderDetails
        case (_, "order_not_eligible"): return .orderNotEligible
        case (_, "stale_revision"): return .reloadReturn
        case (429, _): return .wait(seconds: retryAfterSeconds ?? 60)
        case (500..., _), (408, _), (499, _): return .tryLater
        default: return nextStep == nil ? .fixRequest : .followNextStep
        }
    }

    public var description: String { "api(status: \(status), code: \(code ?? "none"))" }
    public var customMirror: Mirror { Mirror(self, children: ["failure": description]) }

    private static let types: Set = ["authentication_error", "permission_error", "validation_error",
                                     "resource_error", "state_error", "rate_limit_error", "api_error"]
    private static let reasons: Set = ["cancelled", "payment_not_captured", "not_fulfilled"]
    private static let states: Set = ["draft", "pending_review", "approved", "received", "resolving",
                                      "payment_due", "resolved", "rejected", "cancelled", "unknown"]
    private static let methods: Set = ["original_payment_method", "shopify_store_credit", "gift_card",
                                       "discount_code", "online_bank_transfer", "same_product", "advanced",
                                       "on_store"]

    private static func oneOf(_ value: String?, _ allowed: Set<String>) -> String? {
        value.flatMap { allowed.contains($0) ? $0 : nil }
    }

    private static func matching(_ value: String?, _ pattern: String) -> String? {
        value.flatMap { $0.range(of: "^(?:\(pattern))$", options: .regularExpression) == nil ? nil : $0 }
    }

    private static func reference(_ value: String?) -> String? {
        matching(value, "[A-Za-z0-9_=.-]{1,1000}")
    }

    private static func safeStep(_ action: NextAction) -> ReturnStep {
        let step = ReturnStep(NextAction(
            kind: action.kind, step: nil, code: nil,
            stage: action.stage.flatMap { (1...4).contains($0) ? $0 : nil },
            method: oneOf(action.method, methods), mode: nil, message: nil,
            itemId: reference(action.itemId),
            shippingMethodId: matching(action.shippingMethodId, "[1-9][0-9]{0,17}"),
            quoteFingerprint: matching(action.quoteFingerprint, "[0-9a-f]{32}"),
            confirmations: action.confirmations
        ))
        if case .unknown = step { return .unknown(kind: "unrecognized") }
        return step
    }

    private static func staleReturn(_ snapshot: CurrentReturnEnvelope.Snapshot) -> StaleReturn? {
        guard let id = reference(snapshot.id), let revision = matching(snapshot.revision, "[0-9a-f]{16}") else {
            return nil
        }
        return StaleReturn(id: id, revision: revision, state: oneOf(snapshot.state, states),
                           nextStep: safeStep(snapshot.nextAction))
    }

    private static func identifier(_ value: String?) -> String? {
        guard let value, (1...64).contains(value.count),
              value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-.".contains($0)) })
        else { return nil }
        return value
    }
}

private struct ErrorEnvelope: Decodable {
    struct Body: Decodable {
        let type: String?
        let code: String?
        let param: String?
        let reason: String?
        let nextAction: NextAction?
    }

    let error: Body
}

private struct CurrentReturnEnvelope: Decodable {
    struct Snapshot: Decodable {
        let id: String
        let revision: String
        let state: String
        let nextAction: NextAction
    }

    struct Body: Decodable { let `return`: Snapshot? }

    let error: Body
}
