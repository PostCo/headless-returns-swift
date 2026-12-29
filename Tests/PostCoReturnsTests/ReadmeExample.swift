import Foundation
import PostCoReturns

/// Refunds the first eligible item of an order and returns what to show the customer.
/// `confirm` shows the price and returns the customer's yes or no.
func refundFirstItem(
    client: ReturnsClient,
    order: String,
    contact: String,
    confirm: (Quote) async -> Bool
) async throws -> String {
    let found = try await client.lookUp(order: order, emailOrPhone: contact)
    let web = "Continue at \(client.returnCenterURL.absoluteString)"
    if found.hasWithdrawalConflict { return web }

    let session = found.session
    var draft = try await session.startReturn()
    var step = draft.nextStep

    if case .answerQuestions(stage: 1, _) = step {
        let asked = try await session.questions(for: draft)
        // Draw `asked.questions.inputs` and send what the customer picks.
        if !asked.questions.inputs.isEmpty { return web }
        let saved = try await session.answerQuestions([], for: asked.return)
        (draft, step) = (saved.return, saved.nextStep)
    }
    guard step == .chooseItems else { return web }

    var listed = try await session.items(in: draft)
    var foundUnit = listed.items.lines.lazy.filter(\.eligible).compactMap(\.units.first).first
    while foundUnit == nil, let page = listed.items.nextPage {
        listed = try await session.items(in: listed.return, page: page)
        foundUnit = listed.items.lines.lazy.filter(\.eligible).compactMap(\.units.first).first
    }
    guard let unit = foundUnit else { return "Nothing on this order can be returned" }
    let picked = try await session.selectItem(unitRef: unit.ref, in: listed.return)

    // Let the customer choose. This takes the first reason that needs no photo and no note.
    guard picked.nextStep == .chooseReason,
          let reason = picked.item.requirements.reasons.first(where: { $0.images == "none" && $0.note == "none" })
    else { return web }
    let reasoned = try await session.chooseReason(reason.id, itemID: picked.item.id, in: picked.return)

    guard reasoned.nextStep == .chooseResolution,
          reasoned.item.offers?.contains(where: { $0.resolution == .originalPaymentMethod }) == true
    else { return web }
    let chosen = try await session.chooseResolution(
        .originalPaymentMethod, itemID: picked.item.id, in: reasoned.return
    )
    guard chosen.selection.status == .saved else { return web }

    let shipping = try await session.shippingMethods(for: chosen.return)
    guard shipping.nextStep == .chooseShippingMethod,
          let method = shipping.shipping.methods?.first(where: { $0.requiredContactFields.isEmpty })
    else { return web }

    let priced = try await session.quote(for: shipping.return, shippingMethodID: method.id)
    guard case .submit(let pending) = priced.nextStep, let quote = priced.quote.quote,
          !pending.needsExchangeAddressConfirmation
    else { return web }
    // Show `balance`, `fees` and `payment`: money can be due later even when the balance is even.
    guard await confirm(quote) else { return "Not submitted" }

    let sent = try await session.submit(pending, for: priced.return, shippingMethodID: method.id)
    // A changed price comes back as `stale` with a new quote: show it before submitting again.
    guard sent.submission.isCommitted else { return web }
    let status = try await session.status(returnID: sent.return.id)
    return status.nextStep == .openReturnCenter(.payment) ? web : "Return submitted"
}

func makeReturnsClient() throws -> ReturnsClient {
    try ReturnsClient(
        apiURL: URL(string: "https://api.example.com")!,
        appKey: "pk_your_public_app_key",
        returnCenterURL: URL(string: "https://returns.example.com")!
    )
}
