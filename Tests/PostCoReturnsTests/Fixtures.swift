import Foundation

/// Made-up API answers for the offline tests. No store, order or customer here is real.
enum Recorded {
    private static let token = "synthetic-token-001"
    private static let expiry = "2030-01-01T00:00:00Z"
    private static let fingerprint = String(repeating: "f", count: 32)

    static func body(_ name: String, run: String = "journey") -> [String: Any] {
        entry(name, run).body
    }

    static func reply(_ name: String, run: String = "journey") -> StubProtocol.Reply {
        let entry = entry(name, run)
        return .init(status: entry.status, body: json(entry.body), headers: entry.headers)
    }

    static func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    private typealias Entry = (status: Int, body: [String: Any], headers: [String: String])

    private static func entry(_ name: String, _ run: String) -> Entry {
        if let body = answers["\(run)/\(name)"] ?? answers[name] { return (200, body, [:]) }
        let failure = failures[name]!
        return (failure.status, ["error": failure.error], name == "rateLimited" ? ["Retry-After": "3600"] : [:])
    }

    private static func money(_ cents: Int) -> [String: Any] { ["cents": cents, "currency": "USD"] }

    private static func action(_ kind: String) -> [String: Any] { ["kind": kind] }

    private static func snapshot(
        _ next: String = "choose_items", state: String = "draft", canCancel: Bool = false
    ) -> [String: Any] {
        [
            "id": "return-1", "revision": "0123456789abcdef", "state": state, "native": false,
            "awaiting_payment": false, "order_name": "#7001",
            "counts": ["items": 0, "refunds": 0, "exchanges": 0],
            "next_action": action(next), "can_cancel": canCancel,
        ]
    }

    private static func session(_ token: String) -> [String: Any] { ["token": token, "expires_at": expiry] }

    private static func item(_ next: String, offers: [[String: Any]] = []) -> [String: Any] {
        [
            "id": "item-1", "line_item_id": "line-1",
            "requirements": [
                "status": "input_required", "next_action": action(next),
                "required_inputs": [], "optional_inputs": [],
                "reasons": [["id": "2", "name": "Too small", "selected": false, "images": "none", "note": "none"]],
            ],
            "offers": offers,
        ]
    }

    private static func outcome(
        _ key: String, _ status: String, _ next: [String: Any], _ extra: [String: Any] = [:]
    ) -> [String: Any] {
        var outcome = extra
        outcome["status"] = status
        outcome["next_action"] = next
        return ["return": snapshot(), key: outcome]
    }

    private static let quote: [String: Any] = [
        "currency": "USD", "fingerprint": fingerprint,
        "items": [["name": "Sample shirt", "credit": money(2500), "replacements": []]],
        "refunds": [["destination": "original_payment_method", "amount": money(2500)]],
        "balance": ["direction": "refund", "amount": money(2500)],
        "payment": ["needed_now": false, "timing": "none"],
        "fees": [], "adjustments": [],
    ]

    private static let lookup: [String: Any] = [
        "session": session(token), "order": ["name": "#7001"],
    ]

    private static let answers: [String: [String: Any]] = [
        "getConfiguration": ["configuration": [
            "available": true, "default_locale": "en", "supported_locales": ["en"], "operations": [],
        ]],
        "lookup": lookup,
        "lookupResumed": lookup.merging(["return": snapshot()]) { _, new in new },
        "startReturn": ["session": session("synthetic-token-002"), "return": snapshot()],
        "returnSaved": ["return": snapshot()],
        "exchange/returnEmpty": ["return": snapshot()],
        "removeItem": ["return": snapshot()],
        "getReturnQuestions": outcome("questions", "ready", action("choose_items"), ["inputs": []]),
        "answerReturnQuestions": outcome("questions", "ready", action("choose_items"), ["inputs": []]),
        "listItems": [
            "return": snapshot(),
            "items": ["lines": [[
                "id": "line-1", "eligible": true, "name": "Sample shirt", "product_title": "Sample shirt",
                "units": [["position": 1, "ref": "unit-1"]],
            ]]],
            "selected": [], "saved": [],
        ],
        "selectItem": ["return": snapshot(), "item": item("choose_reason")],
        "getItem": ["return": snapshot(), "item": item("choose_reason")],
        "chooseReason": ["return": snapshot(), "item": item("choose_method", offers: [[
            "method": "original_payment_method", "kind": "refund", "name": "Original payment method",
            "value": money(2500), "bonus": money(0), "total": money(2500),
        ]])],
        "chooseResolution": outcome("selection", "saved", action("reload_return")),
        "exchange/chooseReplacement": outcome("selection", "input_required", action("choose_replacement")),
        "exchange/listReplacements": ["return": snapshot(), "replacements": [
            "status": "ready",
            "variants": [["id": "7301", "title": "Large", "price": money(3000), "bonus": money(0),
                          "balance": money(500)]],
        ]],
        "getShipping": outcome("shipping", "ready", action("choose_shipping_method"), ["methods": [[
            "id": "1", "kind": "mail", "title": "Post", "selected": false,
            "required_contact_fields": [], "supports_replacement_address": false,
        ]]]),
        "address/getShippingEditAddress": outcome("shipping", "blocked", action("edit_from_address")),
        "getQuote": outcome("quote", "ready", ["kind": "submit_return", "quote_fingerprint": fingerprint],
                            ["quote": quote]),
        "submit": outcome("submission", "submitted", action("view_status")),
        "exchange/submitPaymentRequired": outcome("submission", "payment_required", action("open_checkout")),
        "bank/submitTwoInputs": outcome(
            "submission", "input_required", ["kind": "submit_return", "quote_fingerprint": fingerprint],
            ["inputs": [["field": "confirm_address"], ["field": "bank_account"]]]
        ),
        "getReturnSubmitted": ["return": snapshot("view_status", state: "pending_review", canCancel: true)],
        "cancel": [
            "return": snapshot("view_status", state: "cancelled"),
            "cancellation": ["status": "cancelled", "next_action": action("view_status")],
        ],
    ]

    private static let failures: [String: (status: Int, error: [String: Any])] = [
        "forbidden": (403, ["type": "permission_error", "code": "operation_not_allowed"]),
        "rateLimited": (429, ["type": "rate_limit_error", "code": "rate_limited"]),
        "invalidSession": (401, ["type": "authentication_error", "code": "invalid_session"]),
        "invalidCredential": (401, ["type": "authentication_error", "code": "invalid_credential"]),
        "lookupWrongContact": (404, ["type": "resource_error", "code": "order_not_verified"]),
        "versionNotSupported": (400, ["type": "validation_error", "code": "version_not_supported"]),
        "upstreamDown": (503, ["type": "api_error", "code": "upstream_unavailable"]),
        "staleRevision": (409, [
            "type": "state_error", "code": "stale_revision", "next_action": action("reload_return"),
            "return": snapshot(),
        ]),
    ]
}
