import Foundation

/// An answer's `status`. A 200 can mean nothing was saved, so check it.
public struct OutcomeStatus: RawRepresentable, Decodable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public static let ready = Self(rawValue: "ready")
    public static let saved = Self(rawValue: "saved")
    public static let blocked = Self(rawValue: "blocked")
    public static let unavailable = Self(rawValue: "unavailable")
    public static let notOffered = Self(rawValue: "not_offered")
    public static let inputRequired = Self(rawValue: "input_required")
    public static let hostedContinuation = Self(rawValue: "hosted_continuation")
    public static let paymentRequired = Self(rawValue: "payment_required")
    public static let submitted = Self(rawValue: "submitted")
    public static let alreadySubmitted = Self(rawValue: "already_submitted")
    public static let stale = Self(rawValue: "stale")
    public static let cancelled = Self(rawValue: "cancelled")
    public static let alreadyCancelled = Self(rawValue: "already_cancelled")
}

/// The store's words for the customer. Show `texts`; printing this value hides them.
public struct CustomerMessages: Decodable, Sendable, CustomStringConvertible, CustomReflectable {
    public let texts: [String]

    public init(from decoder: Decoder) throws {
        texts = try decoder.singleValueContainer().decode([String].self)
    }

    public var description: String { "CustomerMessages(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

func gatedStep(
    _ status: OutcomeStatus,
    among known: [OutcomeStatus],
    _ action: NextAction,
    inputs: [RequiredInput]? = nil
) -> ReturnStep {
    known.contains(status) ? .resolve(action, inputs: inputs) : .unknown(kind: status.rawValue)
}

public struct Selection: Decodable, Sendable {
    public let status: OutcomeStatus
    public let code: String?
    public let reference: String?
    public let nextAction: NextAction
    public let requiredInputs: [RequiredInput]?
}

public struct SelectionAnswer: Decodable, Sendable {
    public let `return`: Return
    public let selection: Selection

    public var nextStep: ReturnStep {
        gatedStep(selection.status, among: [.saved, .inputRequired, .hostedContinuation, .unavailable],
             selection.nextAction, inputs: selection.requiredInputs)
    }
}

public struct Variant: Decodable, Sendable {
    public let id: String
    public let title: String?
    public let options: [String]?
    public let imageUrl: String?
    public let price: Money
    public let bonus: Money
    public let balance: Money
}

public struct Replacements: Decodable, Sendable {
    public struct OptionGroup: Decodable, Sendable {
        public let name: String
        public let values: [String]
    }

    public let status: OutcomeStatus
    public let code: String?
    public let optionGroups: [OptionGroup]?
    public let variants: [Variant]?
    public let nextAction: NextAction?
    public let requiredInputs: [RequiredInput]?
}

public struct ReplacementsAnswer: Decodable, Sendable, ContractChecked {
    public let `return`: Return
    public let replacements: Replacements

    var satisfiesContract: Bool {
        let refusals: [OutcomeStatus] = [.inputRequired, .hostedContinuation, .blocked, .unavailable, .notOffered]
        if replacements.status == .ready { return replacements.variants != nil }
        return !refusals.contains(replacements.status) || replacements.nextAction != nil
    }

    public var nextStep: ReturnStep {
        guard let action = replacements.nextAction else {
            return replacements.status == .ready ? .chooseReplacement : .unknown(kind: replacements.status.rawValue)
        }
        return gatedStep(replacements.status,
                    among: [.ready, .inputRequired, .hostedContinuation, .blocked, .unavailable, .notOffered],
                    action, inputs: replacements.requiredInputs)
    }
}

public struct RemovalAnswer: Decodable, Sendable {
    public let `return`: Return

    public var nextStep: ReturnStep { `return`.nextStep }
}

public struct ShippingMethod: Decodable, Sendable {
    public let id: String
    /// `mail`, `in_store`, `custom` or `label`.
    public let kind: String
    public let title: String
    public let description: String?
    public let fee: Money?
    public let feeLabel: String?
    public let selected: Bool
    public let requiredContactFields: [String]
    public let supportsReplacementAddress: Bool
    public let storeListUrl: String?
}

public struct PostalAddress: Decodable, Sendable, CustomStringConvertible, CustomReflectable {
    public var description: String { "PostalAddress(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public let address1: String?
    public let address2: String?
    public let city: String?
    public let province: String?
    public let zip: String?
    public let country: String?
}

public struct UnavailableShippingMethod: Decodable, Sendable {
    public struct Problem: Decodable, Sendable, CustomStringConvertible, CustomReflectable {
        public let field: String?
        public let message: String?

        public var description: String { "Problem(redacted)" }
        public var customMirror: Mirror { Mirror(self, children: [:]) }
    }

    public let id: String
    public let title: String
    public let problems: [Problem]
}

public struct Shipping: Decodable, Sendable {
    public let status: OutcomeStatus
    public let code: String?
    public let methods: [ShippingMethod]?
    /// Methods that cannot be used, and why.
    public let unavailable: [UnavailableShippingMethod]?
    /// Where an exchange is sent, when that differs from `fromAddress`.
    public let replacementAddress: PostalAddress?
    /// Present for exchanges only. When true, `quote` accepts another replacement address.
    public let canEditReplacementAddress: Bool?
    public let fromAddress: PostalAddress?
    public let messages: CustomerMessages?
    /// Send back with a corrected address. Nil when the address cannot be edited.
    public let addressFingerprint: String?
    public let nextAction: NextAction
}

public struct ShippingAnswer: Decodable, Sendable, ContractChecked {
    public let `return`: Return
    public let shipping: Shipping

    var satisfiesContract: Bool { shipping.status != .ready || shipping.methods != nil }

    public var nextStep: ReturnStep {
        gatedStep(shipping.status, among: [.ready, .blocked, .hostedContinuation], shipping.nextAction)
    }
}

public struct Quote: Decodable, Sendable {
    public struct Balance: Decodable, Sendable {
        /// `even`, `due` (the customer pays) or `refund` (the shop pays).
        public let direction: String
        public let amount: Money
    }

    public struct NamedAmount: Decodable, Sendable {
        public let name: String
        public let amount: Money
    }

    public struct PaymentTerms: Decodable, Sendable {
        public let neededNow: Bool
        /// `on_submit`, `later` or `none`. Money can be owed later even when the balance is `even`.
        public let timing: String
        public let amount: Money?
        /// `save_payment_method` or `invoice_later`.
        public let action: String?
    }

    public struct Replacement: Decodable, Sendable {
        public struct Option: Decodable, Sendable {
            /// Send it as `exchangeShipping`.
            public let name: String
            public let price: Money
        }

        public let options: [Option]?
        public let requiresAddressConfirmation: Bool?
        public let address: PostalAddress?
    }

    public struct Line: Decodable, Sendable {
        public let name: String?
        public let credit: Money
        public let replacements: [ReplacementLine]
    }

    public struct ReplacementLine: Decodable, Sendable {
        public let name: String?
        public let amount: Money?
    }

    public struct Refund: Decodable, Sendable {
        public let destination: String
        public let title: String?
        public let amount: Money
    }

    public let currency: String
    public let fingerprint: String
    public let items: [Line]
    public let refunds: [Refund]
    /// Tax already inside the credit. Never add it to a total. Nil means unknown.
    public let includedTax: Money?
    public let balance: Balance
    public let payment: PaymentTerms
    public let fees: [NamedAmount]
    public let adjustments: [NamedAmount]
    public let replacementShipping: Replacement?
}

public struct QuoteOutcome: Decodable, Sendable {
    public let status: OutcomeStatus
    public let code: String?
    public let quote: Quote?
    public let paymentNeeded: Bool?
    public let inputs: [RequiredInput]?
    /// Why the items cannot be returned, when `code` is `items_not_returnable`.
    public let messages: CustomerMessages?
    public let nextAction: NextAction
}

public struct QuoteAnswer: Decodable, Sendable, ContractChecked {
    public let `return`: Return
    public let quote: QuoteOutcome

    var satisfiesContract: Bool {
        ![OutcomeStatus.ready, .paymentRequired].contains(quote.status) || quote.quote != nil
    }

    public var nextStep: ReturnStep {
        if quote.status == .hostedContinuation, quote.paymentNeeded == true { return .openReturnCenter(.payment) }
        return gatedStep(quote.status, among: [.ready, .paymentRequired, .hostedContinuation, .inputRequired, .blocked],
             quote.nextAction, inputs: quote.inputs)
    }
}

public struct Submission: Decodable, Sendable {
    public let status: OutcomeStatus
    public let code: String?
    /// The new price when `code` is `quote_changed`. Show it before submitting again.
    public let quote: Quote?
    public let address: PostalAddress?
    public let inputs: [RequiredInput]?
    public let messages: CustomerMessages?
    public let nextAction: NextAction

    /// Only these two mean the return is in.
    public var isCommitted: Bool { status == .submitted || status == .alreadySubmitted }
}

public struct SubmissionAnswer: Decodable, Sendable {
    public let `return`: Return
    public let submission: Submission

    public var nextStep: ReturnStep {
        gatedStep(submission.status,
             among: [.submitted, .alreadySubmitted, .stale, .blocked, .inputRequired, .paymentRequired,
                     .hostedContinuation],
             submission.nextAction, inputs: submission.inputs)
    }
}

public struct Cancellation: Decodable, Sendable {
    public let status: OutcomeStatus
    public let code: String?
    public let nextAction: NextAction
}

public struct CancellationAnswer: Decodable, Sendable {
    public let `return`: Return
    public let cancellation: Cancellation

    public var nextStep: ReturnStep {
        gatedStep(cancellation.status,
             among: [.cancelled, .alreadyCancelled, .stale, .unavailable, .hostedContinuation],
             cancellation.nextAction)
    }
}
