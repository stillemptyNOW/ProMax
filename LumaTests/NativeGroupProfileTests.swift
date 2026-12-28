import XCTest
@testable import ProMax

final class NativeGroupProfileTests: XCTestCase {
    func testRequiresVerifiedKindAndTitleOfExactAuthenticatedRoom() {
        let room = NativeDraftSendLedger.Room(account:1,generation:2,chat:42)
        let connection = NativeChatListConnectionScope(owner:1,generation:2)
        var group = RemoteChat(id:42,title:"Команда",preview:"",time:0,unread:0,muted:false)
        group.kind = .group; group.knownMetadata = [.kind,.title]
        let accepted = NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:group,connection:connection)
        XCTAssertEqual(accepted?.title,"Группа MAX")
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:nil,current:group,connection:connection))
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:group,connection:.init(owner:1,generation:3)))
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:group,connection:.init(owner:2,generation:2)))
        var invalid = group; invalid.knownMetadata.remove(.title)
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:invalid,connection:connection))
        invalid = group; invalid.peer = 5
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:invalid,connection:connection))
        invalid = group; invalid.kind = .channel
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:group,room:room,currentRoom:room,current:invalid,connection:connection))
        XCTAssertEqual(NativeGroupProfileRoute.authorized(visible:invalid,room:room,currentRoom:room,current:invalid,connection:connection)?.title,"Канал MAX")
        invalid = group; invalid.kind = .dialog
        XCTAssertNil(NativeGroupProfileRoute.authorized(visible:invalid,room:room,currentRoom:room,current:invalid,connection:connection))
    }
}
