import Foundation
import XCTest
@testable import ProMax

final class NativeChatNoteTests:XCTestCase {
    private enum FakeFailure:Error { case io }
    @MainActor private final class Fake {
        var values=[String:String]()
        var reads=[String](),writes=[String]()
        var afterRead:(()->Void)?
        var afterWrite:(()->Void)?
        var dropWrite=false,failWrite=false
        var store:NativeChatNoteStore {
            NativeChatNoteStore(read:{ key in
                self.reads.append(key)
                let value=self.values[key]
                self.afterRead?()
                return value
            },write:{ key,value in
                self.writes.append(key)
                if self.failWrite { throw FakeFailure.io }
                if !self.dropWrite { self.values[key]=value }
                self.afterWrite?()
            })
        }
    }

    private func route(_ owner:Int=901,_ chat:Int=41,_ generation:Int=1) -> NativeChatNoteRoute {
        .init(room:.init(account:owner,generation:generation,chat:chat))
    }

    #if canImport(SwiftUI)
    @MainActor func testLivePresentationNonceRejectsDismissedOrSupersededEditor() {
        let presentation = NativeChatNotePresentation()
        let first = route(), replacement = route()
        let callback: @MainActor () -> Bool = { presentation.owns(first) }
        XCTAssertFalse(callback())
        presentation.route = first
        XCTAssertTrue(callback())
        presentation.route = replacement
        XCTAssertFalse(callback())
        XCTAssertTrue(presentation.owns(replacement))
        presentation.route = nil
        XCTAssertFalse(presentation.owns(replacement))
    }
    #endif

