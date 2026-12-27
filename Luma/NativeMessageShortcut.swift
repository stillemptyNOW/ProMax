import Foundation

extension MessageTapPreferences {
    // A previous device-wide preference is deliberately not migrated:
    // each verified MAX account must explicitly opt in on this device.
    static func storageKey(owner:Int) -> String? {
        guard owner > 0 else { return nil }
        return "promax.messageTap.v1.owner.\(owner)"
    }
    static let unavailableStorageKey = "promax.messageTap.unavailable"

    mutating func enableDoubleEdit(_ enabled: Bool) {
        doubleTap = enabled ? .edit : .off
    }
}

extension MaxSession {
    // All reads/writes are bound to the exact authenticated connection.
    // The preference survives a same-owner reconnect, but the callback does
    // not. Injected access is for synthetic tests only.
    func editorTapPreferences(for scope:NativeChatListConnectionScope,
                              read:(String)->String? = { UserDefaults.standard.string(forKey:$0) }) -> MessageTapPreferences {
        guard chatListConnectionScope == scope,
              let key = MessageTapPreferences.storageKey(owner:scope.owner) else { return .init() }
        let stored = read(key)
        guard chatListConnectionScope == scope else { return .init() }
        return .init(restoring:stored)
    }

    @discardableResult
    func setEditorTapEnabled(_ enabled:Bool,for scope:NativeChatListConnectionScope,
                             read:(String)->String? = { UserDefaults.standard.string(forKey:$0) },
                             write:(String,String)->Void = { UserDefaults.standard.set($0,forKey:$1) }) -> Bool {
        guard !Task.isCancelled, chatListConnectionScope == scope,
              let key = MessageTapPreferences.storageKey(owner:scope.owner) else { return false }
        var preferences = MessageTapPreferences(restoring:read(key))
        guard !Task.isCancelled, chatListConnectionScope == scope else { return false }
        preferences.enableDoubleEdit(enabled)
        write(preferences.encoded,key)
        return true
    }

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
