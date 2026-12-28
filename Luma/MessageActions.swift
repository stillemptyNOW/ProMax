import SwiftUI
import UIKit

// Only adjacent displayed messages from the same sender are grouped. Avoid
// joining across midnight, a large time gap, or missing sender information.
enum OutlineBubbleGrouping {
    static func messageDate(_ milliseconds: Int) -> Date? {
        guard (1...253_402_300_799_999).contains(milliseconds) else { return nil }
        return Date(timeIntervalSince1970:Double(milliseconds)/1000)
    }
    static func canJoin(_ earlier: RemoteMessage, _ later: RemoteMessage, calendar: Calendar = .current) -> Bool {
        guard earlier.sender > 0, earlier.sender == later.sender,
              let earlierDate = messageDate(earlier.time), let laterDate = messageDate(later.time) else { return false }
        let gap = Double(later.time) - Double(earlier.time)
        guard gap >= 0, gap <= 180_000 else { return false }
        return calendar.isDate(earlierDate,inSameDayAs:laterDate)
    }
}

// Keep every OLED bubble on the same contour. Adjacency affects spacing
// and whether the last bubble has a tail, never the radius of a corner.
// Both sides are the same path reflected about the proposed bounds.
struct OutlineBubbleShape: Shape {
    let own: Bool
    let endsRun: Bool

    static let gutter: CGFloat = 6
    static let lineWidth: CGFloat = 0.65

    func path(in proposed: CGRect) -> Path {
        let inset = Self.lineWidth / 2 + 0.25
        guard proposed.width > 2 * inset, proposed.height > 2 * inset else { return Path() }
        let rect = proposed.insetBy(dx:inset,dy:inset)
        let gutter = min(Self.gutter,rect.width / 4)
        let right = rect.width - gutter, bottom = rect.height
        let radius = min(14,min(right,bottom) / 2)
        // The contour is defined once in logical outgoing coordinates.
        // On iOS 17+ Shape mirrors for RTL, just as the row's spacers do.
        func p(_ x:CGFloat,_ y:CGFloat) -> CGPoint {
            CGPoint(x:own ? rect.minX + x : rect.maxX - x,y:rect.minY + y)
        }

        var path = Path()
        path.move(to:p(radius,0))
        path.addLine(to:p(right-radius,0))
        path.addQuadCurve(to:p(right,radius),control:p(right,0))
        path.addLine(to:p(right,bottom-radius))
        if endsRun {
            // Reserve the same trailing gutter on every row. The terminal
            // tail tapers inside it even on a short one-line message.
            path.addQuadCurve(to:p(right+gutter,bottom-radius*0.08),
                              control:p(right,bottom-radius*0.22))
            path.addQuadCurve(to:p(right-radius*0.25,bottom-radius*0.18),
                              control:p(right+gutter*0.42,bottom))
            path.addQuadCurve(to:p(right-radius,bottom),
                              control:p(right-radius*0.53,bottom))
        } else {
            path.addQuadCurve(to:p(right-radius,bottom),control:p(right,bottom))
        }
        path.addLine(to:p(radius,bottom))
        path.addQuadCurve(to:p(0,bottom-radius),control:p(0,bottom))
        path.addLine(to:p(0,radius))
        path.addQuadCurve(to:p(radius,0),control:p(0,0))
        path.closeSubpath()
        return path
    }
}

// Rasterize a tiny vector path at the device scale once for each state so
// the two checks overlap cleanly even when appended inside a wrapped Text.
// It encodes only the existing server-verified receipt status.
@MainActor private enum ReceiptCheckGlyph {
    private static func make(read:Bool) -> UIImage {
        let size = CGSize(width:read ? 15 : 10,height:10)
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        return UIGraphicsImageRenderer(size:size,format:format).image { context in
            let c = context.cgContext
            c.setStrokeColor(UIColor.white.cgColor)
            c.setLineWidth(1.35)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            c.move(to:CGPoint(x:1,y:5.7))
            c.addLine(to:CGPoint(x:3.7,y:8.3))
            c.addLine(to:CGPoint(x:9.1,y:1.9))
            if read {
                c.move(to:CGPoint(x:5.9,y:6.7))
                c.addLine(to:CGPoint(x:7.6,y:8.3))
                c.addLine(to:CGPoint(x:13.9,y:1.9))
            }
            c.strokePath()
        }.withRenderingMode(.alwaysTemplate)
    }

