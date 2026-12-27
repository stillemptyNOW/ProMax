import XCTest
@testable import ProMax

final class NativeChatListPolicyTests:XCTestCase {
    private func folder(_ id:String,_ title:String,include:[Int]=[],filters:[Int]=[],options:[Int]=[]) -> Fields {
        ["id":id,"title":title,"include":include,"filters":filters,"options":options,"favorites":[Int]()]
    }

    private func row(_ id:Int,kind:NativeListChatKind? = .dialog,unread:Int?=2,muted:Bool?=false,protected:Bool=false) -> NativeListChatRow {
        NativeListChatRow(id:id,title:"Чат \(id)",preview:"Приватный текст",time:Date(),unread:unread,muted:muted,kind:kind,protected:protected)
    }

    func testVerifiedFolderOrderAndConservativeMembership() throws {
        let custom = folder("work","Работа",include:[4],filters:[0,4])
        let unknown = folder("bot","Боты",filters:[10])
        let snapshot = try XCTUnwrap(NativeFolderSnapshot(["folders":[custom,unknown],"foldersOrder":["bot","work"]]))
        XCTAssertEqual(snapshot.folders.map(\.id),["bot","work"])
        XCTAssertTrue(snapshot.completeOrder)
        XCTAssertFalse(try XCTUnwrap(NativeFolderSnapshot(["folders":[custom,unknown]])).completeOrder)
        var opaque = custom
        opaque["emoji"] = "☀️"
        XCTAssertFalse(try XCTUnwrap(NativeServerFolder(opaque)).canRename)
        var unfamiliar = custom
        unfamiliar["futureRule"] = ["requireSpecialMembership":true] as Fields
        let unknownField = try XCTUnwrap(NativeServerFolder(unfamiliar))
        XCTAssertEqual(unknownField.matches(row(2),archived:false),.unknown)
        XCTAssertEqual(unknownField.matches(row(4),archived:true),.excluded)
        var imported = custom
        imported["sourceId"] = "source-with-unverified-rules"
        XCTAssertEqual(try XCTUnwrap(NativeServerFolder(imported)).matches(row(2),archived:false),.unknown)
        let f = try XCTUnwrap(snapshot.folder("work"))
        XCTAssertEqual(f.matches(row(2),archived:false),.included)
        XCTAssertEqual(f.matches(row(3,kind:.channel),archived:false),.excluded)
        XCTAssertEqual(f.matches(row(4,kind:.channel),archived:true),.excluded) // archive wins even over manual membership
        XCTAssertEqual(f.matches(row(2),archived:true),.excluded)
        XCTAssertEqual(f.matches(row(2,unread:0),archived:false),.excluded)
        XCTAssertEqual(f.matches(row(2,unread:nil),archived:false),.unknown)
        XCTAssertEqual(snapshot.folder("bot")?.matches(row(9),archived:false),.unknown)
        XCTAssertNil(NativeFolderSnapshot(["folders":[custom,custom]]))
        XCTAssertNil(NativeFolderSnapshot(["folders":[custom],"foldersOrder":["work","work"]]))
        XCTAssertNil(NativeServerFolder(["id":"bad","title":"Bad","include":[true],"filters":[Int](),"options":[Int](),"favorites":[Int]()]))
    }

    func testProtectedRowsRemovePreviewAndPreviewSearchData() {
        let locked = row(9,protected:true)
        XCTAssertNil(locked.preview)
        XCTAssertNil(locked.time)
        XCTAssertNil(locked.unread)
        XCTAssertFalse(locked.matches("Приватный"))
        XCTAssertTrue(locked.matches("Чат 9"))
    }

