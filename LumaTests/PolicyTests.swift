import XCTest
@testable import ProMax

final class PolicyTests: XCTestCase {
    func testSeparateActions() {
        let policy = StoryPolicy()
        XCTAssertEqual(policy.commands(for: .open), [])
        XCTAssertEqual(policy.commands(for: .like), [.like])
        XCTAssertEqual(policy.commands(for: .reply("ok")), [.reply("ok")])
    }

    func testStoryRing() {
        let story = SavedStory()
        XCTAssertFalse(story.isActive(at: story.added.addingTimeInterval(-1)))
        XCTAssertTrue(story.isActive(at: story.added))
        XCTAssertTrue(story.isActive(at: story.added.addingTimeInterval(86399)))
        XCTAssertFalse(story.isActive(at: story.added.addingTimeInterval(86400)))
    }

    func testPacket() throws {
        let bytes = try MaxFrame.pack(49, 17, ["chatId": -911, "getMessages": true, "text": "Привет", "items": [1,2]])
        let frame = try MaxFrame.parse(bytes)
        XCTAssertEqual(frame.opcode,49)
        XCTAssertEqual(frame.sequence,17)
        XCTAssertEqual(frame.fields["chatId"] as? Int,-911)
        XCTAssertEqual(frame.fields["text"] as? String,"Привет")
        XCTAssertEqual(frame.fields["getMessages"] as? Bool,true)
        for size in 0..<bytes.count { XCTAssertThrowsError(try MaxFrame.parse(Data(bytes.prefix(size)))) }
        XCTAssertThrowsError(try MaxFrame.parse(Data([10,1,0,1,0,19,0,0,0,1,0xc1])))
    }

    func testCallRecords() throws {
        let call: Fields = ["_type":"CALL","contactIds":[22],"duration":14]
        let message: Fields = ["id":101,"sender":11,"time":1234567,"attaches":[call]]
        let raw: Fields = ["message":message]
        XCTAssertEqual(MaxCall(raw,own:11)?.peer,22)
        XCTAssertEqual(MaxCall(raw,own:22)?.peer,11)
        XCTAssertEqual(MaxCall(raw,own:11)?.missed,false)
        XCTAssertNil(MaxCall([:],own:11))
    }

    func testCompressedResponse() throws {
        let bytes = Data([10,1,0,9,0,19,1,0,0,6,0x50,0x81,0xa2,105,100,42])
        XCTAssertEqual(try MaxFrame.parse(bytes).fields["id"] as? Int,42)
    }

    func testTrust() {
        let tag = "v0.1.1-beta+2"
        let name = "ProMax-ios-unsigned.ipa"
        func release(_ host: String, digest: String?) -> Release {
            let url = URL(string: "https://\(host)/stillemptyNOW/ProMax/releases/download/v0.1.1-beta%2B2/\(name)")!
            return Release(tag_name: tag, assets: [ReleaseFile(name: name, digest: digest, browser_download_url: url, size: 23)], draft: false)
        }
        let hash = "sha256:" + String(repeating: "a", count: 64)
        XCTAssertNotNil(release("github.com", digest: hash).trusted)
        XCTAssertNil(release("github.com.example.org", digest: hash).trusted)
        XCTAssertNil(release("github.com", digest: nil).trusted)
        XCTAssertNil(Release(tag_name: "v1.3.0+124", assets: [], draft: false).parsed)
    }
}
