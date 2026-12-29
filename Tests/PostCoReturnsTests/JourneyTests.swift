import XCTest
@testable import PostCoReturns

final class JourneyTests: XCTestCase {
    func testLookupToSubmittedRefundAndCancel() async throws {
        StubProtocol.script([
            "getConfiguration", "lookup", "startReturn", "getReturnQuestions", "answerReturnQuestions",
            "listItems", "selectItem", "chooseReason", "chooseResolution", "getShipping", "getQuote",
            "submit", "getReturnSubmitted", "cancel",
        ].map { Recorded.reply($0) })
        let client = try makeClient()

        let configuration = try await client.storeConfiguration()
        XCTAssertTrue(configuration.available)
        let found = try await client.lookUp(order: " 7001 ", emailOrPhone: "customer@example.com")
        XCTAssertNil(found.existingReturn)
        XCTAssertFalse(found.hasWithdrawalConflict)
        let session = found.session
        var current = try await session.startReturn()
        XCTAssertEqual(current.nextStep, .chooseItems)

        _ = try await session.questions(for: current)
        current = try await session.answerQuestions([], for: current).return

        let listed = try await session.items(in: current)
        let unit = try XCTUnwrap(listed.items.lines.first?.units.first)
        let picked = try await session.selectItem(unitRef: unit.ref, in: current)
        XCTAssertEqual(picked.nextStep, .chooseReason)
        current = picked.return

        let reasoned = try await session.chooseReason("2", itemID: picked.item.id, in: current)
        XCTAssertEqual(reasoned.nextStep, .chooseResolution)
        let offer = try XCTUnwrap(reasoned.item.offers?.first)
        let resolution = try XCTUnwrap(offer.resolution)
        XCTAssertEqual(resolution, .originalPaymentMethod)
        current = reasoned.return

        let chosen = try await session.chooseResolution(resolution, itemID: picked.item.id, in: current)
        XCTAssertEqual(chosen.selection.status, .saved)
        XCTAssertEqual(chosen.nextStep, .reloadReturn)
        current = chosen.return

        let shipping = try await session.shippingMethods(for: current)
        XCTAssertEqual(shipping.nextStep, .chooseShippingMethod)
        let method = try XCTUnwrap(shipping.shipping.methods?.first)
        current = shipping.return

        let priced = try await session.quote(for: current, shippingMethodID: method.id)
        XCTAssertEqual(priced.quote.quote?.balance.direction, "refund")
        guard case .submit(let pending) = priced.nextStep else { return XCTFail("\(priced.nextStep)") }
        current = priced.return

        let sent = try await session.submit(pending, for: current, shippingMethodID: method.id)
        XCTAssertTrue(sent.submission.isCommitted)
        XCTAssertEqual(sent.nextStep, .viewStatus)

        let status = try await session.status(returnID: sent.return.id)
        XCTAssertEqual(status.return.state, "pending_review")
        XCTAssertEqual(status.return.canCancel, true)
        let cancelled = try await session.cancel(status.return)
        XCTAssertEqual(cancelled.cancellation.status, .cancelled)
        XCTAssertEqual(cancelled.return.state, "cancelled")

        try assertWire(StubProtocol.seen, pending: pending)
    }

    private func assertWire(_ seen: [StubProtocol.Seen], pending: PendingSubmission) throws {
        XCTAssertEqual(seen.count, 14)
        for request in seen {
            XCTAssertEqual(request.headers["Authorization"], "Bearer pk_test_key")
            XCTAssertEqual(request.headers["X-Headless-Version"], "2027-01-01")
            XCTAssertNil(request.headers["X-Headless-Buyer-IP"])
            XCTAssertTrue(request.url.path.hasPrefix("/headless/v1/"))
            XCTAssertEqual(request.headers["Content-Type"], request.body == nil ? nil : "application/json")
        }
        XCTAssertNil(seen[0].headers["X-Headless-Session"])
        XCTAssertNil(seen[1].headers["X-Headless-Session"])
        XCTAssertEqual(seen[1].json["order"] as? String, "7001")
        XCTAssertEqual(seen[1].json["email_or_phone"] as? String, "customer@example.com")
        XCTAssertEqual(seen[2].headers["X-Headless-Session"], "synthetic-token-001")
        XCTAssertEqual(seen[3].headers["X-Headless-Session"], "synthetic-token-002")
        XCTAssertEqual(seen[5].url.query, "page=1")
        let submit = seen[11]
        XCTAssertEqual(submit.method, "POST")
        XCTAssertEqual(Set(submit.json.keys), ["revision", "quote_fingerprint", "shipping_method_id"])
        XCTAssertEqual(submit.json["quote_fingerprint"] as? String, pending.quoteFingerprint)
    }