    func testRealPeerIDSearchAndStoryCollapse() {
        let direct=NativeListChatRow(id:12,title:"Алиса",peerID:42,preview:"Привет",time:nil,unread:nil,muted:nil,kind:.dialog,protected:false)
        XCTAssertTrue(direct.matches("42"))
        XCTAssertFalse(direct.matches("4"))
        let locked=NativeListChatRow(id:12,title:"Алиса",peerID:42,preview:"Привет",time:nil,unread:nil,muted:nil,kind:.dialog,protected:true)
        XCTAssertFalse(locked.matches("42"))
        XCTAssertFalse(locked.matches("Привет"))
        XCTAssertEqual(NativeListStoryMotion.collapse(offset:20,reduceMotion:false),0)
        XCTAssertEqual(NativeListStoryMotion.collapse(offset:-39,reduceMotion:false),0.5)
        XCTAssertEqual(NativeListStoryMotion.collapse(offset:-78,reduceMotion:false),1)
        XCTAssertEqual(NativeListStoryMotion.collapse(offset:-39,reduceMotion:true),0)
        XCTAssertEqual(NativeListStoryMotion.collapse(offset:-78,reduceMotion:true),1)
    }

    func testFolderReadOnlyTransportAndNotificationShape() {
        XCTAssertTrue(NativeFolderWire.validRequest(272,payload:["folderSync":0]))
        XCTAssertFalse(NativeFolderWire.validRequest(272,payload:["folderSync":true]))
        XCTAssertFalse(NativeFolderWire.validRequest(272,payload:["folderSync":0,"other":true]))
        XCTAssertFalse(NativeFolderWire.validRequest(274,payload:["id":"work"]))
        XCTAssertFalse(NativeFolderWire.validRequest(275,payload:["foldersOrder":["work"]]))
        XCTAssertFalse(NativeFolderWire.validRequest(276,payload:["folderIds":["work"]]))
        XCTAssertFalse(NativeFolderWire.validRequest(64,payload:[:]))
        XCTAssertTrue(NativeFolderWire.matchesNotification(cmd:0,opcode:277,fields:["folderSync":1]))
        XCTAssertFalse(NativeFolderWire.matchesNotification(cmd:1,opcode:277,fields:[:]))
        XCTAssertFalse(NativeFolderWire.matchesNotification(cmd:0,opcode:277,fields:["error":"rejected"]))
        XCTAssertFalse(NativeFolderWire.matchesNotification(cmd:0,opcode:64,fields:[:]))
    }

    @MainActor func testLocalArchiveIsDeviceOnlyAndPerAccount() throws {
        var disk:[Int:Set<Int>]=[:]
        var writes=0
        var wireRequests=0
        let store=NativeChatListStore(archiveDisk:NativeArchivePersistence(
            read:{ disk[$0] ?? [] },write:{ owner,ids in writes+=1;disk[owner]=ids }))
        let transport:NativeChatListStore.Transport={ _,_ in wireRequests+=1;throw WireError.malformed }
        store.configure(owner:1,transport:transport,current:{true},knownChatIDs:{[7,8]})
        let first=try XCTUnwrap(store.scope)
        XCTAssertTrue(store.archiveReady)
        XCTAssertTrue(store.setArchived([7],value:true,known:[7,8],scope:first))
        XCTAssertEqual(store.archived,[7])
        XCTAssertEqual(disk[1],[7])
        XCTAssertEqual(wireRequests,0)

        store.configure(owner:2,transport:transport,current:{true},knownChatIDs:{[7,8]})
        let second=try XCTUnwrap(store.scope)
        XCTAssertNotEqual(first,second)
        XCTAssertEqual(store.archived,[])
        XCTAssertFalse(store.setArchived([8],value:true,known:[7,8],scope:first))
        XCTAssertTrue(store.setArchived([8],value:true,known:[7,8],scope:second))
        XCTAssertEqual(disk[2],[8])

        store.configure(owner:1,transport:transport,current:{true},knownChatIDs:{[7,8]})
        let third=try XCTUnwrap(store.scope)
        XCTAssertNotEqual(first,third)
        XCTAssertEqual(store.archived,[7])
        XCTAssertTrue(store.setArchived([7],value:false,known:[7,8],scope:third))
        XCTAssertEqual(disk[1],[])
        XCTAssertEqual(disk[2],[8])
        XCTAssertEqual(wireRequests,0)
        XCTAssertEqual(writes,3)
    }

