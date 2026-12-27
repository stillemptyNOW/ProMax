import XCTest
@testable import ProMax

final class LoginOptionsTests:XCTestCase {
    func testEveryMaskRoundTripsAndRejectsOverflow() throws {
        XCTAssertEqual(LoginCountry.catalog.count,193)
        for c in LoginCountry.catalog.values {
            let national = String(repeating:"5",count:c.length)
            let full = c.prefix + " " + c.display(national)
            XCTAssertTrue((7...15).contains(c.prefix.count - 1 + c.length),c.id)
            XCTAssertEqual(c.flag.count,1,c.id)
            XCTAssertEqual(c.number(national),c.prefix + national)
            XCTAssertNil(c.number(String(national.dropLast())))
            XCTAssertEqual(c.edit("",range:NSRange(location:0,length:0),replacement:full)?.digits,national,c.id)
            XCTAssertNil(c.edit(national,range:NSRange(location:c.mask.count,length:0),replacement:"1"))
        }
    }

    func testSelectionPasteDeletionAndSharedPrefix() throws {
        let c = try XCTUnwrap(LoginCountry.catalog["RU"])
        XCTAssertEqual(c.prefix + " " + c.mask,"+7 000 000-00-00")
        XCTAssertEqual(c.display("1234567890"),"123 456-78-90")
        XCTAssertEqual(c.display("1234"),"123 4")
        let empty = NSRange(location:0,length:0)
        XCTAssertEqual(c.edit("",range:empty,replacement:"8 (123) 456-78-90")?.digits,"1234567890")
        for value in ["+375123456789","12345678901234567","1234а56789","+7+1234567890","123*45"] {
            XCTAssertNil(c.edit("",range:empty,replacement:value))
        }
        let edit = c.edit("1234567890",range:NSRange(location:4,length:3),replacement:"000")
        XCTAssertEqual(edit?.digits,"1230007890")
        XCTAssertEqual(edit?.caret,7)
        XCTAssertEqual(c.edit("1234567",range:NSRange(location:7,length:1),replacement:"")?.digits,"123457")
        XCTAssertEqual(LoginCountry.allowed(["by","UNKNOWN","RU","BY","KZ","ZZ"]).map(\.id),["BY","RU","KZ"])
        XCTAssertTrue(LoginCountry.allowed(["RU",false] as [Any]).isEmpty)
        XCTAssertTrue(LoginCountry.allowed(nil).isEmpty)
    }

    func testDeviceRoundTrips() {
        XCTAssertEqual(Set(LoginDevice.presets.map(\.name)).count,50)
        for p in LoginDevice.presets + [.duo] {
            XCTAssertTrue(p.valid,p.name)
            XCTAssertEqual(LoginDevice.restore(p.encoded),p)
        }
        XCTAssertEqual(LoginDevice.restore("iPhone Duo"),.duo)
        XCTAssertEqual(LoginDevice.restore("invalid"),.standard)
        var p = LoginDevice.duo
        p.screen = "abc"
        XCTAssertFalse(p.valid)
        p = .duo
        p.name = "a\nb"
        XCTAssertFalse(p.valid)
    }
}
