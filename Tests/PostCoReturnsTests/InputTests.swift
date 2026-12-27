import XCTest
@testable import PostCoReturns

final class InputTests: XCTestCase {
    private let key = "pk_test_key"
    private let web = URL(string: "https://returns.example.test")!

    func testConfigurationRequiresHTTPSAndAPublicKey() {
        let good = "https://api.example.test/headless/v1"
        XCTAssertNoThrow(try ReturnsClient(apiURL: URL(string: good)!, appKey: key, returnCenterURL: web))
        for url in ["http://api.example.test", "https://u:p@api.example.test", "https://api.example.test/other",
                    "https://api.example.test?x=1", "api.example.test"] {
            XCTAssertThrowsError(try ReturnsClient(apiURL: URL(string: url)!, appKey: key, returnCenterURL: web), url)
        }
        for appKey in ["sk_secret_server_key", "pk_", "pk_a b", ""] {
            XCTAssertThrowsError(
                try ReturnsClient(apiURL: URL(string: good)!, appKey: appKey, returnCenterURL: web), appKey
            )
        }
    }

    func testBadInputSendsNothing() async throws {
        StubProtocol.script([Recorded.reply("lookup")])
        let client = try makeClient()
        _ = await assertThrows(try await client.lookUp(order: " ", emailOrPhone: "a@example.com"))
        _ = await assertThrows(try await client.lookUp(order: "70\n01", emailOrPhone: "a@example.com"))
        let session = try await client.lookUp(order: "7001", emailOrPhone: "a@example.com").session
        let draft = try JSONDecoderForTests.return("returnSaved")
        let unconfirmed = PendingSubmission(quoteFingerprint: String(repeating: "a", count: 32),
                                            needsExchangeAddressConfirmation: true)

        let errors = [
            await assertThrows(try await session.submit(unconfirmed, for: draft, shippingMethodID: "1")),
            await assertThrows(try await session.quote(for: draft, shippingMethodID: "mail")),
            await assertThrows(try await session.status(returnID: "..")),
            await assertThrows(try await session.chooseResolution(.sameProduct(variantID: "x"), itemID: "i", in: draft)),
            await assertThrows(try await session.answerItemQuestions([], stage: 2, itemID: "i", in: draft)),
            await assertThrows(try await session.items(in: draft, page: 0)),
        ]

        XCTAssertEqual(errors.compactMap { $0?.description }, [
            "invalidInput(confirm_address)", "invalidInput(shipping_method_id)", "invalidInput(reference)",
            "invalidInput(variant_id)", "invalidInput(answers)", "invalidInput(page)",
        ])
        XCTAssertEqual(StubProtocol.seen.count, 1)
    }

    func testReferencesCannotChangeThePath() async throws {
        StubProtocol.script([Recorded.reply("lookup"), Recorded.reply("returnSaved")])
        let session = try await makeClient().lookUp(order: "7001", emailOrPhone: "a@example.com").session
        _ = try await session.status(returnID: "a/b?c#d")
        XCTAssertEqual(StubProtocol.seen.last?.url.absoluteString,
                       "https://api.example.test/headless/v1/returns/a%2Fb%3Fc%23d")
    }

    func testSaveSelectionKeepsTheChosenMethod() throws {
        for (method, step) in [
            ("gift_card", ReturnStep.saveResolution(.giftCard)),
            ("online_bank_transfer", .openReturnCenter(.bankDetails)),
            ("on_store", .openReturnCenter(.storeExchange)),
            ("new_method", .unknown(kind: "save_selection")),
        ] {
            let action = try Transport.decoder.decode(
                NextAction.self, from: Recorded.json(["kind": "save_selection", "method": method])
            )
            XCTAssertEqual(ReturnStep(action), step)
        }
    }

    func testEveryKnownKindIsMapped() throws {
        let kinds = """
            answer_questions choose_items finish_item choose_reason provide_note choose_method save_selection
            choose_replacement choose_shipping_method edit_from_address choose_exchange_shipping review_items
            review_quote submit_return reload_return reload_item reload_items view_status unavailable
            continue_in_hosted_portal continue_in_withdrawal_portal provide_images open_checkout setup_card
            finish_payment pay_balance open_store validate_cart quote_exchange save_exchange edit_cart
            """.split(whereSeparator: \.isWhitespace).map(String.init)
        for kind in kinds {
            let action = try Transport.decoder.decode(NextAction.self, from: Recorded.json([
                "kind": kind, "stage": 1, "item_id": "i", "quote_fingerprint": "f", "method": "same_product",
            ]))
            XCTAssertNotEqual(ReturnStep(action), .unknown(kind: kind), kind)
        }
    }
}
