import XCTest
@testable import ProMax

final class NativeOwnDeletionTests: XCTestCase {
    func testExactSingleAcknowledgement() throws {
        for id in [9,"9"] as [Any] {
            XCTAssertTrue(NativeOwnDeletion.confirms(["messageIds":[id],"error":NSNull(),"chat":["id":-7],
                "itemType":"REGULAR","forMe":false],chat:-7,id:9))
        }
        for ids in [[],[true],[0],[9.0],["09"],["9",9],[9,8],[8],[NSNull()]] as [[Any]] {
            XCTAssertFalse(NativeOwnDeletion.confirms(["messageIds":ids],chat:-7,id:9))
        }
        for var ack in [["error":false],["error":0],["chatId":7],["chat":["id":7]],["messageId":10],
                        ["itemType":"DELAYED"],["forMe":true],["forMe":0],["delayedAttributes":Fields()],
                        ["message":["id":8]],["status":"FAILED"]] as [Fields] {
            ack["messageIds"] = [9]
            XCTAssertFalse(NativeOwnDeletion.confirms(ack,chat:-7,id:9))
        }
        XCTAssertFalse(NativeOwnDeletion.confirms([:],chat:-7,id:9))
    }

    func testDuplicateKeysCannotOverwriteError() throws {
        for opcode in [64,66] {
            var packet = try MaxFrame.pack(opcode,4,nil,cmd:1)
            let body:[UInt8] = [0x82,0xa1,97,1,0xa1,97,2]
            packet[9] = UInt8(body.count)
            packet.append(contentsOf:body)
            XCTAssertThrowsError(try MaxFrame.parse(packet))
        }
    }
}
