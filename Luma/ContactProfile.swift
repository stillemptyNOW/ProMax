import SwiftUI

struct MaxContactMetadataRows: View {
    let id: Int
    let registeredAt: Date?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                UIPasteboard.general.string = String(id)
            } label: {
                HStack {
                    Text("ID MAX")
                    Spacer()
                    Text(String(id)).monospacedDigit()
                    Image(systemName: "doc.on.doc")
                }
                .foregroundStyle(.primary)
            }.accessibilityLabel("Скопировать ID MAX \(id)")
                .accessibilityIdentifier("profile-id-copy")
            if let registeredAt {
                let date = registeredAt.formatted(date:.numeric,time:.omitted)
                HStack(alignment:.firstTextBaseline,spacing:10) {
                    Text("Дата регистрации")
                        .fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:4)
                    Text(date).monospacedDigit().foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                }
                // Expose the real server date as a labelled, readable value.
                .accessibilityElement(children:.ignore)
                .accessibilityLabel(Text("Дата регистрации"))
                .accessibilityValue(Text(date))
                .accessibilityIdentifier("profile-registration-date")
            }
        }
    }
}

// The interpolation is pure and bounded; scroll offset never becomes identity data.
enum ContactHeroMotion {
    static func clamp(_ value:CGFloat) -> CGFloat {
        value.isFinite ? min(1,max(0,value)) : 0
    }

    static func expansion(expanded:Bool,drag:CGFloat,pull:CGFloat,instant:Bool) -> CGFloat {
        if instant { return expanded ? 1 : 0 }
        let base:CGFloat = expanded ? 1 : 0
        let direct = clamp(base + drag/150)
        return expanded ? direct : max(direct,clamp(pull/120))
    }

    static func settle(expanded:Bool,drag:CGFloat,predicted:CGFloat) -> Bool {
        let base:CGFloat = expanded ? 1 : 0
        let distance = drag*0.7 + predicted*0.3
        return clamp(base + distance/150) >= 0.5
    }

    static func titleVisibility(offset:CGFloat,headerHeight:CGFloat,instant:Bool) -> CGFloat {
        let visibility = clamp((-offset-52) / max(64,headerHeight-116))
        return instant ? (visibility >= 0.85 ? 1 : 0) : visibility
    }

    static func mix(_ a:CGFloat,_ b:CGFloat,_ progress:CGFloat) -> CGFloat {
        a + (b-a)*clamp(progress)
    }
}

private struct ContactHeroScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value:inout CGFloat,nextValue:() -> CGFloat) { value = nextValue() }
}
private struct ContactHeroHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value:inout CGFloat,nextValue:() -> CGFloat) { value = max(value,nextValue()) }
}
private struct ContactHeroDetailsHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value:inout CGFloat,nextValue:() -> CGFloat) { value = max(value,nextValue()) }
}

private struct ContactProfileActionLabel: View {
    @Environment(\.proMaxAppearance) private var appearance
    let title: String
    let icon: String
    var enabled = true
    var body: some View {
        VStack(spacing:3) {
            Image(systemName:icon).font(.system(size:18,weight:.medium))
                .frame(width:40,height:40)
                .background(appearance == .oled ? Color(white:0.09) : Color(uiColor:.tertiarySystemFill),in:Circle())
                .overlay {
                    Circle().strokeBorder(appearance == .oled ? ProMaxOLEDPalette.controlOutline : .clear,lineWidth:1)
                        .allowsHitTesting(false)
                }
            Text(title).font(.caption).multilineTextAlignment(.center)
        }
        .foregroundStyle(enabled ? Color.primary : Color.secondary)
        .frame(maxWidth:.infinity,minHeight:54)
        .contentShape(Rectangle())
    }
}

