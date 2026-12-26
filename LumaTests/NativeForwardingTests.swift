import XCTest
@testable import ProMax

private enum ForwardFixtureError: Error { case timeout, invalidRequest }

@MainActor
private final class ForwardFixture {
    var scope: NativeForwardScope? = .init(accountID: 1, generation: 7)
    var visible: Set<Int> = [10, 20, 30]
    var protected: Set<Int> = []
    var chatRows: [Int: Fields] = [:]
    var infoReplies: [Int: Fields] = [:]
    var contactRows: [Int: Fields] = [1: ["id": 1, "options": [String]()],
                                     2: ["id": 2, "options": [String]()]]
    var contactReplies: [Int: Fields] = [:]
    var requests: [(Int, Fields)] = []
    var acknowledged: [(Int, Fields)] = []
    var sendReplies: [Int: [Fields]] = [:]
    var timeoutTargets: Set<Int> = []
    var changeScopeOnInfo: Int?
    var ledger = NativeForwardLedger()

    init() {
        for id in visible { chatRows[id] = chat(id) }
    }

    func chat(_ id: Int, options: Fields = [:], type: String = "DIALOG") -> Fields {
        ["id": id, "type": type, "options": options,
         "participants": ["1": 0, "2": 0] as Fields]
    }

    func transport() -> NativeForwardTransport {
        NativeForwardTransport(currentScope: { self.scope },
                               chatAvailable: { self.visible.contains($0) },
                               locallyProtected: { self.protected.contains($0) },
                               request: { op, body in
            self.requests.append((op, body))
            if op == 48 {
                guard let id = (body["chatIds"] as? [Int])?.first,
                      let row = self.chatRows[id] else { throw ForwardFixtureError.invalidRequest }
                if self.changeScopeOnInfo == id {
                    self.scope = .init(accountID: 2, generation: 8)
                }
                return self.infoReplies[id] ?? ["chats": [row]]
            }
            if op == 32 {
                guard let ids = body["contactIds"] as? [Int], ids.count == 1,
                      let id = ids.first, let row = self.contactRows[id] else { throw ForwardFixtureError.invalidRequest }
                return self.contactReplies[id] ?? ["contacts": [row]]
            }
            guard op == 64, let id = body["chatId"] as? Int else { throw ForwardFixtureError.invalidRequest }
            if self.timeoutTargets.contains(id) { throw ForwardFixtureError.timeout }
            guard var replies = self.sendReplies[id], !replies.isEmpty else { throw ForwardFixtureError.invalidRequest }
            let answer = replies.removeFirst()
            self.sendReplies[id] = replies
            return answer
        }, acknowledge: { self.acknowledged.append(($0, $1)) },
           previouslyUncertain: { self.ledger.blocks($0) },
           recordUncertain: { self.ledger.mark($0) })
    }

    var sends: [Fields] { requests.filter { $0.0 == 64 }.map { $0.1 } }
}

final class NativeForwardingTests: XCTestCase {
    private func record(_ id: Int = 701) -> NativeForwardRecord {
        NativeForwardRecord.decode(["id": id, "sender": 9, "time": 1000 + id,
                                    "text": "Synthetic original"])!
    }

    private func source(_ records: [NativeForwardRecord]? = nil) -> NativeForwardSource {
        NativeForwardSource(scope: .init(accountID: 1, generation: 7),
                            chatID: 10, title: "Synthetic chat", author: "Synthetic sender",
                            records: records ?? [record()])!
    }

