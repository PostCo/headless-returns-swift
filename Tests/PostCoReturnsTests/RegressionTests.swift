import XCTest
@testable import PostCoReturns

final class RegressionTests: XCTestCase {
    private let pending = PendingSubmission(quoteFingerprint: String(repeating: "a", count: 32),
                                            needsExchangeAddressConfirmation: false)

    private func session(then replies: [StubProtocol.Reply]) async throws -> (ReturnsSession, Return) {
        StubProtocol.script([Recorded.reply("lookup")] + replies)
        let found = try await makeClient().lookUp(order: "7001", emailOrPhone: "a@example.com")
        return (found.session, try JSONDecoderForTests.return("returnSaved"))
    }

    private func reply(_ name: String, run: String = "journey", edit: (inout [String: Any]) -> Void)
        -> StubProtocol.Reply {
        var body = Recorded.body(name, run: run)
        edit(&body)
        return .init(status: Recorded.reply(name, run: run).status, body: Recorded.json(body))
    }

    func testReadmeExampleLooksPastTheFirstPage() async throws {
        let firstPage = reply("listItems") { body in
            var items = body["items"] as! [String: Any]
            items["lines"] = []
            items["next_page"] = 2
            body["items"] = items
        }
        StubProtocol.script([Recorded.reply("lookup"), Recorded.reply("startReturn"), firstPage] + [
            "listItems", "selectItem", "chooseReason", "chooseResolution", "getShipping", "getQuote", "submit",
            "getReturnSubmitted",
        ].map { Recorded.reply($0) })

        let result = try await refundFirstItem(client: try makeClient(), order: "7001", contact: "a@example.com") {
            _ in true
        }

        XCTAssertEqual(result, "Return submitted")
        XCTAssertEqual(StubProtocol.seen[3].url.query, "page=2")
    }

