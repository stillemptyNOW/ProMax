import XCTest
@testable import ProMax

final class ContactMetadataTests: XCTestCase {
    func testStrictNumericID() {
        XCTAssertEqual(MaxContactMetadata.parseID(" 123456 "), 123456)
        for value in ["", "0", "-1", "+123", "12 34", "user123", "１２３", "99999999999999999999999999"] {
            XCTAssertNil(MaxContactMetadata.parseID(value))
        }
    }

    func testExactContactAndServerRegistration() {
        let now = Date(timeIntervalSince1970: 1767268800)
        let valid: Fields = ["id": 7, "registrationTime": 1750000000000,
                             "names": [["type":"ONEME", "firstName":"Демо", "lastName":"Имя"] as Fields]]
        let response: Fields = ["contacts": [["id": 8, "registrationTime": 1740000000000] as Fields, valid]]
        let result = MaxContactMetadata.exact(response, id: 7, now: now)
        XCTAssertEqual(result?.id, 7)
        XCTAssertEqual(result?.name, "Демо Имя")
        XCTAssertEqual(result?.registeredAt, Date(timeIntervalSince1970: 1750000000))
        XCTAssertNil(MaxContactMetadata.exact(response, id: 9, now: now))
        let invalid: [Any] = [0, -1, "1750000000000", true, 1767268900000, 123.5]
        for value in invalid {
            XCTAssertNil(MaxContactMetadata.registrationDate(value, now: now))
        }
        XCTAssertNil(MaxContactMetadata.exact(["contacts": [["id": 7] as Fields]], id: 7)?.registeredAt)
    }

    func testRejectStaleAccountOrConnection() {
        XCTAssertTrue(MaxContactMetadata.accepts(account: 1, generation: 2, currentAccount: 1, currentGeneration: 2, ready: true))
        XCTAssertFalse(MaxContactMetadata.accepts(account: 1, generation: 2, currentAccount: 3, currentGeneration: 2, ready: true))
        XCTAssertFalse(MaxContactMetadata.accepts(account: 1, generation: 2, currentAccount: 1, currentGeneration: 3, ready: true))
        XCTAssertFalse(MaxContactMetadata.accepts(account: 1, generation: 2, currentAccount: 1, currentGeneration: 2, ready: false))
    }

    @MainActor func testSingleExactIDRequest() async throws {
        let session = MaxSession()
        session.fixture = { opcode, body in
            switch opcode {
            case 17: return ["token":"challenge"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"test"]]]
            case 19: return ["profile":["contact":["id":1]],"contacts":[Fields](),"chats":[Fields]()]
            case 32:
                XCTAssertEqual(body?["contactIds"] as? [Int], [123])
                return ["contacts":[["id":123,"registrationTime":1750000000000] as Fields]]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("0000000")
        await session.authenticate("code")
        let found = try await session.contactMetadata(123)
        XCTAssertEqual(found?.id, 123)
        XCTAssertNotNil(found?.registeredAt)
    }
}

extension ContactMetadataTests {
    func testOptionalProfileFieldsOnlyFromExactServerContact() {
        let response: Fields = ["contacts":[
            ["id":8,"phone":79991112233,"about":"Другое лицо"] as Fields,
            ["id":7,"phone":"+79992223344","description":"  Серверное описание  "] as Fields
        ]]
        XCTAssertEqual(MaxContactMetadata.exact(response,id:7)?.phone, "+79992223344")
        XCTAssertEqual(MaxContactMetadata.exact(response,id:7)?.about, "Серверное описание")
        XCTAssertNil(MaxContactMetadata.exact(["contacts":[["id":7] as Fields]],id:7)?.phone)
        XCTAssertNil(MaxContactMetadata.exact(["contacts":[["id":7] as Fields]],id:7)?.about)
        XCTAssertNil(MaxContactMetadata.exact(["error":"rejected","contacts":[["id":7] as Fields]],id:7))
        XCTAssertNil(MaxContactMetadata.exact(["contacts":[["id":7],["id":7]] as [Fields]],id:7))
        XCTAssertNil(MaxContactMetadata.exact(["contacts":[["id":true] as Fields]],id:1))
        for bad in [true, 0, -79992223344, 123.5, "hidden", "+7***", "0000000000", "12 345 678", "1234567890123456"] as [Any] {
            XCTAssertNil(MaxContactMetadata.phoneText(bad))
        }
        XCTAssertEqual(MaxContactMetadata.phoneText(79992223344), "+79992223344")
        XCTAssertNil(MaxContactMetadata.aboutText(" \n "))
        XCTAssertNil(MaxContactMetadata.aboutText("unsafe\u{0000}data"))
        XCTAssertNil(MaxContactMetadata.aboutText(String(repeating:"x",count:2049)))
    }
}
