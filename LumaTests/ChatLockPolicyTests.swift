import XCTest
@testable import ProMax

final class ChatLockPolicyTests: XCTestCase {
    private let first = ChatLockPolicy.Chat(accountID: 1, chatID: -7)!
    private let second = ChatLockPolicy.Chat(accountID: 1, chatID: 12)!
    private let otherAccount = ChatLockPolicy.Chat(accountID: 2, chatID: -7)!

    private func loaded(_ ids: Set<Int64> = [-7]) -> ChatLockPolicy {
        var policy = ChatLockPolicy()
        policy.setScene(.active)
        let ticket = policy.selectAccount(1)!
        XCTAssertTrue(policy.loadSucceeded(ticket, locked: ids))
        return policy
    }

    func testAccountSelectionAndUnknownStorageFailClosed() {
        var policy = ChatLockPolicy()
        policy.setScene(.active)
        let stale = policy.selectAccount(1)!
        let current = policy.selectAccount(2)!
        XCTAssertFalse(policy.loadSucceeded(stale, locked: []))
        XCTAssertFalse(policy.settingsReady)
        XCTAssertFalse(policy.mayDisplayConversation(otherAccount))
        XCTAssertFalse(policy.mayDisplayOrSearchPreview(otherAccount))
        XCTAssertFalse(policy.mayIncludeNotificationBody(otherAccount))
        policy.loadFailed(current)
        XCTAssertFalse(policy.mayIncludeNotificationBody(otherAccount))
        XCTAssertNil(policy.beginAuthentication(otherAccount, purpose: .unlock))

        let retry = policy.selectAccount(2)!
        XCTAssertTrue(policy.loadSucceeded(retry, locked: []))
        XCTAssertTrue(policy.mayDisplayConversation(otherAccount))
        XCTAssertFalse(policy.mayDisplayConversation(first))
        XCTAssertFalse(policy.mayDisplayOrSearchPreview(first))
    }

    func testLockRemovesPreviewSearchAndNotificationEvenWhileTemporarilyUnlocked() {
        var policy = loaded()
        XCTAssertFalse(policy.mayDisplayConversation(first))
        XCTAssertFalse(policy.mayDisplayOrSearchPreview(first))
        XCTAssertFalse(policy.mayIncludeNotificationBody(first))
        XCTAssertTrue(policy.mayDisplayConversation(second))
        XCTAssertTrue(policy.mayDisplayOrSearchPreview(second))
        XCTAssertFalse(policy.mayIncludeNotificationBody(second))
        policy.setNotificationPreviewsHidden(false)
        XCTAssertTrue(policy.mayIncludeNotificationBody(second))
        XCTAssertFalse(policy.mayIncludeNotificationBody(first))
        let ticket = policy.beginAuthentication(first, purpose: .unlock)!
        XCTAssertTrue(policy.recordAuthentication(ticket, succeeded: true))
        XCTAssertTrue(policy.consumeConversationApproval(ticket))
        XCTAssertTrue(policy.mayDisplayConversation(first))
        XCTAssertFalse(policy.mayDisplayOrSearchPreview(first))
        XCTAssertFalse(policy.mayIncludeNotificationBody(first))
        XCTAssertFalse(policy.consumeConversationApproval(ticket))
        policy.closeConversation(first)
        XCTAssertFalse(policy.mayDisplayConversation(first))
    }

    func testNotificationPreviewOptInNeverTransfersAcrossAccountSelection() {
        var policy = loaded([])
        policy.setNotificationPreviewsHidden(false)
        XCTAssertTrue(policy.mayIncludeNotificationBody(first))

        let next = policy.selectAccount(2)!
        XCTAssertTrue(policy.notificationPreviewsHidden)
        policy.setNotificationPreviewsHidden(false)
        XCTAssertTrue(policy.notificationPreviewsHidden)
        XCTAssertFalse(policy.mayIncludeNotificationBody(otherAccount))
        XCTAssertTrue(policy.loadSucceeded(next, locked: []))
        XCTAssertFalse(policy.mayIncludeNotificationBody(otherAccount))

        policy.setNotificationPreviewsHidden(false)
        XCTAssertTrue(policy.mayIncludeNotificationBody(otherAccount))
        let reload = policy.selectAccount(2)!
        XCTAssertTrue(policy.loadSucceeded(reload, locked: []))
        XCTAssertFalse(policy.mayIncludeNotificationBody(otherAccount))
        policy.setNotificationPreviewsHidden(false)
        policy.selectAccount(nil)
        XCTAssertTrue(policy.notificationPreviewsHidden)
        XCTAssertFalse(policy.mayIncludeNotificationBody(otherAccount))
    }

    func testInactiveCoversWithoutInvalidatingLegitimateSystemPrompt() {
        var policy = loaded()
        let ticket = policy.beginAuthentication(first, purpose: .unlock)!
        policy.setScene(.inactive)
        XCTAssertTrue(policy.requiresSnapshotCover)
        XCTAssertFalse(policy.mayDisplayConversation(second))
        XCTAssertFalse(policy.mayDisplayOrSearchPreview(second))
        XCTAssertTrue(policy.recordAuthentication(ticket, succeeded: true))
        XCTAssertNil(policy.approvedRequest)
        XCTAssertFalse(policy.consumeConversationApproval(ticket))
        XCTAssertFalse(policy.mayDisplayConversation(first))

        policy.setScene(.active)
        XCTAssertFalse(policy.requiresSnapshotCover)
        XCTAssertEqual(policy.approvedRequest, ticket)
        XCTAssertTrue(policy.consumeConversationApproval(ticket))
        policy.setScene(.inactive)
        XCTAssertTrue(policy.requiresSnapshotCover)
        XCTAssertFalse(policy.mayDisplayConversation(first))
        policy.setScene(.active)
        XCTAssertTrue(policy.mayDisplayConversation(first))
    }