    @MainActor
    func testRealForwardUsesOriginalReferenceAndExactlySelectedUniqueDestinations() async {
        let fixture = ForwardFixture()
        fixture.sendReplies[20] = [["message": ["id": 901] as Fields]]
        fixture.sendReplies[30] = [["message": ["id": 902] as Fields]]
        var cid = -100
        let result = await NativeForwardService.send(source(), destinations: [20, 30, 20],
            confirmed: true, transport: fixture.transport(), nextCID: { cid -= 1; return cid })

        XCTAssertTrue(result.allConfirmed)
        XCTAssertEqual(result.confirmedDestinations, Set([20, 30]))
        XCTAssertEqual(fixture.sends.compactMap { $0["chatId"] as? Int }, [20, 30])
        XCTAssertEqual(fixture.acknowledged.map { $0.0 }, [20, 30])
        let peerRequests = fixture.requests.filter { $0.0 == 32 }
        XCTAssertEqual(peerRequests.count, 4)
        XCTAssertTrue(peerRequests.allSatisfy { ($0.1["contactIds"] as? [Int]) == [2] })
        XCTAssertEqual(result.units.map(\.status), [.confirmed(serverID: 901), .confirmed(serverID: 902)])
        for body in fixture.sends {
            let message = body["message"] as? Fields
            let link = message?["link"] as? Fields
            XCTAssertEqual(link?["type"] as? String, "FORWARD")
            XCTAssertEqual(link?["chatId"] as? Int, 10)
            XCTAssertEqual(link?["messageId"] as? Int, 701)
            XCTAssertNil(message?["text"])
            XCTAssertEqual((message?["attaches"] as? [Any])?.count, 0)
            XCTAssertEqual((message?["elements"] as? [Any])?.count, 0)
        }
        XCTAssertEqual(Set(result.units.compactMap(\.cid)).count, 2)
    }

    @MainActor
    func testExplicitChoiceAndProtectedSourceBlockAllTraffic() async {
        let fixture = ForwardFixture()
        let unconfirmed = await NativeForwardService.send(source(), destinations: [20, 30],
            confirmed: false, transport: fixture.transport())
        XCTAssertTrue(fixture.requests.isEmpty)
        XCTAssertEqual(unconfirmed.units.map(\.status), Array(repeating: .notSent(.confirmationRequired), count: 2))

        fixture.protected.insert(10)
        let protected = await NativeForwardService.send(source(), destinations: [20],
            confirmed: true, transport: fixture.transport())
        XCTAssertTrue(fixture.requests.isEmpty)
        XCTAssertEqual(protected.units.first?.status, .notSent(.restricted))
    }

    @MainActor
    func testAuthoritativeSourceRestrictionAndWrongOrDuplicateChatIDAreRejected() async {
        let fixture = ForwardFixture()
        fixture.chatRows[10] = fixture.chat(10, options: ["DISABLE_FORWARD": true])
        let blocked = await NativeForwardService.send(source(), destinations: [20],
            confirmed: true, transport: fixture.transport())
        XCTAssertEqual(blocked.units.first?.status, .notSent(.restricted))
        XCTAssertTrue(fixture.sends.isEmpty)

        fixture.chatRows[10] = fixture.chat(99)
        let unrelated = await NativeForwardService.send(source(), destinations: [20],
            confirmed: true, transport: fixture.transport())
        XCTAssertEqual(unrelated.units.first?.status, .notSent(.metadataUnavailable))
        XCTAssertTrue(fixture.sends.isEmpty)

        fixture.infoReplies[10] = ["chats": [fixture.chat(10), fixture.chat(10)]]
        let duplicate = await NativeForwardService.send(source(), destinations: [20],
            confirmed: true, transport: fixture.transport())
        XCTAssertEqual(duplicate.units.first?.status, .notSent(.metadataUnavailable))
        XCTAssertTrue(fixture.sends.isEmpty)
    }

