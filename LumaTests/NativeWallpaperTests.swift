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
