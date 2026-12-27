# Local biometric chat-lock adapter (not yet enabled)

The native iOS app already has a window snapshot cover. `ChatLockPolicy` and the
new `NativeChatBiometricGate` / `NativeChatLocalAuthentication` are a separate,
local-only foundation for authenticating before opening a locked chat. They are
not wired to the application's chat UI, do not encrypt messages, and are not an
E2EE feature. Do not advertise a live lock or write lock settings yet.

## Integration prerequisites

1. Add `INFOPLIST_KEY_NSFaceIDUsageDescription: Для разблокировки защищённых чатов ProMax на этом устройстве.` to the **app** target in `project.yml` (preserve
   the other current Info.plist keys). The provider refuses to evaluate without
   this description. Create a new `NativeChatLocalAuthentication()` only inside
   the factory for a user-initiated biometric unlock; never invoke from a
   synthetic screenshot fixture, startup, notification, or background task.
2. Bind connection to the current verified `MaxSession.chatListConnectionScope`
   (actual owner and socket generation), not a saved login, displayed user name,
   or a guessed account ID. On logout, socket revocation, switching, and new
   generation, synchronously call `selectConnection(nil/new)` before content or
   callbacks are admitted. Hide old routes before presenting another account.
3. Persistent settings are deliberately deferred. The current credential vault
   does not expose a live fully integrated lock-configuration storage contract.
   Add a strict, owner-bound, device-local protected Keychain record, with
   distinct missing vs unavailable/corrupt states and exact durable write/read
   verification. Pass that exact load ticket to `loadSucceeded` or `loadFailed`.
   Unknown settings must not be interpreted as an empty lock list. Require a
   separate *fresh* platform biometric confirmation for enable/disable, use
   `ChatLockPolicy.proposedLockSettings` and commit only after verified persistence.
4. Review **all** presentation paths first: chat list rows, list/remote search,
   archive, contact profile/open-chat navigation, deep links, attachment/forward
   pickers, reply/quoted content, notifications, app-switch cover, and any local
   offline cache/export. Until the binding is verified, keep the feature off.
   Locked/unknown previews must not be read, searched, or constructed (including
   accessibility data). A temporary grant authorizes only the currently open
   conversation. Keep push/local notification bodies generic. Loading/error UI
   is not an unlocked view. Do not log biometric or lock settings data.
5. Bind `open` and the `currentRoom` callback to the actual verified live room;
   the callback must recompute from live state, not return a captured older room.
   Use the route nonce. Close the exact route when it disappears or is replaced.
   Call scene changes synchronously, including background revocation; keep the
   existing opaque UIKit/root cover. `requestUnlock` can return an approval while
   a system Face ID sheet makes the scene inactive. Consume it only when active
   and the exact room is still current, then require `mayDisplayConversation`
   before constructing content. No successful callback automatically makes any
   content visible. The provider does not use a passcode fallback; unavailable,
   locked-out, denied, and cancelled attempts remain closed.

## Real-device acceptance (not done here)

- iPhone with permission allowed/denied; Face ID enrolled/disabled/locked out,
  Touch ID if available; missing `NSFaceIDUsageDescription` fails closed.
- Fresh explicit prompt only; cancel/system interruption; every attempt new;
  account or chat changes while Face ID sheet is open; reconnect same owner;
  background during pending/approved/unlocked state, then foreground requires
  reauthentication; no stale completion or unexpected passcode fallback.
- Device-local protected read/write and corruption/logout/account switch across
  processes; absent records distinguished from unavailable; no secret/token,
  photo, biometric payload or user message in diagnostics. Confirm local-only lock
  does not alter MAX or imply encryption at rest.
- Actual views and app-switcher pixels on hardware: no message/preview in UI,
  search, accessibility tree or app switcher before successful scoped unlock.
  This is not a guarantee of foreground screenshot/recording prevention.

The new XCTest fake explicitly allows a late callback even after cancellation to
exercise the admission barrier. No test invokes LocalAuthentication or Keychain.
Apple documentation: https://developer.apple.com/documentation/LocalAuthentication/LAContext and https://developer.apple.com/documentation/localauthentication/lapolicy/deviceownerauthenticationwithbiometrics/ .
