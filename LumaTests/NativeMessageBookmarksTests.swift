import XCTest
@testable import ProMax

@MainActor final class NativeMessageBookmarksTests: XCTestCase {
    let a = BookmarkLease(owner:7,generation:3)
    let ref = MessageBookmark(chat:-12,message:100,time:54321)
    private func memory() -> (MessageBookmarkIndex,Snapshot) {
        let snapshot = Snapshot()
        let index = MessageBookmarkIndex(read:{ snapshot.saved[$0] },write:{ snapshot.saved[$0]=$1 })
        return (index,snapshot)
    }
    private final class Snapshot { var saved:[Int:Data]=[:] }

    func testFreshFileAndRestartKeepOnlyCoordinatesAndRemove() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let first = MessageBookmarkIndex.localFiles { root }
        XCTAssertEqual(try first.list(a,current:{self.a}),[])
        try first.set(true,ref,lease:a,current:{self.a})
        let fresh=MessageBookmarkIndex.localFiles { root }
        let reconnected=BookmarkLease(owner:a.owner,generation:8)
        XCTAssertEqual(try fresh.list(reconnected,current:{reconnected}),[ref])
        let data=try XCTUnwrap(try fresh.read(a.owner))
        let object=try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        XCTAssertEqual(Set(object.keys),["owner","refs","version"])
        let rows=try XCTUnwrap(object["refs"] as? [[String:Any]])
        XCTAssertEqual(rows.count,1); XCTAssertEqual(Set(rows[0].keys),["chat","message","time"])
        try fresh.set(false,ref,lease:reconnected,current:{reconnected})
        XCTAssertNil(try first.read(a.owner))
    }
    func testIsolationAcrossSameRoomAndOwnerCycle() async throws {
        let (index,_)=memory(), b=BookmarkLease(owner:99,generation:4)
        try index.set(true,ref,lease:a,current:{self.a})
        XCTAssertEqual(try index.list(b,current:{b}),[])
        XCTAssertThrowsError(try index.list(a,current:{b}))
        XCTAssertThrowsError(try index.set(true,ref,lease:b,current:{nil}))
        let back=BookmarkLease(owner:a.owner,generation:5)
        XCTAssertThrowsError(try index.removeAll(a,current:{back}))
        XCTAssertEqual(try index.list(back,current:{back}),[ref])
        try index.removeAll(b,current:{b}); XCTAssertEqual(try index.list(back,current:{back}),[ref])
    }
    func testIdempotentAndIndependentOfMatchingIDsElsewhere() async throws {
        let (index,_)=memory(), other=MessageBookmark(chat:14,message:ref.message,time:ref.time)
        for x in [ref,ref,other] { try index.set(true,x,lease:a,current:{self.a}) }
        XCTAssertEqual(try index.list(a,current:{self.a}),[other,ref])
        try index.set(false,ref,lease:a,current:{self.a})
        XCTAssertEqual(try index.list(a,current:{self.a}),[other])
    }
    func testBadDataAndSubstitutedOwnerNeverOverwrite() async throws {
        let (index,backend)=memory()
        for bad in ["not JSON", #"{"version":1,"owner":8,"refs":[]}"#,
                    #"{"version":9,"owner":7,"refs":[]}"#,
                    #"{"version":1,"owner":7,"refs":[{"chat":0,"message":1,"time":1}]}"#,
                    String(repeating:"0",count:MessageBookmarkIndex.byteLimit+1)] {
            let bytes=Data(bad.utf8);backend.saved[a.owner]=bytes
            XCTAssertThrowsError(try index.set(true,ref,lease:a,current:{self.a}))
            XCTAssertEqual(backend.saved[a.owner],bytes)
        }
    }
    func testExplicitClearAndBadRefs() async throws {
        let (index,backend)=memory()
        for bad in [MessageBookmark(chat:0,message:1,time:10),.init(chat:9,message:0,time:10),.init(chat:9,message:1,time:0)] {
            XCTAssertThrowsError(try index.set(true,bad,lease:a,current:{self.a}))
        }
        try index.set(true,ref,lease:a,current:{self.a})
        XCTAssertThrowsError(try index.removeAll(a,current:{nil}))
        try index.removeAll(a,current:{self.a});XCTAssertNil(backend.saved[a.owner])
    }
    func testScopeChangedDuringReadPreventsWrite() async throws {
        var scope:BookmarkLease?=a
        let index=MessageBookmarkIndex(read:{ _ in scope=nil; return nil },write:{ _,_ in XCTFail("stale write") })
        XCTAssertThrowsError(try index.set(true,ref,lease:a,current:{scope}))
    }
    func testWriteFailureDoesNotClaimSuccess() async throws {
        let index=MessageBookmarkIndex(read:{ _ in nil },write:{ _,_ in throw CocoaError(.fileWriteUnknown) })
        XCTAssertThrowsError(try index.set(true,ref,lease:a,current:{self.a}))
        XCTAssertEqual(try index.list(a,current:{self.a}),[])
    }
    func testCapacityIsBoundedWithoutEviction() async throws {
        let (index,backend)=memory()
        let rows=(1...MessageBookmarkIndex.limit).map { ["chat":1,"message":$0,"time":3000] }
        let bytes=try JSONSerialization.data(withJSONObject:["version":1,"owner":a.owner,"refs":rows])
        backend.saved[a.owner]=bytes
        XCTAssertThrowsError(try index.set(true,ref,lease:a,current:{self.a}))
        XCTAssertEqual(backend.saved[a.owner],bytes)
    }
    func testJumpOnlyToExactCurrentVisibleRow() async throws {
        let jump=BookmarkJump(lease:a,ref:ref)
        let newer=BookmarkLease(owner:a.owner,generation:a.generation+1)
        func matches(_ live:BookmarkLease?,_ room:BookmarkLease?,_ chat:Int,_ msg:String,_ when:Int,_ visible:Bool)->Bool {
            jump.matches(lease:live,room:room,chat:chat,messageID:msg,time:when,available:visible)
        }
        XCTAssertTrue(matches(a,a,-12,"100",54321,true))
        XCTAssertFalse(matches(newer,a,-12,"100",54321,true))
        XCTAssertFalse(matches(a,newer,-12,"100",54321,true))
        XCTAssertFalse(matches(nil,a,-12,"100",54321,true))
        XCTAssertFalse(matches(a,a,12,"100",54321,true))
        XCTAssertFalse(matches(a,a,-12,"0100",54321,true))
        XCTAssertFalse(matches(a,a,-12,"100",54322,true))
        XCTAssertFalse(matches(a,a,-12,"100",54321,false))
    }
}