    private static let sentImage = make(read:false)
    private static let readImage = make(read:true)

    static func text(_ status:MaxReadReceiptPolicy.Status,color:Color) -> Text {
        let image = status == .read ? readImage : sentImage
        return Text(Image(uiImage:image).renderingMode(.template))
            .foregroundColor(color)
            .baselineOffset(0.3)
    }
}

private struct EditorTap: ViewModifier {
    @EnvironmentObject private var session: MaxSession
    @AppStorage private var encoded:String
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var phase
    let scope:NativeChatListConnectionScope?
    let enabled: Bool
    let open: (MessageTapPreferences) -> Void

    init(scope:NativeChatListConnectionScope?,enabled:Bool,open:@escaping (MessageTapPreferences)->Void) {
        self.scope=scope;self.enabled=enabled;self.open=open
        _encoded=AppStorage(wrappedValue:MessageTapPreferences().encoded,
            MessageTapPreferences.storageKey(owner:scope?.owner ?? 0) ?? MessageTapPreferences.unavailableStorageKey)
    }

    @ViewBuilder func body(content: Content) -> some View {
        if let scope, session.chatListConnectionScope == scope,
           enabled && !voiceOver && phase == .active && MessageTapPreferences(restoring:encoded).doubleTap == .edit {
            // The three-tap recognizer has priority. Only its failure can
            // complete the two-tap branch. Never dispatch a deletion.
            content.simultaneousGesture(
                TapGesture(count:3).exclusively(before:TapGesture(count:2)).onEnded { result in
                    guard case .second = result, phase == .active, !voiceOver,
                          session.chatListConnectionScope == scope else { return }
                    // AppStorage drives recognition availability; the
                    // callback must reread the verified owner's preference.
                    open(session.editorTapPreferences(for:scope))
                }
            )
        } else { content }
    }
}

