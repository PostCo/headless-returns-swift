import Foundation

/// An integer in the currency's minor unit. Display it; do not compute with it.
public struct Money: Decodable, Equatable, Sendable {
    public let cents: Int
    public let currency: String
}

public struct StoreConfiguration: Decodable, Sendable {
    public let available: Bool
    public let defaultLocale: String
    public let supportedLocales: [String]
    public let operations: [String]
    public let returnPolicyLink: String?
    public let landingPageDisclaimer: String?
}

/// The latest snapshot. Pass it to the next call so its `revision` goes with the write.
public struct Return: Decodable, Equatable, Sendable {
    public struct Counts: Decodable, Equatable, Sendable {
        public let items: Int
        public let refunds: Int
        public let exchanges: Int
    }

    public let id: String
    public let revision: String
    /// `draft`, `pending_review`, `approved` and so on. Treat a value you do not know as in progress.
    public let state: String
    public let native: Bool
    public let awaitingPayment: Bool
    public let orderName: String
    public let counts: Counts
    public let nextAction: NextAction
    public let canCancel: Bool?

    public var nextStep: ReturnStep { ReturnStep(nextAction) }
}

public struct Payment: Decodable, Sendable {
    public let status: String
    public let kind: String
    public let amount: Money?
}

public struct ReturnStatus: Decodable, Sendable {
    public let `return`: Return
    public let payment: Payment?

    /// Money can still be owed on a return that only says `view_status`; it is paid in the web return center.
    public var nextStep: ReturnStep {
        let owed = ["setup_required", "payment_required"].contains(payment?.status)
        switch `return`.nextStep {
        case .viewStatus, .unknown: return owed ? .openReturnCenter(.payment) : `return`.nextStep
        case let step: return step
        }
    }
}

public struct RequiredInput: Decodable, Equatable, Sendable {
    public struct Option: Decodable, Equatable, Sendable {
        public let id: String
        public let name: String
    }

    public let field: String
    public let required: Bool?
    public let choices: [String]?
    public let question: String?
    public let title: String?
    public let type: String?
    public let options: [Option]?
    public let stage: Int?
}

public struct Questions: Decodable, Sendable {
    public let status: OutcomeStatus
    public let inputs: [RequiredInput]
    public let nextAction: NextAction?
}

public struct QuestionsAnswer: Decodable, Sendable {
    public let `return`: Return
    public let questions: Questions

    public var nextStep: ReturnStep {
        gatedStep(questions.status, among: [.ready, .inputRequired, .blocked],
                  questions.nextAction ?? `return`.nextAction, inputs: questions.inputs)
    }
}

public struct Reason: Decodable, Sendable {
    public let id: String
    public let name: String
    public let selected: Bool
    /// `required`, `optional` or `none`. Photos are only taken in the web return center.
    public let images: String
    public let note: String
}

public struct Offer: Decodable, Sendable {
    public let method: String
    public let kind: String
    public let name: String
    public let value: Money
    public let bonus: Money
    public let total: Money

    /// Nil for a choice the app cannot make, such as bank transfer: send the customer to the web.
    public var resolution: Resolution? { Resolution(method: method) }
}

public struct Item: Decodable, Sendable {
    public struct Requirements: Decodable, Sendable {
        public let status: OutcomeStatus
        public let nextAction: NextAction
        public let requiredInputs: [RequiredInput]
        public let optionalInputs: [RequiredInput]
        public let reasons: [Reason]
    }

    public let id: String
    public let lineItemId: String
    public let requirements: Requirements
    public let offers: [Offer]?

    public var nextStep: ReturnStep {
        gatedStep(requirements.status, among: [.ready, .inputRequired, .hostedContinuation, .blocked],
                  requirements.nextAction, inputs: requirements.requiredInputs)
    }
}

public struct ItemAnswer: Decodable, Sendable {
    public let `return`: Return
    public let item: Item

    public var nextStep: ReturnStep { item.nextStep }
}

public struct ReturnableLine: Decodable, Sendable {
    public struct Unit: Decodable, Sendable {
        public let position: Int
        /// Expires after 30 minutes and goes stale after any selection or removal.
        public let ref: String
    }

    public struct Restriction: Decodable, Sendable {
        public let code: String?
        public let message: String?
    }

    public let id: String
    public let eligible: Bool
    public let name: String
    public let productTitle: String
    public let variantTitle: String?
    public let imageUrl: String?
    public let units: [Unit]
    public let restriction: Restriction?
}

public struct SavedChoice: Decodable, Sendable {
    public let reference: String
    public let type: String
    public let method: String
    public let title: String
    public let replacementTitle: String?
}

public struct ItemsAnswer: Decodable, Sendable {
    public struct Page: Decodable, Sendable {
        public let lines: [ReturnableLine]
        public let nextPage: Int?
    }

    public let `return`: Return
    public let items: Page
    public let selected: [Item]
    public let saved: [SavedChoice]
}
