import Foundation

enum NativeAccountVaultError: Error, Equatable {
    case corrupt, storage, busy, stale, unavailable, legacyFirst, recoveryRequired, wrongOwner
}

struct NativeAccountVaultSlot: Codable, Equatable, Hashable {
    let owner: Int64
    let uuid: UUID
}

struct NativeAccountVaultJournal: Codable, Equatable {
    enum Kind: String, Codable { case add, migrate }
    let kind: Kind
    let slot: NativeAccountVaultSlot
}

/// Only metadata: never a token, phone, message, or Keychain plaintext.
struct NativeAccountVaultRegistry: Codable, Equatable {
    let schema: Int
    var revision: Int64
    var legacyRetired: Bool
    var slots: [NativeAccountVaultSlot]
    var journal: NativeAccountVaultJournal?

    static let maxAccounts = 64
    static func empty(retired: Bool) -> Self {
        Self(schema:1,revision:0,legacyRetired:retired,slots:[],journal:nil)
    }

    private func validate() throws {
        guard schema == 1, revision >= 0, slots.count <= Self.maxAccounts,
              slots.allSatisfy({ $0.owner > 0 }),
              slots.map(\.owner) == slots.map(\.owner).sorted(),
              Set(slots.map(\.owner)).count == slots.count,
              Set(slots.map(\.uuid)).count == slots.count,
              legacyRetired || slots.isEmpty else { throw NativeAccountVaultError.corrupt }
        if let journal {
            guard journal.slot.owner > 0, slots.count < Self.maxAccounts,
                  !slots.contains(where:{ $0.owner == journal.slot.owner || $0.uuid == journal.slot.uuid })
            else { throw NativeAccountVaultError.corrupt }
            switch journal.kind {
            case .add: guard legacyRetired else { throw NativeAccountVaultError.corrupt }
            case .migrate: guard !legacyRetired, slots.isEmpty else { throw NativeAccountVaultError.corrupt }
            }
        }
    }

    func bytes() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= 64 * 1024 else { throw NativeAccountVaultError.corrupt }
        let value: Self
        do { value = try JSONDecoder().decode(Self.self,from:data) }
        catch { throw NativeAccountVaultError.corrupt }
        // The new schema has no legacy loosely-parsed aliases. Requiring the
        // canonical bytes also rejects unknown/duplicate fields, lossy numeric
        // conversion and injected credential fields instead of ignoring them.
        guard try value.bytes() == data else { throw NativeAccountVaultError.corrupt }
        return value
    }

    mutating func advance() throws {
        guard revision < Int64.max else { throw NativeAccountVaultError.corrupt }
        revision += 1
    }
}

enum NativeAccountVaultChoice: Hashable {
    case legacy
    case account(NativeAccountVaultSlot)
}

enum NativeAccountVaultChoiceState: Equatable { case available, denied, missingCredential }
struct NativeAccountVaultListedChoice: Equatable {
    let choice: NativeAccountVaultChoice
    let state: NativeAccountVaultChoiceState
}
struct NativeAccountVaultChooser: Equatable {
    let choices: [NativeAccountVaultListedChoice]
    let legacyCleanupNeeded: Bool
}

/// Secret only in a protected slot or a transient transport parameter.
/// Never put this in registry, chooser, leases, UserDefaults or telemetry.
struct NativeAccountVaultProtectedToken: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let owner: Int64
    let secret: String
    var description: String { "NativeAccountVaultProtectedToken(<redacted>)" }
    var debugDescription: String { description }

    static func validSecret(_ secret: String) -> Bool {
        !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            secret.utf8.count <= 64 * 1024
    }

    private static let maximumRecordBytes = 400 * 1024

    private struct WireRecord: Codable {
        let version: Int
        let slot: UUID
        let owner: Int64
        let secret: String
    }

    // The protected payload itself binds both owner and slot. Copying an old
    // slot's record into a different item cannot revive even the same owner.
    func bytes(for slot: UUID) throws -> Data {
        guard owner > 0, Self.validSecret(secret) else { throw NativeAccountVaultError.corrupt }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes: Data
        do { bytes = try encoder.encode(WireRecord(version: 1, slot: slot, owner: owner, secret: secret)) }
        catch { throw NativeAccountVaultError.corrupt }
        guard bytes.count <= Self.maximumRecordBytes else { throw NativeAccountVaultError.corrupt }
        return bytes
    }

    static func decode(_ data: Data, for slot: UUID) throws -> Self {
        guard !data.isEmpty, data.count <= Self.maximumRecordBytes else { throw NativeAccountVaultError.corrupt }
        let decoded: WireRecord
        do { decoded = try JSONDecoder().decode(WireRecord.self, from: data) }
        catch { throw NativeAccountVaultError.corrupt }
        guard decoded.version == 1, decoded.slot == slot else { throw NativeAccountVaultError.corrupt }
        let record = Self(owner: decoded.owner, secret: decoded.secret)
        guard try record.bytes(for: slot) == data else { throw NativeAccountVaultError.corrupt }
        return record
    }
}