    @MainActor
    func testDialogMustVerifyExactPeerOptionsAndRejectContactRestriction() async {
        let fixture = ForwardFixture()
        fixture.contactRows[2] = ["id": 2, "options": ["DISABLE_FORWARD"]]
        let restricted = await NativeForwardService.send(source(), destinations: [20],
            confirmed: true, transport: fixture.transport())
        XCTAssertEqual(restricted.units.first?.status, .notSent(.restricted))
        fixture.contactRows[2] = ["id": 2]
        let absent = await NativeForwardService.send(source(), destinations: [20],
            confirmed: true, transport: fixture.transport())
        XCTAssertEqual(absent.units.first?.status, .notSent(.metadataUnavailable))
        fixture.contactRows[2] = ["id": 2, "options": [String]()]
        fixture.contactReplies[2] = ["contacts": [["id": 3, "options": [String]()] as Fields]]
        let wrongPeer = await NativeForwardService.send(source(), destinations: [20],
            confirmed: true, transport: fixture.transport())
        XCTAssertEqual(wrongPeer.units.first?.status, .notSent(.metadataUnavailable))
        fixture.contactReplies[2] = ["contacts": [fixture.contactRows[2]!, fixture.contactRows[2]!]]
        let duplicate = await NativeForwardService.send(source(), destinations: [20],
            confirmed: true, transport: fixture.transport())
        XCTAssertEqual(duplicate.units.first?.status, .notSent(.metadataUnavailable))
        fixture.contactReplies.removeValue(forKey: 2)
        fixture.chatRows[10] = ["id": 10, "type": "DIALOG", "participants": ["2": 0] as Fields]
        let incomplete = await NativeForwardService.send(source(), destinations: [20],
            confirmed: true, transport: fixture.transport())
        XCTAssertEqual(incomplete.units.first?.status, .notSent(.metadataUnavailable))
        XCTAssertTrue(fixture.sends.isEmpty)
        fixture.chatRows[10] = fixture.chat(10)
        fixture.sendReplies[20] = [["message": ["id": 999] as Fields]]
        let permitted = await NativeForwardService.send(source(), destinations: [20],
            confirmed: true, transport: fixture.transport())
        XCTAssertTrue(permitted.allConfirmed)
    }

    @MainActor
    func testChannelRecipientRequiresPostPermissionAndMissingGroupOptionsFailClosed() async {
        let fixture = ForwardFixture()
        fixture.chatRows[20] = fixture.chat(20, type: "CHANNEL")
        fixture.chatRows[30] = ["id": 30, "type": "CHAT", "participants": ["1": 0] as Fields]
        let denied = await NativeForwardService.send(source(), destinations: [20, 30],
            confirmed: true, transport: fixture.transport())
        XCTAssertEqual(denied.units.map(\.status), [.notSent(.readOnly), .notSent(.metadataUnavailable)])
        XCTAssertTrue(fixture.sends.isEmpty)

        fixture.chatRows[20]?["adminParticipants"] = ["1": ["permissions": 288] as Fields] as Fields
        fixture.sendReplies[20] = [["message": ["id": 930] as Fields]]
        let allowed = await NativeForwardService.send(source(), destinations: [20],
            confirmed: true, transport: fixture.transport())
        XCTAssertTrue(allowed.allConfirmed)
    }

    @MainActor
    func testPartialBatchNeverRetriesUnknownAndKeepsOtherDestinationsIndependent() async {
        let fixture = ForwardFixture()
        fixture.sendReplies[20] = [["message": ["id": 901] as Fields], [:]]
        fixture.sendReplies[30] = [["message": ["id": 902] as Fields],
                                  ["message": ["id": 903] as Fields],
                                  ["message": ["id": 904] as Fields]]
        let result = await NativeForwardService.send(source([record(), record(702), record(703)]),
            destinations: [20, 30], confirmed: true, transport: fixture.transport())
        XCTAssertEqual(fixture.sends.compactMap { $0["chatId"] as? Int }, [20, 20, 30, 30, 30])
        XCTAssertEqual(result.units.map(\.status), [.confirmed(serverID: 901), .uncertain,
            .notSent(.stoppedAfterFailure), .confirmed(serverID: 902), .confirmed(serverID: 903), .confirmed(serverID: 904)])
        XCTAssertEqual(result.confirmedDestinations, Set([30]))
        XCTAssertEqual(fixture.acknowledged.count, 4)
    }

    @MainActor
    func testProtectedDestinationAndExplicitRejectionRemainIndependent() async {
        let fixture = ForwardFixture()
        fixture.protected.insert(20)
        fixture.sendReplies[30] = [["error": "Synthetic rejection"]]
        let result = await NativeForwardService.send(source(), destinations: [20, 30],
            confirmed: true, transport: fixture.transport())
        XCTAssertEqual(result.units.map(\.status), [.notSent(.restricted), .rejected])
        XCTAssertEqual(fixture.sends.compactMap { $0["chatId"] as? Int }, [30])
        XCTAssertTrue(fixture.acknowledged.isEmpty)
    }

