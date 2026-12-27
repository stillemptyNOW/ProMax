import XCTest
@testable import ProMax

@MainActor final class RegistrationFlowTests:XCTestCase {
    func testLegacyHomeCountryOutsideListRequestsCodeOnce() async throws {
        // Legacy max_web_protocol_test.dart: location RU, list includes KZ but omits RU.
        let s = MaxSession()
        var ops = [Int]()
        s.handshakeFixture = { ["location":"RU","reg-country-code":["AZ","AM","KZ"]] }
        s.fixture = { op, data in
            ops.append(op)
            XCTAssertEqual(data as? [String:String], ["phone":"+70000000000","type":"START_AUTH","language":"ru"])
            return ["token":"synthetic"]
        }
        let ru = try XCTUnwrap(LoginCountry.catalog["RU"])
        await s.authenticate("+70000000000",country:ru)
        XCTAssertEqual(ops,[17])
        XCTAssertEqual(s.stage,.code)
        XCTAssertNil(s.issue)
        XCTAssertEqual(s.loginCountries.map(\.id),["RU","AZ","AM","KZ"])
    }

    func testServerLocationCannotOverrideMalformedListOrAddUnknownCountries() async {
        for (codes,location,expected) in [
            (["KZ","RU"] as Any,"ru" as Any,["KZ","RU"]),
            (["KZ"],"by",["BY","KZ"]),
            (["KZ"],"ZZ",["KZ"]),
            (["KZ"],true,["KZ"]),
            (["KZ"]," RU",["KZ"]),
            (["KZ",false] as [Any],"RU",[]),
            ([] as [String],"RU",[])
        ] {
            let s = MaxSession()
            s.fixture = { _,_ in XCTFail("No code request"); return [:] }
            s.handshakeFixture = { ["location":location,"reg-country-code":codes] }
            await s.loadLoginCountries()
            XCTAssertEqual(s.loginCountries.map(\.id),expected)
        }
    }

    func testCountryRefreshRejectsChangedListBeforeCode() async throws {
        let session = MaxSession()
        session.fixture = { _,_ in XCTFail("No code should be requested"); return [:] }
        session.handshakeFixture = { ["reg-country-code":["KZ","RU"],"location":"BY"] }
        await session.loadLoginCountries()
        XCTAssertEqual(session.loginCountries.map(\.id),["BY","KZ","RU"])
        let country = try XCTUnwrap(session.loginCountries.last)
        session.handshakeFixture = { ["reg-country-code":["KZ"]] }
        await session.authenticate("+70000000000",country:country)
        XCTAssertEqual(session.stage,.initial)
        XCTAssertNotNil(session.issue)
    }

    func testExplicitRegistrationAndIdentity() async {
        for mode in ["success","wrongOwner","malformed","lost","logout","retryMismatch"] {
            let s = MaxSession()
            var ops = [Int]()
            s.fixture = { [weak s] op,data in
                ops.append(op)
                switch op {
                case 17:
                    XCTAssertEqual(data?["phone"] as? String,"+70000000000")
                    return ["token":"fake"]
                case 18: return ["tokenAttrs":["REGISTER":["token":"test-register"]]]
                case 23:
                    XCTAssertEqual(data as? [String:String],["token":"test-register","firstName":"Тест","tokenType":"REGISTER"])
                    if mode == "logout" { s?.clear() }
                    if mode == "lost" { throw WireError.disconnected }
                    if mode == "malformed" { return ["token":"test","profile":["contact":["id":true]]] }
                    return ["token":"test","profile":["contact":["id":22]]]
                case 19:
                    if mode == "retryMismatch" && ops.filter({$0 == 19}).count == 1 { throw WireError.disconnected }
                    return ["profile":["contact":["id":mode == "success" ? 22 : 24]],"contacts":[Fields](),"chats":[Fields]()]
                default: throw WireError.rejected
                }
            }
            await s.authenticate("+70000000000",country:LoginCountry.catalog["RU"])
            await s.authenticate("0000")
            XCTAssertEqual(s.stage,.registration)
            await s.authenticate("Тест")
            await s.authenticate("  ",confirmRegistration:true)
            XCTAssertEqual(ops,[17,18])
            await s.authenticate(" Тест ",confirmRegistration:true)
            if mode == "retryMismatch" { await s.authenticate() }
            await s.authenticate("Тест",confirmRegistration:true)
            XCTAssertEqual(ops.filter{$0 == 23}.count,1)
            XCTAssertEqual(s.stage,mode == "success" ? .ready : .initial,mode)
            XCTAssertEqual(s.account,mode == "success" ? 22 : 0)
            if ["malformed","lost","logout"].contains(mode) { XCTAssertFalse(ops.contains(19)) }
        }
    }

    func testMixedOrErrorAnswersNeverAdvance() async {
        for answer: Fields in [["error":false,"tokenAttrs":["LOGIN":["token":"test"]]],
                               ["tokenAttrs":["LOGIN":["token":"test"],"REGISTER":["token":"test"]]],
                               ["passwordChallenge":["trackId":""],"tokenAttrs":["LOGIN":["token":"test"]]]] {
            let s = MaxSession()
            s.fixture = { op,_ in
                XCTAssertTrue([17,18].contains(op))
                return op == 17 ? ["token":"test"] : answer
            }
            await s.authenticate("0000000")
            await s.authenticate("0000")
            XCTAssertEqual(s.stage,.code)
            XCTAssertNotNil(s.issue)
        }
    }
}