    @MainActor func testRevokedLiveConnectionAndStaleChatCannotWriteArchive() throws {
        var current=true
        var live:Set<Int>=[7,8]
        var writes=0
        let store=NativeChatListStore(archiveDisk:NativeArchivePersistence(
            read:{ _ in [] },write:{ _,_ in writes+=1 }))
        store.configure(owner:1,transport:nil,current:{current},knownChatIDs:{live})
        let captured=try XCTUnwrap(store.scope)
        live.remove(8)
        XCTAssertFalse(store.setArchived([8],value:true,known:[7,8],scope:captured))
        current=false // same displayed store, but the verified connection is gone
        XCTAssertNil(store.scope)
        XCTAssertFalse(store.setArchived([7],value:true,known:[7,8],scope:captured))
        XCTAssertEqual(writes,0)
    }

    @MainActor func testUncertainArchiveWriteFailsClosedUntilVerifiedReload() throws {
        var disk=Set<Int>()
        var fail=true
        let store=NativeChatListStore(archiveDisk:NativeArchivePersistence(
            read:{ _ in disk },write:{ _,ids in disk=ids;if fail { throw WireError.rejected } }))
        store.configure(owner:1,transport:nil,current:{true},knownChatIDs:{[7]})
        let scope=try XCTUnwrap(store.scope)
        XCTAssertFalse(store.setArchived([7],value:true,known:[7],scope:scope))
        XCTAssertFalse(store.archiveReady)
        XCTAssertEqual(store.archived,[])
        XCTAssertFalse(store.setArchived([7],value:false,known:[7],scope:scope))
        fail=false
        store.retryArchive(scope:scope)
        XCTAssertTrue(store.archiveReady)
        XCTAssertEqual(store.archived,[7])
        XCTAssertTrue(store.setArchived([7],value:false,known:[7],scope:scope))
        XCTAssertEqual(store.archived,[])
    }

    @MainActor func testFolderInvalidationCoalescesIntoFreshVerifiedGet() async throws {
        let store=NativeChatListStore(archiveDisk:NativeArchivePersistence(read:{ _ in [] },write:{ _,_ in }))
        let old=folder("old","Old")
        let current=folder("current","Current")
        var requests=0
        var suspended:CheckedContinuation<Fields,Error>?
        store.configure(owner:1,transport:{ opcode,payload in
            XCTAssertTrue(NativeFolderWire.validRequest(opcode,payload:payload))
            requests+=1
            if requests==1 {
                return try await withCheckedThrowingContinuation { suspended=$0 }
            }
            return ["folders":[current],"foldersOrder":["current"]]
        },current:{true},knownChatIDs:{[]})
        let scope=try XCTUnwrap(store.scope)
        let first=Task { @MainActor in await store.refresh(scope:scope) }
        for _ in 0..<100 { if suspended != nil { break };await Task.yield() }
        let reply=try XCTUnwrap(suspended)
        await store.refresh(scope:scope)
        await store.refresh(scope:scope)
        XCTAssertFalse(store.foldersVerified)
        reply.resume(returning:["folders":[old],"foldersOrder":["old"]])
        await first.value
        XCTAssertNil(store.snapshot?.folder("old"))
        for _ in 0..<100 { if store.foldersVerified && !store.busy { break };await Task.yield() }
        XCTAssertEqual(requests,2)
        XCTAssertTrue(store.foldersVerified)
        XCTAssertEqual(store.snapshot?.folders.map(\.id),["current"])
    }