struct MaxContactProfile: View {
    @EnvironmentObject private var session: MaxSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.proMaxAppearance) private var appearance
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let id: Int
    var knownName: String? = nil
    var showChat = true
    @State private var found: MaxContactMetadata?
    @State private var loading = true
    @State private var failed = false
    @State private var openingChat = false
    @State private var coverExpanded = false
    @State private var scrollOffset: CGFloat = 0
    @State private var heroHeight: CGFloat = 0
    @State private var detailsHeight: CGFloat = 124
    @GestureState(resetTransaction: Transaction(animation: .spring(response:0.36,dampingFraction:0.88)))
    private var coverDrag: CGFloat = 0
    private let profileCoordinateSpace = "promax-contact-profile-scroll"

    init(id: Int, knownName: String? = nil, showChat: Bool = true) {
        self.id = id
        self.knownName = knownName
        self.showChat = showChat
    }

    private var name: String? { found?.name ?? knownName }
    private var hasProfile: Bool { found != nil || knownName != nil }
    private var knownChat: RemoteChat? { session.chats.values.filter { $0.peer == id }.max { $0.time < $1.time } }
    private var canOpenChat: Bool { !showChat || knownChat != nil }
    private var knownMuted: Bool? {
        guard let chat = knownChat, chat.knownMetadata.contains(.muted) else { return nil }
        return chat.muted
    }
    private var initials: String { ContactDisplayInitials.make(name ?? "") }

    private var instantHero: Bool { reduceMotion || dynamicTypeSize.isAccessibilitySize }
    private var expansion: CGFloat { ContactHeroMotion.expansion(expanded:coverExpanded,drag:coverDrag,pull:max(0,scrollOffset),instant:instantHero) }
    private var titleVisibility: CGFloat {
        hasProfile ? ContactHeroMotion.titleVisibility(offset:scrollOffset,headerHeight:heroHeight,instant:instantHero) : 1
    }
    private var demoContact: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return ScreenshotFixture.active && id == RichScreenshotDemo.contactID
        #else
        return false
        #endif
    }

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(spacing:8) {
                    // A zero-height sentinel measures native overscroll before
                    // the animated hero; its position is independent of hero size.
                    Color.clear.frame(height:0)
                        .background {
                            GeometryReader { position in
                                Color.clear.preference(key:ContactHeroScrollOffsetKey.self,
                                                      value:position.frame(in:.named(profileCoordinateSpace)).minY)
                            }
                        }
                    if hasProfile {
                        profileHero(width:viewport.size.width)
                            .background {
                                GeometryReader { geometry in
                                    Color.clear.preference(key:ContactHeroHeightKey.self,value:geometry.size.height)
                                }
                            }
                        VStack(alignment:.leading,spacing:8) {
                            Text("Информация MAX").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                .padding(.horizontal,4)
                            MaxContactMetadataRows(id:id,registeredAt:found?.registeredAt)
                                .padding(12).proMaxCard(radius:12)
                            #if DEBUG && targetEnvironment(simulator)
                            if demoContact {
                                RichDemoContactDetails().padding(12).proMaxCard(radius:12)
                            }
                            #endif
                        }
                        .padding(.horizontal,14)
                    }
                    if loading { ProgressView("Получение данных MAX…").padding() }
                    else if failed { Text("Не удалось получить данные MAX.").foregroundStyle(.secondary).padding() }
                    else if !hasProfile { ContentUnavailableView("Пользователь не найден",systemImage:"person.crop.circle.badge.questionmark").padding() }
                }
                // Permit the real information card to reach the top even
                // for a short profile. No artificial media grid or data rows.
                .padding(.bottom,12)
                .frame(maxWidth:.infinity,minHeight:viewport.size.height + (hasProfile ? max(0,heroHeight-64) : 0),alignment:.top)
            }
            .accessibilityIdentifier("profile-scroll")
            .defaultScrollAnchor(.top)
            .contentMargins(.top,0,for:.scrollContent)
            .coordinateSpace(name:profileCoordinateSpace)
            .scrollBounceBehavior(.always,axes:.vertical)
            .onPreferenceChange(ContactHeroScrollOffsetKey.self) { value in
                if value.isFinite && abs(value-scrollOffset) > 0.25 { scrollOffset = value }
            }
            .onPreferenceChange(ContactHeroHeightKey.self) { value in
                if value > 0 && value.isFinite && abs(value-heroHeight) > 0.5 { heroHeight = value }
            }
            .onPreferenceChange(ContactHeroDetailsHeightKey.self) { value in
                if value > 0 && value.isFinite && abs(value-detailsHeight) > 0.5 { detailsHeight = value }
            }
        }
        .proMaxCanvas().proMaxBars().navigationTitle("Профиль MAX").navigationBarTitleDisplayMode(.inline)
        // The pushed profile gets the full safe content area, not the
        // directory's tab bar. Keep the system back/interactive-pop control.
        .toolbar(.hidden,for:.tabBar)
        .toolbar(.visible,for:.navigationBar)
        .toolbar {
            ToolbarItem(placement:.principal) {
                Text(name ?? "Профиль MAX")
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                    .padding(.horizontal,13).padding(.vertical,6)
                    .background(Color.primary.opacity(0.06),in:Capsule())
                    .opacity(Double(titleVisibility))
                    .accessibilityHidden(titleVisibility < 0.5)
                    .accessibilityIdentifier("profile-collapsed-title")
            }
        }
        .navigationDestination(isPresented:$openingChat) {
            if let chat = knownChat { MaxConversation(chat:chat) }
        }
        .task(id: "\(session.account):\(id)") {
            coverExpanded = false
            found = nil
            loading = true
            failed = false
            let owner = session.account
            defer { if owner == session.account && !Task.isCancelled { loading = false } }
            do {
                let result = try await session.contactMetadata(id)
                if owner == session.account && !Task.isCancelled { found = result }
            } catch {
                if owner == session.account && !Task.isCancelled { failed = true }
            }
        }
    }
    private func settleCover(_ value:Bool) {
        if instantHero { coverExpanded = value }
        else { withAnimation(.spring(response:0.36,dampingFraction:0.88)) { coverExpanded = value } }
    }

    private func profileHero(width:CGFloat) -> some View {
        let progress = expansion
        let compactSize = min(88,max(1,width))
        let coverWidth = ContactHeroMotion.mix(compactSize,max(1,width),progress)
        let coverHeight = ContactHeroMotion.mix(compactSize,max(288,detailsHeight+138),progress)
        let overlap = ContactHeroMotion.mix(0,detailsHeight+8,progress)
        let radius = ContactHeroMotion.mix(compactSize/2,0,progress)
        let shape = RoundedRectangle(cornerRadius:radius,style:.continuous)
        // The visual lower gradient intentionally overlaps the information
        // controls. Keep the actual cover toggle in its unobscured upper area;
        // it must not intercept taps intended for the action row underneath.
        let hitHeight = min(coverHeight,max(44,coverHeight-overlap))
        return VStack(spacing:8*(1-progress)-overlap) {
            ZStack(alignment:.top) {
                profileCoverArtwork(shape:shape,width:coverWidth,height:coverHeight,
                                    overlap:overlap,progress:progress)
                Button { settleCover(!coverExpanded) } label: {
                    shape.fill(Color.clear)
                        .frame(width:coverWidth,height:hitHeight)
                        .contentShape(shape)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(coverExpanded ? "Свернуть оформление профиля" : "Развернуть оформление профиля"))
                .accessibilityValue(Text(coverExpanded ? "Развёрнуто" : "Свёрнуто"))
                .accessibilityIdentifier("profile-hero-toggle")
                .highPriorityGesture(
                    DragGesture(minimumDistance:16)
                        .updating($coverDrag) { value,state,transaction in
                            transaction.animation = nil
                            state = value.translation.height
                        }
                        .onEnded { value in
                            settleCover(ContactHeroMotion.settle(expanded:coverExpanded,
                                                               drag:value.translation.height,
                                                               predicted:value.predictedEndTranslation.height))
                        }
                )
            }
            .frame(width:coverWidth,height:coverHeight,alignment:.top)
            heroDetails
                .background {
                    GeometryReader { detail in
                        Color.clear.preference(key:ContactHeroDetailsHeightKey.self,value:detail.size.height)
                    }
                }
        }
        .frame(maxWidth:.infinity)
        .padding(.bottom,2)
    }

    private func profileCoverArtwork(shape:RoundedRectangle,width:CGFloat,height:CGFloat,
                                     overlap:CGFloat,progress:CGFloat) -> some View {
        let surface = colorScheme == .dark ? Color.black : Color(uiColor:.systemBackground)
        let top = colorScheme == .dark ? Color(white:0.13) : Color(uiColor:.secondarySystemBackground)
        return ZStack(alignment:.top) {
            shape.fill(LinearGradient(colors:[top,surface],startPoint:.topLeading,endPoint:.bottomTrailing))
            // The ring is solely a synthetic screenshot fixture, never an
            // inferred live story or user photo.
            if demoContact {
                shape.strokeBorder(Color(red:0.48,green:0.66,blue:0.77),lineWidth:1.6)
                    .padding(2).opacity(Double(1-progress))
            }
            Group {
                if initials.isEmpty {
                    Image(systemName:"person.fill").font(.system(size:ContactHeroMotion.mix(34,68,progress)))
                } else {
                    Text(initials).font(.system(size:ContactHeroMotion.mix(34,68,progress),weight:.semibold))
                        .lineLimit(1).minimumScaleFactor(0.55)
                }
            }
            .foregroundStyle(Color.primary)
            .frame(maxWidth:.infinity)
            .frame(height:max(1,height-overlap))
            VStack {
                Spacer()
                LinearGradient(colors:[surface.opacity(0),surface],startPoint:.top,endPoint:.bottom)
                    .frame(height:min(height,overlap+32))
            }.opacity(Double(progress))
        }
        .frame(width:width,height:height)
        .clipShape(shape)
        // Separate rendering bounds from the tappable upper button. The
        // artwork is a passive, fixture-only AX geometry reference; real
        // users navigate with the accessible toggle above it.
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("Оформление профиля")
        .accessibilityIdentifier("profile-hero-cover")
        .accessibilityHidden(!ScreenshotFixture.active)
        .allowsHitTesting(false)
    }

    private var heroDetails: some View {
        VStack(spacing:6) {
            Text(name ?? "MAX \(id)").font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                .accessibilityIdentifier("profile-contact-name")
            if demoContact {
                Text("Тестовая сцена").font(.caption2).foregroundStyle(.secondary)
            }
            actionRow
            if !canOpenChat {
                Text("Открытие нового чата из профиля пока недоступно.")
                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Text("Звонок и изменение звука пока недоступны")
                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let knownMuted {
                Text(knownMuted ? "Уведомления чата отключены" : "Уведомления чата включены")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth:.infinity)
        .padding(.horizontal,14)
        .padding(.bottom,4)
    }

    private var actionRow: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing:10) {
                    HStack { messageAction; callAction }
                    HStack { muteAction; moreAction }
                }
            } else {
                HStack(alignment:.top,spacing:4) {
                    messageAction; callAction; muteAction; moreAction
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var messageAction: some View {
        Button {
            if showChat { openingChat = true }
            else { dismiss() }
        } label: {
            ContactProfileActionLabel(title:"Чат",icon:"message.fill",enabled:canOpenChat)
        }
        .disabled(!canOpenChat)
        .accessibilityLabel("Открыть чат")
    }

    private var callAction: some View {
        Button {} label: {
            ContactProfileActionLabel(title:"Звонок",icon:"phone.fill",enabled:false)
        }
        .disabled(true)
        .accessibilityLabel("Звонок пока недоступен")
    }

    private var muteAction: some View {
        Button {} label: {
            ContactProfileActionLabel(title:"Звук",icon:knownMuted == true ? "bell.slash.fill" : "bell.fill",enabled:false)
        }
        .disabled(true)
        .accessibilityLabel("Изменение уведомлений пока недоступно")
    }

    private var moreAction: some View {
        Menu {
            Button("Скопировать ID MAX",systemImage:"doc.on.doc") { UIPasteboard.general.string = String(id) }
            if let name {
                Button("Скопировать имя",systemImage:"person") { UIPasteboard.general.string = name }
            }
        } label: {
            ContactProfileActionLabel(title:"Ещё",icon:"ellipsis")
        }
        .accessibilityLabel("Действия профиля")
    }
}

struct MaxContactLookupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: MaxSession
    let id: Int
    var body: some View {
        NavigationStack {
            MaxContactProfile(id: id, knownName: session.names[id])
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
        }
    }
}