    @MainActor func testExplicitSaveReadEditAndDeletePerExactAccountChat() async throws {
        let fake=Fake(),store=fake.store
        let a=route(),b=route(901,42),c=route(902,41)
        let empty=try store.load(a,allowed:{ true })
        XCTAssertNil(empty.text)
        XCTAssertTrue(fake.writes.isEmpty)
        let created=try store.save("My note",expected:empty,route:a,allowed:{ true })
        XCTAssertEqual(created.text,"My note")
        XCTAssertNil(try store.load(b,allowed:{ true }).text)
        XCTAssertNil(try store.load(c,allowed:{ true }).text)
        // New presentation/generation can load the same owner+chat record.
        let reopened=route(901,41,2)
        let current=try store.load(reopened,allowed:{ true })
        XCTAssertEqual(current.text,"My note")
        let updated=try store.save("Edited",expected:current,route:reopened,allowed:{ true })
        XCTAssertEqual(updated.text,"Edited")
        XCTAssertThrowsError(try store.delete(expected:updated,route:reopened,confirmed:false,allowed:{ true }))
        XCTAssertEqual(try store.load(reopened,allowed:{ true }).text,"Edited")
        XCTAssertNil(try store.delete(expected:updated,route:reopened,confirmed:true,allowed:{ true }).text)
        XCTAssertNil(try store.load(reopened,allowed:{ true }).text)
        let tombstone=try XCTUnwrap(fake.values["chat-note.v1.account.901.chat.41"])
        let object=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(tombstone.utf8)) as? [String:Any])
        XCTAssertEqual(object["version"] as? Int,2)
        XCTAssertNil(object["text"])
        XCTAssertFalse(tombstone.contains("Edited"))
        XCTAssertFalse(tombstone.contains("My note"))
        XCTAssertEqual(Set(fake.writes),["chat-note.v1.account.901.chat.41"])
    }

    @MainActor func testWrongScopeOrRetiredPresentationNeverReadsOrWrites() async throws {
        let fake=Fake(),store=fake.store
        let a=route(),b=route(902,41),sameRoomNewRoute=route()
        XCTAssertThrowsError(try store.load(a,allowed:{ false }))
        XCTAssertThrowsError(try store.load(route(0),allowed:{ true }))
        XCTAssertThrowsError(try store.load(route(901,0),allowed:{ true }))
        XCTAssertTrue(fake.reads.isEmpty)
        let empty=try store.load(a,allowed:{ true })
        let before=fake.reads
        for other in [b,route(901,42),sameRoomNewRoute,route(901,41,2)] {
            XCTAssertThrowsError(try store.save("Not admitted",expected:empty,route:other,allowed:{ true }))
        }
        XCTAssertEqual(fake.reads,before)
        XCTAssertThrowsError(try store.save("Not admitted",expected:empty,route:a,allowed:{ false }))
        XCTAssertTrue(fake.writes.isEmpty)
    }

    @MainActor func testRevocationDuringReadAndBeforeWriteNeverExposesOrCommits() async throws {
        let fake=Fake(),store=fake.store,a=route()
        var allowed=true
        let empty=try store.load(a,allowed:{ allowed })
        fake.afterRead={ allowed=false }
        XCTAssertThrowsError(try store.load(a,allowed:{ allowed }))
        allowed=true
        XCTAssertThrowsError(try store.save("No commit",expected:empty,route:a,allowed:{ allowed }))
        XCTAssertTrue(fake.writes.isEmpty)
        fake.afterRead=nil
        allowed=true
        let saved=try store.save("Committed by user",expected:empty,route:a,allowed:{ allowed })
        fake.afterRead={ allowed=false }
        XCTAssertThrowsError(try store.delete(expected:saved,route:a,confirmed:true,allowed:{ allowed }))
        XCTAssertEqual(fake.writes.count,1)
    }

    @MainActor func testStaleAndABARecordsCannotOverwriteOrDeleteNewRevision() async throws {
        let fake=Fake(),store=fake.store,a=route()
        let first=try store.save("A",expected:store.load(a,allowed:{ true }),route:a,allowed:{ true })
        let another=route()
        let loaded=try store.load(another,allowed:{ true })
        let changed=try store.save("B",expected:loaded,route:another,allowed:{ true })
        _=try store.save("A",expected:changed,route:another,allowed:{ true })
        XCTAssertEqual(try store.load(a,allowed:{ true }).text,"A")
        let count=fake.writes.count
        XCTAssertThrowsError(try store.save("Stale",expected:first,route:a,allowed:{ true }))
        XCTAssertThrowsError(try store.delete(expected:first,route:a,confirmed:true,allowed:{ true }))
        XCTAssertEqual(fake.writes.count,count)
        XCTAssertEqual(try store.load(a,allowed:{ true }).text,"A")
    }

    @MainActor func testAbsentCreateDeleteABACannotResurrectStaleEditor() async throws {
        let fake=Fake(),store=fake.store
        let stale=route(),writer=route()
        let absent=try store.load(stale,allowed:{ true })
        let created=try store.save("First private text",expected:store.load(writer,allowed:{ true }),route:writer,allowed:{ true })
        let removed=try store.delete(expected:created,route:writer,confirmed:true,allowed:{ true })
        XCTAssertNil(removed.text)
        let count=fake.writes.count
        XCTAssertThrowsError(try store.save("Stale resurrection",expected:absent,route:stale,allowed:{ true })) {
            XCTAssertEqual($0 as? NativeChatNoteError,.stale)
        }
        XCTAssertEqual(fake.writes.count,count)
        XCTAssertNil(try store.load(stale,allowed:{ true }).text)

        // Tombstone-to-tombstone ABA also changes revision, with no text
        // retained in either marker. A genuinely fresh editor remains usable.
        let staleTombstone=try store.load(stale,allowed:{ true })
        let next=try store.save("Second private text",expected:removed,route:writer,allowed:{ true })
        _=try store.delete(expected:next,route:writer,confirmed:true,allowed:{ true })
        let secondCount=fake.writes.count
        XCTAssertThrowsError(try store.save("Stale after second delete",expected:staleTombstone,route:stale,allowed:{ true })) {
            XCTAssertEqual($0 as? NativeChatNoteError,.stale)
        }
        XCTAssertEqual(fake.writes.count,secondCount)
        let fresh=try store.load(stale,allowed:{ true })
        XCTAssertEqual(try store.save("Fresh explicit note",expected:fresh,route:stale,allowed:{ true }).text,"Fresh explicit note")
    }

    @MainActor func testStrictUTF8RejectsMalformedAndOverBoundBytes() async throws {
        let valid=Data("Привет, note".utf8)
        XCTAssertEqual(try NativeChatNoteStore.strictRawUTF8(valid),"Привет, note")
        for bytes in [Data([0xC0,0xAF]),Data([0xFF]),Data([0xED,0xA0,0x80]),
                      Data("{\"text\":\"".utf8)+Data([0xFF])+Data("\"}".utf8),
                      Data(repeating:0x61,count:NativeChatNoteStore.maxStoredBytes+1)] {
            XCTAssertThrowsError(try NativeChatNoteStore.strictRawUTF8(bytes)) {
                XCTAssertEqual($0 as? NativeChatNoteError,.corrupt)
            }
        }
        // A genuine U+FFFD is allowed as UTF-8 bytes; invalid byte 0xFF
        // must never be silently converted into that same String.
        XCTAssertEqual(try NativeChatNoteStore.strictRawUTF8(Data("�".utf8)),"�")
    }

    @MainActor func testTombstoneWithTextAndLiveRecordWithoutTextAreCorrupt() async throws {
        let fake=Fake(),store=fake.store,a=route(),key="chat-note.v1.account.901.chat.41"
        let saved=try store.save("Text",expected:store.load(a,allowed:{true}),route:a,allowed:{true})
        let marker=try store.delete(expected:saved,route:a,confirmed:true,allowed:{true})
        XCTAssertNil(marker.text)
        let raw=try XCTUnwrap(fake.values[key])
        var object=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any])
        object["text"]="Unexpected content"
        fake.values[key]=String(decoding:try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys,.withoutEscapingSlashes]),as:UTF8.self)
        XCTAssertThrowsError(try store.load(a,allowed:{true})) { XCTAssertEqual($0 as? NativeChatNoteError,.corrupt) }
        object.removeValue(forKey:"text");object["version"]=1
        fake.values[key]=String(decoding:try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys,.withoutEscapingSlashes]),as:UTF8.self)
        XCTAssertThrowsError(try store.load(a,allowed:{true})) { XCTAssertEqual($0 as? NativeChatNoteError,.corrupt) }
    }

    @MainActor func testEmptyOversizeCorruptAndUnconfirmedNeverSilentlyOverwrite() async throws {
        let fake=Fake(),store=fake.store,a=route()
        let empty=try store.load(a,allowed:{ true })
        for invalid in ["","  \n",String(repeating:"я",count:NativeChatNoteStore.maxTextBytes)] {
            XCTAssertThrowsError(try store.save(invalid,expected:empty,route:a,allowed:{ true }))
        }
        XCTAssertTrue(fake.writes.isEmpty)
        let key="chat-note.v1.account.901.chat.41"
        fake.values[key]="{broken"
        XCTAssertThrowsError(try store.load(a,allowed:{ true }))
        XCTAssertThrowsError(try store.save("Do not replace",expected:empty,route:a,allowed:{ true }))
        XCTAssertEqual(fake.values[key],"{broken")
        XCTAssertTrue(fake.writes.isEmpty)
        fake.values[key]=nil
        fake.dropWrite=true
        XCTAssertThrowsError(try store.save("Not confirmed",expected:empty,route:a,allowed:{ true })) {
            XCTAssertEqual($0 as? NativeChatNoteError,.unconfirmed)
        }
        XCTAssertNil(fake.values[key])
        fake.dropWrite=false; fake.failWrite=true
        XCTAssertThrowsError(try store.save("IO failure",expected:empty,route:a,allowed:{ true }))
    }

    @MainActor func testRecordIdentityValidatedEvenIfBackendReturnsForeignValue() async throws {
        let fake=Fake(),store=fake.store,a=route(),b=route(902,41)
        _=try store.save("Private A",expected:store.load(a,allowed:{ true }),route:a,allowed:{ true })
        let aKey="chat-note.v1.account.901.chat.41",bKey="chat-note.v1.account.902.chat.41"
        fake.values[bKey]=fake.values[aKey]
        XCTAssertThrowsError(try store.load(b,allowed:{ true })) {
            XCTAssertEqual($0 as? NativeChatNoteError,.corrupt)
        }
        XCTAssertEqual(fake.writes.count,1)
    }
}
