import XCTest
@testable import ProMax

final class InteractionPreferencesTests: XCTestCase {
    func testTabsHideOnlyOptionalAndRetainSelectionByID() {
        var layout = TabBarLayout()
        layout.setVisible(.chats,false)
        layout.setVisible(.settings,false)
        layout.setVisible(.contacts,false)
        XCTAssertEqual(layout.order,[.chats,.calls,.settings])
        XCTAssertEqual(layout.resolvedSelection(.contacts),.chats)
        layout.move(.settings,to:0)
        XCTAssertEqual(layout.order,[.settings,.chats,.calls])
        XCTAssertEqual(layout.resolvedSelection(.calls),.calls)
        XCTAssertEqual(TabBarLayout(restoring:layout.encoded),layout)
        layout.setVisible(.contacts,true)
        layout.setVisible(.contacts,true)
        XCTAssertEqual(layout.order.filter { $0 == .contacts }.count,1)
    }

    func testTabsRecoveryAndMalformedPersistence() {
        XCTAssertEqual(TabBarLayout(restoring:"v1:calls").order,[.chats,.calls,.settings])
        XCTAssertEqual(TabBarLayout(restoring:"v1:chats,settings").order,[.chats,.settings])
        for bad in ["v2:chats,settings","v1:chats,chats","v1:chats,unknown","v1:", "v1:chats,","v1:" + String(repeating:"x",count:129)] {
            XCTAssertEqual(TabBarLayout(restoring:bad).order,PrimaryTab.allCases)
        }
    }

    func testTapPreferencesAreOptInAndReassignable() {
        XCTAssertEqual(MessageTapPreferences().doubleTap,.off)
        XCTAssertEqual(MessageTapPreferences().tripleTap,.off)
        let chosen = MessageTapPreferences(doubleTap:.edit,tripleTap:.deleteForEveryone)
        XCTAssertEqual(MessageTapPreferences(restoring:chosen.encoded),chosen)
        XCTAssertEqual(chosen.action(.double),.edit)
        XCTAssertEqual(chosen.action(.triple),.deleteForEveryone)
        let swapped = MessageTapPreferences(restoring:"v1:copy,edit")
        XCTAssertEqual(swapped.action(.double),.copy)
        XCTAssertEqual(swapped.action(.triple),.edit)
        XCTAssertEqual(MessageTapPreferences(restoring:"v2:edit,deleteForEveryone"),MessageTapPreferences())
    }

    private let target = MessageTapTarget(account:42,chat:-7,message:"123",generation:9)

    func testTripleNeverFiresDoubleFirst() throws {
        var sequence = MessageTapSequence(gapMilliseconds:300)
        let first = try XCTUnwrap(sequence.register(target,atMillis:0))
        let second = try XCTUnwrap(sequence.register(target,atMillis:100))
        XCTAssertNil(sequence.finish(second,atMillis:249))
        let third = try XCTUnwrap(sequence.register(target,atMillis:250))
        XCTAssertNil(sequence.finish(first,atMillis:300))
        XCTAssertNil(sequence.finish(second,atMillis:400))
        XCTAssertEqual(sequence.finish(third,atMillis:550),.triple)
        XCTAssertNil(sequence.finish(third,atMillis:551))
    }

    func testDoubleWaitsAndFourTapsDoNothing() throws {
        var sequence = MessageTapSequence()
        _ = sequence.register(target,atMillis:0)
        let second = try XCTUnwrap(sequence.register(target,atMillis:100))
        XCTAssertNil(sequence.finish(second,atMillis:399))
        XCTAssertEqual(sequence.finish(second,atMillis:400),.double)
        for t in [500,550,600] { _ = sequence.register(target,atMillis:Int64(t)) }
        let fourth = try XCTUnwrap(sequence.register(target,atMillis:650))
        XCTAssertNil(sequence.finish(fourth,atMillis:950))
    }

    func testTargetsCancellationDuplicateEventsAndStaleCallbacks() throws {
        var sequence = MessageTapSequence()
        let other = MessageTapTarget(account:42,chat:-7,message:"124",generation:9)
        _ = sequence.register(target,atMillis:0)
        let second = try XCTUnwrap(sequence.register(target,atMillis:100))
        XCTAssertEqual(sequence.register(target,atMillis:100),second)
        let otherTap = try XCTUnwrap(sequence.register(other,atMillis:150))
        XCTAssertNil(sequence.finish(second,atMillis:400))
        XCTAssertNil(sequence.finish(otherTap,atMillis:450))
        _ = sequence.register(target,atMillis:500)
        let cancelled = try XCTUnwrap(sequence.register(target,atMillis:550))
        sequence.cancel()
        XCTAssertNil(sequence.finish(cancelled,atMillis:850))
        _ = sequence.register(target,atMillis:1000)
        let stale = try XCTUnwrap(sequence.register(target,atMillis:1050))
        XCTAssertNil(sequence.finish(stale,atMillis:1800))
        XCTAssertNil(sequence.register(.init(account:42,chat:-7,message:"temp_1",generation:9),atMillis:2000))
    }

    private func context(_ current: MessageTapTarget? = nil, sender:Int64 = 42, ready:Bool = true,
                         regular:Bool = true, editable:Bool = true, deleteSupported:Bool = true,
                         local:Bool = false, busy:Bool = false) -> MessageTapContext {
        .init(target:current ?? target,sender:sender,sessionReady:ready,confirmedRegular:regular,
              editable:editable,deleteForEveryoneSupported:deleteSupported,localOverride:local,busy:busy)
    }

    func testOwnEditAndDeleteConfirmationOnly() {
        XCTAssertEqual(MessageTapPolicy.intent(.edit,target:target,current:context()),.presentEditor)
        XCTAssertEqual(MessageTapPolicy.intent(.deleteForEveryone,target:target,current:context()),.presentDeleteConfirmation)
        XCTAssertFalse(MessageTapPolicy.canCommitConfirmedDelete(target,current:context(),userConfirmed:false))
        XCTAssertTrue(MessageTapPolicy.canCommitConfirmedDelete(target,current:context(),userConfirmed:true))
        XCTAssertFalse(MessageTapPolicy.canCommitConfirmedDelete(target,current:context(deleteSupported:false),userConfirmed:true))
        XCTAssertFalse(MessageTapPolicy.canCommitConfirmedDelete(target,current:context(sender:43),userConfirmed:true))
        XCTAssertFalse(MessageTapPolicy.canCommitConfirmedDelete(target,current:context(.init(account:42,chat:-7,message:"123",generation:10)),userConfirmed:true))
        for blocked in [context(sender:43),context(ready:false),context(regular:false),context(local:true),context(busy:true)] {
            XCTAssertEqual(MessageTapPolicy.intent(.edit,target:target,current:blocked),.none)
            XCTAssertEqual(MessageTapPolicy.intent(.deleteForEveryone,target:target,current:blocked),.none)
        }
        XCTAssertEqual(MessageTapPolicy.intent(.edit,target:target,current:context(editable:false)),.none)
        XCTAssertEqual(MessageTapPolicy.intent(.off,target:target,current:context()),.none)
    }
}
