import SwiftUI

struct NativeTranscriptScrollScope: Equatable {
    let chat: Int
    let owner: Int
    let room: NativeDraftSendLedger.Room?
}

struct NativeTranscriptJump: Equatable {
    let scope: NativeTranscriptScrollScope
    let id = UUID()
}

typealias NativeTranscriptPolicy = NativeTranscriptAnchorPolicy<NativeTranscriptScrollScope, ConversationRowIdentity>
typealias NativeTranscriptSnapshot = NativeTranscriptPolicy.Snapshot

private struct LegacyTranscriptGeometry: Equatable {
    struct Part: Equatable {
        let snapshot: NativeTranscriptSnapshot
        let frame: CGRect
    }
    var content: Part?
    var viewport: Part?

    var measurement: NativeTranscriptPolicy.Measurement? {
        guard let content, let viewport, content.snapshot == viewport.snapshot else { return nil }
        return .init(snapshot: content.snapshot, contentBottom: content.frame.maxY,
                     visibleBottom: viewport.frame.maxY, viewportHeight: viewport.frame.height)
    }
}

private struct LegacyTranscriptGeometryKey: PreferenceKey {
    static var defaultValue: LegacyTranscriptGeometry { .init() }
    static func reduce(value: inout LegacyTranscriptGeometry, nextValue: () -> LegacyTranscriptGeometry) {
        let next = nextValue()
        if let content = next.content { value.content = content }
        if let viewport = next.viewport { value.viewport = viewport }
    }
}

extension View {
    /// Public native identity tracking retains a visible row across prepend
    /// and resize. Legacy measurements never intercept input.
    @ViewBuilder func nativeTranscriptTargets(snapshot: NativeTranscriptSnapshot) -> some View {
        if #available(iOS 18.0, *) {
            self.scrollTargetLayout()
        } else {
            self.scrollTargetLayout().background {
                GeometryReader { geometry in
                    Color.clear.preference(key: LegacyTranscriptGeometryKey.self,
                        value: .init(content: .init(snapshot: snapshot, frame: geometry.frame(in: .global))))
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

struct NativeTranscriptScroll: ViewModifier {
    let snapshot: NativeTranscriptSnapshot
    let request: NativeTranscriptJump?
    let proxy: ScrollViewProxy
    let currentSnapshot: () -> NativeTranscriptSnapshot
    @State private var policy = NativeTranscriptPolicy()
    @State private var visibleRow: ConversationRowIdentity?
    @State private var visibleScope: NativeTranscriptScrollScope?

    init(snapshot: NativeTranscriptSnapshot, request: NativeTranscriptJump?, proxy: ScrollViewProxy,
         currentSnapshot: @escaping () -> NativeTranscriptSnapshot) {
        self.snapshot = snapshot
        self.request = request
        self.proxy = proxy
        self.currentSnapshot = currentSnapshot
    }

    func body(content: Content) -> some View {
        configured(measured(content.scrollPosition(id: admittedVisibleRow, anchor: .top)))
    }

    private var admittedVisibleRow: Binding<ConversationRowIdentity?> {
        Binding(get: { visibleScope == snapshot.scope ? visibleRow : nil }, set: { value in
            guard currentSnapshot() == snapshot, policy.current == snapshot,
                  snapshot.admitted, visibleScope == snapshot.scope,
                  value.map({ $0.room == snapshot.scope.room }) ?? true else { return }
            visibleRow = value
        })
    }

    @ViewBuilder private func measured<V: View>(_ view: V) -> some View {
        if #available(iOS 18.0, *) {
            view
                .defaultScrollAnchor(.bottom, for: .alignment)
                .onScrollGeometryChange(for: NativeTranscriptPolicy.Measurement.self) { geometry in
                    .init(snapshot: snapshot, contentBottom: geometry.contentSize.height,
                          visibleBottom: geometry.visibleRect.maxY, viewportHeight: geometry.visibleRect.height)
                } action: { _, value in observe(value) }
        } else {
            // iOS 17 lacks separate default anchor roles. Do not retain the
            // old unconditional bottom-on-every-size-change anchor.
            view.background {
                GeometryReader { geometry in
                    let frame = geometry.frame(in: .global)
                    let top = geometry.safeAreaInsets.top
                    let bottom = geometry.safeAreaInsets.bottom
                    let viewport = CGRect(x: frame.minX, y: frame.minY + top, width: frame.width,
                                          height: max(0, frame.height - top - bottom))
                    Color.clear.preference(key: LegacyTranscriptGeometryKey.self,
                        value: .init(viewport: .init(snapshot: snapshot, frame: viewport)))
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
            .onPreferenceChange(LegacyTranscriptGeometryKey.self) {
                if let value = $0.measurement { observe(value) }
            }
        }
    }

    private func configured<V: View>(_ view: V) -> some View {
        view
            .onChange(of: snapshot, initial: true) { _, value in update(value) }
            .onChange(of: request) { _, value in
                if let value { jump(scope: value.scope) }
            }
            .overlay(alignment: .bottomTrailing) {
                if policy.current == snapshot && policy.offersJump {
                    Button { jump(scope: snapshot.scope) } label: {
                        Image(systemName: "arrow.down")
                            .font(.body.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .background(.regularMaterial, in: Circle())
                            .contentShape(Circle())
                    }.buttonStyle(.plain)
                     .accessibilityLabel("К последним сообщениям")
                     .accessibilityIdentifier("conversation-jump-latest")
                     .padding(.trailing, 12).padding(.bottom, 12)
                }
            }
    }

    private func update(_ value: NativeTranscriptSnapshot) {
        guard value == snapshot, currentSnapshot() == value else { return }
        var state = policy
        let target = state.update(value)
        if state != policy { policy = state }
        if value.admitted, visibleScope != value.scope {
            visibleScope = value.scope
            visibleRow = nil
        }
        scroll(to: target)
    }

    private func observe(_ value: NativeTranscriptPolicy.Measurement) {
        guard value.snapshot == snapshot, currentSnapshot() == snapshot, snapshot.admitted else { return }
        // Geometry may arrive before onChange for the same data transition.
        // First apply the data transition using the old measured intent.
        update(value.snapshot)
        var state = policy
        let target = state.observe(value)
        if state != policy { policy = state }
        scroll(to: target)
    }

    private func jump(scope: NativeTranscriptScrollScope) {
        guard scope == snapshot.scope, currentSnapshot() == snapshot, snapshot.admitted else { return }
        update(snapshot)
        var state = policy
        let target = state.jump(scope: scope)
        if state != policy { policy = state }
        scroll(to: target)
    }

    private func scroll(to target: ConversationRowIdentity?) {
        guard currentSnapshot() == snapshot, snapshot.admitted,
              let target, target == snapshot.latest, !snapshot.suspended else { return }
        proxy.scrollTo(target, anchor: .bottom)
    }
}
