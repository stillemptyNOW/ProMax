# Local whole-app protection B15 (native verification pending)

Optional installation-level device-owner authentication protects every account.
Settings > Подтверждения enables/disables only after a fresh `LAContext`
`.deviceOwnerAuthentication` prompt (Face ID, Touch ID or iPhone passcode).
No app PIN, reusable result, account ID, or biometric data is persisted. An
isolated non-synchronized Keychain record uses WhenUnlockedThisDeviceOnly,
canonical service/account/accessibility, exact byte decode and read-back.
An App Support zero-byte installation marker is created exclusively without
following links, file-synced before any configuration write, directory-synced
where supported (EINVAL/ENOTSUP means unsupported), and read back. It stays
after explicit disable, logout and repair. If a valid existing Keychain record
predates the marker, the marker must be established before exposing its state.
Missing Keychain + present marker is unknown/locked (including a re-signing
namespace change while app data survive). Only absence of both witnesses is a
clean default. This is a local access gate, not protection against arbitrary
sandbox tampering, or a hardware power-cut durability guarantee on filesystems
that cannot sync directory metadata. If reinstall removes both app data and
access to the old Keychain namespace, the app cannot distinguish it from a
new install; it cannot protect old data not present in the new sandbox.

Unknown/failed storage presents an opaque recovery shell, never protected
content. Explicit repair requires device-owner authentication and restores
**enabled**, never silently disables protection; its read-back must succeed
before granting access. Disabling remains a separate explicit authenticated
settings action. If the device has no usable biometrics/passcode, restore a
device passcode in system Settings and retry; no in-app bypass.

The root checks admission before creating tabs or Access view. Scope separates
unauthenticated Access, authenticated positive owner/generation, and ready but
not yet verified connection. Even with protection disabled, an unverified
ready state cannot display stale tabs. With protection enabled, a fresh device
owner grant to unverified-ready may only show an opaque retry-connection shell;
it cannot grant Access or authenticated tabs. On reconnect/login verified scope
changes relock as documented. A retry in the shell verifies availability again
at execution; stale grants do not authorize a new connection. Background revokes
grant and pending authentication. Existing opaque UIKit app-switcher cover stays
until the current branch is admitted or the lock shell is the safe branch.
The system auth sheet can make the scene inactive; no approval is consumed
until UIKit is active and policy/SwiftUI active. Both activation orderings are
handled. Scope/background change cancels the exact LAContext and ticket.

Existing DEBUG simulator fixtures bypass the production protection and do not
call LA or Keychain. No per-chat lock enabled; no claims about OS notification
previews, active screenshots, recordings, encryption, or CallKit display names.
Native Apple build, real device passcode/FaceID/TouchID, root accessibility and
pixels (including an old presented sheet during relock), task switching,
multi-scene, and OS prompt cancellation/recovery are mandatory before claiming
native verified security. In integration with the new call coordinator, keep
its presentation gate inside the admitted subtree; its lifecycle/retirement
reconciliation may remain outside so revoked calls retire, but never attach
caller UI outside root admission. Existing CallKit system UI/notifications are
separate surfaces that this app lock does not conceal. No live verification.
