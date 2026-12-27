import XCTest
@testable import PostCoReturns

final class EncodingTests: XCTestCase {
    private func assertBody(
        _ request: StubProtocol.Seen, _ path: String, _ expected: [String: Any],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(request.method, "POST", file: file, line: line)
        XCTAssertTrue(request.url.path.hasSuffix(path), request.url.path, file: file, line: line)
        XCTAssertEqual(request.json as NSDictionary, expected as NSDictionary, file: file, line: line)
    }

    func testWriteBodiesMatchTheContract() async throws {
        StubProtocol.script([
            "lookup", "getQuote", "getQuote", "cancel", "removeItem", "answerReturnQuestions", "chooseReason",
            "submit",
        ].map { Recorded.reply($0) })
        let session = try await makeClient().lookUp(order: "7001", emailOrPhone: "a@example.com").session
        let draft = try JSONDecoderForTests.return("returnSaved")
        let revision = draft.revision
        let fingerprint = String(repeating: "a", count: 32)

        _ = try await session.quote(
            for: draft, shippingMethodID: "1", exchangeShipping: "Express",
            contact: Contact(firstName: "Jane", phone: "+1 555 0100 100"),
            replacement: .address(ReplacementAddress(address1: "1 Main", city: "Austin", province: "Texas",
                                                     zip: "78701"))
        )
        _ = try await session.quote(for: draft, shippingMethodID: "1", contact: Contact(),
                                    replacement: .useReturnAddress)
        _ = try await session.cancel(draft)
        _ = try await session.removeChoice(reference: "choice", from: draft)
        _ = try await session.answerQuestions([Answer(question: "q", options: ["o"])], for: draft)
        _ = try await session.answerItemQuestions(
            [Answer(question: "q", text: "yes")], stage: 4, method: "same_product", itemID: "item", in: draft
        )
        _ = try await session.submit(
            PendingSubmission(quoteFingerprint: fingerprint, needsExchangeAddressConfirmation: true),
            for: draft, shippingMethodID: "1", exchangeShipping: "Express", confirmedExchangeAddress: true
        )

        let seen = StubProtocol.seen
        assertBody(seen[1], "/quote", [
            "revision": revision, "shipping_method_id": "1", "exchange_shipping": "Express",
            "contact": ["first_name": "Jane", "phone": "+1 555 0100 100"],
            "replacement_address": ["address1": "1 Main", "city": "Austin", "province": "Texas", "zip": "78701"],
        ])
        assertBody(seen[2], "/quote", [
            "revision": revision, "shipping_method_id": "1", "use_return_address": true,
        ])
        assertBody(seen[3], "/cancel", ["revision": revision])
        assertBody(seen[4], "/remove", ["revision": revision, "reference": "choice"])
        assertBody(seen[5], "/questions", [
            "revision": revision, "answers": [["question": "q", "options": ["o"]]],
        ])
        assertBody(seen[6], "/items/item/answers", [
            "revision": revision, "stage": 4, "method": "same_product",
            "answers": [["question": "q", "text": "yes"]],
        ])
        assertBody(seen[7], "/submit", [
            "revision": revision, "quote_fingerprint": fingerprint, "shipping_method_id": "1",
            "exchange_shipping": "Express", "confirm_address": true,
        ])
    }
}
