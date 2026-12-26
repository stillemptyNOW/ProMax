# Offline chat history integration

This component is an encrypted, bounded local **display cache**, not an archive, backup,
anti-delete feature, message queue or verified replacement for MAX history.

## Why this matters

Current iOS MaxSession.login() and Android MaxClient.login() clear local history on every
successful reconnect, even for the same verified account. While fetching pages, the conversation
can go blank. Their in-memory disconnect handling keeps existing messages until that reset, but
process death loses all of them. Android OfflineUiSnapshot is a test rendering fixture only.

OfflineHistoryStore is a new local store for each platform. It is not referenced by either
session yet. No UI or network endpoint has been enabled by this change.

## Store and limits

- AES-256-GCM using CryptoKit or Android Keystore/JCE, OS-generated random key/nonce,
  AAD binding format/version/account, and account ID checked again inside the ciphertext.
- Independent key identifiers and encrypted app-private file per account. iOS Keychain
  ThisDeviceOnly, WhenUnlocked and .complete file protection; app support subdirectory excluded
  from backup. Android noBackupFilesDir, Keystore, AtomicFile; reject while locked; API 35+
  uses unlocked-device-required keys. On older Android, local UI authentication remains a
  required gate. Do not equate this with biometric gating of every key operation or E2EE.
- Atomic writes; damaged/wrong-key cache throws without replacing it. Same-account serial IO
  only; staged writes must have strictly increasing savedAt values (epoch milliseconds).
  Never log payloads, key material, ciphertext or account-associated filenames.
- Bounded versioned binary layout (8 MiB plaintext, 512 rooms, 500 messages per room,
  64 KiB per text field, strict UTF-8/lengths/duplicate checks). Select recent rooms and rows
  explicitly rather than silently truncating on failure; show that older history may not be
  cached. Newer schema or corruption: fail closed and allow fresh network history without
  claiming the old cache loaded. Deliberate user-approved cache clear is a separate operation.
- Offline text/title/preview + timestamps, IDs and displayed quote only. No raw wire maps,
  attachment payloads, auth, drafts, outgoing or scheduled messages, keys, plugins or exports.
  Only cache normal received/server-confirmed visible messages. Exclude protected/locked,
  ephemeral, disappearing and E2EE rooms until their per-chat access/expiry policies are
  integrated. Do not use cached messages as inputs to edit/reply/react/forward/delete/send.

## Android: account-scoped history handles and deliberate clear

Use one long-lived `AccountScopePolicy` for the process. On the session actor, capture
`OfflineHistoryStore.open(context, policy, verifiedScope)` **before** queuing IO;
never admit a fresh scope from inside an old callback. A locally authenticated offline
epoch can read but cannot save. All handles for one account are invalidated on clear;
switch/logout invalidates the old policy scope. Check current scope, foreground state and
chat access again on the UI actor before displaying asynchronous results. Do not populate
this cache until those checks and exclusion of protected/expired rooms are integrated.

After explicit confirmation for the named account, clear on the IO executor via
`handle.purgeAfterConfirmation()`. This applies only to Android display history; it does
not touch other accounts, deleted-message archives, chats on MAX, or the login credential.
It removes the per-account AndroidKeyStore entry (without creating/loading the key),
the private encrypted file and both AtomicFile recovery variants. It does not claim
physical erasure of flash blocks. The store serializes purge with reads/writes. A private
non-backup marker blocks access on process restart after an incomplete clear.

- `CLEARED`: both key and files removed; old session handles cannot recreate them. Re-enable
  writes only for a newly verified online epoch and only with the user's cache preference.
- `RETRY_KEY`, `RETRY_FILES`, `RETRY_KEY_AND_FILES`, `RETRY_UNBLOCK`: do not present success.
  Keep cache unavailable and offer a retry. The marker remains when cleanup is incomplete.
- `BARRIER_UNAVAILABLE`: no destructive step was attempted. This process denies access,
  but if the marker could not be written, blocking after a restart is **not guaranteed**.
- A stale/foreign confirmation is rejected, not rebound to a different account. To support
  retry after logout, keep a dedicated, authenticated removal flow for that exact account.
  Do not silently drop its registry entry before cleanup completes.

JUnit covers races and process-restart logic with synthetic temp files. A real device test of
AndroidKeyStore, lock transitions and the eventual session/UI binding is still required.
This is not E2EE; this change does not enable a green badge or local deleted-message retention.

## Session adapter checklist (not yet implemented)

1. Use AccountScopePolicy's verified login and current Scope; on cold offline start, use
   only a protected, previously server-verified account registry after trusted local OS
   authentication. Never infer identity from cache filenames, account labels or last room.
2. On switch/logout, immediately deactivate scope and remove old account UI/navigation,
   lock state, pending callbacks and notifications; cancel old socket and unsaved task chains.
   New account cannot load old account file or inherit selected chat. On same-account
   reconnect, retain visible read-only in-memory rows until the matching account is verified.
3. On IO executor construct store with exact active positive account ID; capture scope/epoch.
   On load result recheck current scope and locked-chat policy before presentation.
   Unknown/mismatched account means no cache, no data leakage, and require login. Check
   account scope validity again before a queued save starts. Serial per-account saves; never
   write an empty interim sync or a detached snapshot from an old account epoch.
4. Preserve cached rows across partial/failed refresh. Map validated server-confirmed rooms
   and text into snapshot, then merge current-generation, authorized newer pages by (room,
   message ID). Track live edit/delete ordering; stale page must not resurrect removed rows.
   Do not infer access or deletion from a partial response. On authoritative leave, revoked
   membership, expiry or deletion, purge corresponding cache rows and previews. Suppress stale
   preview text until revalidated. If server protocol/order isn't known, do not persist
   the affected room as ordinary offline history. Revalidate access on reconnect.
5. Present a local freshness timestamp and offline label. Keep controls read-only; existing
   send requires READY, but cached data must not accidentally enable write actions after
   reconnect. Replace offline view when live data becomes authorized. No retries of old sends,
   read receipts, live calls, or notifications manufactured from cached rows.
6. Verify encrypted file recovery after interruption, unavailable key/device lock, stale
   save refusal, offline restart, account switch/race, missing membership, server delete/edit
   during sync, lost connection mid-page, and legacy upgrade. Tests use synthetic data only.
   Current tests cover codec bounds, duplicate IDs, wrong account/key, ciphertext modification,
   randomized encryption and partial-page preservation; not a device keystore/session test.

References: [Apple Keychain accessibility](https://developer.apple.com/documentation/security/ksecattraccessiblewhenunlockedthisdeviceonly),
[Apple AES.GCM](https://developer.apple.com/documentation/cryptokit/aes/gcm), [Android Keystore](https://developer.android.com/reference/android/security/keystore/KeyGenParameterSpec).
