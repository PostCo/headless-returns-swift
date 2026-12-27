import Foundation

public enum Resolution: Equatable, Sendable {
    case originalPaymentMethod
    case storeCredit
    case giftCard
    case discountCode
    /// Leave `variantID` nil to be told to choose a replacement.
    case sameProduct(variantID: String?)

    init?(method: String) {
        switch method {
        case "original_payment_method": self = .originalPaymentMethod
        case "shopify_store_credit": self = .storeCredit
        case "gift_card": self = .giftCard
        case "discount_code": self = .discountCode
        case "same_product": self = .sameProduct(variantID: nil)
        default: return nil
        }
    }

    var method: String {
        switch self {
        case .originalPaymentMethod: return "original_payment_method"
        case .storeCredit: return "shopify_store_credit"
        case .giftCard: return "gift_card"
        case .discountCode: return "discount_code"
        case .sameProduct: return "same_product"
        }
    }
}

public struct Answer: Encodable, Equatable, Sendable {
    public let question: String
    public let text: String?
    public let options: [String]?

    public init(question: String, text: String? = nil, options: [String]? = nil) {
        self.question = question
        self.text = text
        self.options = options
    }
}

/// A change to an optional address line that the API lets you leave, clear or replace.
public enum OptionalLine: Equatable, Sendable {
    case keep
    /// Sent as `null`.
    case clear
    case set(String)
}

/// The corrected sender address. The country cannot change.
public struct AddressCorrection: Encodable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public var description: String { "AddressCorrection(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public var address1: String
    public var address2: OptionalLine
    /// Send `""` when there is none.
    public var city: String
    /// Nil keeps the saved one; the API cannot clear it.
    public var province: String?
    /// Send `""` when there is none.
    public var zip: String

    public init(address1: String, address2: OptionalLine = .keep, city: String, province: String? = nil, zip: String) {
        self.address1 = address1
        self.address2 = address2
        self.city = city
        self.province = province
        self.zip = zip
    }

    private enum CodingKeys: String, CodingKey { case address1, address2, city, province, zip }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(address1, forKey: .address1)
        switch address2 {
        case .keep: break
        case .clear: try container.encodeNil(forKey: .address2)
        case .set(let line): try container.encode(line, forKey: .address2)
        }
        try container.encode(city, forKey: .city)
        try container.encodeIfPresent(province, forKey: .province)
        try container.encode(zip, forKey: .zip)
    }
}

/// Only the fields the chosen method listed in `requiredContactFields`.
public struct Contact: Encodable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public var description: String { "Contact(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public var firstName: String?
    public var lastName: String?
    public var email: String?
    public var phone: String?

    public init(firstName: String? = nil, lastName: String? = nil, email: String? = nil, phone: String? = nil) {
        self.firstName = firstName
        self.lastName = lastName
        self.email = email
        self.phone = phone
    }
}

public struct ReplacementAddress: Encodable, Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public var description: String { "ReplacementAddress(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public var address1: String
    public var city: String
    public var province: String
    public var zip: String

    public init(address1: String, city: String, province: String, zip: String) {
        self.address1 = address1
        self.city = city
        self.province = province
        self.zip = zip
    }
}

public enum ReplacementDestination: Equatable, Sendable {
    case keepSaved
    case address(ReplacementAddress)
    case useReturnAddress
}

enum Input {
    static func require(_ value: String, max: Int, field: String) throws -> String {
        guard !value.isEmpty else { throw ReturnsError.invalidInput(field: field) }
        return try atMost(value, max: max, field: field)
    }

    static func atMost(_ value: String, max: Int, field: String) throws -> String {
        guard value.count <= max else { throw ReturnsError.invalidInput(field: field) }
        return value
    }

    static func lookup(_ value: String, max: Int, field: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw ReturnsError.invalidInput(field: field)
        }
        return try require(trimmed, max: max, field: field)
    }

    static func digits(_ value: String, max: Int, field: String) throws -> String {
        guard value.allSatisfy({ ("0"..."9").contains($0) }) else { throw ReturnsError.invalidInput(field: field) }
        return try require(value, max: max, field: field)
    }

    static func pathSegment(_ value: String) throws -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~=")
        guard !["", ".", ".."].contains(value),
              let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed)
        else { throw ReturnsError.invalidInput(field: "reference") }
        return encoded
    }
}

struct LookupBody: Encodable { let order: String; let emailOrPhone: String }
struct StartBody: Encodable { let localeCode: String?; let fallbackCountryCode: String? }
struct OrderAnswersBody: Encodable { let revision: String; let answers: [Answer] }
struct UnitBody: Encodable { let revision: String; let unitRef: String }
struct ReasonBody: Encodable { let revision: String; let reasonId: String; let note: String? }
struct ItemAnswersBody: Encodable { let revision: String; let stage: Int; let method: String?; let answers: [Answer] }
struct SelectionBody: Encodable { let revision: String; let method: String; let variantId: String? }
struct RemoveBody: Encodable { let revision: String; let reference: String }
struct ShippingBody: Encodable {
    let revision: String
    let addressFingerprint: String?
    let fromAddress: AddressCorrection?
}
struct QuoteBody: Encodable {
    let revision: String
    let shippingMethodId: String
    let exchangeShipping: String?
    let contact: Contact?
    let replacementAddress: ReplacementAddress?
    let useReturnAddress: Bool?
}
struct SubmitBody: Encodable {
    let revision: String
    let quoteFingerprint: String
    let shippingMethodId: String
    let exchangeShipping: String?
    let confirmAddress: Bool?
}
struct CancelBody: Encodable { let revision: String }

struct ConfigurationEnvelope: Decodable { let configuration: StoreConfiguration }
struct SessionEnvelope: Decodable { let token: String; let expiresAt: Date }
struct LookupEnvelope: Decodable {
    struct Order: Decodable { let name: String }

    let session: SessionEnvelope
    let order: Order
    let conflict: String?
    let `return`: Return?
}
struct StartEnvelope: Decodable { let session: SessionEnvelope; let `return`: Return }
