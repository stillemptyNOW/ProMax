import Foundation

extension MessageTapPreferences {
    static let storageKey = "promax.messageTap.v1"

    mutating func enableDoubleEdit(_ enabled: Bool) {
        doubleTap = enabled ? .edit : .off
    }
}

extension MaxSession {
    // Called only on completion of the system recognizer. Search-only hits
    // do not establish membership in a loaded REGULAR conversation.
    func permitsEditorTap(_ count: MessageTapCount, preferences: MessageTapPreferences,
                          captured: MessageAction, localOverride: Bool, occupied: Bool) -> Bool {
        let room = captured.room
        guard count == .double, preferences.action(count) == .edit, accepts(captured),
              let current = draftLedger.room(chat:room.chat),
              let row = messages[room.chat]?.first(where:{ $0.id == captured.message.id }),
              row.time > 0, row.fire == nil, !row.isDeletedReplyPlaceholder,
              row.spans.isEmpty, !row.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return false }
        let original = MessageTapTarget(account:Int64(room.account),chat:Int64(room.chat),
                                        message:captured.message.id,generation:Int64(room.generation))
        let visible = MessageTapTarget(account:Int64(current.account),chat:Int64(current.chat),
                                       message:row.id,generation:Int64(current.generation))
        let context = MessageTapContext(target:visible,sender:Int64(row.sender),sessionReady:stage == .ready,
                                        confirmedRegular:true,editable:row.editable,deleteForEveryoneSupported:false,
                                        localOverride:localOverride,busy:occupied || busy || callInbox.current != nil)
        return MessageTapPolicy.intent(preferences.action(count),target:original,current:context) == .presentEditor
    }
}