    func testSameProductExchangeStopsAtTheWebForPayment() async throws {
        StubProtocol.script([
            Recorded.reply("lookup", run: "exchange"),
            Recorded.reply("chooseReplacement", run: "exchange"),
            Recorded.reply("listReplacements", run: "exchange"),
            Recorded.reply("chooseResolution", run: "exchange"),
            Recorded.reply("submitPaymentRequired", run: "exchange"),
        ])
        let session = try await makeClient().lookUp(order: "7001", emailOrPhone: "a@example.com").session
        let draft = try JSONDecoderForTests.return("returnEmpty", run: "exchange")

        let asked = try await session.chooseResolution(.sameProduct(variantID: nil), itemID: "item", in: draft)
        XCTAssertEqual(asked.nextStep, .chooseReplacement)
        let listed = try await session.replacements(itemID: "item", in: draft)
        let large = try XCTUnwrap(listed.replacements.variants?.last)
        XCTAssertEqual(large.balance, Money(cents: 500, currency: "USD"))
        _ = try await session.chooseResolution(.sameProduct(variantID: large.id), itemID: "item", in: draft)

        let pending = PendingSubmission(quoteFingerprint: String(repeating: "a", count: 32),
                                        needsExchangeAddressConfirmation: false)
        let sent = try await session.submit(pending, for: draft, shippingMethodID: "12")
        XCTAssertFalse(sent.submission.isCommitted)
        XCTAssertEqual(sent.nextStep, .openReturnCenter(.payment))
        XCTAssertEqual(StubProtocol.seen[2].url.query, "method=same_product")
        XCTAssertEqual(StubProtocol.seen[3].json["variant_id"] as? String, "7301")
    }

    func testAQuoteThatNeedsACardGoesToTheWeb() async throws {
        var body = Recorded.body("getQuote")
        var outcome = try XCTUnwrap(body["quote"] as? [String: Any])
        outcome["status"] = "hosted_continuation"
        outcome["code"] = "payment_required"
        outcome["payment_needed"] = true
        outcome["next_action"] = ["kind": "continue_in_hosted_portal", "step": "submissionPayment"]
        body["quote"] = outcome
        StubProtocol.script([Recorded.reply("lookup"), .init(status: 200, body: Recorded.json(body))])
        let session = try await makeClient().lookUp(order: "7001", emailOrPhone: "a@example.com").session

        let priced = try await session.quote(for: try JSONDecoderForTests.return("returnSaved"), shippingMethodID: "1")

        XCTAssertEqual(priced.nextStep, .openReturnCenter(.payment))
        XCTAssertNotNil(priced.quote.quote)
    }

    func testBankDetailsOutrankTheNextAction() async throws {
        StubProtocol.script([Recorded.reply("lookup"), Recorded.reply("submitTwoInputs", run: "bank")])
        let session = try await makeClient().lookUp(order: "7001", emailOrPhone: "a@example.com").session
        let draft = try JSONDecoderForTests.return("returnSaved")
        let pending = PendingSubmission(quoteFingerprint: String(repeating: "a", count: 32),
                                        needsExchangeAddressConfirmation: false)

        let sent = try await session.submit(pending, for: draft, shippingMethodID: "11")

        XCTAssertEqual(sent.nextStep, .openReturnCenter(.bankDetails))
    }

    func testAddressCorrectionOmitsOrSendsNull() async throws {
        let edit = Recorded.reply("getShippingEditAddress", run: "address")
        StubProtocol.script([Recorded.reply("lookup"), edit, edit, edit])
        let session = try await makeClient().lookUp(order: "7001", emailOrPhone: "a@example.com").session
        let draft = try JSONDecoderForTests.return("returnSaved")
        let fingerprint = String(repeating: "b", count: 32)

        for line in [OptionalLine.keep, .clear, .set("Unit 2")] {
            let address = AddressCorrection(address1: "1 Main St", address2: line, city: "", zip: "")
            _ = try await session.shippingMethods(for: draft, correcting: (address, fingerprint))
        }

        let sent = StubProtocol.seen.dropFirst().map { $0.json["from_address"] as! [String: Any] }
        XCTAssertNil(sent[0]["address2"])
        XCTAssertTrue(sent[1]["address2"] is NSNull)
        XCTAssertEqual(sent[2]["address2"] as? String, "Unit 2")
        XCTAssertNil(sent[0]["province"])
        XCTAssertEqual(sent[0]["city"] as? String, "")
        XCTAssertEqual(sent[0]["zip"] as? String, "")
    }
}

enum JSONDecoderForTests {
    static func `return`(_ name: String, run: String = "journey") throws -> Return {
        let body = Recorded.body(name, run: run)
        return try Transport.decoder.decode(Return.self, from: Recorded.json(body["return"]!))
    }
}
