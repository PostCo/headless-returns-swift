import Foundation

/// One customer's 30 minute session, held in memory only. Every write sends the passed return's revision.
public actor ReturnsSession: CustomStringConvertible, CustomReflectable {
    private let transport: Transport
    private var token: String
    public private(set) var expiresAt: Date

    init(transport: Transport, token: String, expiresAt: Date) {
        self.transport = transport
        self.token = token
        self.expiresAt = expiresAt
    }

    public nonisolated var description: String { "ReturnsSession(redacted)" }
    public nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }

    /// Starts a return or reopens the draft, and switches to the new session token.
    /// After a timeout, calling it again on this session is safe.
    public func startReturn(localeCode: String? = nil, fallbackCountryCode: String? = nil) async throws -> Return {
        let answer: StartEnvelope = try await call(
            .post, ["returns"], body: StartBody(localeCode: localeCode, fallbackCountryCode: fallbackCountryCode)
        )
        token = answer.session.token
        expiresAt = answer.session.expiresAt
        return answer.return
    }

    public func status(returnID: String) async throws -> ReturnStatus {
        try await call(.get, ["returns", returnID])
    }

    public func questions(for draft: Return) async throws -> QuestionsAnswer {
        try await call(.get, ["returns", draft.id, "questions"])
    }

    /// Send an empty list when there are no questions but the step still asks for them.
    public func answerQuestions(_ answers: [Answer], for draft: Return) async throws -> QuestionsAnswer {
        try await call(.post, ["returns", draft.id, "questions"],
                       body: OrderAnswersBody(revision: draft.revision, answers: answers))
    }

    public func items(in draft: Return, page: Int = 1) async throws -> ItemsAnswer {
        guard page >= 1 else { throw ReturnsError.invalidInput(field: "page") }
        return try await call(.get, ["returns", draft.id, "items"],
                              query: [URLQueryItem(name: "page", value: String(page))])
    }

    public func item(_ itemID: String, in draft: Return) async throws -> ItemAnswer {
        try await call(.get, ["returns", draft.id, "items", itemID])
    }

    public func selectItem(unitRef: String, in draft: Return) async throws -> ItemAnswer {
        let body = UnitBody(revision: draft.revision,
                            unitRef: try Input.require(unitRef, max: 1024, field: "unit_ref"))
        return try await call(.post, ["returns", draft.id, "items"], body: body)
    }

    /// An empty `note` clears the saved one; nil leaves it out.
    public func chooseReason(
        _ reasonID: String, note: String? = nil, itemID: String, in draft: Return
    ) async throws -> ItemAnswer {
        let body = ReasonBody(
            revision: draft.revision,
            reasonId: try Input.require(reasonID, max: 32, field: "reason_id"),
            note: try note.map { try Input.atMost($0, max: 2000, field: "note") }
        )
        return try await call(.post, ["returns", draft.id, "items", itemID, "reason"], body: body)
    }

    public func answerItemQuestions(
        _ answers: [Answer], stage: Int, method: String? = nil, itemID: String, in draft: Return
    ) async throws -> ItemAnswer {
        guard (1...50).contains(answers.count) else { throw ReturnsError.invalidInput(field: "answers") }
        guard (1...4).contains(stage) else { throw ReturnsError.invalidInput(field: "stage") }
        guard (stage == 4) == (method != nil) else { throw ReturnsError.invalidInput(field: "method") }
        let body = ItemAnswersBody(revision: draft.revision, stage: stage, method: method, answers: answers)
        return try await call(.post, ["returns", draft.id, "items", itemID, "answers"], body: body)
    }

    public func chooseResolution(
        _ resolution: Resolution, itemID: String, in draft: Return
    ) async throws -> SelectionAnswer {
        var variantID: String?
        if case .sameProduct(let id?) = resolution {
            variantID = try Input.digits(id, max: 20, field: "variant_id")
        }
        let body = SelectionBody(revision: draft.revision, method: resolution.method, variantId: variantID)
        return try await call(.post, ["returns", draft.id, "items", itemID, "selection"], body: body)
    }

    /// Other sizes or colours of the same product.
    public func replacements(itemID: String, in draft: Return) async throws -> ReplacementsAnswer {
        try await call(.get, ["returns", draft.id, "items", itemID, "replacements"],
                       query: [URLQueryItem(name: "method", value: "same_product")])
    }

    public func removeChoice(reference: String, from draft: Return) async throws -> RemovalAnswer {
        let body = RemoveBody(revision: draft.revision,
                              reference: try Input.require(reference, max: 1024, field: "reference"))
        return try await call(.post, ["returns", draft.id, "remove"], body: body)
    }

    /// Saves the items, so it is a write. To correct the address, pass both values from the last answer.
    public func shippingMethods(
        for draft: Return,
        correcting correction: (address: AddressCorrection, fingerprint: String)? = nil
    ) async throws -> ShippingAnswer {
        if let address = correction?.address {
            _ = try Input.require(address.address1, max: 100, field: "address1")
            if let province = address.province { _ = try Input.require(province, max: 60, field: "province") }
        }
        let body = ShippingBody(
            revision: draft.revision,
            addressFingerprint: try correction.map { try fingerprint($0.fingerprint, field: "address_fingerprint") },
            fromAddress: correction?.address
        )
        return try await call(.post, ["returns", draft.id, "shipping"], body: body)
    }

    public func quote(
        for draft: Return,
        shippingMethodID: String,
        exchangeShipping: String? = nil,
        contact: Contact? = nil,
        replacement: ReplacementDestination = .keepSaved
    ) async throws -> QuoteAnswer {
        var address: ReplacementAddress?
        if case .address(let value) = replacement { address = value }
        let body = QuoteBody(
            revision: draft.revision,
            shippingMethodId: try Input.digits(shippingMethodID, max: 18, field: "shipping_method_id"),
            exchangeShipping: exchangeShipping,
            contact: contact == Contact() ? nil : contact,
            replacementAddress: address,
            useReturnAddress: replacement == .useReturnAddress ? true : nil
        )
        return try await call(.post, ["returns", draft.id, "quote"], body: body)
    }

    /// Call after the customer confirms the quoted price. Never call it again without reading the answer.
    public func submit(
        _ pending: PendingSubmission,
        for draft: Return,
        shippingMethodID: String,
        exchangeShipping: String? = nil,
        confirmedExchangeAddress: Bool = false
    ) async throws -> SubmissionAnswer {
        guard !pending.needsExchangeAddressConfirmation || confirmedExchangeAddress else {
            throw ReturnsError.invalidInput(field: "confirm_address")
        }
        let body = SubmitBody(
            revision: draft.revision,
            quoteFingerprint: try fingerprint(pending.quoteFingerprint, field: "quote_fingerprint"),
            shippingMethodId: try Input.digits(shippingMethodID, max: 18, field: "shipping_method_id"),
            exchangeShipping: exchangeShipping,
            confirmAddress: confirmedExchangeAddress ? true : nil
        )
        return try await call(.post, ["returns", draft.id, "submit"], body: body)
    }

    /// Offer it when `canCancel` is true.
    public func cancel(_ submitted: Return) async throws -> CancellationAnswer {
        try await call(.post, ["returns", submitted.id, "cancel"], body: CancelBody(revision: submitted.revision))
    }

    private func fingerprint(_ value: String, field: String) throws -> String {
        guard value.count == 32, value.allSatisfy(\.isHexDigit) else { throw ReturnsError.invalidInput(field: field) }
        return value
    }

    private func call<Response: Decodable & Sendable>(
        _ method: HTTPMethod, _ path: [String], query: [URLQueryItem] = [], body: (any Encodable & Sendable)? = nil
    ) async throws -> Response {
        try await transport.send(method, path, query: query, sessionToken: token, body: body)
    }
}