    @MainActor func testStaleFolderCompletionBeforeReconfigureCannotInstallSnapshot() async throws {
        var current=true
        let old=folder("old","Old")
        let new=folder("new","New")
        let store=NativeChatListStore(archiveDisk:NativeArchivePersistence(read:{ _ in [] },write:{ _,_ in }))
        var suspended:CheckedContinuation<Fields,Error>?
        store.configure(owner:1,transport:{ _,_ in
            try await withCheckedThrowingContinuation { suspended=$0 }
        },current:{current},knownChatIDs:{[]})
        let captured=try XCTUnwrap(store.scope)
        let task=Task { @MainActor in await store.refresh(scope:captured) }
        for _ in 0..<100 { if suspended != nil { break };await Task.yield() }
        let reply=try XCTUnwrap(suspended)
        current=false
        XCTAssertNil(store.scope)
        reply.resume(returning:["folders":[old],"foldersOrder":["old"]])
        await task.value
        XCTAssertNil(store.snapshot)
        XCTAssertFalse(store.foldersVerified)
        store.configure(owner:1,transport:{ _,_ in ["folders":[new],"foldersOrder":["new"]] },
                        current:{true},knownChatIDs:{[]})
        let reconnect=try XCTUnwrap(store.scope)
        XCTAssertNotEqual(captured,reconnect)
        await store.refresh(scope:reconnect)
        XCTAssertTrue(store.foldersVerified)
        XCTAssertEqual(store.snapshot?.folders.map(\.id),["new"])
    }

    #if DEBUG
    @MainActor func testSessionReadOnlyFolderScopeAndExplicitChatTypes() async throws {
        let session=MaxSession()
        let rows:[Fields] = [
            ["id":41,"type":"DIALOG","participants":["1":true,"2":true] as Fields],
            ["id":42,"type":"GROUP","title":"Группа"],
            ["id":43,"type":"CHANNEL","title":"Канал"],
            ["id":44,"type":"FUTURE_TYPE","title":"Другое"]
        ]
        let folders=[folder(NativeServerFolder.allID,"Все"),folder("work","Работа",filters:[3])]
        var ops:[Int]=[]
        session.fixture={ opcode,payload in
            ops.append(opcode)
            switch opcode {
            case 17: return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"test"]]]
            case 19: return ["profile":["contact":["id":1]],"contacts":[Fields](),"chats":rows]
            case 272:
                XCTAssertTrue(NativeFolderWire.validRequest(opcode,payload:payload ?? [:]))
                return ["folders":folders,"foldersOrder":[NativeServerFolder.allID,"work"]]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("+0 000 000 00 00")
        await session.authenticate("1234")
        let scope=try XCTUnwrap(session.chatListConnectionScope)
        XCTAssertEqual(scope.owner,1)
        XCTAssertEqual(session.chats[41]?.kind,.dialog)
        XCTAssertEqual(session.chats[42]?.kind,.group)
        XCTAssertEqual(session.chats[43]?.kind,.channel)
        XCTAssertNil(session.chats[44]?.kind)