    func testBackgroundRevokesGrantAndPendingAuthentication() {
        var policy = loaded()
        let old = policy.beginAuthentication(first, purpose: .unlock)!
        policy.setScene(.inactive)
        policy.setScene(.background)
        policy.setScene(.active)
        XCTAssertFalse(policy.recordAuthentication(old, succeeded: true))
        XCTAssertFalse(policy.consumeConversationApproval(old))

        let new = policy.beginAuthentication(first, purpose: .unlock)!
        XCTAssertTrue(policy.recordAuthentication(new, succeeded: true))
        XCTAssertTrue(policy.consumeConversationApproval(new))
        XCTAssertTrue(policy.mayDisplayConversation(first))
        policy.setScene(.background)
        policy.setScene(.active)
        XCTAssertFalse(policy.mayDisplayConversation(first))
        XCTAssertFalse(policy.consumeConversationApproval(new))
    }

    func testAccountSwitchChatExitAndFailedPromptRejectStaleCallbacks() {
        var policy = loaded([-7, 12])
        let firstTicket = policy.beginAuthentication(first, purpose: .unlock)!
        XCTAssertNil(policy.beginAuthentication(second, purpose: .unlock))
        policy.closeConversation(first)
        XCTAssertFalse(policy.recordAuthentication(firstTicket, succeeded: true))
        let secondTicket = policy.beginAuthentication(second, purpose: .unlock)!
        XCTAssertFalse(policy.recordAuthentication(secondTicket, succeeded: false))
        XCTAssertFalse(policy.consumeConversationApproval(secondTicket))
        let oldAccount = policy.beginAuthentication(first, purpose: .unlock)!
        let next = policy.selectAccount(2)!
        XCTAssertTrue(policy.loadSucceeded(next, locked: [-7]))
        XCTAssertFalse(policy.recordAuthentication(oldAccount, succeeded: true))
        XCTAssertFalse(policy.mayDisplayConversation(otherAccount))
        let valid = policy.beginAuthentication(otherAccount, purpose: .unlock)!
        XCTAssertTrue(policy.recordAuthentication(valid, succeeded: true))
        XCTAssertTrue(policy.consumeConversationApproval(valid))
        XCTAssertTrue(policy.mayDisplayConversation(otherAccount))
        XCTAssertFalse(policy.mayDisplayConversation(first))
        policy.selectAccount(nil)
        XCTAssertFalse(policy.mayDisplayConversation(otherAccount))
    }

    func testEnableDisableRequiresFreshAuthenticationAndExactPersistence() {
        var policy = loaded([])
        let enable = policy.beginAuthentication(first, purpose: .enable)!
        XCTAssertNil(policy.proposedLockSettings(enable))
        XCTAssertTrue(policy.recordAuthentication(enable, succeeded: true))
        XCTAssertEqual(policy.proposedLockSettings(enable), Set<Int64>([-7]))
        XCTAssertTrue(policy.mayDisplayConversation(first))
        XCTAssertTrue(policy.commitLockSettings(enable, persisted: [-7]))
        XCTAssertFalse(policy.mayDisplayConversation(first))
        XCTAssertFalse(policy.mayIncludeNotificationBody(first))

        let unlock = policy.beginAuthentication(first, purpose: .unlock)!
        XCTAssertTrue(policy.recordAuthentication(unlock, succeeded: true))
        XCTAssertTrue(policy.consumeConversationApproval(unlock))
        XCTAssertNil(policy.proposedLockSettings(unlock))
        XCTAssertFalse(policy.commitLockSettings(unlock, persisted: []))

        let disable = policy.beginAuthentication(first, purpose: .disable)!
        XCTAssertFalse(policy.mayDisplayConversation(first))
        XCTAssertTrue(policy.recordAuthentication(disable, succeeded: true))
        XCTAssertFalse(policy.mayDisplayOrSearchPreview(first))
        XCTAssertEqual(policy.proposedLockSettings(disable), Set<Int64>())
        XCTAssertTrue(policy.commitLockSettings(disable, persisted: []))
        XCTAssertTrue(policy.mayDisplayConversation(first))
        XCTAssertTrue(policy.mayDisplayOrSearchPreview(first))
    }

    func testStorageFailureAndBackgroundedSettingChangeCannotSilentlyDisable() {
        var policy = loaded()
        let firstDisable = policy.beginAuthentication(first, purpose: .disable)!
        XCTAssertTrue(policy.recordAuthentication(firstDisable, succeeded: true))
        policy.setScene(.background)
        policy.setScene(.active)
        XCTAssertFalse(policy.commitLockSettings(firstDisable, persisted: []))
        XCTAssertFalse(policy.mayDisplayConversation(first))

        let secondDisable = policy.beginAuthentication(first, purpose: .disable)!
        XCTAssertTrue(policy.recordAuthentication(secondDisable, succeeded: true))
        XCTAssertFalse(policy.commitLockSettings(secondDisable, persisted: [12]))
        XCTAssertFalse(policy.settingsReady)
        XCTAssertFalse(policy.mayDisplayConversation(second))
        XCTAssertFalse(policy.mayIncludeNotificationBody(first))
    }
}
