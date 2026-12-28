import Foundation

/// Only exact public channel addresses already present in authenticated sync.
/// No lookup, redirect, invitation redemption or implicit membership change.
struct NativeMaxLink: Hashable {
    let address: String

    init?(_ raw: String) {
        let prefix = "https://max.ru/"
        guard raw.utf8.count <= prefix.utf8.count + 128, raw.utf8.starts(with: prefix.utf8),
              raw.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let name = raw.dropFirst(prefix.count)
        guard !name.isEmpty, name.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95
        }), !["login","ps","tos","privacy","about","help","join","joincall","c","u",
              "stickerset","redirect","auth","share"].contains(name.lowercased()) else { return nil }
        address = raw
    }

    // Reject detector repairs, fragments of other URLs and truncated tokens.
    static func matches(_ text: String, range: Range<String.Index>, address: String) -> Bool {
        NativeMaxLink(address) != nil && text[range].utf8.elementsEqual(address.utf8) &&
            (text[..<range.lowerBound].last?.isWhitespace ?? true) &&
            (text[range.upperBound...].first?.isWhitespace ?? true)
    }

    struct Target: Equatable {
        let link: NativeMaxLink
        let connection: NativeChatListConnectionScope
        let chat: Int
        let title: String

        init?(sync: Fields, connection: NativeChatListConnectionScope) {
            guard connection.owner > 0, connection.generation > 0,
                  let raw = sync["link"] as? String, let link = NativeMaxLink(raw),
                  let title = sync["title"] as? String, !title.isEmpty,
                  let snapshot = try? ProMaxChannelSnapshot.decode(sync),
                  snapshot.access == .publicChannel, snapshot.isKnownMember(connection.owner)
            else { return nil }
            self.link = link
            self.connection = connection
            chat = snapshot.chatID
            self.title = title
        }
    }

    func resolve(in chats: [Int:RemoteChat], connection: NativeChatListConnectionScope?,
                 archived: Set<Int>) -> Target? {
        guard let connection else { return nil }
        var result: Target?
        for (id,chat) in chats {
            guard let target = chat.channelTarget, target.link == self else { continue }
            guard result == nil, target.connection == connection, id == chat.id, id == target.chat,
                  chat.kind == .channel, chat.title == target.title, !chat.suspectsForwardProtection,
                  !archived.contains(id) else { return nil }
            result = target
        }
        return result
    }
}
