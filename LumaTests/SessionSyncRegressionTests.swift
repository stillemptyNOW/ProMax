import XCTest
@testable import ProMax

final class SessionSyncRegressionTests: XCTestCase {
    @MainActor func testLateMetadataAndMixedHistoryPage() async throws {
        let session = MaxSession()
        let newer: Fields = ["id":7, "newMessages":3, "lastMessage":["text":"new", "time":2000] as Fields]
        let older: Fields = [
            "id":7, "title":"Full title", "type":"DIALOG",
            "participants":["1":true, "2":true] as Fields, "muted":true,
            "lastMessage":["text":"old", "time":1000] as Fields
        ]
        let valid: [Fields] = (0..<49).map {
            ["id":$0 + 1, "time":1000 + $0, "sender":2, "text":"ok"]
        }
        var requests = 0
        session.fixture = { op, body in
            switch op {
            case 17: return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"test"]]]
            case 19: return ["profile":["contact":["id":1]], "contacts":[Fields](),
                             "chats":[newer], "chatMarker":10]
            case 53: return ["chats":[older]]
            case 49:
                requests += 1
                if requests == 1 { return ["messages":valid + [["sender":2] as Fields]] }
                XCTAssertEqual(body?["from"] as? Int,1000)
                return ["messages":[["id":50, "time":999, "sender":2, "text":"oldest"] as Fields]]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("+0 000 000 00 00")
        await session.authenticate("1234")
        let room = try XCTUnwrap(session.chats[7])
        XCTAssertEqual(room.title,"Full title")
        XCTAssertEqual(room.peer,2)
        XCTAssertTrue(room.muted)
        XCTAssertEqual(room.unread,3)
        XCTAssertEqual(room.preview,"new")
        XCTAssertEqual(room.time,2000)

        await session.history(7)
        XCTAssertEqual(session.messages[7]?.count,49)
        XCTAssertFalse(session.exhausted.contains(7))
        await session.history(7,older:true)
        XCTAssertEqual(requests,2)
        XCTAssertEqual(session.messages[7]?.count,50)
        XCTAssertTrue(session.exhausted.contains(7))
    }

    @MainActor func testSnapshotsDoNotRegressKnownOrLiveMetadata() async throws {
        let session = MaxSession()
        let recent: Fields = ["id":8, "title":"Recent", "muted":true, "newMessages":9,
                              "lastMessage":["text":"new", "time":2000] as Fields]
        let stale: Fields = ["id":8, "title":"Stale", "muted":false, "newMessages":1,
                             "lastMessage":["text":"old", "time":1000] as Fields]
        let initial: Fields = ["id":9, "title":"Initial", "muted":true, "newMessages":6,
                               "lastMessage":["text":"same", "time":5000] as Fields]
        let late: Fields = ["id":9, "title":"Late snapshot", "muted":true, "newMessages":6,
                            "lastMessage":["text":"same", "time":5000] as Fields]
        let live: Fields = ["id":9, "title":"Live", "muted":false, "newMessages":0]
        session.fixture = { [weak session] op, _ in
            switch op {
            case 17: return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"test"]]]
            case 19: return ["profile":["contact":["id":1]], "contacts":[Fields](),
                             "chats":[recent,initial], "chatMarker":10]
            case 53:
                session?.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:135,fields:["chat":live]))
                return ["chats":[stale,late]]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("+0 000 000 00 00")
        await session.authenticate("1234")
        XCTAssertEqual(session.stage,.ready)
        let first = try XCTUnwrap(session.chats[8])
        XCTAssertEqual(first.title,"Recent")
        XCTAssertTrue(first.muted)
        XCTAssertEqual(first.unread,9)
        XCTAssertEqual(first.preview,"new")
        XCTAssertEqual(first.time,2000)

        let second = try XCTUnwrap(session.chats[9])
        XCTAssertEqual(second.title,"Live")
        XCTAssertFalse(second.muted)
        XCTAssertEqual(second.unread,0)
        XCTAssertEqual(second.time,5000)

        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:135,
                                       fields:["chat":["id":8,"title":"Updated","muted":false,"newMessages":0] as Fields]))
        let updated = try XCTUnwrap(session.chats[8])
        XCTAssertEqual(updated.title,"Updated")
        XCTAssertFalse(updated.muted)
        XCTAssertEqual(updated.unread,0)
        XCTAssertEqual(updated.time,2000)
        XCTAssertEqual(updated.preview,"new")
    }
}
