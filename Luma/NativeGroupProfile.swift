import SwiftUI

// Authenticated explicit title; never the participant-derived list label.
struct NativeGroupTitleProof: Equatable {
    let scope: NativeChatListConnectionScope
    let kind: NativeListChatKind
    let title: String
}

// Only known non-dialog type and title from the exact authenticated
// conversation. No new history, member roster, attachments or network.
struct NativeGroupProfileRoute: Hashable {
    let room: NativeDraftSendLedger.Room
    let kind: String

    static func authorized(visible: RemoteChat, room: NativeDraftSendLedger.Room?,
                           currentRoom: NativeDraftSendLedger.Room?, current: RemoteChat?,
                           connection: NativeChatListConnectionScope?) -> Self? {
        guard let room, room.account > 0, room.chat != 0, room.chat == visible.id, room == currentRoom,
              visible.peer == nil, visible.knownMetadata.contains(.kind),
              let connection, connection.owner == room.account, connection.generation == room.generation,
              let current, current.id == room.chat, current.peer == nil,
              current.knownMetadata.isSuperset(of:[.kind,.title]),
              let kind = current.kind, visible.kind == kind, kind == .group || kind == .channel,
              let proof = current.verifiedGroupTitle, proof.scope == connection, proof.kind == kind,
              !proof.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return nil }
        return .init(room:room,kind:kind.rawValue)
    }

    var title: String { kind == NativeListChatKind.channel.rawValue ? "Канал MAX" : "Группа MAX" }
}

struct NativeGroupProfile: View {
    @EnvironmentObject private var session: MaxSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let route: NativeGroupProfileRoute

    init(route: NativeGroupProfileRoute) { self.route = route }

    private var current: RemoteChat? {
        guard let chat = session.chats[route.room.chat],
              NativeGroupProfileRoute.authorized(visible:chat,room:route.room,
                currentRoom:session.draftLedger.room(chat:route.room.chat),current:chat,
                connection:session.chatListConnectionScope) == route else { return nil }
        return chat
    }

    var body: some View {
        List {
            if let chat = current, let title = chat.verifiedGroupTitle?.title {
                Section(route.title) {
                    HStack(spacing:12) {
                        Image(systemName:route.kind == NativeListChatKind.channel.rawValue ? "megaphone.fill" : "person.2.fill")
                            .font(.title2).frame(width:60,height:60).background(.thinMaterial,in:Circle())
                            .accessibilityHidden(true)
                        Text(verbatim:title).font(.title2.bold()).fixedSize(horizontal:false,vertical:true)
                    }.proMaxRow()
                    Button {
                        guard phase == .active, current != nil else { return }
                        UIPasteboard.general.string = String(route.room.chat)
                    } label: {
                        HStack { Text("ID чата"); Spacer(); Text(String(route.room.chat)).monospacedDigit(); Image(systemName:"doc.on.doc") }
                    }.accessibilityIdentifier("group-id-copy").proMaxRow()
                    if chat.knownMetadata.contains(.muted) {
                        LabeledContent("Уведомления MAX", value:chat.muted ? "Отключены" : "Включены").proMaxRow()
                    }
                }
                Section("Действия") {
                    Button { guard phase == .active, current != nil else { return }; dismiss() } label: {
                        Label("В чат",systemImage:"message")
                    }.proMaxRow()
                    Text("Список участников, управление группой и общие медиа недоступны.").font(.footnote).foregroundStyle(.secondary).proMaxRow()
                }
            } else {
                ContentUnavailableView("Чат недоступен",systemImage:"lock")
            }
        }
        .proMaxList().proMaxBars().navigationTitle(route.title)
        .toolbar(.hidden,for:.tabBar)
    }
}
