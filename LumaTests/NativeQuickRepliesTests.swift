import XCTest
@testable import ProMax

final class NativeQuickRepliesTests: XCTestCase {
    @MainActor private func context(_ owner: Int = 1, generation: Int = 1) throws
        -> (NativeDraftSendLedger, NativeQuickReplyRoute) {
        var ledger = NativeDraftSendLedger()
        ledger.ready(account: owner, generation: generation)
        let room = try XCTUnwrap(ledger.open(chat: 7, restored: ""))
        return (ledger, NativeQuickReplyRoute(room: room))
    }

    @MainActor func testEditorTokenRejectsCallbacksFromPreviousEditOfSameTemplate() async throws {
        let item = try NativeQuickReply.make(title: "Status", text: "Later")
        let editor = NativeQuickReplyEditingState()
        XCTAssertTrue(editor.begin(item))
        let first = try XCTUnwrap(editor.draft)
        XCTAssertNotEqual(first.id, item.id)
        XCTAssertFalse(editor.begin(item))
        editor.cancel(first.id)
        XCTAssertTrue(editor.begin(item))
        let next = try XCTUnwrap(editor.draft)
        XCTAssertNotEqual(next.id, first.id)
        XCTAssertEqual(next.itemID, first.itemID)
        editor.update(\.title, value: "Status update", editID: next.id)
        editor.update(\.title, value: "stale", editID: first.id)
        editor.update(\.text, value: "stale", editID: first.id)
        editor.cancel(first.id)
        XCTAssertEqual(editor.value(\.title, editID: first.id), "")
        XCTAssertNil(editor.current(first.id))
        let result = try XCTUnwrap(editor.current(next.id)).makeItem()
        XCTAssertEqual(result, try NativeQuickReply.make(id: item.id, title: "Status update", text: "Later"))
    }

    @MainActor func testFixtureStoreSurvivesNavigationAndStillChecksOwnerAndSnapshot() async throws {
        let (_, initial) = try context()
        let presentation = NativeQuickReplyPresentation()
        XCTAssertTrue(presentation.request(currentRoom: initial.room))
        let route = try XCTUnwrap(presentation.route)
        XCTAssertTrue(presentation.didAppear(route, currentRoom: route.room))
        let first = presentation.previewStorage.store
        let live = { presentation.admits(route, currentRoom: route.room) }
        let empty = try first.load(route, allowed: live)
        let item = try NativeQuickReply.make(title: "Status", text: "Later")
        let created = try first.change(.save(item, new: true), expected: empty, route: route, allowed: live)
        let renamed = try NativeQuickReply.make(id: item.id, title: "Status update", text: item.text)
        let otherView = presentation.previewStorage.store
        let edited = try otherView.change(.save(renamed, new: false), expected: created, route: route, allowed: live)
        XCTAssertThrowsError(try first.change(.remove(item.id), expected: created, route: route, allowed: live))
        presentation.close(route)
        XCTAssertThrowsError(try first.selected(renamed, expected: edited, route: route, allowed: live))
        XCTAssertTrue(presentation.request(currentRoom: initial.room))
        let reopened = try XCTUnwrap(presentation.route)
        XCTAssertNotEqual(reopened, route)
        XCTAssertTrue(presentation.didAppear(reopened, currentRoom: reopened.room))
        let reopenedLive = { presentation.admits(reopened, currentRoom: reopened.room) }
        let fresh = presentation.previewStorage.store
        XCTAssertEqual(try fresh.load(reopened, allowed: reopenedLive).items, [renamed])
        XCTAssertEqual(try fresh.selected(renamed, expected: edited, route: reopened, allowed: reopenedLive), "Later")
        let (_, otherOwner) = try context(2)
        XCTAssertTrue(try fresh.load(otherOwner, allowed: { true }).items.isEmpty)
    }

    @MainActor func testPresentationAdmissionReadsLiveRouteAndRoom() async throws {
        let (_, first) = try context()
        let presentation = NativeQuickReplyPresentation()
        var room: NativeDraftSendLedger.Room? = first.room
        let captured = { presentation.admits(first, currentRoom: room) }
        XCTAssertFalse(captured())
        presentation.route = first
        XCTAssertFalse(captured(), "A navigation request is not a mounted destination")
        XCTAssertTrue(presentation.didAppear(first, currentRoom: first.room))
        XCTAssertTrue(captured())
        room = nil
        XCTAssertFalse(captured())
        room = first.room
        let replacement = NativeQuickReplyRoute(room: first.room)
        presentation.route = replacement
        XCTAssertFalse(captured())
        XCTAssertFalse(presentation.admits(replacement, currentRoom: room))
        XCTAssertTrue(presentation.didAppear(replacement, currentRoom: replacement.room))
        XCTAssertTrue(presentation.admits(replacement, currentRoom: room))
        presentation.route = nil
        XCTAssertFalse(presentation.admits(replacement, currentRoom: room))
    }

