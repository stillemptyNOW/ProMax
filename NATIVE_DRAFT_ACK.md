# Native iOS composer: delayed ACK regression

Runtime patch targeting cloud integration base 5fbbbbe3eeef8aa42b21e4427839935f1e2696af. The two shared iOS source blobs match local UI commit aaac203fa05e72a412d153ccdcb8896b5013be9d. The previous Flutter and local ProMax forwarding work are not included. MaxSession and MaxConversation actually use the ledger; no additional UI redesign is intended.

## Behavior

- One session owns the text, reply, formatting, quiet flag and schedule for each authenticated account/chat. A new conversation view uses the existing draft and pending send instead of reloading and independently submitting it.
- A claim captures an immutable send snapshot synchronously before creating a task. A second tap or even a second invocation of the same captured submission never starts another request.
- A valid correlated op64 response updates history. Explicit errors and contradictory chat/CID/sender identities fail closed. Regular sends require a valid own server row with positive canonical ID and bounded server time; scheduled sends require the exact requested time, not merely a positive timestamp. A queued transport task rechecks its socket, generation and outstanding request immediately before sending. The exact current claim can clear the draft only if its revision is still current. Before deleting the scoped Keychain entry, the persisted text is compared too; different stored content is preserved.
- A timeout, disconnect or incomplete receipt does not prove delivery or non-delivery. A pending attempt is retained as unconfirmed across reconnects; nothing is automatically resent. The warning allows either a consciously confirmed send or unlocking future submissions after checking history. Unlocking alone does not send anything or delete the current text.
- Login/sync and timer callbacks reject stale transport generations. On intentional logout or owner replacement, in-memory composer state is discarded; other accounts' Keychain draft records are never read or overwritten by old tasks. This does not change the existing policy for retaining locally stored drafts at logout.
- A never-started claim is released on disconnect. An already-started claim is uncertain. New text can be edited while an older send is in flight.
- Explicit limits: no durable outbox, wire/server idempotency guarantee, or crash/relaunch reconciliation. The persisted draft text survives app restarts, but in-flight markers/options are session-memory-only. Do not equate this patch with guaranteed delivery on unreliable networks.

## Verify

NativeDraftSendLedgerTests drives the real ledger via held receipts; NativeDraftSendSessionFixtureTests uses the real DEBUG request boundary to hold a submitted opcode-64 response while a view-equivalent room reopens or accounts change. No real user, Keychain, notification or server is used by these scenarios.

On a Mac with the project's packages:

    xcodegen generate
    xcodebuild -scheme ProMax -configuration Debug \
      -destination 'platform=iOS Simulator,id=<BOOTED_SIMULATOR_UDID>' \
      -only-testing:ProMaxTests/NativeDraftSendLedgerTests \
      -only-testing:ProMaxTests/NativeDraftSendSessionFixtureTests test

Then verify the real UI on an approved disposable test account/device: send text A, navigate back, reopen, try to send a second time, enter draft B before acknowledgement. Confirm the receiving account sees exactly one A, B and its chosen options remain in the composer, and B can be sent after ACK. Repeat with connectivity interrupted after the write; reconnection must not auto-send. Verify the warning, explicit retry/clear-warning action, scheduled submission, logout/login account separation, and Keychain persistence on actual iOS. Use an injected delay on simulator for reproducibility; do not log message text, keys, phone numbers or tokens. No production-account automated tests.

Cloud verification uses official Swift Linux and a safety-contained extraction of exact native fixture-side function bodies. That is not a full Apple framework/iOS build; CI on macOS and real device verification are still required.
