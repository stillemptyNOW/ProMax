import Foundation
import XCTest
@testable import ProMax

@MainActor final class LoginCodeRecoveryTests: XCTestCase {
    let phone = "+70000000000"   // intercepted locally, never dialled

    func testOneExplicitResendThenVerifyFreshChallenge() async {
        let session = MaxSession()
        let submittedPhone = phone
        var now = ContinuousClock().now
        var types: [String] = []
        session.fixtureCodeClock = { now }
        session.fixture = { op, body in
            if op == 17 {
                let t = body?["type"] as? String ?? "invalid"
                types.append(t)
                XCTAssertEqual(body as? [String:String], ["phone":submittedPhone, "type":t,"language":"ru"])
                return ["token":t == "START_AUTH" ? "first" : "second"]
            }
            if op == 18 {
                XCTAssertEqual(body?["token"] as? String, "second")
                return ["tokenAttrs":["LOGIN":["token":"synthetic"]]]
            }
            XCTAssertEqual(op,19)
            return ["profile":["contact":["id":721]],"contacts":[Fields](),"chats":[Fields]()]
        }
        await session.resendLoginCode() // not yet in a challenge
        await session.authenticate(submittedPhone,country:LoginCountry.catalog["RU"])
        XCTAssertEqual(session.stage,.code)
        XCTAssertEqual(session.secondsUntilCodeResend,30)
        now = now.advanced(by:.milliseconds(29_999))
        XCTAssertEqual(session.secondsUntilCodeResend,1)
        await session.resendLoginCode()
        XCTAssertEqual(types,["START_AUTH"])
        now = now.advanced(by:.milliseconds(1))
        XCTAssertEqual(session.secondsUntilCodeResend,0)
        XCTAssertEqual(types,["START_AUTH"])  // merely becoming eligible is not a request
        await session.resendLoginCode()
        await session.resendLoginCode()
        XCTAssertEqual(types,["START_AUTH","RESEND"])
        XCTAssertNil(session.secondsUntilCodeResend)
        await session.authenticate("123456")
        XCTAssertEqual(session.stage,.ready)
        XCTAssertEqual(session.account,721)
        session.cancelLoginChallenge()
        XCTAssertEqual(session.stage,.ready)
    }

    func testCancelDiscardsChallengeNotKeychainOrAccountData() async throws {
        for target in ["code", "password", "registration"] {
            let session = MaxSession()
            var ops: [Int] = [], writes = 0
            let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            session.fixtureLogin = .init(barrier:{ SessionResumeBarrier(url:marker) }, read:{nil}, write:{_ in writes += 1})
            session.fixture = { op,_ in
                ops.append(op)
                if op == 17 { return ["token":"first"] }
                XCTAssertEqual(op,18)
                if target == "password" { return ["passwordChallenge":["trackId":"test"]] }
                return ["tokenAttrs":["REGISTER":["token":"test"]]]
            }
            await session.authenticate(phone,country:LoginCountry.catalog["RU"])
            if target != "code" { await session.authenticate("123456") }
            XCTAssertEqual(session.stage,target == "code" ? .code : target == "password" ? .password : .registration)
            if target != "code" { XCTAssertNil(session.secondsUntilCodeResend) }
            session.cancelLoginChallenge()
            XCTAssertEqual(session.stage,.initial)
            XCTAssertNil(session.issue)
            XCTAssertNil(session.secondsUntilCodeResend)
            await session.resendLoginCode()
            XCTAssertEqual(writes,0)
            XCTAssertEqual(ops,target == "code" ? [17] : [17,18])
        }
    }

    func testRejectedResendHonoursServerAndNeverRetriesOrShowsSecrets() async {
        let session = MaxSession()
        var now = ContinuousClock().now
        var ops: [Int] = []
        session.fixtureCodeClock = { now }
        session.fixture = { op,body in
            ops.append(op)
            if body?["type"] as? String == "RESEND" {
                return ["error":"limit","localizedMessage":"Слишком много попыток. secret"]
            }
            if op == 18 {
                XCTAssertEqual(body?["token"] as? String,"first")
                return ["passwordChallenge":["trackId":"test"]]
            }
            return ["token":"first"]
        }
        await session.authenticate(phone)
        now = now.advanced(by:.seconds(30))
        await session.resendLoginCode()
        XCTAssertEqual(session.issue,LoginCodeFailure.limited.rawValue)
        XCTAssertEqual(session.stage,.code)
        XCTAssertNil(session.secondsUntilCodeResend)
        await session.resendLoginCode()
        await session.authenticate("123456")
        XCTAssertEqual(ops,[17,17,18])
        XCTAssertEqual(session.stage,.password)
    }

