import XCTest
@testable import ProMax

@MainActor final class AttachmentTransferTests: XCTestCase {
    typealias Map = [String: Any]
    private let endpoint = "https://upload.invalid/slot?signature=test%2B1"
    private let hosts: Set<String> = ["upload.invalid"]
    private let text = Data("Синтетический тест".utf8)
    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!

    private func transfer(photo: Bool = false) throws -> AttachmentTransfer {
        let item = try ReviewedAttachment(photo ? png : text, as: photo ? .png : .text)
        return AttachmentTransfer(item, account: 42, chat: -7, hosts: hosts)
    }

    private var grant: Map { ["info":[["url":endpoint, "fileId":51, "token":"test"] as Map]] }

    private func ack(_ fields: Map, type: String = "FILE") throws -> Map {
        let message = try XCTUnwrap(fields["message"] as? Map)
        let cid = try XCTUnwrap(message["cid"] as? Int)
        XCTAssertEqual(fields["chatId"] as? Int, -7)
        XCTAssertEqual(fields["notify"] as? Bool, false)
        XCTAssertEqual(message["attaches"] as? [[String:String]],
            [["_type":type, type == "FILE" ? "token" : "photoToken":"test"]])
        XCTAssertEqual(cid < 0, type == "PHOTO")
        return ["chatId":-7, "message":["id":77, "sender":42, "cid":cid, "time":123, "attaches":[["_type":type]]] as Map]
    }

