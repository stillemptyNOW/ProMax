import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import ProMax

final class NativeWallpaperTests: XCTestCase {
    private func makePhoto(width: Int = 2400, height: Int = 1600, color: CGFloat = 0.6) throws -> Data {
        let canvas = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                                            bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        canvas.setFillColor(red: color, green: 0.24, blue: 0.52, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        let image = try XCTUnwrap(canvas.makeImage())
        let output = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "synthetic-private-caption"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 11.0, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 22.0, kCGImagePropertyGPSLongitudeRef: "E"]
        ]
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return output as Data
    }

    func testScopesAndInvalidImages() throws {
        XCTAssertNil(NativeWallpaperScope(accountID: 0))
        XCTAssertNil(NativeWallpaperScope(accountID: -1))
        XCTAssertNil(NativeWallpaperScope(accountID: 1, chatID: 0))
        let chat = try XCTUnwrap(NativeWallpaperScope(accountID: 1, chatID: -42))
        XCTAssertEqual(chat.global, NativeWallpaperScope(accountID: 1))
        XCTAssertThrowsError(try NativeWallpaperImage.prepare(Data("not an image".utf8)))
        XCTAssertThrowsError(try NativeWallpaperImage.prepare(Data(count: NativeWallpaperImage.maxInputBytes + 1)))
    }

    func testSanitizationIsolationFallbackAndClear() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ProMax-wallpaper-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = NativeWallpaperStore(directory: directory)
        let global = try XCTUnwrap(NativeWallpaperScope(accountID: 1))
        let chat = try XCTUnwrap(NativeWallpaperScope(accountID: 1, chatID: -42))
        let another = try XCTUnwrap(NativeWallpaperScope(accountID: 2, chatID: -42))
        let wide = try NativeWallpaperImage.prepare(makePhoto())
        XCTAssertLessThanOrEqual(max(wide.width, wide.height), NativeWallpaperImage.maxSide)
        XCTAssertGreaterThan(wide.height, wide.width, "EXIF orientation must be applied before encoding")
        try await store.save(wide, for: global)
        var inherited = await store.resolve(chat)
        XCTAssertEqual(inherited?.source, global)
        let missing = await store.resolve(another)
        XCTAssertNil(missing)

        // Inspect only the synthetic file in this unique test directory.
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let normalized = try Data(contentsOf: XCTUnwrap(files.first))
        XCTAssertLessThanOrEqual(normalized.count, NativeWallpaperImage.maxStoredBytes)
        let src = try XCTUnwrap(CGImageSourceCreateWithData(normalized as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        XCTAssertNil(props[kCGImagePropertyGPSDictionary])
        XCTAssertNil((props[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment])

        let small = try NativeWallpaperImage.prepare(makePhoto(width: 400, height: 600, color: 0.1))
        try await store.save(small, for: chat)
        let selected = await store.resolve(chat)
        XCTAssertEqual(selected?.source, chat)
        XCTAssertEqual(selected?.image.width, small.width)
        // A corrupt per-chat record cannot erase the account's global fallback.
        let override = try XCTUnwrap(try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.contains("-chat-") })
        try Data("corrupt".utf8).write(to: override)
        inherited = await store.resolve(chat)
        XCTAssertEqual(inherited?.source, global)
        try await store.clear(chat)
        inherited = await store.resolve(chat)
        XCTAssertEqual(inherited?.source, global)
        try await store.clear(global)
        let reset = await store.resolve(chat)
        XCTAssertNil(reset)
    }
}

extension NativeWallpaperTests {
    @MainActor private func enter(_ session: MaxSession, owner: Int) async throws -> NativeWallpaperRoute {
        session.fixture = { op,_ in
            switch op {
            case 17: return ["token":"fixture"]
            case 18: return ["tokenAttrs":["LOGIN":["token":"synthetic"]]]
            case 19: return ["profile":["contact":["id":owner]],"contacts":[Fields](),"chats":[["id":-42] as Fields]]
            default: throw WireError.malformed
            }
        }
        await session.authenticate("00000000000")
        await session.authenticate("code")
        let room = try XCTUnwrap(session.openDraft(-42))
        XCTAssertNil(NativeWallpaperRoute(chat:99,room:room))
        return try XCTUnwrap(NativeWallpaperRoute(chat:-42,room:room))
    }