    @MainActor func testPresentationDoesNotReadBeforeAdmissionOrWriteAfterRevocation() async throws {
        let (_, route) = try context()
        let presentation = NativeQuickReplyPresentation()
        var reads = 0, writes = 0
        let store = NativeQuickReplyStore(read: { _ in reads += 1; return nil },
                                          write: { _, _ in writes += 1 })
        let allowed = { presentation.admits(route, currentRoom: route.room) }
        XCTAssertThrowsError(try store.load(route, allowed: allowed))
        XCTAssertEqual(reads, 0)
        presentation.route = route
        XCTAssertThrowsError(try store.load(route, allowed: allowed))
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(presentation.didAppear(route, currentRoom: route.room))
        let empty = try store.load(route, allowed: allowed)
        XCTAssertEqual(reads, 1)
        presentation.route = nil
        let item = try NativeQuickReply.make(title: "Ready", text: "later")
        XCTAssertThrowsError(try store.change(.save(item, new: true), expected: empty,
                                              route: route, allowed: allowed))
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(writes, 0)
    }

    @MainActor func testComposerNavigationRequestWaitsForExactMountedChild() async throws {
        let (_, initial) = try context()
        let presentation = NativeQuickReplyPresentation()
        XCTAssertFalse(presentation.request(currentRoom: nil))
        XCTAssertTrue(presentation.request(currentRoom: initial.room))
        let route = try XCTUnwrap(presentation.route)
        XCTAssertFalse(presentation.request(currentRoom: initial.room))
        XCTAssertFalse(presentation.admits(route, currentRoom: initial.room))
        presentation.presenterDidAppear() // duplicate appearance before departure
        XCTAssertEqual(presentation.route, route)
        presentation.presenterDidDisappear() // underlying chat is pushed away
        XCTAssertEqual(presentation.route, route)
        XCTAssertFalse(presentation.admits(route, currentRoom: initial.room))
        XCTAssertTrue(presentation.didAppear(route, currentRoom: route.room))
        XCTAssertTrue(presentation.admits(route, currentRoom: initial.room))
        presentation.presenterDidAppear() // e.g. cancelled interactive return
        XCTAssertTrue(presentation.admits(route, currentRoom: initial.room))
        presentation.close(route)
        XCTAssertNil(presentation.route)
        XCTAssertNil(presentation.mounted)
        XCTAssertFalse(presentation.admits(route, currentRoom: initial.room))
    }

    @MainActor func testAbandonedPushCannotReopenAndLateChildCannotCloseReplacement() async throws {
        let (_, context) = try context()
        let presentation = NativeQuickReplyPresentation()
        XCTAssertTrue(presentation.request(currentRoom: context.room))
        let abandoned = try XCTUnwrap(presentation.route)
        presentation.presenterDidDisappear()
        presentation.presenterDidAppear()
        XCTAssertNil(presentation.route)
        XCTAssertFalse(presentation.didAppear(abandoned, currentRoom: abandoned.room))
        XCTAssertTrue(presentation.request(currentRoom: context.room))
        let current = try XCTUnwrap(presentation.route)
        XCTAssertNotEqual(abandoned, current)
        XCTAssertTrue(presentation.didAppear(current, currentRoom: current.room))
        XCTAssertFalse(presentation.didAppear(abandoned, currentRoom: abandoned.room))
        presentation.close(abandoned)
        XCTAssertTrue(presentation.admits(current, currentRoom: context.room))
        presentation.route = nil // system back/pop binding writes nil
        XCTAssertNil(presentation.mounted)
    }

    @MainActor func testPendingAndMountedRouteRevocationCannotSurviveRoomGenerationChange() async throws {
        let (_, oldRoom) = try context()
        let (_, replacementRoom) = try context(generation: 2)
        let presentation = NativeQuickReplyPresentation()
        XCTAssertTrue(presentation.request(currentRoom: oldRoom.room))
        let first = try XCTUnwrap(presentation.route)
        presentation.reconcile(currentRoom: replacementRoom.room)
        XCTAssertNil(presentation.route)
        XCTAssertFalse(presentation.didAppear(first, currentRoom: first.room))
        XCTAssertTrue(presentation.request(currentRoom: oldRoom.room))
        let second = try XCTUnwrap(presentation.route)
        XCTAssertTrue(presentation.didAppear(second, currentRoom: second.room))
        presentation.reconcile(currentRoom: nil)
        XCTAssertNil(presentation.mounted)
        XCTAssertFalse(presentation.admits(second, currentRoom: oldRoom.room))
        XCTAssertFalse(presentation.didAppear(second, currentRoom: second.room))
    }

