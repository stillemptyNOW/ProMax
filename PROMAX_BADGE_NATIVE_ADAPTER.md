# Independent ProMax badge native client (production disabled)

Exact current synthetic contract is `promax.badge.local-v1`, with P-256
challenge possession, independent pm_ IDs, bearer kept only in the client
lifetime, consent off by default, explicit independent recipient invitation and
recipient-bound redemption before lookup. No MAX account, device identity,
contacts or messages are read or sent. No arbitrary MAX lookup and no claim a
MAX user's identity maps to a ProMax identity. `max_mapping_verified=true` is
rejected. The returned fox may only be shown for the independently redeemed
ProMax identity. No UI or network endpoint is instantiated in production.

The actual HTTPS adapter uses an externally supplied independently approved
origin-to-audience table, exact HTTPS scheme/host/port/path, default OS TLS
validation, no redirects/cookies/cache, bounded request/streamed response,
strict schemas and canonical proof transcript. It refuses the local synthetic
audience for real network transport. No configured origin exists. HTTP authentication challenges other than ordinary
OS server-trust validation are explicitly cancelled. A deployed
server with reviewed origin-specific audience, TLS/ingress policy, operator and
consent approval, actual enrollment/recovery UI and independent relationship
management is mandatory. The existing hidden production badge toggle stays
hidden; DEBUG previews continue as before.

Session, scope, request and challenge nonces are separate. Connectivity callbacks
require the exact bound scope, and a cancelled mutation response invalidates only
its own current session. A stale or cancelled
response cannot grant a session or lease. Confirmed server consent is required;
local opt-out immediately hides. Remote mutation failures are uncertain, not
success, and are never automatically repeated. If opt-out/logout races an
in-flight mutation, local state is cleared and fresh explicit remote retry is
required. An ambiguous register may create an account with unknown ID; the
current API has no recovery endpoint, so do not auto-register a replacement.
Delete requires the matching live bearer and signed possession proof; caller
must explicitly confirm and destroy local key after confirmed server deletion.
Native identity storage and production enrollment UI are not wired here.

Verified offline against exact user-owned synthetic server package
7d1f09e357b7c8880fbe770b4e80fc7e06633fa87a9e201e1573dd63b1e55d44:
61/61 server tests and independently assembled in-process wire round-trip with
real synthetic ECDSA, replay, consent, invite/redeem, mapping=false, logout.
Seven Swift XCTest cases use injected transport and real ephemeral CryptoKit
key, not actual URLSession/Keychain; they were not run because no Swift or Apple
SDK is available. Syntax parser and Git checks only on native code. Real iOS
compile, Keychain and transport interoperability, deploy audit and all client
tests required. No network request, secret logging, or deployment performed.
