import SwiftUI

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

// One continuous outline includes the small tail instead of layering a
// separate wedge over the border. Reserve the tail margin for grouped rows
// too, so both sides stay aligned when tails are hidden.
private struct OutlineBubbleShape: Shape {
    let own: Bool
    let joinsPrevious: Bool
    let joinsNext: Bool

    func path(in proposed: CGRect) -> Path {
        let rect = proposed.insetBy(dx:0.6,dy:0.6)
        let tailWidth: CGFloat = 6
        let l = rect.minX + (own ? 0 : tailWidth)
        let r = rect.maxX - (own ? tailWidth : 0)
        let t = rect.minY, b = rect.maxY
        let radius = max(0,min(15,min((r-l)/2,(b-t)/2)))
        let small = min(radius,6)
        let tl = !own && joinsPrevious ? small : radius
        let tr = own && joinsPrevious ? small : radius
        let bl = !own && joinsNext ? small : radius
        let br = own && joinsNext ? small : radius
        let tail = !joinsNext && b-t >= 30 && r-l >= 26
        var path = Path()
        path.move(to:CGPoint(x:l+tl,y:t))
        path.addLine(to:CGPoint(x:r-tr,y:t))
        path.addQuadCurve(to:CGPoint(x:r,y:t+tr),control:CGPoint(x:r,y:t))
        if own && tail {
            path.addLine(to:CGPoint(x:r,y:b-14))
            path.addQuadCurve(to:CGPoint(x:r+5,y:b-3),control:CGPoint(x:r,y:b-6))
            path.addQuadCurve(to:CGPoint(x:r-1,y:b-2),control:CGPoint(x:r+4,y:b-1))
            path.addQuadCurve(to:CGPoint(x:r-9,y:b),control:CGPoint(x:r-4,y:b))
        } else {
            path.addLine(to:CGPoint(x:r,y:b-br))
            path.addQuadCurve(to:CGPoint(x:r-br,y:b),control:CGPoint(x:r,y:b))
        }
        if !own && tail {
            path.addLine(to:CGPoint(x:l+9,y:b))
            path.addQuadCurve(to:CGPoint(x:l+1,y:b-2),control:CGPoint(x:l+4,y:b))
            path.addQuadCurve(to:CGPoint(x:l-5,y:b-3),control:CGPoint(x:l-4,y:b-1))
            path.addQuadCurve(to:CGPoint(x:l,y:b-14),control:CGPoint(x:l,y:b-6))
        } else {
            path.addLine(to:CGPoint(x:l+bl,y:b))
            path.addQuadCurve(to:CGPoint(x:l,y:b-bl),control:CGPoint(x:l,y:b))
        }
        path.addLine(to:CGPoint(x:l,y:t+tl))
        path.addQuadCurve(to:CGPoint(x:l+tl,y:t),control:CGPoint(x:l,y:t))
        path.closeSubpath()
        return path
    }
}