    @MainActor func testInitiallyInvalidChildCannotMountOrReviveAndLateMountCannotRevokeNewRoute() async throws {
        let (_, initial) = try context()
        let (_, other) = try context(generation: 2)
        let presentation = NativeQuickReplyPresentation()
        XCTAssertTrue(presentation.request(currentRoom: initial.room))
        let missing = try XCTUnwrap(presentation.route)
        XCTAssertFalse(presentation.didAppear(missing, currentRoom: nil))
        XCTAssertNil(presentation.route)
        XCTAssertFalse(presentation.didAppear(missing, currentRoom: initial.room))
        XCTAssertTrue(presentation.request(currentRoom: initial.room))
        let mismatched = try XCTUnwrap(presentation.route)
        XCTAssertFalse(presentation.didAppear(mismatched, currentRoom: other.room))
        XCTAssertNil(presentation.route)
        XCTAssertTrue(presentation.request(currentRoom: other.room))
        let current = try XCTUnwrap(presentation.route)
        XCTAssertTrue(presentation.didAppear(current, currentRoom: other.room))
        XCTAssertFalse(presentation.didAppear(missing, currentRoom: nil))
        XCTAssertTrue(presentation.admits(current, currentRoom: other.room))
    }

    @MainActor func testCRUDRoundTripAndIsolation() async throws {
        var storage: [String: String] = [:]
        let store = NativeQuickReplyStore(read: { storage[$0] }, write: { storage[$0] = $1 })
        let (ledger, route) = try context()
        let current = { NativeQuickReplyRoute.allowed(route.room, ledger: ledger) }
        let empty = try store.load(route, allowed: current)
        let first = try NativeQuickReply.make(title: "  Обед  ", text: "Скоро буду 👋")
        let added = try store.change(.save(first, new: true), expected: empty, route: route, allowed: current)
        XCTAssertEqual(first.title, "Обед")
        XCTAssertEqual(try store.load(route, allowed: current), added)
        XCTAssertEqual(try store.selected(first, expected: added, route: route, allowed: current), first.text)
        let changed = try NativeQuickReply.make(id: first.id, title: "Звонок", text: "Перезвоню\nпозже")
        let edited = try store.change(.save(changed, new: false), expected: added, route: route, allowed: current)
        XCTAssertEqual(edited.items, [changed])
        let (otherLedger, other) = try context(2)
        let allowedOther = { NativeQuickReplyRoute.allowed(other.room, ledger: otherLedger) }
        XCTAssertEqual(try store.load(other, allowed: allowedOther).items, [])
        XCTAssertThrowsError(try store.change(.remove(first.id), expected: edited, route: other, allowed: allowedOther))
        let deleted = try store.change(.remove(first.id), expected: edited, route: route, allowed: current)
        XCTAssertTrue(deleted.items.isEmpty)
        XCTAssertEqual(try store.load(route, allowed: current), empty)
        XCTAssertEqual(storage.keys.sorted(), ["quick-replies.v1.account.1"])
    }

    @MainActor func testPendingOrStaleGenerationRejectsInsertAndStorageAccess() async throws {
        var reads = 0, writes = 0
        let store = NativeQuickReplyStore(read: { _ in reads += 1; return nil }, write: { _,_ in writes += 1 })
        var (ledger, route) = try context()
        let current = { NativeQuickReplyRoute.allowed(route.room, ledger: ledger) }
        let empty = try store.load(route, allowed: current)
        let reply = try NativeQuickReply.make(title: "Ready", text: "reply")
        ledger.edit("existing", in: route.room)
        let attempt = try XCTUnwrap(ledger.claim(route.room))
        XCTAssertFalse(current())
        XCTAssertThrowsError(try store.load(route, allowed: current))
        XCTAssertThrowsError(try store.change(.save(reply, new: true), expected: empty, route: route, allowed: current))
        XCTAssertTrue(ledger.beginTransmission(attempt))
        ledger.notConfirmed(attempt)
        XCTAssertFalse(current())
        ledger.disconnected(generation: 1)
        ledger.ready(account: 2, generation: 2)
        _ = ledger.open(chat: 7, restored: "other")
        XCTAssertFalse(current())
        ledger.ready(account: 1, generation: 3)
        _ = ledger.open(chat: 7, restored: "returned")
        XCTAssertFalse(current())
        XCTAssertThrowsError(try store.selected(reply, expected: empty, route: route, allowed: current))
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(writes, 0)
    }

