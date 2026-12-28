import Foundation
import Combine
import SwiftUI

// Trusted deployment adapter must provide the authorized app-specific profile
// and exact approved origins for this authenticated connection. No default
// platform identity, URL allowlist, or invite-derived authorization exists.
struct NativeIncomingProviderPolicy {
    let scope: MaxCallInbox.Connection
    let profile: NativeVoiceClientInfo
    let origins: Set<NativeVoiceTLSOrigin>
    let relayOnly: Bool
}

@MainActor protocol NativeIncomingProvider {
    func policy(for scope: MaxCallInbox.Connection) -> NativeIncomingProviderPolicy?
}

@MainActor enum NativeIncomingAdmission {
    static func policy(provider: (any NativeIncomingProvider)?,
                       scope: MaxCallInbox.Connection?) -> NativeIncomingProviderPolicy? {
        guard let scope, let policy = provider?.policy(for: scope),
              policy.scope == scope, !policy.origins.isEmpty else { return nil }
        return policy
    }
}

struct NativeIncomingRoute: Equatable {
    let scope: MaxCallInbox.Connection?
    let noticeID: UUID?

    // Retain a same-connection ended screen with no visible inbox notice.
    // Never retain an old identity across a different authenticated scope.
    func retains(ownerScope: MaxCallInbox.Connection, ownerID: UUID, ended: Bool) -> Bool {
        guard scope == ownerScope else { return false }
        if let noticeID { return noticeID == ownerID }
        return ended
    }
}

// One lifetime owner per real notification and system call. No socket/media
// is constructed unless the inbox consumes its exact authenticated invite.
@MainActor final class NativeIncomingCoordinator: ObservableObject {
    struct Presented: Identifiable {
        let id: UUID
        let scope: MaxCallInbox.Connection
        let presentation: NativeCallPresentation
        let session: NativeVoiceDirectCallSession
    }
    @Published private(set) var active: Presented?
    @Published private(set) var unavailable: UUID?
    private var attempted: UUID?
    private var terminalObserver: AnyCancellable?
    private let provider: (any NativeIncomingProvider)?

    // Production has no independently verified native provider yet.
    init(provider: (any NativeIncomingProvider)? = nil) {
        self.provider = provider
    }

    func reconcile(_ session: MaxSession, route: NativeIncomingRoute) async {
        guard session.incomingCallRoute == route else { return }
        if let prior = active {
            // CallKit's terminal callback can be deferred by inbox
            // revocation. Read the actual media session phase, not lagging
            // presentation state, when deciding whether to retain the screen.
            let ended: Bool
            if case .ended = prior.session.phase { ended = true } else { ended = false }
            if !route.retains(ownerScope: prior.scope, ownerID: prior.id, ended: ended) {
                retireActive(prior)
            }
        }
        guard let noticeID = route.noticeID, let call = session.callInbox.current,
              call.noticeID == noticeID else {
            unavailable = nil
            return
        }
        guard attempted != noticeID else { return }
        attempted = noticeID
        unavailable = nil
        guard let policy = NativeIncomingAdmission.policy(provider: provider,
                     scope: session.incomingCallScope(noticeID: noticeID)) else {
            unavailable = noticeID
            return
        }
        let bootstrap: NativeVoiceDirectBootstrap
        do {
            bootstrap = try session.takeIncomingVoiceForNotice(noticeID, policy: policy)
        } catch {
            unavailable = noticeID
            return
        }
        let direct = NativeVoiceDirectCallSession(bootstrap: bootstrap,
                            signal: NativeVoiceSocket(), media: NativeVoiceWebRTCMedia())
        let owner = NativeCallPresentation(kit: NativeVoiceCallKit(), session: direct,
                     verifiedDisplayName: session.names[call.caller], verifiedHandle: String(call.caller))
        let candidate = Presented(id: noticeID, scope: policy.scope, presentation: owner, session: direct)
        active = candidate
        terminalObserver = owner.$state.sink { [weak self,weak session] state in
            guard state.canDismiss else { return }
            Task { @MainActor in
                guard self?.active?.id == noticeID,
                      session?.incomingCallRoute.scope == policy.scope,
                      session?.callInbox.current?.noticeID == noticeID else { return }
                // A completed owned call must not occupy the inbox forever.
                // Keep its ended screen available until explicitly dismissed.
                session?.callInbox.current = nil
            }
        }
        await owner.present()
        guard active?.id == noticeID, session.incomingCallRoute.scope == policy.scope else {
            if active?.id == noticeID { retireActive(candidate) }
            else { owner.retire() }
            return
        }
    }

    private func retireActive(_ owner: Presented) {
        guard active?.id == owner.id else { return }
        terminalObserver = nil
        owner.presentation.retire()
        active = nil
    }

    func dismiss(_ noticeID: UUID) {
        guard let owner = active, owner.id == noticeID,
              owner.presentation.state.canDismiss else { return }
        retireActive(owner)
    }

    // Stale dismissal of an informational notice must not clear a successor.
    func unavailableBinding(_ session: MaxSession) -> Binding<MaxCallInvite?> {
        let id = unavailable
        return Binding(get: { [weak self,weak session] in
            guard let id, self?.unavailable == id,
                  let call = session?.callInbox.current, call.noticeID == id else { return nil }
            return call
        }, set: { [weak self,weak session] value in
            guard value == nil, let id, self?.unavailable == id,
                  session?.callInbox.current?.noticeID == id else { return }
            session?.callInbox.current = nil
            self?.unavailable = nil
        })
    }

    func presentationBinding(_ session: MaxSession) -> Binding<Presented?> {
        let id = active?.id
        return Binding(get: { [weak self,weak session] in
            guard let active = self?.active, active.id == id,
                  session?.incomingCallRoute.scope == active.scope else { return nil }
            return active
        }, set: { [weak self] value in
            if value == nil, let id { self?.dismiss(id) }
        })
    }
}
