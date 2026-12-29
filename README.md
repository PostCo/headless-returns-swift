# PostCoReturns

A Swift package for PostCo's Headless Returns API, for your iOS app. You draw the screens. PostCo decides
what the customer can do next, and the package tells you which step that is.

It uses your store's **public app key** (`pk_...`) and talks to PostCo from the phone, with no server of
yours in between. It needs iOS 15 or macOS 12, and depends only on Foundation.

## Developer preview

`0.1.0-preview.2` is a developer preview, and its Swift API may change. **Live API access is restricted.**
To call a real store you need a public app key and an API address from PostCo. You can read the code, build
it and run the [offline demonstration](#offline-demonstration) without them.

## Install

In Xcode, choose **File > Add Package Dependencies**, enter
`https://github.com/PostCo/headless-returns-swift` and pick the exact version `0.1.0-preview.2`. In
`Package.swift`:

```swift
.package(url: "https://github.com/PostCo/headless-returns-swift", exact: "0.1.0-preview.2")
// target dependency:
.product(name: "PostCoReturns", package: "headless-returns-swift")
```

## Offline demonstration

The tests run the client against made-up answers from a stubbed `URLProtocol`. They need no key, account or
PostCo server, and send no API requests. From a clone of this repository:

```sh
swift test --filter JourneyTests
```

[`JourneyTests`](Tests/PostCoReturnsTests/JourneyTests.swift) goes from order lookup to a submitted refund
and cancels it. It also covers an exchange that stops for payment in the web return center.
[`Fixtures.swift`](Tests/PostCoReturnsTests/Fixtures.swift) holds the synthetic answers. They show how the
package behaves, not what a particular store will answer.

## A refund, start to finish

Use the app key and API address PostCo gave you. Never put the secret server key in an app: the package
refuses any key that does not start with `pk_`.

```swift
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
```

Replace the two addresses and the key, then call `refundFirstItem` from a `Task`. It creates a real
pending return, so use a test order.

## Following the next step

Every answer has a `nextStep`. Use it in preference to `return.nextStep`: the saved return does not know
what was just refused or priced.

| `ReturnStep`                                | Call                                                                     |
| ------------------------------------------- | ------------------------------------------------------------------------ |
| `answerQuestions(stage: 1)`                 | `questions`, `answerQuestions`                                           |
| `answerQuestions(stage: 2...)`              | `answerItemQuestions`                                                    |
| `chooseItems`, `reviewItems`                | `items`, then `selectItem` or `removeChoice`                             |
| `finishItem`                                | `item`, then its `nextStep`                                              |
| `chooseReason`, `provideNote`               | `chooseReason`, with `note` when asked                                   |
| `chooseResolution`                          | `chooseResolution` with one of the item's `offers`                       |
| `saveResolution`                            | `chooseResolution` with the given resolution                             |
| `chooseReplacement`                         | `replacements`, then `chooseResolution(.sameProduct(variantID:))`        |
| `chooseShippingMethod`                      | `shippingMethods`, then `quote`                                          |
| `editReturnAddress`                         | `shippingMethods(for:correcting:)`                                       |
| `chooseExchangeShipping`                    | `quote` again with an `exchangeShipping` option from the last quote      |
| `reviewQuote`                               | `quote`                                                                  |
| `quoteWithReturnAddress`                    | `quote` with `replacement: .useReturnAddress`, after telling the customer |
| `submit`                                    | `submit`, after the customer says yes                                     |
| `reloadReturn`, `reloadItem`, `reloadItems` | `status`, `item` or `items`                                              |
| `viewStatus`                                | Show the return (`status`)                                               |
| `contactStore`                              | Offer your store's contact details                                       |
| `openReturnCenter`                          | Open `client.returnCenterURL`                                            |
| `unknown`                                   | Show the status and link to the web return center                        |

`openReturnCenter` carries the reason: card payment, bank details, photos, a store exchange, an EU
withdrawal, a detail the package cannot send, or PostCo asking for it.

**Required inputs come first.** When an answer asks for something the app cannot send, such as
`bank_account`, its `nextStep` is `openReturnCenter`, whatever the answer's `next_action` says. When
`submit` needs the customer to confirm the replacement address, `needsExchangeAddressConfirmation` is true
and `submit` refuses to send until you pass `confirmedExchangeAddress: true`.

**Refusals.** When an order cannot be returned at all, the error's `recovery` is `orderNotEligible` and
`reason` is `cancelled`, `payment_not_captured` or `not_fulfilled` when known. When items cannot be
returned, the quote, submission or shipping answer carries `messages`; show `messages.texts`. Printing
`messages`, a `Lookup`, a `Contact` or an address type shows nothing of what it holds.

**Shipping answers.** `unavailable` lists the methods that cannot be used, each with its `problems`. For an
exchange, `canEditReplacementAddress` says whether `quote` takes another replacement address, and
`replacementAddress` is where it goes when that differs from `fromAddress`.

**Check the status after submitting.** Call `status` after every submit, before you tell the customer that
nothing more is needed. An invoice can be due while the return only says `view_status`;
`ReturnStatus.nextStep` then answers `openReturnCenter(.payment)`. If `status` itself fails after a
committed submit, do not submit again: read the status later.

**Questions for one resolution.** `replacements` or `chooseResolution` can answer
`answerQuestions(stage: 4, method:)`. Draw that answer's `requiredInputs` and pass the method to
`answerItemQuestions`. Optional inputs never send the customer to the web; a required one the package does
not know does.

**Clearing a note.** Pass `note: ""` to `chooseReason`. Nil leaves the note out.

**Correcting an address.** Pass `addressFingerprint` from the shipping answer. `address2` is `.keep` (left
out), `.clear` (sent as `null`) or `.set`. Send `city` and `zip` as `""` when blank. Leave `province` nil
to keep the saved one.

## Errors and retries

Every failure is a `ReturnsError`. It holds no key, session token, order number or name, contact, address
or server message, though it can hold opaque return and item references. Successful answers do hold order
details, so do not log them. The package itself logs nothing. An `.api` failure has a `recovery` that says
what to do, including `wait(seconds:)` for a 429. On `stale_revision`, `currentReturn` gives the return's
reference, revision, state and next step; call `status` with that reference to get the full return.

The package never retries. If `writeMayHaveHappened` is true, call `status` before anything else. After a
submit, a `state` other than `draft` means it went through, and a `draft` with `awaitingPayment` is waiting
on a card, so do not submit it again. Any other draft was not submitted: follow its `nextStep`. The
exception is `startReturn`: it replaces the session token and the return id, so after a timeout call it
again on the same session, which reopens the draft. A session lasts 30 minutes; on `.lookUpAgain`, look
the order up again. Redirects are refused, so the key never follows one to another host.

## Limitations

Version 0.1 does not do these. Send the customer to the web return center:

- Card payment and bank transfer details.
- Reason photos, the fit step, a different product from the catalog, and exchanges in your online store.
- Gift returns, warranty claims, protection claims and EU withdrawals.
- Return history, editing a submitted return, tracking, labels and documents.

It also keeps nothing on disk, so an app restart means a new lookup, and draws no UI. It sends API
version `2027-01-01`. It never sends `X-Headless-Buyer-IP`: PostCo reads the address from the connection.

## Develop

```sh
swift build
swift test
xcodebuild -scheme PostCoReturns -destination 'generic/platform=iOS' build
```