    @MainActor func testCorruptionWriteFailureAndConcurrentMutationDoNotOverwrite() async throws {
        var storage: String?
        var failWrite = false
        let store = NativeQuickReplyStore(read: { _ in storage }, write: {
            if failWrite { throw NativeQuickReplyError.unavailable }
            storage = $1
        })
        let (_, route) = try context()
        let blank = try store.load(route, allowed: { true })
        let item = try NativeQuickReply.make(title: "Reply", text: "Hello")
        let saved = try store.change(.save(item, new: true), expected: blank, route: route, allowed: { true })
        let prior = storage
        XCTAssertThrowsError(try store.change(.save(item, new: true), expected: blank, route: route, allowed: { true }))
        XCTAssertThrowsError(try store.selected(item, expected: blank, route: route, allowed: { true }))
        XCTAssertEqual(storage, prior)
        failWrite = true
        XCTAssertThrowsError(try store.change(.remove(item.id), expected: saved, route: route, allowed: { true }))
        XCTAssertEqual(storage, prior)
        failWrite = false
        for corrupt in ["{bad", "{\"version\":1,\"owner\":2,\"items\":[]}", String(repeating: "x",count:NativeQuickReplyStore.maxStoredBytes + 1)] {
            storage = corrupt
            XCTAssertThrowsError(try store.load(route, allowed: { true }))
            XCTAssertThrowsError(try store.change(.save(item, new: true), expected: blank, route: route, allowed: { true }))
            XCTAssertEqual(storage, corrupt)
        }
    }

    @MainActor func testRevocationDuringReadCannotExposeOrOverwriteTemplates() async throws {
        var valid = true
        var writes = 0
        let store = NativeQuickReplyStore(read: { _ in valid = false; return nil }, write: { _,_ in writes += 1 })
        let (_, route) = try context()
        let current = { valid }
        let empty = NativeQuickReplySnapshot(version: 1, owner: route.room.account, items: [])
        let item = try NativeQuickReply.make(title: "Private", text: "example")
        XCTAssertThrowsError(try store.load(route, allowed: current))
        valid = true
        XCTAssertThrowsError(try store.change(.save(item,new:true),expected:empty,route:route,allowed:current))
        XCTAssertEqual(writes, 0)
    }

    @MainActor func testValidationAndCapacity() async throws {
        XCTAssertThrowsError(try NativeQuickReply.make(title: " ", text: "test"))
        XCTAssertThrowsError(try NativeQuickReply.make(title: "multi\nline", text: "test"))
        XCTAssertThrowsError(try NativeQuickReply.make(title: "valid", text: "\n "))
        XCTAssertThrowsError(try NativeQuickReply.make(title: "valid", text: String(repeating: "👋",count:513)))
        XCTAssertNoThrow(try NativeQuickReply.make(title: "valid", text: String(repeating: "👋",count:512)))
        var saved: String?
        let store = NativeQuickReplyStore(read: { _ in saved }, write: { saved = $1 })
        let (_, route) = try context()
        var value = try store.load(route, allowed: { true })
        for i in 0..<NativeQuickReplyStore.maxItems {
            let item = try NativeQuickReply.make(title: "Item \(i)", text: "Body")
            value = try store.change(.save(item,new:true), expected:value,route:route,allowed:{ true })
        }
        let item = try NativeQuickReply.make(title: "Extra", text: "extra")
        XCTAssertThrowsError(try store.change(.save(item,new:true),expected:value,route:route,allowed:{ true }))
        XCTAssertEqual(try store.load(route, allowed: { true }), value)
    }

    @MainActor func testInsertKeepsDraftAndRemainsEditingUntilExplicitClaim() async throws {
        var (ledger, route) = try context()
        ledger.edit("Текущий черновик🙂", in: route.room)
        let original = try XCTUnwrap(ledger.text(in: route.room))
        let combined = NativeQuickReplyStore.appended("Шаблон\nстрока 2", to: original)
        XCTAssertEqual(combined, original + "\nШаблон\nстрока 2")
        XCTAssertEqual(NativeQuickReplyStore.appended("reply", to: ""), "reply")
        XCTAssertEqual(NativeQuickReplyStore.appended("reply", to: "a\n"), "a\nreply")
        XCTAssertTrue(ledger.edit(combined, in: route.room))
        XCTAssertEqual(ledger.status(in: route.room), .editing)
        ledger.edit(combined + "!", in: route.room)
        XCTAssertEqual(ledger.status(in: route.room), .editing)
        let attempt = try XCTUnwrap(ledger.claim(route.room))
        XCTAssertEqual(attempt.text, combined + "!")
    }
}
