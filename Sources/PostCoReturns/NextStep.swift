import Foundation

/// The wire's `next_action`. Prefer `ReturnStep`, and an answer's `nextStep` over `return.nextAction`.
public struct NextAction: Decodable, Equatable, Sendable {
    public let kind: String
    public let step: String?
    public let code: String?
    public let stage: Int?
    public let method: String?
    public let mode: String?
    public let message: String?
    public let itemId: String?
    public let shippingMethodId: String?
    public let quoteFingerprint: String?
    public let confirmations: [String]?
}

public enum WebReason: Equatable, Sendable {
    /// PostCo asked for the web return center.
    case requested
    case withdrawal
    case payment
    case bankDetails
    case photos
    case storeExchange
    /// An answer asks for a detail this SDK cannot send.
    case unsupportedInput(String)
}

public struct PendingSubmission: Equatable, Sendable {
    public let quoteFingerprint: String
    /// Show the replacement address and get the customer's yes before submitting.
    public let needsExchangeAddressConfirmation: Bool
}

/// What the app does next.
public enum ReturnStep: Equatable, Sendable {
    /// Stage 1 is the store's order questions; later stages belong to an item.
    case answerQuestions(stage: Int, method: String?)
    case chooseItems
    case finishItem(itemID: String)
    case chooseReason
    case provideNote
    case chooseResolution
    /// The method is already chosen: pass it to `chooseResolution`.
    case saveResolution(Resolution)
    case chooseReplacement
    case chooseShippingMethod
    case editReturnAddress
    case chooseExchangeShipping
    case reviewItems
    case reviewQuote(shippingMethodID: String?)
    /// The saved replacement address cannot be used. Tell the customer, then quote with
    /// `replacement: .useReturnAddress`; quoting without it is refused again.
    case quoteWithReturnAddress(shippingMethodID: String?)
    case submit(PendingSubmission)
    case reloadReturn
    case reloadItem
    case reloadItems
    case viewStatus
    case contactStore(message: String?)
    case openReturnCenter(WebReason)
    /// A step newer than this SDK. Show the status and link to the web return center.
    case unknown(kind: String)

    public init(_ action: NextAction) {
        switch action.kind {
        case "answer_questions":
            self = action.stage.map { .answerQuestions(stage: $0, method: action.method) } ?? .unknown(kind: action.kind)
        case "choose_items": self = .chooseItems
        case "finish_item": self = action.itemId.map { .finishItem(itemID: $0) } ?? .unknown(kind: action.kind)
        case "choose_reason": self = .chooseReason
        case "provide_note": self = .provideNote
        case "choose_method": self = .chooseResolution
        case "save_selection":
            switch action.method {
            case "online_bank_transfer": self = .openReturnCenter(.bankDetails)
            case "advanced", "on_store": self = .openReturnCenter(.storeExchange)
            case let method: self = method.flatMap(Resolution.init(method:)).map(ReturnStep.saveResolution)
                    ?? .unknown(kind: action.kind)
            }
        case "choose_replacement": self = .chooseReplacement
        case "choose_shipping_method": self = .chooseShippingMethod
        case "edit_from_address": self = .editReturnAddress
        case "choose_exchange_shipping": self = .chooseExchangeShipping
        case "review_items": self = .reviewItems
        case "review_quote": self = .reviewQuote(shippingMethodID: action.shippingMethodId)
        case "submit_return":
            self = action.quoteFingerprint.map {
                .submit(PendingSubmission(
                    quoteFingerprint: $0,
                    needsExchangeAddressConfirmation: action.confirmations?.contains("exchange_address") ?? false
                ))
            } ?? .unknown(kind: action.kind)
        case "reload_return": self = .reloadReturn
        case "reload_item": self = .reloadItem
        case "reload_items": self = .reloadItems
        case "view_status": self = .viewStatus
        case "unavailable": self = .contactStore(message: action.message)
        case "continue_in_hosted_portal": self = .openReturnCenter(.requested)
        case "continue_in_withdrawal_portal": self = .openReturnCenter(.withdrawal)
        case "provide_images": self = .openReturnCenter(.photos)
        case "open_checkout", "setup_card", "finish_payment", "pay_balance": self = .openReturnCenter(.payment)
        case "open_store", "validate_cart", "quote_exchange", "save_exchange", "edit_cart":
            self = .openReturnCenter(.storeExchange)
        default: self = .unknown(kind: action.kind)
        }
    }

    /// An answer's own step, unless it first needs something the app cannot send.
    static func resolve(_ action: NextAction, inputs: [RequiredInput]?) -> ReturnStep {
        let sendable: Set = ["confirm_address", "shipping_method_id", "exchange_shipping", "quote_fingerprint",
                             "reason", "note", "method", "variant_id", "answer"]
        let required = (inputs ?? []).filter { $0.required != false }
        for input in required where input.field != "use_return_address" && !sendable.contains(input.field) {
            switch input.field {
            case "bank_account": return .openReturnCenter(.bankDetails)
            case "images": return .openReturnCenter(.photos)
            default: return .openReturnCenter(.unsupportedInput(input.field))
            }
        }
        let step = ReturnStep(action)
        guard required.contains(where: { $0.field == "use_return_address" }) else { return step }
        switch step {
        case .reviewQuote(let method): return .quoteWithReturnAddress(shippingMethodID: method)
        case .chooseShippingMethod: return .quoteWithReturnAddress(shippingMethodID: nil)
        case .openReturnCenter: return step
        default: return .openReturnCenter(.unsupportedInput("use_return_address"))
        }
    }
}