    @MainActor func testPreviewCommitAndScopedReset() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let session = MaxSession(), route = try await enter(session,owner:11)
        let store = NativeWallpaperStore(directory:directory)
        let draft = try await route.prepare(in:session) {
            try NativeWallpaperImage.prepare(makePhoto(width:24,height:16))
        }
        let before = await store.resolve(route.scope)
        XCTAssertNil(before)
        try await store.apply(.save(draft),to:route.global) { session.allowsWallpaper(route.global) }
        let inherited = await store.resolve(route.scope)
        XCTAssertEqual(inherited?.source,route.scope.global)
        try await store.apply(.save(draft),to:route) { session.allowsWallpaper(route) }
        let selected = await store.resolve(route.scope)
        XCTAssertEqual(selected?.source,route.scope)
        let files = try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
        let file = try XCTUnwrap(files.first { $0.lastPathComponent.contains("-chat-") })
        try Data("invalid".utf8).write(to:file)
        let fallback = await store.resolve(route.scope)
        XCTAssertEqual(fallback?.source,route.scope.global)
        let corrupt = await store.hasRecord(route.scope)
        XCTAssertTrue(corrupt)
        try await store.apply(.reset,to:route) { session.allowsWallpaper(route) }
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
        let after = await store.resolve(route.scope)
        XCTAssertEqual(after?.source,route.scope.global)
        try await store.apply(.reset,to:route.global) { session.allowsWallpaper(route.global) }
        let reset = await store.resolve(route.scope)
        XCTAssertNil(reset)
    }

    @MainActor func testSwitchAndReconnectRejectStalePreviewSaveAndReset() async throws {
        for next in [11,22] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:directory) }
            let session = MaxSession(), route = try await enter(session,owner:11)
            let store = NativeWallpaperStore(directory:directory)
            let image = try NativeWallpaperImage.prepare(makePhoto(width:24,height:16))
            try await store.apply(.save(image),to:route.global) { session.allowsWallpaper(route.global) }
            do {
                _ = try await route.prepare(in:session) {
                    session.disconnectFixture()
                    _ = try await enter(session,owner:next)
                    return image
                }
                XCTFail("Stale preview")
            } catch is CancellationError {}
            XCTAssertFalse(session.allowsWallpaper(route))
            for (change, target) in [(NativeWallpaperChange.save(image),route),(.reset,route.global)] {
                do {
                    try await store.apply(change,to:target) { session.allowsWallpaper(target) }
                    XCTFail("Stale change")
                } catch is CancellationError {}
            }
            let prior = await store.resolve(route.scope)
            XCTAssertEqual(prior?.source,route.scope.global)
            let fresh = try XCTUnwrap(NativeWallpaperRoute(chat:-42,room:session.draftLedger.room(chat:-42)))
            XCTAssertTrue(session.allowsWallpaper(fresh))
            let current = await store.resolve(fresh.scope)
            XCTAssertEqual(current?.source,next == 11 ? route.scope.global : nil)
        }
    }

    @MainActor func testCancelledPickerAndRemovedChatCannotCommit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let session = MaxSession(), route = try await enter(session,owner:11)
        let image = try NativeWallpaperImage.prepare(makePhoto(width:24,height:16))
        let store = NativeWallpaperStore(directory:directory)
        let picking = Task {
            try await route.prepare(in:session) {
                withUnsafeCurrentTask { $0?.cancel() }
                return image
            }
        }
        do { _ = try await picking.value; XCTFail("Cancelled preview") } catch is CancellationError {}
        session.chats.removeValue(forKey:-42)
        do {
            try await store.apply(.save(image),to:route.global) { session.allowsWallpaper(route.global) }
            XCTFail("Removed chat")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath:directory.path))
    }

    @MainActor func testCancelledWriteAndOversizedRecord() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let session = MaxSession(), route = try await enter(session,owner:11)
        let store = NativeWallpaperStore(directory:directory)
        let image = try NativeWallpaperImage.prepare(makePhoto(width:24,height:16))
        try await store.apply(.save(image),to:route) { session.allowsWallpaper(route) }
        let attempt = Task {
            try await store.apply(.reset,to:route) {
                withUnsafeCurrentTask { $0?.cancel() }
                return session.allowsWallpaper(route)
            }
        }
        do { try await attempt.value; XCTFail("Cancelled reset") } catch is CancellationError {}
        let files = try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
        let file = try XCTUnwrap(files.first)
        try Data(count:NativeWallpaperImage.maxStoredBytes + 1).write(to:file)
        let resolved = await store.resolve(route.scope)
        XCTAssertNil(resolved)
        try await store.apply(.reset,to:route) { session.allowsWallpaper(route) }
        let exists = await store.hasRecord(route.scope)
        XCTAssertFalse(exists)
    }
}