@MainActor
protocol NativeAccountVaultStorage: AnyObject {
    // nil means precise "item not found", NEVER locked/corrupt/read denied.
    func registryData() throws -> Data?
    func replaceRegistry(expected: Data?, with data: Data) throws

    // Existence checks must not read another account's credential bytes.
    func tokenExists(_ uuid: UUID) throws -> Bool
    func token(_ uuid: UUID) throws -> NativeAccountVaultProtectedToken?
    func insertToken(_ uuid: UUID, _ token: NativeAccountVaultProtectedToken) throws
    func replaceToken(_ uuid: UUID, expected: NativeAccountVaultProtectedToken, with token: NativeAccountVaultProtectedToken) throws
    func eraseToken(_ uuid: UUID) throws

    func legacyExists() throws -> Bool
    func legacyToken() throws -> String?
    func eraseLegacy() throws

    // Independent per-slot fail-closed barrier. A production adapter must not
    // derive a path from arbitrary user text, or follow symlinks.
    func blocked(_ choice: NativeAccountVaultChoice) throws -> Bool
    func block(_ choice: NativeAccountVaultChoice) throws
    func unblock(_ choice: NativeAccountVaultChoice) throws
}

/// Single-writer protected storage transaction engine. This component is not
/// activated by MaxSession yet. Use exactly one instance for the installation
/// and retire all legacy direct token writers before integration. No await or
/// transport access occurs inside a transaction. The caller must enforce live
/// correlated login proof, account-switch UI/socket invalidation and scope checks.
@MainActor
final class NativeAccountVault {
    struct Lease: Equatable {
        fileprivate let nonce: UUID
        let choice: NativeAccountVaultChoice?
    }

    struct CommitResult {
        let scope: AccountScopePolicy.Scope
        let slot: NativeAccountVaultSlot
        let legacyCleanupPending: Bool
    }

    enum ForgetResult: Equatable { case erased, cleanupPending, blockedNotErased, notDurable }

    private struct Snapshot {
        let raw: Data?
        let registry: NativeAccountVaultRegistry
    }

    private struct Context {
        let lease: Lease
        let attempt: AccountScopePolicy.Attempt
        let snapshot: Snapshot
    }

    private let storage: NativeAccountVaultStorage
    private var policy: AccountScopePolicy?
    private var pending: Context?
    private var processDenials = Set<NativeAccountVaultChoice>()
    private(set) var active: AccountScopePolicy.Scope?
    private(set) var activeSlot: NativeAccountVaultSlot?

    func deactivate() {
        policy?.deactivate()
        pending = nil
        active = nil
        activeSlot = nil
    }

    func admits(_ scope: AccountScopePolicy.Scope, slot: NativeAccountVaultSlot) -> Bool {
        activeSlot == slot && active == scope && policy?.admitsNetwork(scope) == true
    }

    init(storage: NativeAccountVaultStorage) { self.storage = storage }

    private func read() throws -> Snapshot {
        if let data = try storage.registryData() {
            return Snapshot(raw:data,registry:try NativeAccountVaultRegistry.decode(data))
        }
        let legacy = try storage.legacyExists()
        let denied = try storage.blocked(.legacy)
        return Snapshot(raw:nil,registry:.empty(retired:!legacy && !denied))
    }

