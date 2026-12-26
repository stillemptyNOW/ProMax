import Foundation
import XCTest
@testable import ProMax

final class MaxServerPrivacyTests: XCTestCase {
    private let scope = MaxServerPrivacy.Scope(accountID: 1, generation: 1)!
    private let stale = MaxServerPrivacy.Scope(accountID: 1, generation: 2)!

    private func snapshot(_ user: Fields) -> MaxServerPrivacy {
        MaxServerPrivacy(scope: scope, login: ["config": ["user": user] as Fields])
    }

    private func payload(_ mutation: MaxServerPrivacy.Mutation) throws -> Fields {
        let settings = try XCTUnwrap(mutation.payload["settings"] as? Fields)
        return try XCTUnwrap(settings["user"] as? Fields)
    }

    func testMissingAndUnknownValuesAreNeverDefaults() {
        let state = snapshot(["INCOMING_CALL":"NOBODY", "HIDDEN":1,
                              "SHOW_READ_MARK":false, "PHONE_NUMBER_PRIVACY":"FUTURE",
                              "UNKNOWN_EXPERIMENT":true])
        XCTAssertEqual(state.field(.incomingCalls), .unsupported)
        XCTAssertEqual(state.field(.hiddenPresence), .unsupported)
        XCTAssertEqual(state.field(.showReadMarks), .known(.flag(false)))
        XCTAssertEqual(state.field(.phoneVisibility), .unsupported)
        XCTAssertEqual(state.field(.chatInvites), .unknown)
        XCTAssertThrowsError(try state.makeChange(.phoneVisibility, value: .audience(.contacts)))
    }

    func testExactPartialMutationAndAcknowledgement() throws {
        var state = snapshot(["SAFE_MODE":false,"INCOMING_CALL":"ALL",
                              "PHONE_NUMBER_PRIVACY":"NOBODY","UNKNOWN_EXPERIMENT":true])
        let mutation = try state.makeChange(.incomingCalls, value: .audience(.contacts))
        let wire = try payload(mutation)
        XCTAssertEqual(Set(wire.keys), ["INCOMING_CALL"])
        XCTAssertEqual(wire["INCOMING_CALL"] as? String, "CONTACTS")
        XCTAssertEqual(state.field(.incomingCalls), .known(.audience(.all)))
        try state.acceptAcknowledgement(["user":["INCOMING_CALL":"CONTACTS"] as Fields],
                                        for: mutation, scope: scope)
        XCTAssertEqual(state.field(.incomingCalls), .known(.audience(.contacts)))
        XCTAssertEqual(state.field(.phoneVisibility), .known(.audience(.nobody)))
        XCTAssertThrowsError(try state.acceptAcknowledgement(["user":["INCOMING_CALL":"CONTACTS"] as Fields],
                                                             for: mutation, scope: scope))
        XCTAssertThrowsError(try state.makeChange(.incomingCalls, value: .audience(.nobody)))
    }

    func testMissingMismatchedAndStaleAcknowledgement() throws {
        var state = snapshot(["HIDDEN":false])
        let mutation = try state.makeChange(.hiddenPresence, value: .flag(true), confirmed: true)
        XCTAssertThrowsError(try state.acceptAcknowledgement(["user":["HIDDEN":true] as Fields],
                                                             for: mutation, scope: stale))
        XCTAssertEqual(state.field(.hiddenPresence), .known(.flag(false)))
        XCTAssertThrowsError(try state.acceptAcknowledgement(["user":["HIDDEN":false] as Fields],
                                                             for: mutation, scope: scope))
        XCTAssertEqual(state.field(.hiddenPresence), .unknown)
        XCTAssertTrue(state.applyNotification(["config":["user":["HIDDEN":true] as Fields] as Fields], scope: scope))
        XCTAssertEqual(state.field(.hiddenPresence), .known(.flag(true)))
        let next = try state.makeChange(.hiddenPresence, value: .flag(false))
        XCTAssertThrowsError(try state.acceptAcknowledgement(["user":Fields()], for: next, scope: scope))
        XCTAssertEqual(state.field(.hiddenPresence), .unknown)
    }