    @MainActor
    func testTimeoutAndConflictingAcknowledgementNeverReportSuccess() async {
        let fixture = ForwardFixture()
        fixture.timeoutTargets.insert(20)
        fixture.sendReplies[30] = [["chatId": 99, "message": ["id": 901] as Fields]]
        let result = await NativeForwardService.send(source(), destinations: [20, 30],
            confirmed: true, transport: fixture.transport())
        XCTAssertEqual(result.units.map(\.status), [.uncertain, .uncertain])
        XCTAssertTrue(fixture.acknowledged.isEmpty)
        XCTAssertEqual(fixture.sends.count, 2)
    }

    @MainActor
    func testTimeoutSecondInvocationIsSuppressedUntilExactHistoryProof() async {
        let fixture = ForwardFixture()
        fixture.timeoutTargets.insert(20)
        let first = await NativeForwardService.send(source(), destinations: [20], confirmed: true,
            transport: fixture.transport(), nextCID: { -501 })
        XCTAssertEqual(first.units.first?.status, .uncertain)
        fixture.timeoutTargets.remove(20)
        fixture.sendReplies[20] = [
            ["message": ["id": 902] as Fields],
            ["message": ["id": 903] as Fields]
        ]
        let repeatUncertain = await NativeForwardService.send(source(), destinations: [20], confirmed: true,
            transport: fixture.transport(), nextCID: { -502 })
        XCTAssertEqual(repeatUncertain.units.first?.status, .notSent(.previousUncertain))
        XCTAssertEqual(fixture.sends.count, 1)

        let proof = NativeForwardProof.decode(["id": 901, "sender": 1, "cid": -501,
            "link": ["type": "FORWARD", "chatId": 10, "messageId": 701] as Fields])!
        XCTAssertFalse(fixture.ledger.resolve(accountID: 2, destination: 20, proof: proof))
        XCTAssertFalse(fixture.ledger.resolve(accountID: 1, destination: 30, proof: proof))
        let wrongReference = NativeForwardProof.decode(["id": 901, "sender": 1, "cid": -501,
            "link": ["type": "FORWARD", "chatId": 10, "messageId": 999] as Fields])!
        XCTAssertFalse(fixture.ledger.resolve(accountID: 1, destination: 20, proof: wrongReference))
        XCTAssertTrue(fixture.ledger.resolve(accountID: 1, destination: 20, proof: proof))
        // Two fresh user-confirmed forwards of an already-known delivered source
        // are deliberate actions, not suppressed as uncertain retries.
        let second = await NativeForwardService.send(source(), destinations: [20], confirmed: true,
            transport: fixture.transport(), nextCID: { -502 })
        let intentionalAgain = await NativeForwardService.send(source(), destinations: [20], confirmed: true,
            transport: fixture.transport(), nextCID: { -503 })
        XCTAssertTrue(second.allConfirmed)
        XCTAssertTrue(intentionalAgain.allConfirmed)
        XCTAssertEqual(fixture.sends.count, 3)
    }

    @MainActor
    func testUnresolvedReferenceIsAccountScopedAcrossReconnects() async {
        let fixture = ForwardFixture()
        fixture.timeoutTargets.insert(20)
        _ = await NativeForwardService.send(source(), destinations: [20], confirmed: true,
            transport: fixture.transport(), nextCID: { -601 })
        fixture.timeoutTargets.remove(20)
        fixture.scope = .init(accountID: 2, generation: 8)
        let otherSource = NativeForwardSource(scope: fixture.scope!, chatID: 10, title: "Test",
                                             author: "Test", records: [record()])!
        fixture.sendReplies[20] = [["message": ["id": 980] as Fields]]
        let other = await NativeForwardService.send(otherSource, destinations: [20], confirmed: true,
            transport: fixture.transport(), nextCID: { -602 })
        XCTAssertTrue(other.allConfirmed)

        fixture.scope = .init(accountID: 1, generation: 9)
        let reconnected = NativeForwardSource(scope: fixture.scope!, chatID: 10, title: "Test",
                                             author: "Test", records: [record()])!
        let original = await NativeForwardService.send(reconnected, destinations: [20], confirmed: true,
            transport: fixture.transport(), nextCID: { -603 })
        XCTAssertEqual(original.units.first?.status, .notSent(.previousUncertain))
        XCTAssertEqual(fixture.sends.count, 2)
    }

