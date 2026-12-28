import XCTest
@testable import ProMax

final class NativeMaxLinkTests: XCTestCase {
    private let scope = NativeChatListConnectionScope(owner:7,generation:3)
    private let address = "https://max.ru/News_42"
    private var sync: Fields {
        ["type":"CHANNEL","id":-20,"title":"News","link":address,
         "status":"ACTIVE","access":"PUBLIC","participants":["7":0] as Fields]
    }

    func testOnlyExactPublicShape() {
        XCTAssertNotNil(NativeMaxLink(address))
        for value in ["http://max.ru/x","https://www.max.ru/x","https://max.ru.evil.test/x",
                      "https://max.ru@evil.test/x","https://user@max.ru/x","https://max.ru:443/x",
                      "https://mаx.ru/x","https://max.ru./x","https://max.ru/"," https://max.ru/x",
                      "https://max.ru/%58","https://max.ru/join/private","https://max.ru/Redirect",
                      "https://max.ru/x%2Fy","https://max.ru/../x",address+"?next=evil",address+"#x",
                      address+"\n",address+"/1",address+"\u{200B}",address+String(repeating:"x",count:129)] {
            XCTAssertNil(NativeMaxLink(value),value)
        }
    }

    func testDetectorMustMatchWholeOriginalToken() throws {
        for (string,allowed) in [("see "+address+" now",true), (address,true),
                                 ("https://bad.test/?url="+address,false),(address+"%2f",false)] {
            let token = try XCTUnwrap(string.range(of:address))
            XCTAssertEqual(NativeMaxLink.matches(string,range:token,address:address),allowed)
        }
        XCTAssertFalse(NativeMaxLink.matches("News",range:"News".startIndex..<"News".endIndex,address:address))
    }

    func testRequiresCurrentMembershipAndFullEvidence() {
        for (key,value) in [("type","DIALOG" as Any),("status","LEFT"),("access","PRIVATE"),
                            ("participants",["8":0]),("participants",NSNull()),("id",true),
                            ("link","https://max.ru/join/token"),("title","")] {
            var data = sync
            data[key] = value
            XCTAssertNil(NativeMaxLink.Target(sync:data,connection:scope),key)
        }
        XCTAssertNil(NativeMaxLink.Target(sync:sync,connection:.init(owner:8,generation:3)))
        XCTAssertNil(NativeMaxLink.Target(sync:sync,connection:.init(owner:7,generation:0)))
    }

    func testConfirmRechecksScopeAndVisibility() throws {
        let link = try XCTUnwrap(NativeMaxLink(address))
        let target = try XCTUnwrap(NativeMaxLink.Target(sync:sync,connection:scope))
        var chat = RemoteChat(id:-20,channelTarget:target,title:"News",preview:"",time:0,unread:0,muted:false,kind:.channel)
        let list = [-20:chat]
        XCTAssertEqual(link.resolve(in:list,connection:scope,archived:[]),target)
        XCTAssertNil(link.resolve(in:list,connection:nil,archived:[]))
        XCTAssertNil(link.resolve(in:list,connection:.init(owner:8,generation:3),archived:[]))
        XCTAssertNil(link.resolve(in:list,connection:.init(owner:7,generation:4),archived:[]))
        XCTAssertNil(link.resolve(in:list,connection:scope,archived:[-20]))
        XCTAssertNil(link.resolve(in:[:],connection:scope,archived:[]))
        var duplicate = sync
        duplicate["id"] = -21
        let second = try XCTUnwrap(NativeMaxLink.Target(sync:duplicate,connection:scope))
        let other = RemoteChat(id:-21,channelTarget:second,title:"News",preview:"",time:0,unread:0,muted:false,kind:.channel)
        XCTAssertNil(link.resolve(in:[-20:chat,-21:other],connection:scope,archived:[]))
        chat.suspectsForwardProtection = true
        XCTAssertNil(link.resolve(in:[-20:chat],connection:scope,archived:[]))
        chat.suspectsForwardProtection = false
        chat.title = "Renamed"
        XCTAssertNil(link.resolve(in:[-20:chat],connection:scope,archived:[]))
    }
}
