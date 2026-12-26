import XCTest
@testable import ProMax

final class PolicyTests: XCTestCase {
    func testSeparateActions() {
        let policy = StoryPolicy()
        XCTAssertEqual(policy.commands(for: .open), [])
        XCTAssertEqual(policy.commands(for: .like), [.like])
        XCTAssertEqual(policy.commands(for: .reply("ok")), [.reply("ok")])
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