    @MainActor
    func testScopeChangeDuringMetadataFetchPreventsDispatch() async {
        let fixture = ForwardFixture()
        fixture.changeScopeOnInfo = 20
        let result = await NativeForwardService.send(source(), destinations: [20, 30],
            confirmed: true, transport: fixture.transport())
        XCTAssertEqual(result.units.map(\.status), [.notSent(.scopeChanged), .notSent(.scopeChanged)])
        XCTAssertTrue(fixture.sends.isEmpty)
    }

    func testSourceRecordRejectsControlDelayedAndKnownEncryptedMessages() {
        var row: Fields = ["id": 701, "sender": 9, "time": 1000, "text": "Original"]
        XCTAssertNotNil(NativeForwardRecord.decode(row))
        row["attaches"] = [["_type": "CONTROL"] as Fields]
        XCTAssertNil(NativeForwardRecord.decode(row))
        row.removeValue(forKey: "attaches")
        row["delayedAttributes"] = ["timeToFire": 10000]
        XCTAssertNil(NativeForwardRecord.decode(row))
        row.removeValue(forKey: "delayedAttributes")
        row["e2ee"] = 1
        XCTAssertNil(NativeForwardRecord.decode(row))
        row.removeValue(forKey: "e2ee")
        row["text"] = "🔐 ProMax: сквозное шифрование включено."
        XCTAssertNil(NativeForwardRecord.decode(row))
    }

    func testOpaqueCipherCarriersAndUnclassifiedMediaAreFailClosed() {
        let base: Fields = ["id": 701, "sender": 9, "time": 1000]
        var row = base
        row["text"] = "PMXG1:synthetic"
        XCTAssertNil(NativeForwardRecord.decode(row))
        row["text"] = String(repeating: "а", count: 141) // potential v3 envelope shape
        XCTAssertNil(NativeForwardRecord.decode(row))
        row["text"] = String(repeating: "A", count: 65)
        XCTAssertNil(NativeForwardRecord.decode(row))
        row["text"] = "Привет, как дела?"
        XCTAssertNotNil(NativeForwardRecord.decode(row))

        row = base
        row["attaches"] = [["_type": "UNRECOGNIZED"] as Fields]
        XCTAssertNil(NativeForwardRecord.decode(row))
        row["attaches"] = [["_type": "PHOTO"] as Fields]
        XCTAssertNil(NativeForwardRecord.decode(row))
        XCTAssertNotNil(NativeForwardRecord.decode(row, verifiedPlaintextMedia: true))
        row["attaches"] = [["_type": "FILE"] as Fields]
        XCTAssertNil(NativeForwardRecord.decode(row))
        row["attaches"] = [["_type": "VIDEO"] as Fields]
        XCTAssertNotNil(NativeForwardRecord.decode(row))

        row = base
        row["link"] = ["type": "FORWARD", "chatId": 10, "messageId": 111] as Fields
        XCTAssertNil(NativeForwardRecord.decode(row))
        row["link"] = ["type": "FORWARD", "message": ["text": "PMXG1:synthetic"] as Fields] as Fields
        XCTAssertNil(NativeForwardRecord.decode(row))
    }

