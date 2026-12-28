import Foundation

extension MaxSession {
    // Local editor limit only. Never truncate a reviewed file or transmit it.
    func reviewedTextDraft(_ item: ReviewedAttachment, in room: NativeDraftSendLedger.Room) -> String? {
        guard !item.photo, chatListConnectionScope?.owner == room.account,
              attachmentReviewAllowed(account:room.account,generation:room.generation,chat:room.chat),
              options(in:room)?.formatted == false,
              let draft = draftLedger.text(in:room), draft.utf16.count < 4096,
              let value = String(data:item.bytes,encoding:.utf8),
              !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return nil }
        let result = draft.isEmpty ? value : draft + "\n" + value
        return result.utf16.count <= 4096 ? result : nil
    }

    func appendReviewedText(_ item: ReviewedAttachment, in room: NativeDraftSendLedger.Room) -> Bool {
        guard let result = reviewedTextDraft(item,in:room) else { return false }
        editDraft(result,in:room)
        return draftLedger.text(in:room) == result
    }
}
