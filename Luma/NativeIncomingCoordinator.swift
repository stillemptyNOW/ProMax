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

// One lifetime owner per real notification and system call. No socket/media
// is constructed unless the inbox consumes its exact authenticated invite.
@MainActor final class NativeIncomingCoordinator: ObservableObject {
    struct Presented: Identifiable {
        let id: UUID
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

    func reconcile(_ session: MaxSession, noticeID: UUID?) async {
        guard let noticeID, let call = session.callInbox.current, call.noticeID == noticeID else {
            unavailable = nil
            return
        }
        guard attempted != noticeID else { return }
        attempted = noticeID
        unavailable = nil
        if let prior = active {
            // New inbox identity has revoked the previous lease. The
            // coordinator retains only the current system/presentation owner.
            terminalObserver = nil
            prior.session.abort()
            active = nil
        }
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
        let candidate = Presented(id: noticeID, presentation: owner, session: direct)
        active = candidate
        terminalObserver = owner.$state.sink { [weak self,weak session] state in
            guard state.canDismiss else { return }
            Task { @MainActor in
                guard self?.active?.id == noticeID,
                      session?.callInbox.current?.noticeID == noticeID else { return }
                // A completed owned call must not occupy the inbox forever.
                // Keep its ended screen available until explicitly dismissed.
                session?.callInbox.current = nil
            }
        }
        await owner.present()
        guard active?.id == noticeID else {
            direct.abort()
            return
        }
    }

    func dismiss(_ noticeID: UUID) {
        guard let owner = active, owner.id == noticeID,
              owner.presentation.state.canDismiss else { return }
        terminalObserver = nil
        active = nil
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

    var presentationBinding: Binding<Presented?> {
        let id = active?.id
        return Binding(get: { [weak self] in
            guard self?.active?.id == id else { return nil }
            return self?.active
        }, set: { [weak self] value in
            if value == nil, let id { self?.dismiss(id) }
        })
    }
}