    private func write(_ registry: NativeAccountVaultRegistry, replacing old: Snapshot) throws -> Snapshot {
        let data = try registry.bytes()
        try storage.replaceRegistry(expected:old.raw,with:data)
        guard try storage.registryData() == data else { throw NativeAccountVaultError.storage }
        return Snapshot(raw:data,registry:registry)
    }

    private func state(_ choice: NativeAccountVaultChoice) throws -> NativeAccountVaultChoiceState {
        if processDenials.contains(choice) { return .denied }
        if try storage.blocked(choice) { return .denied }
        let exists: Bool
        switch choice {
        case .legacy: exists = try storage.legacyExists()
        case .account(let slot): exists = try storage.tokenExists(slot.uuid)
        }
        return exists ? .available : .missingCredential
    }

    func choices() throws -> NativeAccountVaultChooser {
        let current = try read().registry
        guard current.journal == nil else { throw NativeAccountVaultError.recoveryRequired }
        if !current.legacyRetired {
            return NativeAccountVaultChooser(choices:[NativeAccountVaultListedChoice(choice:.legacy,state:try state(.legacy))],
                                 legacyCleanupNeeded:false)
        }
        return NativeAccountVaultChooser(choices:try current.slots.map {
            let choice = NativeAccountVaultChoice.account($0)
            return NativeAccountVaultListedChoice(choice:choice,state:try state(choice))
        },legacyCleanupNeeded:try storage.legacyExists())
    }

    /// The UI must hide old scoped views/close transport synchronously BEFORE
    /// beginning. The returned lease deliberately contains no credential.
    func begin(_ choice: NativeAccountVaultChoice?) throws -> Lease {
        guard pending == nil else { throw NativeAccountVaultError.busy }
        deactivate()
        let snapshot = try read()
        guard snapshot.registry.journal == nil else { throw NativeAccountVaultError.recoveryRequired }
        let kind: AccountScopePolicy.LoginKind
        switch choice {
        case .legacy?:
            guard !snapshot.registry.legacyRetired, try state(.legacy) == .available else {
                throw NativeAccountVaultError.unavailable
            }
            kind = .migrateLegacy
        case .account(let slot)?:
            guard snapshot.registry.slots.contains(slot), try state(.account(slot)) == .available else {
                throw NativeAccountVaultError.unavailable
            }
            kind = .resume(expectedAccountID:slot.owner)
        case nil:
            guard snapshot.registry.legacyRetired else { throw NativeAccountVaultError.legacyFirst }
            guard snapshot.registry.slots.count < NativeAccountVaultRegistry.maxAccounts else { throw NativeAccountVaultError.unavailable }
            kind = .add
        }
        guard var next = AccountScopePolicy(knownAccounts:Set(snapshot.registry.slots.map(\.owner))),
              let attempt = next.begin(kind) else { throw NativeAccountVaultError.corrupt }
        let lease = Lease(nonce:UUID(),choice:choice)
        policy = next
        pending = Context(lease:lease,attempt:attempt,snapshot:snapshot)
        return lease
    }

    private func context(_ lease: Lease) throws -> Context {
        guard let pending, pending.lease == lease,
              try storage.registryData() == pending.snapshot.raw else { throw NativeAccountVaultError.stale }
        return pending
    }

    /// The caller uses this once for the exact saved login. Never load other
    /// token slots while listing/selecting or retain this value in UI state.
    func resumeSecret(_ lease: Lease) throws -> String? {
        _ = try context(lease)
        guard let choice = lease.choice else { return nil } // explicit add
        guard try state(choice) == .available else { throw NativeAccountVaultError.unavailable }
        switch choice {
        case .legacy:
            guard let token = try storage.legacyToken(), NativeAccountVaultProtectedToken.validSecret(token) else {
                throw NativeAccountVaultError.unavailable
            }
            return token
        case .account(let slot):
            guard let token = try storage.token(slot.uuid), token.owner == slot.owner,
                  NativeAccountVaultProtectedToken.validSecret(token.secret) else { throw NativeAccountVaultError.wrongOwner }
            return token.secret
        }
    }

