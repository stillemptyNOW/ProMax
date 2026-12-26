import CryptoKit
import XCTest
@testable import ProMax

final class OfflineHistoryCacheTests: XCTestCase {
    let item = CachedHistoryLine(id: "test-1", time: 100, sender: 1, text: "Synthetic only", quote: "")
    func snapshot(account: Int64 = 1, lines: [CachedHistoryLine]? = nil) -> CachedHistorySnapshot {
        CachedHistorySnapshot(account: account, savedAt: 123, rooms: [
            CachedHistoryRoom(id: -7, title: "Test", preview: item.text, time: 100, messages: lines ?? [item])
        ])
    }
    func testAuthenticatedRoundTripAndIsolation() throws {
        let key = SymmetricKey(size: .bits256)
        let value = snapshot()
        let first = try OfflineHistoryCipher.seal(value, account: 1, key: key)
        let second = try OfflineHistoryCipher.seal(value, account: 1, key: key)
        XCTAssertNotEqual(first, second)
        XCTAssertNil(first.range(of: Data(item.text.utf8)))
        XCTAssertEqual(try OfflineHistoryCipher.open(first, account: 1, key: key), value)
        XCTAssertThrowsError(try OfflineHistoryCipher.open(first, account: 2, key: key))
        XCTAssertThrowsError(try OfflineHistoryCipher.open(first, account: 1, key: SymmetricKey(size: .bits256)))
        var tampered = first; tampered[tampered.startIndex + 15] ^= 1
        XCTAssertThrowsError(try OfflineHistoryCipher.open(tampered, account: 1, key: key))
        XCTAssertThrowsError(try OfflineHistoryCipher.seal(value, account: 2, key: key))
    }
    func testBoundsDuplicatesTruncationAndTrailingBytes() throws {
        XCTAssertThrowsError(try OfflineHistoryCodec.encode(snapshot(lines: [item, item]), account: 1))
        let oversized = CachedHistoryLine(id: "test", time: 1, sender: 0,
            text: String(repeating: "A", count: OfflineHistoryCodec.maxText + 1), quote: "")
        XCTAssertThrowsError(try OfflineHistoryCodec.encode(snapshot(lines: [oversized]), account: 1))
        let data = try OfflineHistoryCodec.encode(snapshot(), account: 1)
        XCTAssertThrowsError(try OfflineHistoryCodec.decode(Data(data.dropLast()), account: 1))
        XCTAssertThrowsError(try OfflineHistoryCodec.decode(data + Data([0]), account: 1))
        XCTAssertThrowsError(try OfflineHistoryCodec.decode(data, account: 2))
    }
    func testPartialPageKeepsHistoryAndDeletionClearsPreview() throws {
        let room = snapshot().rooms[0]
        XCTAssertEqual(try room.merging([]), room)
        let newest = CachedHistoryLine(id: "test-2", time: 101, sender: 1, text: "Second", quote: "")
        let merged = try room.merging([newest])
        XCTAssertEqual(merged.messages, [item, newest])
        XCTAssertEqual(merged.preview, newest.text)
        let erased = try merged.merging([], removed: [newest.id])
        XCTAssertEqual(erased.messages, [item])
        XCTAssertEqual(erased.preview, item.text)
    }
}