    @MainActor
    func testKnownEncryptedChatMetadataBlocksSourceAndDestination() async {
        let fixture = ForwardFixture()
        fixture.chatRows[10]?["encrypted"] = true
        let sourceBlocked = await NativeForwardService.send(source(), destinations: [20],
            confirmed: true, transport: fixture.transport())
        XCTAssertEqual(sourceBlocked.units.first?.status, .notSent(.restricted))
        fixture.chatRows[10] = fixture.chat(10)
        fixture.chatRows[20]?["e2ee"] = 1
        let destinationBlocked = await NativeForwardService.send(source(), destinations: [20],
            confirmed: true, transport: fixture.transport())
        XCTAssertEqual(destinationBlocked.units.first?.status, .notSent(.restricted))
        XCTAssertTrue(fixture.sends.isEmpty)

        let session = MaxSession()
        let protectedChat: Fields = ["id": 5, "type": "DIALOG", "participants": ["1": 0, "2": 0] as Fields,
            "lastMessage": ["id": 8, "sender": 2, "time": 1000, "text": "Visible label", "encrypted": true] as Fields]
        session.fixture = { opcode,_ in
            switch opcode {
            case 17: return ["token": "challenge"]
            case 18: return ["tokenAttrs": ["LOGIN": ["token": "synthetic"]]]
            case 19: return ["profile": ["contact": ["id": 1]], "contacts": [Fields](), "chats": [protectedChat]]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("0000000")
        await session.authenticate("test")
        let ordinary = RemoteMessage(["id": 9, "sender": 1, "time": 2000, "text": "Ordinary message", "e2ee": false])!
        XCTAssertFalse(ordinary.suspectsForwardProtection)
        XCTAssertNotNil(ordinary.forwardRecord)
        XCTAssertNil(session.forwardSource(ordinary,in:5))
        XCTAssertEqual(session.forwardRecipients().first(where:{ $0.id == 5 })?.preview, "Содержимое скрыто")
        let update: Fields = ["id": 5, "type": "DIALOG", "participants": ["1": 0, "2": 0] as Fields,
                             "lastMessage": ["id": 9, "text": "Ordinary message", "time": 2000] as Fields]
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:135,fields:["chat":update]))
        XCTAssertNil(session.forwardSource(ordinary,in:5))
        XCTAssertEqual(session.forwardRecipients().first(where:{ $0.id == 5 })?.preview, "Содержимое скрыто")
    }

    func testNestedReplyAndForwardMustProveOrdinaryContent() {
        var row: Fields = ["id": 701, "sender": 9, "time": 1000, "text": "Ordinary reply"]
        row["link"] = ["type": "REPLY", "messageId": 123] as Fields
        XCTAssertNil(NativeForwardRecord.decode(row))
        row["link"] = ["type": "REPLY", "message": ["text": "Ordinary quote"] as Fields] as Fields
        XCTAssertNotNil(NativeForwardRecord.decode(row))
        row["link"] = ["type": "REPLY", "message": ["text": "Visible", "e2ee": 1] as Fields] as Fields
        XCTAssertNil(NativeForwardRecord.decode(row))
        row["link"] = ["type": "REPLY", "message": ["attaches": [["_type": "PHOTO"] as Fields]] as Fields] as Fields
        XCTAssertNil(NativeForwardRecord.decode(row))
        let protected: Fields = ["text": "Visible", "encrypted": true]
        let intermediate: Fields = ["text": "Visible", "link": ["type": "REPLY", "message": protected] as Fields]
        row["link"] = ["type": "FORWARD", "message": intermediate] as Fields
        XCTAssertNil(NativeForwardRecord.decode(row))
        var nested: Fields = ["text": "Ordinary quote"]
        for _ in 0..<5 { nested = ["text": "Ordinary", "link": ["type": "REPLY", "message": nested] as Fields] }
        row["link"] = ["type": "REPLY", "message": nested] as Fields
        XCTAssertNil(NativeForwardRecord.decode(row))
    }

    func testForwardedAttributionIsNotAnOrdinaryReply() {
        let raw: Fields = ["id": 701, "sender": 9, "time": 1000, "link": [
            "type": "FORWARD", "chatId": 55, "messageId": 123,
            "chatName": "Synthetic channel", "message": ["sender": 12, "text": "Original text"] as Fields
        ] as Fields]
        let decoded = NativeForwardRecord.decode(raw)
        XCTAssertEqual(decoded?.id, 701)
        XCTAssertEqual(decoded?.summary, "Original text")
        XCTAssertEqual(decoded?.attribution?.originalMessageID, 123)
        XCTAssertEqual(decoded?.attribution?.originalSenderID, 12)
        XCTAssertEqual(decoded?.attribution?.originalChatName, "Synthetic channel")
        let displayed = RemoteMessage(raw)
        XCTAssertNil(displayed?.quote)
        XCTAssertNil(displayed?.quoteSender)
        XCTAssertEqual(displayed?.forwardAttribution?.originalSenderID, 12)
        XCTAssertEqual(displayed?.text, "Original text")
        XCTAssertFalse(displayed?.editable ?? true)
    }
}