    func cancel(_ lease: Lease) {
        guard pending?.lease == lease else { return }
        if let pending { policy?.fail(pending.attempt) }
        pending = nil; active = nil; activeSlot = nil
    }

    private func live(_ lease: Lease, _ current: () -> Bool) -> Bool {
        pending?.lease == lease && current() && pending?.lease == lease
    }

    /// Called only with the verified correlated op19 owner/token. The storage
    /// lease is not an authentication proof. The adapter supplies the live
    /// scope check before storage writes and after suspension/verification.
    func commit(_ lease: Lease, verifiedOwner: Int64, token: String,
                current: () -> Bool) throws -> CommitResult {
        guard pending?.lease == lease else { throw NativeAccountVaultError.stale }
        do {
            let ctx = try context(lease)
            guard live(lease, current), NativeAccountVaultProtectedToken.validSecret(token),
                  var identity = policy else { throw NativeAccountVaultError.stale }
            guard let verified = identity.validate(ctx.attempt,serverAccountID:verifiedOwner),
                  identity.tokenTarget(for:verified) == verifiedOwner else { throw NativeAccountVaultError.wrongOwner }
            policy = identity
            let record = NativeAccountVaultProtectedToken(owner:verifiedOwner,secret:token)
            var cleanup = false
            let committedSlot: NativeAccountVaultSlot
            if case .account(let slot)? = lease.choice {
                guard slot.owner == verifiedOwner, try state(.account(slot)) == .available,
                      let previous = try storage.token(slot.uuid), previous.owner == slot.owner,
                      NativeAccountVaultProtectedToken.validSecret(previous.secret), live(lease, current)
                else { throw NativeAccountVaultError.wrongOwner }
                committedSlot = slot
                // Rotate only the exact existing owner slot. Atomic Keychain
                // record replacement cannot create a registry/owner mismatch.
                try storage.replaceToken(slot.uuid,expected:previous,with:record)
                guard try storage.token(slot.uuid) == record else { throw NativeAccountVaultError.storage }
            } else {
                let migrate = lease.choice == .legacy
                if migrate {
                    guard try state(.legacy) == .available else { throw NativeAccountVaultError.unavailable }
                }
                let slot = NativeAccountVaultSlot(owner:verifiedOwner,uuid:UUID())
                guard try !storage.tokenExists(slot.uuid), live(lease, current)
                else { throw NativeAccountVaultError.storage }
                committedSlot = slot
                var staged = ctx.snapshot.registry
                staged.journal = NativeAccountVaultJournal(kind:migrate ? .migrate : .add,slot:slot)
                try staged.advance()
                let journalSnapshot = try write(staged,replacing:ctx.snapshot)
                guard live(lease, current) else { throw NativeAccountVaultError.stale }
                try storage.insertToken(slot.uuid,record)
                guard try storage.token(slot.uuid) == record, live(lease, current) else { throw NativeAccountVaultError.storage }
                if migrate {
                    // A durable independent legacy barrier protects the old
                    // credential before the new registry pointer can commit.
                    try storage.block(.legacy)
                    guard try storage.blocked(.legacy), live(lease, current) else { throw NativeAccountVaultError.storage }
                }
                var committed = staged
                committed.journal = nil
                committed.legacyRetired = true
                committed.slots.append(slot)
                committed.slots.sort { $0.owner < $1.owner }
                try committed.advance()
                _ = try write(committed,replacing:journalSnapshot)
                guard live(lease, current) else { throw NativeAccountVaultError.stale }
                if migrate {
                    // Once the registry says retired, the old credential can
                    // never be a fallback, even if exact erasure fails.
                    do {
                        try storage.eraseLegacy()
                        cleanup = try storage.legacyExists()
                    } catch { cleanup = true }
                }
            }
            guard live(lease, current), let scope = identity.activate(verified,persistedAccountID:verifiedOwner) else {
                throw NativeAccountVaultError.stale
            }
            policy = identity
            active = scope
            activeSlot = committedSlot
            pending = nil
            return CommitResult(scope:scope,slot:committedSlot,legacyCleanupPending:cleanup)
        } catch {
            // An ambiguous commit may have completed an owner-bound durable
            // write. Never auto-activate or delete a previously saved account
            // by guess. The restart/chooser reads the authoritative registry.
            cancel(lease)
            throw error
        }
    }

