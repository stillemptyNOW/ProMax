import XCTest
@testable import ProMax

final class PortableTransferTests: XCTestCase {
    private func link(_ json: String, prefix: String = "native1.") -> String {
        "https://proma-x.xyz/settings#" + prefix + Data(json.utf8).base64EncodedString()
            .replacingOccurrences(of:"=",with:"").replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_")
    }

    private let sample = NativeSettingsPatch(showGreeting:true,confirmFirst:false,confirmCalls:true,appearance:.dark)

    func testNativeSettingsRoundTripAndPlatformPreview() throws {
        let encoded = try NativeSettingsLink.encode(sample)
        XCTAssertEqual(try NativeSettingsLink.preview(encoded,supportsAppearance:true).patch,sample)
        let android = try NativeSettingsLink.preview(encoded,supportsAppearance:false)
        XCTAssertEqual(android.patch,NativeSettingsPatch(showGreeting:true,confirmFirst:false,confirmCalls:true))
        XCTAssertEqual(android.skipped,["appearance"])
        let androidFixture = link(#"{"format":"ProMaxNativeSettings","version":1,"settings":{"confirmFirst":false,"showGreeting":true}}"#)
        XCTAssertEqual(try NativeSettingsLink.preview(androidFixture,supportsAppearance:true).patch,NativeSettingsPatch(showGreeting:true,confirmFirst:false))
    }

    func testLegacyPortableOnlySupportedSubset() throws {
        let legacy = link(#"{"format":"ProMax","version":1,"settings":{"app_theme_mode":"light"}}"#,prefix:"v1.")
        XCTAssertEqual(try NativeSettingsLink.preview(legacy,supportsAppearance:true).patch.appearance,.light)
        XCTAssertThrowsError(try NativeSettingsLink.preview(legacy,supportsAppearance:false))
        let unsupported = link(#"{"format":"ProMax","version":1,"settings":{"app_theme_mode":"dark","promax_ghost_mode":true}}"#,prefix:"v1.")
        XCTAssertThrowsError(try NativeSettingsLink.preview(unsupported,supportsAppearance:true))
    }

    func testSettingsRejectMalformedOrUnknownAndDoNotFetchShortLink() throws {
        let invalid = [
            #"{"format":"ProMaxNativeSettings","version":1,"settings":{"showGreeting":1}}"#,
            #"{"format":"ProMaxNativeSettings","version":true,"settings":{"showGreeting":true}}"#,
            #"{"format":"ProMaxNativeSettings","version":2,"settings":{"showGreeting":true}}"#,
            #"{"format":"ProMaxNativeSettings","version":1,"settings":{"token":"TEST"}}"#,
            #"{"format":"ProMaxNativeSettings","version":1,"settings":{"accountId":"42"}}"#,
            #"{"format":"ProMaxNativeSettings","version":1,"settings":{"showGreeting":false,"showGreeting":true}}"#,
            #"{"format":"ProMaxNativeSettings","version":1,"settings":{"showGreeting":true},"deleted":[]}"#,
            #"{"format":"ProMaxNativeSettings","version":1,"settings":{"showGreeting":true}} extra"#,
            #"{"format":"ProMaxNativeSettings","version":1,"settings":{"showGreeting":true,}}"#
        ]
        for json in invalid { XCTAssertThrowsError(try NativeSettingsLink.preview(link(json),supportsAppearance:true)) }
        let encoded = try NativeSettingsLink.encode(sample)
        XCTAssertThrowsError(try NativeSettingsLink.preview(encoded.replacingOccurrences(of:"proma-x.xyz",with:"evil.example"),supportsAppearance:true))
        XCTAssertThrowsError(try NativeSettingsLink.preview("https://proma-x.xyz/s#abcdefghijklmnopqrstuv",supportsAppearance:true))
        XCTAssertThrowsError(try NativeSettingsLink.preview(String(repeating:"a",count:NativeSettingsLink.maxLength+1),supportsAppearance:true))
    }

    func testSettingsRequireExactVersionBeforeNumberRounding() throws {
        for (prefix,format,settings,version) in [
            ("native1.","ProMaxNativeSettings",#""confirmFirst":false"#,"1"),
            ("native2.","ProMaxNativeSettings",#""appearance":"oled""#,"2"),
            ("v1.","ProMax",#""app_theme_mode":"dark""#,"1")
        ] {
            func preview(_ raw: String) throws -> NativeSettingsPreview {
                let json = #"{"format":"\#(format)","settings":{\#(settings)},"version": \#(raw) }"#
                return try NativeSettingsLink.preview(link(json,prefix:prefix),supportsAppearance:true)
            }
            XCTAssertNoThrow(try preview(version))
            for raw in [version + ".00000000000000001", version + ".0", version + "e0"] {
                XCTAssertThrowsError(try preview(raw),"\(prefix) accepted \(raw)")
            }
        }
    }

    func testSettingsExportOnlyExplicitPreferences() throws {
        for theme in NativeAppearance.allCases {
            let patch = NativeSettingsPatch(showGreeting:true,confirmFirst:false,confirmCalls:true,appearance:theme)
            let version = theme == .oled ? 2 : 1
            let json = #"{"format":"ProMaxNativeSettings","settings":{"appearance":"\#(theme.rawValue)","confirmCalls":true,"confirmFirst":false,"showGreeting":true},"version":\#(version)}"#
            XCTAssertEqual(try NativeSettingsLink.encode(patch),link(json,prefix:"native\(version)."))
        }
        for key in ["chatId","accountId","path","token","deleted","messages","wallpaper"] {
            let json = #"{"format":"ProMaxNativeSettings","version":2,"settings":{"appearance":"oled","\#(key)":"fixture"}}"#
            XCTAssertThrowsError(try NativeSettingsLink.preview(link(json,prefix:"native2."),supportsAppearance:true))
        }
    }

    func testOLEDLinkVersionAndPlatformCapabilities() throws {
        XCTAssertEqual(NativeAppearance(storageValue:3),.oled)
        XCTAssertEqual(NativeAppearance.oled.storageValue,3)
        XCTAssertEqual(NativeAppearance(storageValue:99),.system)
        let patch = NativeSettingsPatch(showGreeting:true,appearance:.oled)
        let encoded = try NativeSettingsLink.encode(patch)
        XCTAssertTrue(encoded.contains("#native2."))
        XCTAssertEqual(try NativeSettingsLink.preview(encoded,supportedAppearances:[.dark,.oled]).patch,patch)
        let skipped = try NativeSettingsLink.preview(encoded,supportedAppearances:[.dark])
        XCTAssertEqual(skipped.patch,NativeSettingsPatch(showGreeting:true))
        XCTAssertEqual(skipped.skipped,["appearance"])
        let dark = try NativeSettingsLink.encode(NativeSettingsPatch(appearance:.dark))
        XCTAssertTrue(dark.contains("#native1."))
        XCTAssertEqual(try NativeSettingsLink.preview(dark,supportedAppearances:[.dark,.oled]).patch.appearance,.dark)
        XCTAssertThrowsError(try NativeSettingsLink.preview(link(#"{"format":"ProMaxNativeSettings","version":1,"settings":{"appearance":"oled"}}"#),supportsAppearance:true))
        XCTAssertThrowsError(try NativeSettingsLink.preview(link(#"{"format":"ProMaxNativeSettings","version":1,"settings":{"appearance":"oled"}}"#,prefix:"native2."),supportsAppearance:true))
        XCTAssertThrowsError(try NativeSettingsLink.preview(link(#"{"format":"ProMaxNativeSettings","version":2,"settings":{"appearance":"dark"}}"#,prefix:"native2."),supportsAppearance:true))
        XCTAssertThrowsError(try NativeSettingsLink.preview(NativeSettingsLink.encode(NativeSettingsPatch(appearance:.oled)),supportedAppearances:[.dark]))
        let oldOLED = link(#"{"format":"ProMax","version":1,"settings":{"app_theme_mode":"dark","app_amoled":true}}"#,prefix:"v1.")
        XCTAssertEqual(try NativeSettingsLink.preview(oldOLED,supportedAppearances:[.oled]).patch.appearance,.oled)
        XCTAssertThrowsError(try NativeSettingsLink.preview(link(#"{"format":"ProMax","version":1,"settings":{"app_theme_mode":"system","app_amoled":true}}"#,prefix:"v1."),supportsAppearance:true))
    }

    private func row(_ id: String = "10", account: String = "42", text: String = "test note", sender: String = "100") -> DeletedArchiveRecord {
        DeletedArchiveRecord(accountId:account,chatId:"-5",messageId:id,senderId:sender,time:"1730000000000",text:text)
    }

    func testDeletedPayloadRejectsOwnRecordAtEveryCodecBoundary() throws {
        let incoming = DeletedArchivePayload(accountId:"42", messages:[row()])
        let own = DeletedArchivePayload(accountId:"42", messages:[row("11", sender:"42")])
        let mixed = DeletedArchivePayload(accountId:"42", messages:incoming.messages + own.messages)

        // A structurally valid incoming record still round-trips; this says
        // nothing about whether an actual received message may be retained.
        let bytes = try DeletedArchiveCodec.encodeForEncryption(incoming,currentAccount:"42")
        XCTAssertEqual(try DeletedArchiveCodec.decodeAfterDecryption(bytes,currentAccount:"42"),incoming)
        XCTAssertThrowsError(try DeletedArchiveCodec.encodeForEncryption(own,currentAccount:"42"))
        XCTAssertThrowsError(try DeletedArchiveCodec.encodeForEncryption(mixed,currentAccount:"42"))

        // Check a preexisting/synthetic v1 byte payload directly, because the
        // corrected encoder itself must refuse to create these bytes.
        let invalid = #"{"format":"ProMaxDeletedPayload","version":1,"accountId":"42","messages":[{"accountId":"42","chatId":"-5","messageId":"11","senderId":"42","time":"1730000000000","text":"fixture","deleted":true}]}"#
        XCTAssertThrowsError(try DeletedArchiveCodec.decodeAfterDecryption(Data(invalid.utf8),currentAccount:"42"))
        XCTAssertThrowsError(try DeletedArchiveCodec.merged(incoming,mixed,currentAccount:"42"))
        XCTAssertThrowsError(try DeletedArchiveCodec.merged(own,incoming,currentAccount:"42"))
        XCTAssertEqual(incoming.messages,[row()])
    }

    func testDeletedPayloadAccountAndMerge() throws {
        let duplicate = row()
        let existing = DeletedArchivePayload(accountId:"42",messages:[duplicate])
        let incoming = DeletedArchivePayload(accountId:"42",messages:[row(text:"not replacing"),row("11"),row("11")])
        let bytes = try DeletedArchiveCodec.encodeForEncryption(incoming,currentAccount:"42")
        let decoded = try DeletedArchiveCodec.decodeAfterDecryption(bytes,currentAccount:"42")
        let merged = try DeletedArchiveCodec.merged(existing,decoded,currentAccount:"42")
        XCTAssertEqual(merged.added,1)
        XCTAssertEqual(merged.payload.messages,[duplicate,row("11")])
        XCTAssertEqual(try DeletedArchiveCodec.merged(merged.payload,decoded,currentAccount:"42").added,0)
        XCTAssertThrowsError(try DeletedArchiveCodec.decodeAfterDecryption(bytes,currentAccount:"43"))
        XCTAssertThrowsError(try DeletedArchiveCodec.decodeAfterDecryption(bytes,currentAccount:"042"))
        XCTAssertThrowsError(try DeletedArchiveCodec.merged(existing,decoded,currentAccount:"43"))
    }

    func testDeletedPayloadRejectsCrossAccountInvalidAndConflictingDuplicates() throws {
        XCTAssertThrowsError(try DeletedArchiveCodec.encodeForEncryption(.init(accountId:"42",messages:[row(account:"43")]),currentAccount:"42"))
        XCTAssertThrowsError(try DeletedArchiveCodec.encodeForEncryption(.init(accountId:"42",messages:[row(),row(text:"different")]),currentAccount:"42"))
        XCTAssertThrowsError(try DeletedArchiveCodec.encodeForEncryption(.init(accountId:"42",messages:[row(text:String(repeating:"a",count:DeletedArchiveCodec.maxTextBytes+1))]),currentAccount:"42"))
        let bad = #"{"format":"ProMaxDeletedPayload","version":1,"accountId":"42","messages":[{"accountId":"42","chatId":"-5","messageId":"10","senderId":"100","time":"1730000000000","text":"fixture","deleted":false}]}"#
        XCTAssertThrowsError(try DeletedArchiveCodec.decodeAfterDecryption(Data(bad.utf8),currentAccount:"42"))
        let badId = #"{"format":"ProMaxDeletedPayload","version":1,"accountId":42,"messages":[]}"#
        XCTAssertThrowsError(try DeletedArchiveCodec.decodeAfterDecryption(Data(badId.utf8),currentAccount:"42"))
        let foreign = #"{"format":"ProMaxDeletedPayload","version":1,"accountId":"42","messages":[{"accountId":"43","chatId":"-5","messageId":"10","senderId":"100","time":"1730000000000","text":"fixture","deleted":true}]}"#
        XCTAssertThrowsError(try DeletedArchiveCodec.decodeAfterDecryption(Data(foreign.utf8),currentAccount:"42"))
    }
}