struct ConversationBubble: View {
    @EnvironmentObject var session: MaxSession
    @Environment(\.proMaxAppearance) private var appearance
    @Environment(\.proMaxThemePreset) private var themePreset
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection
    let item: RemoteMessage
    let chat: Int
    let room: NativeDraftSendLedger.Room?
    @Binding var reply: RemoteMessage?
    var joinsPrevious = false
    var joinsNext = false
    var directPeer: Int? = nil
    var maxBubbleWidth: CGFloat = 288
    @State private var draft = ""
    @State private var editing = false
    @State private var local = false
    @State private var update = false
    @State private var failure = false
    // Pin only identifiers while the picker is presented, not a second copy
    // of message content. Revalidate the live bubble/room on each admission.
    private struct ReminderTarget {
        let room:NativeDraftSendLedger.Room
        let id:Int
        let sender:Int
        let time:Int
    }
    @State private var reminding: ReminderTarget?
    private func permitsReminder(_ pending:ReminderTarget) -> Bool {
        guard let live = target, live.room == pending.room, live.id == pending.id,
              live.message.sender == pending.sender, live.message.time == pending.time else { return false }
        return allows(live)
    }
    @State private var reaction: String?
    @Environment(\.scenePhase) private var forwardPhase
    @State private var forwardPicker: MaxSession.ForwardPicker?
    @State private var overrideText: String?
    private var own: Bool { item.sender == session.account }
    @State private var active = false
    @State private var deleteTarget: MaxSession.MessageAction?
    @State private var deleting = false
    @State private var unconfirmedDeletion = false
    @State private var bookmarkNotice: String?
    @State private var editTarget: MaxSession.MessageAction?
    @State private var pending: Task<Void,Never>?
    private var target: MaxSession.MessageAction? {
        MaxSession.MessageAction(item,chat:chat,room:room)
    }
    private func allows(_ captured: MaxSession.MessageAction) -> Bool {
        active && session.accepts(captured)
    }
    private var value: String { overrideText ?? item.text }
    private var oled: Bool { appearance == .oled }
    private var quoteAccent: Color { themePreset.accent(fallback:Color(red:0.59,green:0.72,blue:0.92)) }
    private var quoteAuthor: String? {
        guard let sender = item.quoteSender else { return nil }
        return sender == session.account ? "Вы" : session.names[sender]
    }
    private var receipt: MaxReadReceiptPolicy.Status? {
        MaxReadReceiptPolicy.status(item,in:session.chats[chat],owner:session.account)
    }
    private var receiptDescription: String {
        switch receipt {
        case .read: return "Прочитано собеседником"
        case .sent: return "Отправлено, подтверждено MAX"
        case nil: return ""
        }
    }
    private var quoteTint: Color {
        guard let sender=item.quoteSender else { return Color(white:0.82) }
        return sender == session.account ? Color.white.opacity(0.88) : quoteAccent
    }
    private var timeString: String {
        OutlineBubbleGrouping.messageDate(item.time)?.formatted(date:.omitted,time:.shortened) ?? ""
    }
    private var messageText: Text { Text(MessageFormat.render(value,overrideText == nil ? item.spans : [])) }
    private var separateMetadata: Bool {
        NativeChatSurfaceMetrics.separateMetadata(text:value,rightToLeft:layoutDirection == .rightToLeft,
                                                   accessibility:dynamicTypeSize.isAccessibilitySize)
    }
    @AppStorage(NativeLinkPreview.key) private var linkCards = NativeLinkPreview.defaultValue
    private var link: URL? { MessageFormat.link(value) }
    private var hasDemoMedia: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return RichScreenshotDemo.media(chat:chat,id:item.id) != nil
        #else
        return false
        #endif
    }

    private var standaloneDemo: Bool {
        #if DEBUG && targetEnvironment(simulator)
        guard let kind = RichScreenshotDemo.media(chat:chat,id:item.id) else { return false }
        switch kind {
        case .video,.sticker: return true
        default: return false
        }
        #else
        return false
        #endif
    }
    private var showsDemoCaption: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if let kind = RichScreenshotDemo.media(chat:chat,id:item.id), case .photo = kind { return true }
        #endif
        return false
    }

    var body: some View {
        remoteActionAlerts
            .alert("Закладки",isPresented:Binding(get:{ bookmarkNotice != nil },set:{ if !$0 { bookmarkNotice=nil } })) {
                Button("Закрыть") { bookmarkNotice=nil }
            } message:{ Text(bookmarkNotice ?? "") }
            .alert("Не удалось применить изменение",isPresented:$failure) { Button("Закрыть") {} }
            .sheet(isPresented:Binding(get:{ reminding != nil },set:{ if !$0 { reminding = nil } })) {
                if let captured = reminding {
                    NewMessageReminderSheet(reminders:session.messageReminders,owner:captured.room.account,
                        chat:captured.room.chat,message:captured.id,allowed:{ permitsReminder(captured) })
                }
            }
    }

    private var bubbleVisual: some View {
        Group {
            if oled {
                Group {
                    if standaloneDemo { standaloneMedia }
                    else { outlineBubble }
                }.frame(maxWidth:maxBubbleWidth,alignment:own ? .trailing : .leading)
            } else {
                standardBubble.frame(maxWidth:maxBubbleWidth,alignment:own ? .trailing : .leading)
            }
        }
        .modifier(EditorTap(scope:room.map { NativeChatListConnectionScope(owner:$0.account,generation:$0.generation) },
                            enabled:own && item.editable && link == nil && overrideText == nil && !ScreenshotFixture.active,
                            open:openTappedEditor))
        .contextMenu { if let target, allows(target) { actions(target) } }
    }

    private var bubbleRow: some View {
        HStack(spacing:4) {
            if own { Spacer(minLength:oled ? 26 : 38) }
            // Own a concrete layout container for the real bubble. A Group
            // plus conditional gesture/context-menu modifiers can flatten or
            // replace its AX container, losing the message and media IDs.
            // Keep the actual visual view, gesture/menu and child semantics
            // inside a stable, single accessibility container in all themes.
            VStack(alignment:own ? .trailing : .leading,spacing:0) {
                bubbleVisual
            }
            // Identify actual bubble bounds, never the spacer row. Keep
            // the receipt, text and each real media control accessible.
            .accessibilityElement(children:.contain)
            .accessibilityIdentifier("message-\(item.id)")
            if !own { Spacer(minLength:oled ? 26 : 38) }
        }
        .padding(.top,oled && !joinsPrevious ? 2 : 0)
    }

    @ViewBuilder private func forwardSheet(_ picker:MaxSession.ForwardPicker) -> some View {
        if session.forwardCurrent(picker) {
            NativeForwardSheet(source:picker.source,recipients:picker.recipients,sendMany:{ choices in
                await session.sendForward(picker,destinations:choices.map(\.id),confirmed:true) {
                    forwardPicker?.id == picker.id && active && overrideText == nil &&
                        UIApplication.shared.applicationState == .active
                }
            }).proMaxPresentation()
        }
    }

    private var forwardableBubble: some View {
        bubbleRow
            .onAppear {
                active = true
                guard let target, allows(target) else { return }
                overrideText = try? SessionKey.get(target.storage)
            }
            .sheet(item:$forwardPicker) { picker in forwardSheet(picker) }
            .onChange(of:forwardPhase) { _,phase in if phase != .active { forwardPicker = nil } }
            .onChange(of:session.currentForwardScope) { _,_ in forwardPicker = nil }
            .onChange(of:forwardPicker.map { session.forwardCurrent($0) }) { _,valid in
                if valid == false { forwardPicker = nil }
            }
            .onDisappear { forwardPicker = nil; active = false; deleting = false; deleteTarget = nil; pending?.cancel() }
    }

    private var remoteActionAlerts: some View {
        forwardableBubble
            .alert("Удалить сообщение у всех?",isPresented:$deleting,presenting:deleteTarget) { captured in
                Button("Удалить у всех",role:.destructive) { confirmDeletion(captured) }
                Button("Отмена",role:.cancel) { deleteTarget = nil }
            } message: { _ in Text("Отменить удаление в MAX нельзя.") }
            .alert("MAX не подтвердил удаление",isPresented:$unconfirmedDeletion) {
                Button("Закрыть") {}
            } message: { Text("Проверьте историю чата. Повторный запрос не отправлен.") }
            .alert(local ? "Изменить только на iPhone" : "Изменить в MAX",isPresented:$editing,presenting:editTarget) { captured in
                TextField("Текст",text:$draft)
                Button("Сохранить") {
                    let text = draft
                    if local { saveLocal(text,for:captured) }
                    else { perform(captured) { try await session.edit(captured,text:text) } }
                }.disabled(draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                Button("Отмена",role:.cancel) {}
            }
    }


    @ViewBuilder private var demoMedia: some View {
        #if DEBUG && targetEnvironment(simulator)
        if let media = RichScreenshotDemo.media(chat:chat,id:item.id) {
            RichDemoMediaCard(kind:media,width:max(100,maxBubbleWidth-24))
        }
        #endif
    }

    @ViewBuilder private var linkPreview: some View {
        if (linkCards || ScreenshotFixture.active), let link {
            LinkCard(url:link).id(link).foregroundStyle(.primary).disabled(ScreenshotFixture.active)
                .accessibilityElement(children:.contain)
                .accessibilityLabel(Text(link.host ?? link.absoluteString))
                .accessibilityIdentifier("message-link-\(item.id)")
        }
    }

    @ViewBuilder private var forwardHeader: some View {
        if let origin = item.forwardAttribution {
            NativeForwardedHeader(attribution:origin,senderName:origin.originalSenderID.flatMap { session.names[$0] },
                                  tint:own ? .white : themePreset.accent(fallback:.accentColor))
        }
    }

    private var standardBubble: some View {
        VStack(alignment:.leading,spacing:4) {
            forwardHeader
            if !own, let name = session.names[item.sender] { Text(name).font(.caption.bold()).foregroundStyle(themePreset.accent(fallback:.indigo)) }
            if item.forwardAttribution == nil, let quote = item.quote {
                VStack(alignment:.leading,spacing:2) {
                    if let quoteAuthor { Text(quoteAuthor).font(.caption.bold()) }
                    Text(quote).lineLimit(2).font(.caption)
                }.padding(7).background(.primary.opacity(0.1),in:RoundedRectangle(cornerRadius:9))
            }
            demoMedia
            if !hasDemoMedia || showsDemoCaption { messageText }
            linkPreview
            standardFooter
        }.padding(12)
            .background(own ? themePreset.controlFill(fallback:.indigo) : Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:19))
            .foregroundStyle(own ? Color.white : Color.primary)
    }

    @ViewBuilder private var standardFooterContents: some View {
        if update { ProgressView().controlSize(.small) }
        if let reaction { Text(reaction) }
        if overrideText != nil { Label("Локально",systemImage:"iphone") }
        if let date = OutlineBubbleGrouping.messageDate(item.time) {
            Text(date,style:.time).opacity(own ? 1 : 0.7)
        }
        if let receipt {
            ReceiptCheckGlyph.text(receipt,color:.white)
                .accessibilityLabel(Text(receiptDescription))
        }
    }

    private var standardFooter: some View {
        ViewThatFits(in:.horizontal) {
            HStack(spacing:5) { standardFooterContents }
            VStack(alignment:.trailing,spacing:2) { standardFooterContents }
        }.font(.caption2)
    }

    private var outlineBubble: some View {
        let shape = OutlineBubbleShape(own:own,endsRun:!joinsNext)
        return VStack(alignment:.leading,spacing:3) {
            if !own && directPeer != item.sender && !joinsPrevious, let name = session.names[item.sender] {
                Text(name).font(.caption.bold()).foregroundStyle(quoteAccent)
            }
            if item.forwardAttribution == nil, let quote = item.quote { quoteBlock(quote) }
            if hasDemoMedia {
                VStack(alignment:.trailing,spacing:3) {
                    VStack(alignment:.leading,spacing:3) {
                        demoMedia
                        if showsDemoCaption { messageText.fixedSize(horizontal:false,vertical:true) }
                    }
                    outlineFooter
                }
            } else if item.forwardAttribution != nil || ((linkCards || ScreenshotFixture.active) && link != nil) || update || reaction != nil || overrideText != nil {
                VStack(alignment:.trailing,spacing:3) {
                    VStack(alignment:.leading,spacing:3) {
                        forwardHeader
                        messageText.fixedSize(horizontal:false,vertical:true)
                        linkPreview
                    }
                    outlineFooter
                }
            } else if separateMetadata {
                // Keep the receipt/date separate from bidi text and very
                // large type without changing either server-derived status.
                VStack(alignment:.trailing,spacing:3) {
                    messageText.fixedSize(horizontal:false,vertical:true)
                    outlineFooter
                }
            } else {
                // Appending inline metadata to the formatted text lets it
                // occupy the final line, not invariably create a second row.
                // The short timestamp + checks stay together via NBSP.
                inlineMessage
            }
        }
        .padding(.horizontal,9).padding(.vertical,5)
        .padding(own ? .trailing : .leading,OutlineBubbleShape.gutter)
        .foregroundStyle(Color.white)
        .background { shape.fill(ProMaxOLEDPalette.canvas) }
        .overlay {
            shape.stroke(own ? themePreset.accent(fallback:Color.white.opacity(0.86)) : Color.white.opacity(0.86),style:StrokeStyle(
                lineWidth:OutlineBubbleShape.lineWidth,lineJoin:.round))
                .allowsHitTesting(false)
        }
        .contentShape(shape)
    }

    private func quoteBlock(_ quote:String) -> some View {
        VStack(alignment:.leading,spacing:2) {
            if let quoteAuthor { Text(quoteAuthor).font(.caption.weight(.semibold)).foregroundStyle(quoteTint) }
            Text(quote).font(.caption).lineLimit(2).foregroundStyle(Color.white.opacity(0.88))
        }
        .padding(.leading,10).padding(.trailing,7).padding(.vertical,4)
        .background(quoteTint.opacity(0.11),in:RoundedRectangle(cornerRadius:6))
        .overlay(alignment:.leading) {
            Capsule().fill(quoteTint).frame(width:2.5).padding(.vertical,3).offset(x:2)
        }
    }

    private var metadataText: Text {
        let time = Text(timeString).font(.caption2).foregroundColor(Color(white:0.59))
        if let receipt {
            return time + Text("\u{00A0}") + ReceiptCheckGlyph.text(receipt,color:.white)
        }
        return time
    }

    private var metadataAccessibility: String {
        [timeString,receiptDescription].filter { !$0.isEmpty }.joined(separator:", ")
    }

    private var inlineMessage: some View {
        let body = timeString.isEmpty ? messageText : (messageText + Text("\u{00A0}\u{00A0}") + metadataText)
        return body.fixedSize(horizontal:false,vertical:true)
            .accessibilityLabel(Text([value,metadataAccessibility].filter { !$0.isEmpty }.joined(separator:", ")))
    }

    private var standaloneMedia: some View {
        VStack(alignment:own ? .trailing : .leading,spacing:4) {
            demoMedia
            outlineFooter.padding(.horizontal,6).padding(.vertical,3)
                .background(Color.white.opacity(0.07),in:Capsule())
        }.foregroundStyle(Color.white)
    }

    @ViewBuilder private var outlineStatus: some View {
        if update { ProgressView().controlSize(.small) }
        // This is only the user's confirmed reaction in this view. The wire
        // model does not include aggregate reaction counts.
        if let reaction {
            Text(reaction).padding(.horizontal,6).padding(.vertical,2)
                .background(ProMaxOLEDPalette.elevated,in:Capsule())
                .overlay { Capsule().strokeBorder(ProMaxOLEDPalette.controlOutline,lineWidth:0.7).allowsHitTesting(false) }
                .accessibilityLabel(Text("Ваша реакция " + reaction))
        }
        if overrideText != nil { Label("Локально",systemImage:"iphone") }
    }

    @ViewBuilder private var separatedTimeContents: some View {
        Text(timeString).font(.caption2).foregroundColor(Color(white:0.59))
        if let receipt { ReceiptCheckGlyph.text(receipt,color:.white) }
    }

    @ViewBuilder private var outlineTime: some View {
        if !timeString.isEmpty {
            if separateMetadata {
                ViewThatFits(in:.horizontal) {
                    HStack(spacing:3) { separatedTimeContents }
                    VStack(alignment:.trailing,spacing:2) { separatedTimeContents }
                }
                .accessibilityElement(children:.ignore)
                .accessibilityLabel(Text(metadataAccessibility))
            } else {
                metadataText.accessibilityLabel(Text(metadataAccessibility))
            }
        }
    }

    private var outlineFooter: some View {
        ViewThatFits(in:.horizontal) {
            HStack(spacing:5) {
                outlineStatus
                outlineTime
            }
            VStack(alignment:.trailing,spacing:2) {
                outlineStatus
                outlineTime
            }
        }.font(.caption2)
    }

    @ViewBuilder private func actions(_ captured: MaxSession.MessageAction) -> some View {
        if Int(item.id) != nil {
            Menu("Реакция",systemImage:"face.smiling") {
                ForEach(["👍","❤️","😂","🔥","😢","👏"],id:\.self) { emoji in
                    Button(emoji) { react(emoji,for:captured) }
                }
                Button("Убрать реакцию",role:.destructive) { react(nil,for:captured) }
            }
            if overrideText == nil && session.canDeleteForEveryone(captured) {
                Button("Удалить у всех",systemImage:"trash",role:.destructive) {
                    requestDeletion(captured)
                }
            }
            if overrideText == nil, item.forwardRecord != nil, item.replyReference == nil,
               item.forwardAttribution == nil, item.forwardRecord?.kinds.isEmpty == true,
               session.forwardSource(captured.message,in:captured.room.chat) != nil {
                Button("Переслать",systemImage:"arrowshape.turn.up.right") {
                    guard allows(captured), forwardPhase == .active, overrideText == nil, !editing,
                          !deleting, !update, forwardPicker == nil else { return }
                    forwardPicker = session.forwardPicker(captured)
                }.accessibilityIdentifier("forward-open")
            }
            Button("Ответить",systemImage:"arrowshape.turn.up.left") { if allows(captured) { reply = captured.message } }
            if own && item.editable && overrideText == nil {
                Button("Изменить в MAX",systemImage:"pencil") { beginEdit(captured,deviceOnly:false) }
            }
        }
        Button("В закладки",systemImage:"bookmark") {
            guard allows(captured) else { return }
            do { try session.saveBookmark(captured); bookmarkNotice="Ссылка сохранена на этом iPhone." }
            catch MessageBookmarkIndex.Failure.full { bookmarkNotice="Список заполнен. Уберите ненужную закладку." }
            catch { bookmarkNotice="Не удалось сохранить закладку." }
        }
        Button("Напомнить",systemImage:"bell.badge") {
            if allows(captured) { reminding = ReminderTarget(room:captured.room,id:captured.id,
                sender:captured.message.sender,time:captured.message.time) }
        }.accessibilityIdentifier("message-reminder-open")
        Button("Копировать",systemImage:"doc.on.doc") { if allows(captured) { UIPasteboard.general.string = value } }
        Divider()
        Button("Изменить локально",systemImage:"iphone") { beginEdit(captured,deviceOnly:true) }
        if overrideText != nil {
            Button("Вернуть оригинал",systemImage:"arrow.uturn.backward") { saveLocal(nil,for:captured) }
        }
    }

    private func openTappedEditor(_ settings: MessageTapPreferences) {
        guard let target, allows(target),
              session.permitsEditorTap(.double,preferences:settings,captured:target,
                localOverride:overrideText != nil,occupied:editing || update || failure || deleting || unconfirmedDeletion) else { return }
        beginEdit(target,deviceOnly:false)
    }

    private func beginEdit(_ captured: MaxSession.MessageAction, deviceOnly: Bool) {
        guard !update, !deleting, !unconfirmedDeletion, allows(captured) else { return }
        editTarget = captured
        local = deviceOnly
        draft = deviceOnly ? value : captured.message.text
        editing = true
    }
    private func requestDeletion(_ captured: MaxSession.MessageAction) {
        guard !update, !editing, !deleting, overrideText == nil, allows(captured),
              session.canDeleteForEveryone(captured) else { return }
        deleteTarget = captured
        deleting = true
    }

    private func confirmDeletion(_ captured: MaxSession.MessageAction) {
        guard let shown = deleteTarget, shown.room == captured.room, shown.id == captured.id,
              !update, !editing, overrideText == nil, allows(captured),
              session.canDeleteForEveryone(captured) else { return }
        deleteTarget = nil
        update = true
        pending = Task { @MainActor in
            defer { update = false; pending = nil }
            do {
                try await session.deleteForEveryone(captured,confirmed:true) {
                    active && overrideText == nil && UIApplication.shared.applicationState == .active
                }
            } catch {
                if !Task.isCancelled && allows(captured) { unconfirmedDeletion = true }
            }
        }
    }

    private func saveLocal(_ value:String?, for captured: MaxSession.MessageAction) {
        guard !update, allows(captured) else { return }
        do { try session.setOverride(value,for:captured); overrideText = value }
        catch { failure = true }
    }
    private func perform(_ captured: MaxSession.MessageAction, _ action:@escaping @MainActor () async throws -> Void) {
        guard !update, allows(captured) else { return }
        update = true
        pending = Task { @MainActor in
            defer { update = false; pending = nil }
            do { try await action() }
            catch { if !Task.isCancelled && allows(captured) { failure = true } }
        }
    }
    private func react(_ emoji:String?, for captured: MaxSession.MessageAction) {
        perform(captured) {
            try await session.react(captured,emoji:emoji)
            if !Task.isCancelled && allows(captured) { reaction = emoji }
        }
    }
}