struct ConversationBubble: View {
    @EnvironmentObject var session: MaxSession
    @Environment(\.proMaxAppearance) private var appearance
    let item: RemoteMessage
    let chat: Int
    @Binding var reply: RemoteMessage?
    var joinsPrevious = false
    var joinsNext = false
    var directPeer: Int? = nil
    @State private var draft = ""
    @State private var editing = false
    @State private var local = false
    @State private var update = false
    @State private var failure = false
    @State private var reaction: String?
    @State private var overrideText: String?
    private var own: Bool { item.sender == session.account }
    private var storage: String { "edit.\(session.account).\(chat).\(item.id)" }
    private var value: String { overrideText ?? item.text }
    private var oled: Bool { appearance == .oled }
    private var quoteAccent: Color { Color(red:0.63,green:0.70,blue:1) }
    private var messageText: Text { Text(MessageFormat.render(value,overrideText == nil ? item.spans : [])) }
    private var link: URL? { MessageFormat.link(value) }
    private var hasDemoMedia: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return RichScreenshotDemo.media(chat:chat,id:item.id) != nil
        #else
        return false
        #endif
    }

    var body: some View {
        HStack {
            if own { Spacer(minLength:38) }
            Group {
                if oled { outlineBubble }
                else { standardBubble }
            }.contextMenu { actions }
            if !own { Spacer(minLength:38) }
        }
        .padding(.top,oled && !joinsPrevious ? 3 : 0)
        .onAppear { overrideText = try? SessionKey.get(storage) }
        .alert(local ? "Изменить только на iPhone" : "Изменить в MAX",isPresented:$editing) {
            TextField("Текст",text:$draft)
            Button("Сохранить") {
                if local { saveLocal(draft) }
                else { perform { try await session.edit(item,in:chat,text:draft) } }
            }.disabled(draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            Button("Отмена",role:.cancel) {}
        }
        .alert("Не удалось применить изменение",isPresented:$failure) { Button("Закрыть") {} }
    }

    @ViewBuilder private var demoMedia: some View {
        #if DEBUG && targetEnvironment(simulator)
        if let media = RichScreenshotDemo.media(chat:chat,id:item.id) {
            RichDemoMediaCard(kind:media)
        }
        #endif
    }

    @ViewBuilder private var linkPreview: some View {
        if let link {
            LinkCard(url:link).id(link).foregroundStyle(.primary).disabled(ScreenshotFixture.active)
        }
    }

    private var standardBubble: some View {
        VStack(alignment:.leading,spacing:4) {
            if !own, let name = session.names[item.sender] { Text(name).font(.caption.bold()).foregroundStyle(.indigo) }
            if let quote = item.quote {
                Text(quote).lineLimit(2).font(.caption).padding(7).background(.primary.opacity(0.1),in:RoundedRectangle(cornerRadius:9))
            }
            demoMedia
            messageText
            linkPreview
            HStack(spacing:5) {
                if update { ProgressView().controlSize(.small) }
                if let reaction { Text(reaction) }
                if overrideText != nil { Label("Локально",systemImage:"iphone") }
                if let date = OutlineBubbleGrouping.messageDate(item.time) {
                    Text(date,style:.time).opacity(own ? 1 : 0.7)
                }
            }.font(.caption2)
        }.padding(12)
            .background(own ? Color.indigo : Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:19))
            .foregroundStyle(own ? Color.white : Color.primary)
    }

    private var outlineBubble: some View {
        let shape = OutlineBubbleShape(own:own,joinsPrevious:joinsPrevious,joinsNext:joinsNext)
        return VStack(alignment:.leading,spacing:4) {
            if !own && directPeer != item.sender && !joinsPrevious, let name = session.names[item.sender] {
                Text(name).font(.caption.bold()).foregroundStyle(quoteAccent)
            }
            if let quote = item.quote {
                Text(quote).lineLimit(2).font(.caption)
                    .padding(.leading,11).padding(.trailing,8).padding(.vertical,6)
                    .foregroundStyle(Color.white.opacity(0.83))
                    .background(quoteAccent.opacity(0.10),in:RoundedRectangle(cornerRadius:8))
                    .overlay(alignment:.leading) {
                        Capsule().fill(quoteAccent).frame(width:2).padding(.vertical,4).offset(x:3)
                    }
            }
            if hasDemoMedia || link != nil || value.rangeOfCharacter(from:.newlines) != nil {
                demoMedia
                messageText.fixedSize(horizontal:false,vertical:true)
                linkPreview
                outlineFooter.frame(maxWidth:.infinity,alignment:.trailing)
            } else {
                // Use the compact inline time only if the entire message and
                // status fit. Multiline or accessibility sizes wrap normally.
                ViewThatFits(in:.horizontal) {
                    HStack(alignment:.lastTextBaseline,spacing:8) {
                        messageText.lineLimit(1).fixedSize(horizontal:true,vertical:false)
                        outlineFooter.fixedSize()
                    }
                    VStack(alignment:.trailing,spacing:4) {
                        messageText.fixedSize(horizontal:false,vertical:true)
                            .frame(maxWidth:.infinity,alignment:.leading)
                        outlineFooter
                    }
                }
            }
        }
        .padding(.horizontal,10).padding(.vertical,7)
        .padding(own ? .trailing : .leading,6)
        .foregroundStyle(Color.white)
        .background { shape.fill(ProMaxOLEDPalette.canvas) }
        .overlay {
            shape.stroke(Color.white.opacity(own ? 0.58 : 0.47),lineWidth:1)
                .allowsHitTesting(false)
        }
        .contentShape(shape)
    }

    @ViewBuilder private var outlineStatus: some View {
        if update { ProgressView().controlSize(.small) }
        // This is only the user's confirmed reaction in this view. The wire
        // model does not yet include reaction counts or read receipts.
        if let reaction {
            Text(reaction).padding(.horizontal,6).padding(.vertical,2)
                .background(ProMaxOLEDPalette.elevated,in:Capsule())
                .overlay { Capsule().strokeBorder(ProMaxOLEDPalette.controlOutline,lineWidth:0.7).allowsHitTesting(false) }
                .accessibilityLabel(Text("Ваша реакция " + reaction))
        }
        if overrideText != nil { Label("Локально",systemImage:"iphone") }
    }

    @ViewBuilder private var outlineTime: some View {
        if let date = OutlineBubbleGrouping.messageDate(item.time) {
            Text(date,style:.time).monospacedDigit().foregroundStyle(Color.white.opacity(0.68))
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

    @ViewBuilder private var actions: some View {
        if Int(item.id) != nil {
            Menu("Реакция",systemImage:"face.smiling") {
                ForEach(["👍","❤️","😂","🔥","😢","👏"],id:\.self) { emoji in
                    Button(emoji) { react(emoji) }
                }
                Button("Убрать реакцию",role:.destructive) { react(nil) }
            }
            Button("Ответить",systemImage:"arrowshape.turn.up.left") { reply = item }
            if own && item.editable && overrideText == nil {
                Button("Изменить в MAX",systemImage:"pencil") { local = false; draft = item.text; editing = true }
            }
        }
        Button("Копировать",systemImage:"doc.on.doc") { UIPasteboard.general.string = value }
        Divider()
        Button("Изменить локально",systemImage:"iphone") { local = true; draft = value; editing = true }
        if overrideText != nil {
            Button("Вернуть оригинал",systemImage:"arrow.uturn.backward") { saveLocal(nil) }
        }
    }

    private func saveLocal(_ value:String?) {
        do { try SessionKey.set(value,storage); overrideText = value }
        catch { failure = true }
    }
    private func perform(_ action:@escaping @MainActor () async throws -> Void) {
        guard !update else { return }
        update = true
        Task { @MainActor in
            defer { update = false }
            do { try await action() } catch { failure = true }
        }
    }
    private func react(_ emoji:String?) {
        let owner = session.account
        perform {
            try await session.react(item,in:chat,emoji:emoji)
            if session.account == owner && session.stage == .ready {
                reaction = emoji
            }
        }
    }
}