    /// On launch, a still-journaled slot was never committed to the account
    /// index. Delete only that exact orphan before removing the journal. If
    /// migration temporarily blocked legacy, unwind it only with this journal
    /// proving that the retirement commit never completed.
    func recoverPending() throws {
        guard pending == nil else { throw NativeAccountVaultError.busy }
        deactivate()
        let current = try read()
        guard let journal = current.registry.journal else { return }
        // Never erase a slot whose protected owner disagrees with its journal.
        if let staged = try storage.token(journal.slot.uuid), staged.owner != journal.slot.owner {
            throw NativeAccountVaultError.wrongOwner
        }
        try storage.eraseToken(journal.slot.uuid)
        guard try !storage.tokenExists(journal.slot.uuid) else { throw NativeAccountVaultError.recoveryRequired }
        if journal.kind == .migrate, try storage.blocked(.legacy) {
            try storage.unblock(.legacy)
            guard try !storage.blocked(.legacy) else { throw NativeAccountVaultError.recoveryRequired }
        }
        var registry = current.registry
        registry.journal = nil
        try registry.advance()
        _ = try write(registry,replacing:current)
    }

    /// Cleanup of an already retired, nonselectable old credential. Does not
    /// unblock legacy or touch any account slot.
    func cleanupRetiredLegacy() throws {
        guard pending == nil else { throw NativeAccountVaultError.busy }
        let snapshot = try read()
        guard snapshot.registry.legacyRetired, snapshot.registry.journal == nil,
              snapshot.raw != nil else { throw NativeAccountVaultError.stale }
        try storage.block(.legacy)
        guard try storage.blocked(.legacy) else { throw NativeAccountVaultError.storage }
        try storage.eraseLegacy()
        guard try !storage.legacyExists() else { throw NativeAccountVaultError.storage }
    }

    /// UI confirmation must specify this exact previously listed choice. Hides
    /// local content immediately. No implicit selection of another account.
    func forget(_ choice: NativeAccountVaultChoice) throws -> ForgetResult {
        guard pending == nil else { throw NativeAccountVaultError.busy }
        deactivate()
        let current = try read()
        guard current.registry.journal == nil else { throw NativeAccountVaultError.recoveryRequired }
        switch choice {
        case .legacy: guard !current.registry.legacyRetired else { throw NativeAccountVaultError.stale }
        case .account(let slot):
            guard current.registry.slots.contains(slot) else { throw NativeAccountVaultError.stale }
        }
        processDenials.insert(choice)
        // Deny the exact registry slot before reading its possibly unavailable
        // protected token. If ownership cannot be checked, denial is still
        // useful and independent; never erase an unverified/mismatched record.
        do { try storage.block(choice) } catch {}
        // A write can return an ambiguous failure after taking effect. Claim
        // durable denial only if the independent marker can be read back.
        let barrier = (try? storage.blocked(choice)) == true
        do {
            switch choice {
            case .legacy:
                try storage.eraseLegacy()
                guard try !storage.legacyExists() else { throw NativeAccountVaultError.storage }
            case .account(let slot):
                if let record = try storage.token(slot.uuid), record.owner != slot.owner {
                    throw NativeAccountVaultError.wrongOwner
                }
                try storage.eraseToken(slot.uuid)
                guard try !storage.tokenExists(slot.uuid) else { throw NativeAccountVaultError.storage }
            }
            var registry = current.registry
            switch choice {
            case .legacy: registry.legacyRetired = true
            case .account(let slot): registry.slots.removeAll { $0 == slot }
            }
            try registry.advance()
            _ = try write(registry,replacing:current)
        } catch {
            return barrier ? .blockedNotErased : .notDurable
        }
        // A retired legacy marker remains blocked to prevent fallback. Other
        // exact deleted slot barriers can be cleaned only after registry commit.
        processDenials.remove(choice)
        if case .account = choice {
            do { try storage.unblock(choice) } catch { return .cleanupPending }
        }
        return .erased
    }
}