    func testExactCopyAndLimits() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let link = url.appendingPathExtension("link")
        defer { try? FileManager.default.removeItem(at: link); try? FileManager.default.removeItem(at: url) }
        try text.write(to: url)
        let item = try ReviewedAttachment.copy(url, as: .text)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        XCTAssertThrowsError(try ReviewedAttachment.copy(link, as: .text))
        try Data(repeating:65, count:262144).write(to: url)
        XCTAssertEqual(item.bytes, text)
        XCTAssertEqual(try ReviewedAttachment.copy(url, as: .text).bytes.count, 262144)
        try Data(repeating:65, count:262145).write(to: url)
        XCTAssertThrowsError(try ReviewedAttachment.copy(url, as: .text))
        for bad in [Data(), Data([0]), Data([255]), Data("a\u{202e}b".utf8)] {
            XCTAssertThrowsError(try ReviewedAttachment(bad, as: .text))
        }
        XCTAssertThrowsError(try ReviewedAttachment(text, as: .jpeg))
        XCTAssertThrowsError(try ReviewedAttachment(text, as: .png))
        XCTAssertThrowsError(try ReviewedAttachment(png + Data(count: 5242880), as: .png))
    }

    func testConfirmedExactlyOnce() async throws {
        for photo in [false,true] {
            let tx = try transfer(photo: photo)
            XCTAssertFalse(tx.authorized(account: 42, chat: -7))
            var ops = [Int]()
            XCTAssertEqual(tx.state, .review)
            let row = await tx.confirm(notify:false, current:{true}, rpc:{ op, fields in
                ops.append(op)
                if op == 64 { return try self.ack(fields, type:photo ? "PHOTO" : "FILE") }
                XCTAssertEqual(fields as? [String:Int], ["count":1])
                return photo ? ["url":self.endpoint] : self.grant
            }, upload:{ request in
                XCTAssertEqual(request.url?.absoluteString, self.endpoint)
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertFalse(request.httpShouldHandleCookies)
                XCTAssertNil(request.value(forHTTPHeaderField:"Authorization"))
                let body = try XCTUnwrap(request.httpBody)
                if photo {
                    XCTAssertNotNil(body.range(of:self.png))
                    XCTAssertNotNil(body.range(of:Data("name=\"file\"; filename=\"photo.png\"".utf8)))
                    return (200,Data(#"{"photos":{"one":{"token":"test"}}}"#.utf8))
                }
                XCTAssertEqual(body, self.text)
                XCTAssertEqual(request.value(forHTTPHeaderField:"Content-Range"), "bytes 0-\(body.count-1)/\(body.count)")
                return (200,Data())
            })
            XCTAssertEqual(row?["id"] as? Int,77)
            XCTAssertEqual(tx.state,.confirmed)
            XCTAssertEqual(ops,[photo ? 80 : 87,64])
            await assertNoRetry(tx)
        }
    }

    private func assertNoRetry(_ tx: AttachmentTransfer) async {
        let row = await tx.confirm(notify:true, current:{true}, rpc:{ _,_ in XCTFail(); return [:] },
                                   upload:{ _ in XCTFail(); return (200, Data()) })
        XCTAssertNil(row)
    }

    func testUnknownOriginsAndGrants() async throws {
        XCTAssertTrue(AttachmentTransfer.verifiedHosts.isEmpty)
        let blocked = AttachmentTransfer(try ReviewedAttachment(text, as:.text), account:42, chat:-7, hosts:[])
        await assertNoRetry(blocked)
        for url in ["http://upload.invalid/a","https://upload.invalid.evil/a","https://upload.invalid:443/a",
                    "https://upload.invalid@evil.invalid/a",endpoint+"#x","https://upload.invalid./a",
                    "https://user@upload.invalid/a","https://%75pload.invalid/a","https://upload.invalid/a b"] {
            let tx = try transfer(photo:true)
            _ = await tx.confirm(notify:false,current:{true},rpc:{ op,_ in
                XCTAssertEqual(op,80); return ["url":url]
            }, upload:{ _ in XCTFail(); return (200,Data()) })
            XCTAssertEqual(tx.state,.failed)
        }
        for info in [[],[["url":endpoint,"fileId":true,"token":"test"]], [["url":endpoint,"fileId":3,"token":" "]]] as [[Map]] {
            let tx = try transfer()
            _ = await tx.confirm(notify:false,current:{true},rpc:{ _,_ in ["info":info] },
                                 upload:{ _ in XCTFail(); return (200,Data()) })
            XCTAssertEqual(tx.state,.failed)
        }
    }

    func testBadUploadNeverSends() async throws {
        for response in [(0,Data()), (302,Data()), (500,Data()), (200,Data(count:65537)),
                         (200,Data("{}".utf8)), (200,Data(#"{"error":1,"photoToken":"test"}"#.utf8))] {
            let tx = try transfer(photo:true)
            _ = await tx.confirm(notify:false,current:{true},rpc:{ op,_ in
                XCTAssertEqual(op,80); return ["url":self.endpoint]
            }, upload:{ _ in response })
            XCTAssertEqual(tx.state,.failed)
        }
    }

    func testLostOrMismatchedAck() async throws {
        for key in ["timeout","chatId","cid","sender","time","id","attaches","error"] {
            let tx = try transfer()
            _ = await tx.confirm(notify:false,current:{true},rpc:{ op,fields in
                if op == 87 { return self.grant }
                if key == "timeout" { throw CancellationError() }
                var response = try self.ack(fields)
                var row = try XCTUnwrap(response["message"] as? Map)
                if key == "chatId" { response[key] = 123 }
                else { row[key] = 0 }
                response["message"] = row
                return response
            }, upload:{ _ in (200,Data()) })
            XCTAssertEqual(tx.state,.uncertain)
            await assertNoRetry(tx)
        }
    }

    func testCancelAndReentryAtEachBoundary() async throws {
        for cancel in [true,false] {
            for at in [0,87,1,64] {
                let tx = try transfer()
                let task = Task { @MainActor in
                    var live = true
                    var ops = [Int]()
                    func step(_ n: Int) {
                        if at == n {
                            if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                            else { live = false }
                        }
                    }
                    step(0)
                    _ = await tx.confirm(notify:false,current:{live},rpc:{ op,fields in
                        ops.append(op)
                        await self.assertNoRetry(tx)
                        step(op)
                        if op == 87 { return self.grant }
                        return try self.ack(fields)
                    }, upload:{ _ in ops.append(1); step(1); return (200,Data()) })
                    return ops
                }
                let ops = await task.value
                XCTAssertEqual(ops, at == 0 ? [] : at == 87 ? [87] : at == 1 ? [87,1] : [87,1,64])
                XCTAssertEqual(tx.state, at == 64 ? .uncertain : .failed)
                await assertNoRetry(tx)
            }
        }
    }

    #if DEBUG && (canImport(UIKit) || PROMAX_PORTABLE_SESSION)
    func testReviewCurrentDraftScopeAndBlockedProductionTransport() async throws {
        let session = MaxSession()
        let chat = -7
        var ops = [Int]()
        session.fixture = { opcode, _ in
            ops.append(opcode)
            switch opcode {
            case 17: return ["token":"fixture"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"fixture"]]]
            case 19: return ["profile":["contact":["id":42]],"contacts":[Fields](),
                             "chats":[["id":chat,"title":"Fixture"] as Fields]]
            case 64: return ["error":"uncertain"]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("0000000")
        await session.authenticate("1234")
        let room = try XCTUnwrap(session.openDraft(chat))
        func allowed(_ r: NativeDraftSendLedger.Room) -> Bool {
            session.attachmentReviewAllowed(account:r.account,generation:r.generation,chat:r.chat)
        }
        XCTAssertTrue(allowed(room))
        XCTAssertFalse(session.attachmentReviewAllowed(account:41,generation:room.generation,chat:chat))
        XCTAssertFalse(session.attachmentReviewAllowed(account:room.account,generation:room.generation,chat:99))
        session.editDraft("keep",in:room)
        session.updateDraftOptions(in:room) { $0.planning = true }
        XCTAssertFalse(allowed(room))
        session.updateDraftOptions(in:room) { $0.planning = false; $0.reply = RemoteMessage(["id":1,"sender":3,"time":123,"text":"fixture"]) }
        XCTAssertFalse(allowed(room))
        session.updateDraftOptions(in:room) { $0.reply = nil }
        XCTAssertTrue(allowed(room))
        let tx = try transfer()
        await session.submitAttachment(tx,in:chat,notify:false,current:{true},upload:{ _ in XCTFail("Unverified transfer"); return (200,Data()) })
        XCTAssertEqual(tx.state,.review)
        XCTAssertEqual(ops,[17,18,19])
        XCTAssertEqual(session.draftLedger.text(in:room),"keep")
        let draft = try XCTUnwrap(session.claimDraft(room))
        XCTAssertFalse(allowed(room))
        _ = await session.sendDraft(draft)
        XCTAssertEqual(session.draftLedger.status(in:room),.unconfirmed)
        XCTAssertFalse(allowed(room))
        session.disconnectFixture()
        XCTAssertFalse(allowed(room))
        session.clear()
        XCTAssertFalse(allowed(room))
    }
    #endif

}
