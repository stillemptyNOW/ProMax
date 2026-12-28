import XCTest
@testable import ProMax

final class NativeAppProtectionStorageTests: XCTestCase {
    private typealias Config = NativeAppProtectionPolicy.Configuration
    private typealias Rule = NativeAppProtectionStorageRule
    private enum Failure: Error { case expected }

    func testCleanInstallLostNamespaceAndPreviouslyDisabledRecord() throws {
        var marker = false
        var keychain:Config? = nil
        var establishes = 0
        func read() throws -> Config {
            try Rule.read(markerExists:{marker},establishMarker:{ establishes += 1; marker = true },record:{keychain})
        }
        XCTAssertEqual(try read(),.disabled)
        XCTAssertEqual(establishes,0)
        keychain = .enabled // migration of an existing configured installation
        XCTAssertEqual(try read(),.enabled)
        XCTAssertTrue(marker); XCTAssertEqual(establishes,1)
        keychain = nil // signing / access group changed, app data retained
        XCTAssertThrowsError(try read())
        keychain = .disabled // explicit authenticated disable, not absence
        XCTAssertEqual(try read(),.disabled)
        keychain = nil
        XCTAssertThrowsError(try read())
    }

    func testMarkerIsOrderedBeforeWriteAndReadBackMustMatch() throws {
        var marker = false
        var keychain:Config? = nil
        var events:[String] = []
        try Rule.save(.enabled,markerExists:{ events.append("marker-check"); return marker },
            establishMarker:{ events.append("establish"); marker = true },
            write:{ events.append("write"); XCTAssertTrue(marker); keychain = $0 },
            record:{ events.append("keychain-check"); return keychain })
        XCTAssertEqual(events,["establish","marker-check","write","keychain-check","marker-check"])
        XCTAssertTrue(marker); XCTAssertEqual(keychain,.enabled)
        try Rule.save(.disabled,markerExists:{marker},establishMarker:{ marker = true },
            write:{keychain = $0},record:{keychain})
        XCTAssertTrue(marker); XCTAssertEqual(keychain,.disabled)
        XCTAssertThrowsError(try Rule.save(.enabled,markerExists:{marker},establishMarker:{ marker = true },
            write:{ _ in keychain = nil },record:{keychain}))
        XCTAssertTrue(marker)
    }

    func testFailedMarkerWriteNeverWritesKeychainAndUnknownReadNeverAdmits() {
        var writes = 0
        XCTAssertThrowsError(try Rule.save(.enabled,markerExists:{false},establishMarker:{throw Failure.expected},
            write:{_ in writes += 1},record:{nil}))
        XCTAssertThrowsError(try Rule.save(.enabled,markerExists:{false},establishMarker:{},
            write:{_ in writes += 1},record:{nil}))
        XCTAssertEqual(writes,0)
        XCTAssertThrowsError(try Rule.read(markerExists:{throw Failure.expected},establishMarker:{},record:{.disabled}))
        XCTAssertThrowsError(try Rule.read(markerExists:{false},establishMarker:{},record:{throw Failure.expected}))
        XCTAssertThrowsError(try Rule.read(markerExists:{true},establishMarker:{},record:{.unknown}))
        XCTAssertThrowsError(try Rule.read(markerExists:{false},establishMarker:{},record:{.enabled}))
        var first = true
        XCTAssertThrowsError(try Rule.read(markerExists:{ defer { first = false }; return !first },establishMarker:{},record:{nil}))
    }

    func testMarkerFirstCreationIdempotentAndNeverFollowsSymlink() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:folder) }
        let marker = NativeAppProtectionMarker(url:folder.appendingPathComponent("marker"))
        XCTAssertFalse(try marker.exists())
        try marker.establish(); try marker.establish()
        XCTAssertTrue(try marker.exists())
        let other = folder.appendingPathComponent("target")
        try Data("untouched".utf8).write(to:other)
        let link = NativeAppProtectionMarker(url:folder.appendingPathComponent("marker-link"))
        try fm.createSymbolicLink(at:link.url,withDestinationURL:other)
        XCTAssertTrue(try link.exists())
        try link.establish()
        XCTAssertEqual(try Data(contentsOf:other),Data("untouched".utf8))
    }
}
