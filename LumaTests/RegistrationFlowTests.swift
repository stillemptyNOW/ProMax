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

    func testWireCodeRefusalRequiresMatchingAdmittedRequest() async throws {
        func packet(_ command: Int, _ op: Int, _ fields: Fields) throws -> MaxFrame {
            try MaxFrame.parse(MaxFrame.pack(op, 2, fields, cmd: command))
        }
        let fields: Fields = ["title":"Слишком много запросов", "token":"synthetic"]
        let refused = try packet(3,17,fields)
        XCTAssertEqual(MaxSession.codeRefusal(refused,pendingOpcode:17,admitted:true),.limited)
        XCTAssertNil(MaxSession.codeRefusal(refused,pendingOpcode:17,admitted:false))
        XCTAssertNil(MaxSession.codeRefusal(refused,pendingOpcode:18,admitted:true))
        XCTAssertNil(MaxSession.codeRefusal(try packet(3,18,fields),pendingOpcode:17,admitted:true))
        XCTAssertNil(MaxSession.codeRefusal(try packet(1,17,fields),pendingOpcode:17,admitted:true))
        XCTAssertEqual(MaxSession.codeRefusal(try packet(1,17,["error":false]),pendingOpcode:17,admitted:true),.inconsistent)
    }

    func testPhoneFlagBlocksOnlyCurrentAttempt() async throws {
        let s = MaxSession()
        let ru = try XCTUnwrap(LoginCountry.catalog["RU"])
        var ops = [Int]()
        s.fixture = { op,_ in ops.append(op); return ["token":"test"] }
        for flag: Any in [false, 1, "true", NSNull()] {
            s.handshakeFixture = { ["phone-auth-enabled":flag,"reg-country-code":["RU"]] }
            await s.authenticate("+70000000000",country:ru)
            XCTAssertTrue(ops.isEmpty)
            XCTAssertEqual(s.stage,.initial)
            XCTAssertEqual(s.issue,flag is Bool ? LoginCodeFailure.unavailable.rawValue : LoginCodeFailure.malformed.rawValue)
        }
        s.handshakeFixture = { ["phone-auth-enabled":true,"reg-country-code":["RU"]] }
        await s.authenticate("+70000000000",country:ru)
        XCTAssertEqual(ops,[17])
        XCTAssertEqual(s.stage,.code)
        XCTAssertNil(s.issue)
    }

    func testRefusalAndUnconfirmedRequestNeverRetryOrExposePayload() async {
        let cases: [(Fields?,LoginCodeFailure?)] = [
            (["error":"test","localizedMessage":"Слишком много попыток. secret","token":"fake"],.inconsistent),
            (["error":"test","localizedMessage":"Слишком много попыток. secret"],.limited),
            (["error":"test","localizedMessage":"Key: secret","title":"Неверный номер телефона +70000000000"],.invalidPhone),
            (["error":"test","message":"CAPTCHA required secret"],.verification),
            (["error":"secret","message":"https://example.invalid/secret"],.inconsistent),
            (["token":"  "],nil),
            (nil,nil)
        ]
        for (fields,reason) in cases {
            let s = MaxSession()
            var ops = [Int]()
            s.fixture = { op,_ in
                ops.append(op)
                guard let fields else { throw WireError.disconnected }
                return fields
            }
            await s.authenticate("+70000000000")
            XCTAssertEqual(ops,[17])
            XCTAssertEqual(s.stage,.initial)
            if let reason { XCTAssertEqual(s.issue,reason.rawValue) }
            else { XCTAssertTrue(s.issue?.contains("Код мог быть отправлен") == true) }
        }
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
