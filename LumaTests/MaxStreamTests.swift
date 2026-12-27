import XCTest
@testable import ProMax

final class MaxStreamTests: XCTestCase {
    func testSplitAndCoalescedFrames() async throws {
        let first = try MaxFrame.pack(6,1,["location":"RU","reg-country-code":["KZ"]],cmd:1)
        let second = try MaxFrame.pack(17,2,["token":"synthetic"],cmd:1)
        let empty = try MaxFrame.pack(1,3,nil,cmd:1)
        for chunk in [1,3,10,1024] {
            var bytes = first + second + empty
            for expected in [first,second,empty] {
                let packet = try await MaxStream.packet { requested in
                    let part = bytes.prefix(min(requested,chunk))
                    bytes.removeFirst(part.count)
                    return Data(part)
                }
                XCTAssertEqual(packet,expected)
                XCTAssertEqual(try MaxFrame.parse(packet).cmd,1)
            }
            XCTAssertTrue(bytes.isEmpty)
        }
    }

    func testCompressionFlagAndBoundedReads() async throws {
        var bytes = Data([10,1,0,1,0,6,2,1,0,1]) + Data(repeating:1,count:65537)
        let original = bytes
        let packet = try await MaxStream.packet { n in
            XCTAssertLessThanOrEqual(n,65536)
            defer { bytes.removeFirst(n) }
            return Data(bytes.prefix(n))
        }
        XCTAssertEqual(packet,original)
    }

    func testRejectsTruncationOversizeAndWrongVersion() async {
        for input in [Data(),Data([10]),Data([10,1,0,1,0,6,0,0,0,1]),
                      Data([10,1,0,1,0,6,0,255,255,255]),Data(repeating:0,count:10)] {
            var bytes = input
            do {
                _ = try await MaxStream.packet { n in
                    if input.count == 10 && input[7] == 255 { XCTAssertEqual(n,10) }
                    defer { bytes.removeAll() }
                    return bytes
                }
                XCTFail("Invalid stream was accepted")
            } catch WireError.limit { XCTAssertEqual(input.last,255) }
            catch WireError.malformed { XCTAssertEqual(input.first,0) }
            catch WireError.disconnected { XCTAssertTrue(input.count < 10 || input.last == 1) }
            catch { XCTFail("Unexpected error") }
        }
    }
}
