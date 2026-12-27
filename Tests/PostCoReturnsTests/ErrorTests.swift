import XCTest
@testable import PostCoReturns

final class ErrorTests: XCTestCase {
    private let secrets = ["pk_test_key", "synthetic-token-001", "private@example.com", "SECRET-ORDER", "free text"]

    private func session(then replies: [StubProtocol.Reply]) async throws -> (ReturnsSession, Return) {
        StubProtocol.script([Recorded.reply("lookup")] + replies)
        let found = try await makeClient().lookUp(order: "SECRET-ORDER", emailOrPhone: "private@example.com")
        return (found.session, try JSONDecoderForTests.return("returnSaved"))
    }

    private func assertRedacted(_ values: Any..., file: StaticString = #filePath, line: UInt = #line) {
        for value in values {
            var dumped = ""
            dump(value, to: &dumped)
            let text = dumped + String(describing: value) + String(reflecting: value)
            for secret in secrets {
                XCTAssertFalse(text.contains(secret), "leaked \(secret)", file: file, line: line)
            }
        }
    }

    func testForbiddenRateLimitedAndSessionErrors() async throws {
        let client = try makeClient()
        for (reply, recovery) in [
            (Recorded.reply("forbidden", run: "forbidden"), Recovery.openReturnCenter),
            (Recorded.reply("rateLimited"), .wait(seconds: 3600)),
            (Recorded.reply("invalidSession"), .lookUpAgain),
            (Recorded.reply("invalidCredential"), .openReturnCenter),
            (Recorded.reply("lookupWrongContact"), .checkOrderDetails),
            (Recorded.reply("versionNotSupported", run: "version"), .openReturnCenter),
            (Recorded.reply("upstreamDown"), .tryLater),
            (.init(status: 502, body: Data("<html>free text</html>".utf8)), .tryLater),
        ] {
            StubProtocol.script([reply])
            guard case .api(let failure) = await assertThrows(try await client.storeConfiguration()) else {
                return XCTFail("Expected an API failure")
            }
            XCTAssertEqual(failure.recovery, recovery)
            XCTAssertFalse(failure.writeMayHaveHappened)
            XCTAssertEqual(StubProtocol.seen.count, 1)
        }
    }

    func testErrorsNeverCarryInputOrServerText() async throws {
        let body = Recorded.json(["error": [
            "type": "validation_error", "code": "invalid_lookup", "message": "free text private@example.com",
            "param": "private@example.com",
        ]])
        StubProtocol.script([.init(status: 400, body: body)])
        let client = try makeClient()
        let error = await assertThrows(
            try await client.lookUp(order: "SECRET-ORDER", emailOrPhone: "private@example.com")
        )
        let (session, _) = try await session(then: [])
        assertRedacted(client, session, error as Any)
    }

    func testStaleRevisionCarriesTheCurrentReturn() async throws {
        let (session, draft) = try await session(then: [Recorded.reply("staleRevision")])
        let error = await assertThrows(try await session.shippingMethods(for: draft))
        guard case .api(let failure) = error else { return XCTFail("Expected an API failure") }
        XCTAssertEqual(failure.recovery, .reloadReturn)
        XCTAssertNotNil(failure.currentReturn)
        assertRedacted(failure)
    }

    func testFailedWritesAreNeverRetried() async throws {
        let down = StubProtocol.Reply(status: 0, body: Data(), failure: .timedOut)
        let (session, draft) = try await session(then: [down, down])
        let write = await assertThrows(try await session.cancel(draft))
        XCTAssertEqual(write?.writeMayHaveHappened, true)
        let read = await assertThrows(try await session.status(returnID: draft.id))
        XCTAssertEqual(read?.writeMayHaveHappened, false)
        XCTAssertEqual(StubProtocol.seen.count, 3)
    }

    func testRedirectsAreRefused() async throws {
        #if canImport(FoundationNetworking)
        throw XCTSkip("Linux Foundation traps on a redirect from a stubbed URLProtocol")
        #else
        let moved = StubProtocol.Reply(status: 307, body: Data(),
                                       headers: ["Location": "https://elsewhere.example.test/x"])
        let (session, draft) = try await session(then: [moved, Recorded.reply("cancel")])
        let error = await assertThrows(try await session.cancel(draft))
        guard case .redirectRefused(307, true) = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertEqual(StubProtocol.seen.count, 2)
        #endif
    }

    func testMalformedAnswers() async throws {
        var missing = Recorded.body("getShipping")
        missing["shipping"] = ["status": "ready", "next_action": ["kind": "choose_shipping_method"]]
        let replies = [Data("not json".utf8), Data("{}".utf8), Recorded.json(missing)]
            .map { StubProtocol.Reply(status: 200, body: $0) }
        let (session, draft) = try await session(then: replies)
        for _ in replies {
            let error = await assertThrows(try await session.shippingMethods(for: draft))
            guard case .badResponse(200, true) = error else { return XCTFail("\(String(describing: error))") }
        }
    }

    func testUnknownKindsStatusesAndFieldsAreSafe() async throws {
        var newKind = Recorded.body("submit")
        newKind["submission"] = ["status": "submitted", "next_action": ["kind": "scan_parcel"], "extra": 1]
        var newStatus = Recorded.body("submit")
        newStatus["submission"] = ["status": "queued", "next_action": ["kind": "view_status"]]
        let (session, draft) = try await session(
            then: [newKind, newStatus].map { .init(status: 200, body: Recorded.json($0)) }
        )
        let pending = PendingSubmission(quoteFingerprint: String(repeating: "a", count: 32),
                                        needsExchangeAddressConfirmation: false)

        let first = try await session.submit(pending, for: draft, shippingMethodID: "1")
        XCTAssertEqual(first.nextStep, .unknown(kind: "scan_parcel"))
        XCTAssertTrue(first.submission.isCommitted)
        let second = try await session.submit(pending, for: draft, shippingMethodID: "1")
        XCTAssertEqual(second.nextStep, .unknown(kind: "queued"))
        XCTAssertFalse(second.submission.isCommitted)
    }
}