        let response=try await session.requestNativeFolder(272,payload:NativeFolderWire.getPayload,scope:scope)
        XCTAssertNotNil(NativeFolderSnapshot(response))
        let revision=session.chatFolderRevision
        session.receiveFixture(MaxFrame(cmd:1,sequence:0,opcode:277,fields:[:]))
        XCTAssertEqual(session.chatFolderRevision,revision)
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:277,fields:["folderSync":1]))
        XCTAssertNotEqual(session.chatFolderRevision,revision)
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:135,fields:["chat":["id":42,"newMessages":1] as Fields]))
        XCTAssertEqual(session.chats[42]?.kind,.group)
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:135,fields:["chat":["id":42,"type":"FUTURE_TYPE"] as Fields]))
        XCTAssertNil(session.chats[42]?.kind)

        for opcode in [64,274,275,276] {
            do {
                _ = try await session.requestNativeFolder(opcode,payload:[:],scope:scope)
                XCTFail("Read-only folder adapter must not send unrelated opcodes")
            } catch { }
        }
        session.disconnectFixture()
        XCTAssertNil(session.chatListConnectionScope)
        let offlineRevision=session.chatFolderRevision
        session.receiveFixture(MaxFrame(cmd:0,sequence:0,opcode:277,fields:[:]))
        XCTAssertEqual(session.chatFolderRevision,offlineRevision)
        do {
            _ = try await session.requestNativeFolder(272,payload:NativeFolderWire.getPayload,scope:scope)
            XCTFail("Stale socket generation must not read folders")
        } catch { }

        await session.authenticate("+0 000 000 00 00")
        await session.authenticate("1234")
        let reconnect=try XCTUnwrap(session.chatListConnectionScope)
        XCTAssertEqual(reconnect.owner,scope.owner)
        XCTAssertNotEqual(reconnect.generation,scope.generation)
        do {
            _ = try await session.requestNativeFolder(272,payload:NativeFolderWire.getPayload,scope:scope)
            XCTFail("Same-owner reconnect must not rebind the old scope")
        } catch { }
        let newer=try await session.requestNativeFolder(272,payload:NativeFolderWire.getPayload,scope:reconnect)
        XCTAssertNotNil(NativeFolderSnapshot(newer))
        // Hold the real fixture immediately before request's queued wire
        // admission. An account reauth before admission cannot send the GET
        // under the replacement generation, even for the same owner.
        var queuedResume:CheckedContinuation<Void,Never>?
        session.beforeFolderGetFixture={ await withCheckedContinuation { queuedResume=$0 } }
        let queued=Task { @MainActor in
            do {
                _=try await session.requestNativeFolder(272,payload:NativeFolderWire.getPayload,scope:reconnect)
                return false
            } catch { return true }
        }
        for _ in 0..<100 { if queuedResume != nil { break };await Task.yield() }
        let permit=try XCTUnwrap(queuedResume)
        session.disconnectFixture()
        await session.authenticate("+0 000 000 00 00")
        await session.authenticate("1234")
        let latest=try XCTUnwrap(session.chatListConnectionScope)
        XCTAssertEqual(latest.owner,reconnect.owner)
        XCTAssertNotEqual(latest.generation,reconnect.generation)
        permit.resume()
        let rejected=await queued.value
        session.beforeFolderGetFixture=nil
        XCTAssertTrue(rejected,"A queued prior-generation folder request must never reach the fixture wire")
        XCTAssertEqual(ops.filter{$0==272}.count,2)
        XCTAssertTrue(ops.allSatisfy{![64,274,275,276].contains($0)})
    }

    @MainActor func testMissingCredentialReadyRefreshRevokesScopeWithoutDeletingDraft() async throws {
        let session=MaxSession()
        session.fixture={ opcode,_ in
            switch opcode {
            case 17: return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"test"]]]
            case 19:
                let dialog:Fields = ["id":41,"type":"DIALOG","participants":["1":true,"2":true] as Fields]
                return ["profile":["contact":["id":1]],"contacts":[Fields](),"chats":[dialog]]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("0000000")
        await session.authenticate("1234")
        let oldScope=try XCTUnwrap(session.chatListConnectionScope)
        let oldRoom=try XCTUnwrap(session.openDraft(41))
        session.editDraft("Сохранённый черновик",in:oldRoom)
        XCTAssertEqual(session.draftLedger.text(in:oldRoom),"Сохранённый черновик")

        // fixtureLogin is intentionally absent: the ready refresh cannot read
        // a persisted token. It must close/revoke, not merely change stage.
        await session.authenticate()
        XCTAssertTrue(session.stage == .initial)
        XCTAssertNil(session.chatListConnectionScope)
        XCTAssertNil(session.draftLedger.room(chat:41))
        XCTAssertNil(session.draftLedger.text(in:oldRoom))

        await session.authenticate("0000000")
        await session.authenticate("1234")
        let fresh=try XCTUnwrap(session.chatListConnectionScope)
        let newRoom=try XCTUnwrap(session.openDraft(41))
        XCTAssertEqual(fresh.owner,oldScope.owner)
        XCTAssertNotEqual(fresh.generation,oldScope.generation)
        XCTAssertNotEqual(newRoom,oldRoom)
        XCTAssertEqual(session.draftLedger.text(in:newRoom),"Сохранённый черновик")
    }
    #endif
}