    func testReadmeShowsTheTestedExample() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let readme = try String(contentsOf: tests.appendingPathComponent("../../README.md").standardized,
                                encoding: .utf8)
        let example = try String(contentsOf: tests.appendingPathComponent("ReadmeExample.swift"), encoding: .utf8)
        XCTAssertTrue(readme.contains("```swift\n\(example)```"))
    }

    func testEvenQuoteKeepsTheFeeInvoicedLater() async throws {
        let even = reply("getQuote") { body in
            var outcome = body["quote"] as! [String: Any]
            var quote = outcome["quote"] as! [String: Any]
            quote["balance"] = ["direction": "even", "amount": ["cents": 0, "currency": "USD"]]
            quote["payment"] = ["needed_now": false, "action": "invoice_later", "timing": "later",
                                "amount": ["cents": 700, "currency": "USD"]]
            outcome["quote"] = quote
            body["quote"] = outcome
        }
        let (session, draft) = try await session(then: [even])

        let terms = try await session.quote(for: draft, shippingMethodID: "1").quote.quote?.payment

        XCTAssertEqual(terms?.timing, "later")
        XCTAssertEqual(terms?.action, "invoice_later")
        XCTAssertEqual(terms?.amount, Money(cents: 700, currency: "USD"))
        XCTAssertEqual(terms?.neededNow, false)
    }

    func testOwedInvoiceOnViewStatusGoesToTheWeb() async throws {
        let expected: [(String, ReturnStep)] = [
            ("payment_required", .openReturnCenter(.payment)), ("setup_required", .openReturnCenter(.payment)),
            ("payment_pending", .viewStatus), ("paid", .viewStatus),
        ]
        let (session, draft) = try await session(then: expected.map { status, _ in
            reply("getReturnSubmitted") { $0["payment"] = ["status": status, "kind": "invoice"] }
        })
        for (status, step) in expected {
            let answer = try await session.status(returnID: draft.id)
            XCTAssertEqual(answer.nextStep, step, status)
        }
    }

    func testReasonNoteCanBeClearedButNotOverfilled() async throws {
        let (session, draft) = try await session(then: [Recorded.reply("chooseReason"), Recorded.reply("chooseReason")])
        _ = try await session.chooseReason("2", note: "", itemID: "i", in: draft)
        _ = try await session.chooseReason("2", itemID: "i", in: draft)
        let long = String(repeating: "n", count: 2001)
        let error = await assertThrows(try await session.chooseReason("2", note: long, itemID: "i", in: draft))

        XCTAssertEqual(StubProtocol.seen[1].json["note"] as? String, "")
        XCTAssertNil(StubProtocol.seen[2].json["note"])
        XCTAssertEqual(error?.description, "invalidInput(note)")
        XCTAssertEqual(StubProtocol.seen.count, 3)
    }

    func testReplacementStageFourQuestionsRespectRequiredInputs() async throws {
        let cases: [([String: Any], ReturnStep)] = [
            (["field": "answer", "stage": 4, "question": "q", "required": true],
             .answerQuestions(stage: 4, method: "same_product")),
            (["field": "signature", "required": false], .answerQuestions(stage: 4, method: "same_product")),
            (["field": "signature", "required": true], .openReturnCenter(.unsupportedInput("signature"))),
            (["field": "signature"], .openReturnCenter(.unsupportedInput("signature"))),
        ]
        let (session, draft) = try await session(then: cases.map { input, _ in
            reply("listReplacements", run: "exchange") {
                $0["replacements"] = [
                    "status": "input_required", "required_inputs": [input], "gaps": [],
                    "next_action": ["kind": "answer_questions", "stage": 4, "method": "same_product"],
                ]
            }
        })
        for (_, step) in cases {
            let answer = try await session.replacements(itemID: "i", in: draft)
            XCTAssertEqual(answer.nextStep, step)
        }
        let missing = await assertThrows(try await session.answerItemQuestions(
            [Answer(question: "q", text: "yes")], stage: 4, itemID: "i", in: draft
        ))
        XCTAssertEqual(missing?.description, "invalidInput(method)")
    }

    func testOrderQuestionsWithAnUnknownRequiredInputGoToTheWeb() async throws {
        let (session, draft) = try await session(then: [reply("getReturnQuestions") {
            $0["questions"] = ["status": "input_required", "inputs": [["field": "signature", "required": true]]]
        }])
        let answer = try await session.questions(for: draft)
        XCTAssertEqual(answer.nextStep, .openReturnCenter(.unsupportedInput("signature")))
    }

    func testReadyChoicesKeepTheirMethod() async throws {
        let choices: [(String, ReturnStep)] = [
            ("original_payment_method", .saveResolution(.originalPaymentMethod)),
            ("shopify_store_credit", .saveResolution(.storeCredit)),
            ("gift_card", .saveResolution(.giftCard)),
            ("discount_code", .saveResolution(.discountCode)),
            ("same_product", .saveResolution(.sameProduct(variantID: nil))),
        ]
        let (session, draft) = try await session(then: choices.map { method, _ in
            reply("getItem") { body in
                var item = body["item"] as! [String: Any]
                var requirements = item["requirements"] as! [String: Any]
                requirements["status"] = "ready"
                requirements["required_inputs"] = []
                requirements["next_action"] = ["kind": "save_selection", "method": method]
                item["requirements"] = requirements
                body["item"] = item
            }
        })
        for (method, step) in choices {
            let answer = try await session.item("i", in: draft)
            XCTAssertEqual(answer.nextStep, step, method)
        }
    }

    func testReturnAddressRefusalIsNotQuotedAgainUnchanged() async throws {
        let cases: [(String, ReturnStep)] = [
            ("review_quote", .quoteWithReturnAddress(shippingMethodID: "1")),
            ("continue_in_hosted_portal", .openReturnCenter(.requested)),
        ]
        let (session, draft) = try await session(then: cases.map { kind, _ in
            reply("getQuote") {
                $0["quote"] = [
                    "status": "blocked", "code": "replacement_address_unavailable",
                    "inputs": [["field": "use_return_address", "required": true]],
                    "next_action": ["kind": kind, "shipping_method_id": "1"],
                ]
            }
        } + [Recorded.reply("getQuote")])
        for (_, step) in cases {
            let answer = try await session.quote(for: draft, shippingMethodID: "1")
            XCTAssertEqual(answer.nextStep, step)
        }
        _ = try await session.quote(for: draft, shippingMethodID: "1", replacement: .useReturnAddress)
        XCTAssertEqual(StubProtocol.seen.last?.json["use_return_address"] as? Bool, true)
    }

    func testRefusalReasonAndMessagesAreUsableButNotPrinted() async throws {
        let refused = StubProtocol.Reply(status: 409, body: Recorded.json(["error": [
            "type": "state_error", "code": "order_not_eligible", "reason": "not_fulfilled",
            "message": "PRIVATE text",
        ]]))
        let blocked = reply("getQuote") {
            $0["quote"] = [
                "status": "blocked", "code": "items_not_returnable", "messages": ["PRIVATE item text"],
                "next_action": ["kind": "review_items"],
            ]
        }
        let (session, draft) = try await session(then: [refused, blocked])

        let error = await assertThrows(try await session.startReturn())
        guard case .api(let failure) = error else { return XCTFail("Expected an API failure") }
        XCTAssertEqual(failure.reason, "not_fulfilled")
        XCTAssertEqual(failure.recovery, .orderNotEligible)

        let answer = try await session.quote(for: draft, shippingMethodID: "1")
        XCTAssertEqual(answer.quote.messages?.texts, ["PRIVATE item text"])
        XCTAssertEqual(answer.nextStep, .reviewItems)
        var dumped = "\(failure) \(String(reflecting: failure)) \(answer.quote)"
        dump(failure, to: &dumped)
        dump(answer, to: &dumped)
        XCTAssertFalse(dumped.contains("PRIVATE"), dumped)
    }

    func testCustomerValuesAreNotPrinted() async throws {
        StubProtocol.script([Recorded.reply("lookupResumed")])
        let found = try await makeClient().lookUp(order: "7001", emailOrPhone: "a@example.com")
        let values: [Any] = [
            found,
            Contact(firstName: "PRIVATE", email: "PRIVATE@example.com"),
            AddressCorrection(address1: "PRIVATE", city: "PRIVATE", zip: "PRIVATE"),
            ReplacementDestination.address(ReplacementAddress(
                address1: "PRIVATE", city: "PRIVATE", province: "PRIVATE", zip: "PRIVATE"
            )),
        ]
        for value in values {
            var dumped = "\(value) \(String(reflecting: value))"
            dump(value, to: &dumped)
            XCTAssertFalse(dumped.contains("PRIVATE") || dumped.contains("#7001"), dumped)
        }
    }

    func testErrorObjectsKeepOnlyValidatedValues() async throws {
        let hostile = "PRIVATE text"
        let actions: [[String: Any]] = [
            ["kind": hostile], ["kind": "finish_item", "item_id": hostile],
            ["kind": "submit_return", "quote_fingerprint": hostile],
            ["kind": "review_quote", "shipping_method_id": hostile],
        ]
        let (session, draft) = try await session(then: actions.map { action in
            .init(status: 409, body: Recorded.json(["error": [
                "type": hostile, "code": "stale_revision", "reason": "PRIVATE", "param": hostile,
                "next_action": action,
                "return": ["id": hostile, "revision": hostile, "state": hostile, "next_action": action],
            ]]))
        })
        for _ in actions {
            let error = await assertThrows(try await session.cancel(draft))
            guard case .api(let failure) = error else { return XCTFail("Expected an API failure") }
            XCTAssertNil(failure.currentReturn)
            XCTAssertEqual(failure.recovery, .reloadReturn)
            var dumped = "\(String(describing: failure.nextStep)) \(String(describing: failure.reason))"
            dump(failure.type, to: &dumped)
            dump(failure.param, to: &dumped)
            XCTAssertFalse(dumped.contains("PRIVATE"), dumped)
        }
    }

    func testAbandonedWritesMayHaveHappenedAndAreNotRetried() async throws {
        for status in [408, 499] {
            let reply = StubProtocol.Reply(status: status, body: Data())
            let (session, draft) = try await session(then: [reply, reply, reply])
            let submitted = await assertThrows(try await session.submit(pending, for: draft, shippingMethodID: "1"))
            let cancelled = await assertThrows(try await session.cancel(draft))
            let read = await assertThrows(try await session.status(returnID: draft.id))
            XCTAssertEqual(submitted?.writeMayHaveHappened, true)
            XCTAssertEqual(cancelled?.writeMayHaveHappened, true)
            XCTAssertEqual(read?.writeMayHaveHappened, false)
            XCTAssertEqual(StubProtocol.seen.count, 4)
        }
    }

    func testUnknownStatusesAreNotFollowed() async throws {
        let (session, draft) = try await session(then: [
            reply("listReplacements", run: "exchange") { $0["replacements"] = ["status": "queued"] },
            reply("getItem") { body in
                var item = body["item"] as! [String: Any]
                var requirements = item["requirements"] as! [String: Any]
                requirements["status"] = "queued"
                item["requirements"] = requirements
                body["item"] = item
            },
            reply("getReturnQuestions") { $0["questions"] = ["status": "queued", "inputs": []] },
        ])
        let replacements = try await session.replacements(itemID: "i", in: draft)
        let item = try await session.item("i", in: draft)
        let questions = try await session.questions(for: draft)
        for step in [replacements.nextStep, item.nextStep, questions.nextStep] {
            XCTAssertEqual(step, .unknown(kind: "queued"))
        }
    }

    func testShippingExposesUnavailableMethodsAndReplacementAddress() async throws {
        let (session, draft) = try await session(then: [reply("getShipping") { body in
            var shipping = body["shipping"] as! [String: Any]
            shipping["unavailable"] = [["id": "9", "title": "Courier",
                                        "problems": [["field": "zip", "message": "PRIVATE zip"]]]]
            shipping["can_edit_replacement_address"] = true
            shipping["replacement_address"] = ["address1": "PRIVATE street", "city": "Austin"]
            body["shipping"] = shipping
        }])
        let shipping = try await session.shippingMethods(for: draft).shipping
        XCTAssertEqual(shipping.unavailable?.first?.problems.first?.field, "zip")
        XCTAssertEqual(shipping.canEditReplacementAddress, true)
        XCTAssertEqual(shipping.replacementAddress?.city, "Austin")
        var dumped = ""
        dump(shipping, to: &dumped)
        XCTAssertFalse(dumped.contains("PRIVATE"), dumped)
    }

    func testStaleErrorKeepsOnlyRetryContext() async throws {
        let stale = reply("staleRevision") { body in
            var error = body["error"] as! [String: Any]
            var current = error["return"] as! [String: Any]
            current["order_name"] = "#PRIVATE-ORDER"
            current["next_action"] = ["kind": "unavailable", "message": "PRIVATE text"]
            error["return"] = current
            error["next_action"] = ["kind": "unavailable", "message": "PRIVATE text"]
            body["error"] = error
        }
        let (session, draft) = try await session(then: [stale])

        let error = await assertThrows(try await session.cancel(draft))

        guard case .api(let failure) = error else { return XCTFail("Expected an API failure") }
        let current = try XCTUnwrap(failure.currentReturn)
        XCTAssertFalse(current.id.isEmpty)
        XCTAssertFalse(current.revision.isEmpty)
        XCTAssertEqual(current.nextStep, .contactStore(message: nil))
        XCTAssertEqual(failure.nextStep, .contactStore(message: nil))
        var dumped = ""
        dump(failure.currentReturn, to: &dumped)
        dump(failure.nextStep, to: &dumped)
        XCTAssertFalse(dumped.contains("PRIVATE"), dumped)
    }
}