    func testUncertainOrMalformedResendCannotVerifyWrongChallenge() async {
        for mode in ["lost","malformed","logout","disconnect"] {
            let session = MaxSession()
            var now = ContinuousClock().now
            var ops: [Int] = []
            session.fixtureCodeClock = { now }
            session.fixture = { [weak session] op,body in
                ops.append(op)
                guard body?["type"] as? String == "RESEND" else { return ["token":"first"] }
                if mode == "lost" { throw WireError.disconnected }
                if mode == "malformed" { return ["token":"  "] }
                if mode == "logout" { session?.clear() }
                if mode == "disconnect" { session?.disconnectFixture() }
                return ["token":"obsolete"]
            }
            await session.authenticate(phone)
            now = now.advanced(by:.seconds(31))
            await session.resendLoginCode()
            await session.resendLoginCode()
            XCTAssertEqual(ops,[17,17])
            XCTAssertEqual(session.stage,mode == "disconnect" ? .offline : .initial)
            XCTAssertNil(session.secondsUntilCodeResend)
            XCTAssertEqual(session.account,0)
        }
    }

    func testTransportFailureBeforeCodeRequestNeverClaimsItWasSent() async {
        let session = MaxSession()
        session.handshakeFixture = { throw WireError.disconnected }
        session.fixture = { _,_ in XCTFail("No opcode 17 without hello"); return [:] }
        await session.authenticate(phone,country:LoginCountry.catalog["RU"])
        XCTAssertEqual(session.stage,.initial)
        XCTAssertTrue(session.issue?.contains("Запрос кода не отправлен") == true)
        XCTAssertFalse(session.issue?.contains("Связки ключей") == true)
        XCTAssertNil(session.secondsUntilCodeResend)
    }

    func testConflictingResendReplyRetiresOldChallengeInsteadOfCheckingIt() async {
        let session = MaxSession()
        var now = ContinuousClock().now
        var ops: [Int] = []
        session.fixtureCodeClock = { now }
        session.fixture = { op, body in
            ops.append(op)
            if body?["type"] as? String == "RESEND" {
                return ["token":"private-new","error":false,"message":"private response"]
            }
            return ["token":"private-old"]
        }
        await session.authenticate(phone)
        XCTAssertEqual(session.stage,.code)
        now = now.advanced(by:.seconds(31))
        await session.resendLoginCode()
        XCTAssertEqual(session.stage,.initial)
        XCTAssertEqual(session.issue,LoginCodeFailure.inconsistent.rawValue)
        XCTAssertNil(session.secondsUntilCodeResend)
        XCTAssertEqual(session.account,0)
        await session.resendLoginCode()
        await session.authenticate("123456") // cannot verify a stale challenge
        XCTAssertEqual(ops,[17,17])
    }

    func testCodeReplyClassificationIsCorrelatedAndNeverExposesPayload() throws {
        let cases: [(Int, Fields, LoginCodeFailure?)] = [
            (1,["error":false,"token":"private"],.inconsistent),
            (1,["error":"e","token":"private","title":"Слишком много попыток"],.inconsistent),
            (1,["error":"e","title":"Слишком много попыток. private"],.limited),
            (1,["token":"private"],nil),
            (2,["error":"private"],.notFound),
            (2,["title":"Слишком много попыток. private"],.limited),
            (3,["title":"private"],.denied)
        ]
        for (command,payload,expected) in cases {
            let frame = try MaxFrame.parse(MaxFrame.pack(17,7,payload,cmd:command))
            let result = MaxSession.codeRefusal(frame,pendingOpcode:17,admitted:true)
            XCTAssertEqual(result,expected)
            XCTAssertFalse(result?.rawValue.contains("private") == true)
            XCTAssertNil(MaxSession.codeRefusal(frame,pendingOpcode:17,admitted:false))
            XCTAssertNil(MaxSession.codeRefusal(frame,pendingOpcode:18,admitted:true))
        }
    }

    func testCmdNotFoundIsARefusalNotAnUncertainDelivery() async throws {
        let frame = try MaxFrame.parse(MaxFrame.pack(17,7,["token":"not-a-success"],cmd:2))
        XCTAssertEqual(MaxSession.codeRefusal(frame,pendingOpcode:17,admitted:true), .notFound)
        XCTAssertNil(MaxSession.codeRefusal(frame,pendingOpcode:17,admitted:false))
    }
}
