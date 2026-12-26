import SwiftUI

struct ConversationBubble: View {
    @EnvironmentObject var session: MaxSession
    @Environment(\.proMaxAppearance) private var appearance
    let item: RemoteMessage
    let chat: Int
    @Binding var reply: RemoteMessage?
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
    var body: some View {
        HStack {
            if own { Spacer(minLength:38) }
            VStack(alignment:.leading,spacing:4) {
                if !own, let name = session.names[item.sender] { Text(name).font(.caption.bold()).foregroundStyle(.indigo) }
                if let quote = item.quote {
                    Text(quote).lineLimit(2).font(.caption).padding(7).background(.primary.opacity(0.1),in:RoundedRectangle(cornerRadius:9))
                }
                #if DEBUG && targetEnvironment(simulator)
                if let media = RichScreenshotDemo.media(chat:chat,id:item.id) {
                    RichDemoMediaCard(kind:media)
                }
                #endif
                Text(MessageFormat.render(value,overrideText == nil ? item.spans : []))
                if let url = MessageFormat.link(value) {
                    LinkCard(url:url).id(url).foregroundStyle(.primary).disabled(ScreenshotFixture.active)
                }
                HStack(spacing:5) {
                    if update { ProgressView().controlSize(.small) }
                    if let reaction { Text(reaction) }
                    if overrideText != nil { Label("Локально",systemImage:"iphone") }
                    Text(Date(timeIntervalSince1970:Double(item.time)/1000),style:.time).opacity(own ? 1 : 0.7)
                }.font(.caption2)
            }.padding(12)
                .background(own ? Color.indigo : (appearance == .oled ? ProMaxOLEDPalette.incoming : Color(uiColor:.secondarySystemBackground)),in:RoundedRectangle(cornerRadius:19))
                .foregroundStyle(own ? Color.white : Color.primary)
                .contextMenu { actions }
            if !own { Spacer(minLength:38) }
        }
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
        perform {
            try await session.react(item,in:chat,emoji:emoji)
            reaction = emoji
        }
    }
}