    func testPushAndTimeoutInvalidateStaleOperations() throws {
        var state = snapshot(["HIDDEN":false, "PUSH_DETAILS":true])
        let mutation = try state.makeChange(.pushDetails, value: .flag(false))
        XCTAssertFalse(state.applyNotification(["user":["PUSH_DETAILS":false] as Fields], scope: stale))
        XCTAssertTrue(state.markUnconfirmed(mutation, scope: scope))
        XCTAssertEqual(state.field(.pushDetails), .unknown)
        XCTAssertTrue(state.applyNotification(["user":["PUSH_DETAILS":true] as Fields], scope: scope))
        let next = try state.makeChange(.pushDetails, value: .flag(false))
        XCTAssertTrue(state.applyNotification(["user":["HIDDEN":"future"] as Fields], scope: scope))
        XCTAssertEqual(state.field(.hiddenPresence), .unsupported)
        XCTAssertThrowsError(try state.acceptAcknowledgement(["user":["PUSH_DETAILS":false] as Fields],
                                                             for: next, scope: scope))
    }

    func testSafeModeAtomicAndDoesNotBroadenOnDisable() throws {
        var state = snapshot(["SAFE_MODE":false,"SAFE_MODE_NO_PIN":false,"INCOMING_CALL":"ALL",
                              "CHATS_INVITE":"ALL","SEARCH_BY_PHONE":"ALL","CONTENT_LEVEL_ACCESS":false])
        XCTAssertThrowsError(try state.makeSafeMode(true, confirmed: false))
        let enable = try state.makeSafeMode(true, confirmed: true)
        let exact = try payload(enable)
        XCTAssertEqual(Set(exact.keys), ["SAFE_MODE","SAFE_MODE_NO_PIN","INCOMING_CALL",
                                        "CHATS_INVITE","SEARCH_BY_PHONE","CONTENT_LEVEL_ACCESS"])
        try state.acceptAcknowledgement(["user":exact], for: enable, scope: scope)
        XCTAssertThrowsError(try state.makeChange(.incomingCalls, value: .audience(.all)))
        let disable = try state.makeSafeMode(false, confirmed: true)
        let off = try payload(disable)
        XCTAssertEqual(Set(off.keys), ["SAFE_MODE","SAFE_MODE_NO_PIN"])
        try state.acceptAcknowledgement(["user":off], for: disable, scope: scope)
        XCTAssertEqual(state.field(.incomingCalls), .known(.audience(.contacts)))
        XCTAssertEqual(state.field(.safeContent), .known(.flag(true)))
    }

    func testExperimentalSwitchesNeedKnownFieldAndExplicitConsent() throws {
        let state = snapshot(["SHOW_READ_MARK":true,"HIDDEN":false,"CHATS_PUSH_NOTIFICATION":"ON"])
        XCTAssertTrue(MaxServerPrivacy.Key.showReadMarks.experimental)
        XCTAssertThrowsError(try state.makeChange(.showReadMarks, value: .flag(false)))
        XCTAssertNoThrow(try state.makeChange(.showReadMarks, value: .flag(false), confirmed: true))
        XCTAssertThrowsError(try state.makeChange(.alternateKeyboard, value: .flag(true), confirmed: true))
        XCTAssertThrowsError(try state.makeChange(.hiddenPresence, value: .flag(true)))
        XCTAssertThrowsError(try state.makeChange(.chatNotifications, value: .flag(false)))
        XCTAssertNoThrow(try state.makeChange(.chatNotifications, value: .delivery(.off)))
    }

    func testSoundSettingsMustBeChangedAsPair() throws {
        let state = snapshot(["PUSH_SOUND":"oki.aiff","CHATS_PUSH_SOUND":""])
        XCTAssertThrowsError(try state.makeChange(.pushSound, value: .sound(.silent)))
        XCTAssertThrowsError(try state.makeSounds(.silent, confirmed: false))
        let mutation = try state.makeSounds(.silent, confirmed: true)
        let wire = try payload(mutation)
        XCTAssertEqual(wire["PUSH_SOUND"] as? String, "")
        XCTAssertEqual(wire["CHATS_PUSH_SOUND"] as? String, "")
    }
}
