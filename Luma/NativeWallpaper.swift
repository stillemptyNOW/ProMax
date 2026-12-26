import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CoreTransferable
import PhotosUI
import SwiftUI
import UIKit

/// Global is scoped to the verified account, never the entire device.
/// A separate optional chat ID distinguishes the global wallpaper from every chat.
struct NativeWallpaperScope: Hashable, Sendable {
    let accountID: Int64
    let chatID: Int64?

    init?(accountID: Int64, chatID: Int64? = nil) {
        guard accountID > 0, chatID != 0 else { return nil }
        self.accountID = accountID
        self.chatID = chatID
    }

    private init(verifiedAccountID: Int64) { accountID = verifiedAccountID; chatID = nil }
    var global: Self { Self(verifiedAccountID: accountID) }
    fileprivate var name: String {
        if let chatID { return "a\(accountID)-chat-\(chatID).jpg" }
        return "a\(accountID)-global.jpg"
    }
}

enum NativeWallpaperError: Error, Equatable {
    case invalidImage, tooLarge, unsafeStorage, noSelection
}

/// Only a sanitized, bounded JPEG is ever retained. No raw image, file URL,
/// accessibility metadata, EXIF/location data, or asset ID is persisted.
struct NativeWallpaperImage: Sendable {
    static let maxInputBytes = 24 * 1024 * 1024
    static let maxStoredBytes = 3 * 1024 * 1024
    static let maxSide = 1920
    static let maxSourcePixels: Int64 = 64_000_000

    fileprivate let jpeg: Data
    let width: Int
    let height: Int

    private init(jpeg: Data, width: Int, height: Int) {
        self.jpeg = jpeg
        self.width = width
        self.height = height
    }

    @MainActor var preview: UIImage? { UIImage(data: jpeg) }

    fileprivate static func boundedRead(_ url: URL, max: Int) throws -> Data {
        guard url.isFileURL else { throw NativeWallpaperError.invalidImage }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw NativeWallpaperError.invalidImage }
        if let size = values.fileSize, size > max { throw NativeWallpaperError.tooLarge }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var result = Data()
        while true {
            let count = min(65536, max + 1 - result.count)
            guard count > 0 else { throw NativeWallpaperError.tooLarge }
            let chunk = try file.read(upToCount: count) ?? Data()
            if chunk.isEmpty { return result }
            result.append(chunk)
            guard result.count <= max else { throw NativeWallpaperError.tooLarge }
        }
    }

    private static func source(_ data: Data, limit: Int) throws -> (CGImageSource, Int, Int) {
        guard !data.isEmpty else { throw NativeWallpaperError.invalidImage }
        guard data.count <= limit else { throw NativeWallpaperError.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image),
              CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 16000, h <= 16000,
              Int64(w) * Int64(h) <= maxSourcePixels else {
            throw NativeWallpaperError.invalidImage
        }
        // Avoid vector/PDF/TIFF/decompression paths other than normal photos.
        let allowed = ["public.jpeg", "public.png", "public.heic", "public.heif", "org.webmproject.webp"]
        guard allowed.contains(type.identifier) else { throw NativeWallpaperError.invalidImage }
        return (source, w, h)
    }

    static func prepare(_ data: Data) throws -> Self {
        let (source, _, _) = try source(data, limit: maxInputBytes)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard CGImageSourceGetStatus(source) == .statusComplete,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              thumbnail.width > 0, thumbnail.height > 0,
              max(thumbnail.width, thumbnail.height) <= maxSide,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: thumbnail.width, height: thumbnail.height,
                                     bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw NativeWallpaperError.invalidImage
        }
        // Flatten transparency onto a dark neutral background and render into
        // a new standard-RGB bitmap. Do not copy any metadata from the source.
        let rect = CGRect(x: 0, y: 0, width: CGFloat(thumbnail.width), height: CGFloat(thumbnail.height))
        canvas.setFillColor(red: 0.075, green: 0.075, blue: 0.09, alpha: 1)
        canvas.fill(rect)
        canvas.draw(thumbnail, in: rect)
        guard let image = canvas.makeImage() else { throw NativeWallpaperError.invalidImage }
        for quality in [0.86, 0.72, 0.60] {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw NativeWallpaperError.invalidImage
            }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw NativeWallpaperError.invalidImage }
            if output.length <= maxStoredBytes {
                return Self(jpeg: output as Data, width: image.width, height: image.height)
            }
        }
        throw NativeWallpaperError.tooLarge
    }

    fileprivate static func stored(_ bytes: Data) throws -> Self {
        let (source, w, h) = try source(bytes, limit: maxStoredBytes)
        guard (CGImageSourceGetType(source) as String?) == UTType.jpeg.identifier,
              max(w,h) <= maxSide,
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil else {
            throw NativeWallpaperError.invalidImage
        }
        return Self(jpeg: bytes, width: w, height: h)
    }
}

/// Import only the URL supplied by the system's user-selected photo picker.
/// The provider's temporary file is read inside the import callback, not stored.
struct NativeWallpaperSelection: Transferable, Sendable {
    let image: NativeWallpaperImage

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let bytes = try NativeWallpaperImage.boundedRead(received.file, max: NativeWallpaperImage.maxInputBytes)
            return Self(image: try NativeWallpaperImage.prepare(bytes))
        }
    }

    static func prepare(_ item: PhotosPickerItem) async throws -> NativeWallpaperImage {
        guard let picked = try await item.loadTransferable(type: Self.self) else { throw NativeWallpaperError.noSelection }
        return picked.image
    }
}

struct NativeWallpaperResolved: Sendable {
    let source: NativeWallpaperScope
    let image: NativeWallpaperImage
    var isGlobal: Bool { source.chatID == nil }
}

/// Serialized local file operations. Uses complete file protection and excludes
/// the directory from backups. A stored image is never sent or inserted into
/// portable settings links. Only internally-generated numeric names are used.
actor NativeWallpaperStore {
    static let shared = NativeWallpaperStore()
    private let folder: URL

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "NativeWallpapers-v1", directoryHint: .isDirectory)) {
        // The alternate directory is for isolated unit tests only.
        self.folder = directory
    }

    private func secureFolder() throws {
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
        }
        let existing = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard existing.isDirectory == true, existing.isSymbolicLink != true else { throw NativeWallpaperError.unsafeStorage }
        var directory = folder
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try directory.setResourceValues(options)
    }

    private func target(_ scope: NativeWallpaperScope) -> URL {
        folder.appendingPathComponent(scope.name, isDirectory: false)
    }

    private func checkTarget(_ file: URL) throws {
        if let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw NativeWallpaperError.unsafeStorage }
        } else if FileManager.default.fileExists(atPath: file.path) {
            throw NativeWallpaperError.unsafeStorage
        }
    }

    func save(_ image: NativeWallpaperImage, for scope: NativeWallpaperScope) throws {
        try secureFolder()
        let file = target(scope)
        try checkTarget(file)
        try image.jpeg.write(to: file, options: [.atomic, .completeFileProtection])
    }

    func clear(_ scope: NativeWallpaperScope) throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try secureFolder()
        let file = target(scope)
        try checkTarget(file)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    private func read(_ scope: NativeWallpaperScope) -> NativeWallpaperImage? {
        // Don't create an empty store by reading defaults, and don't render
        // a symlink, unreadable image, or unexpectedly large/corrupt JPEG.
        guard let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return nil }
        let file = target(scope)
        guard let data = try? NativeWallpaperImage.boundedRead(file, max: NativeWallpaperImage.maxStoredBytes) else { return nil }
        return try? NativeWallpaperImage.stored(data)
    }

    func resolve(_ scope: NativeWallpaperScope) -> NativeWallpaperResolved? {
        if let image = read(scope) { return NativeWallpaperResolved(source: scope, image: image) }
        if scope.chatID != nil, let image = read(scope.global) {
            return NativeWallpaperResolved(source: scope.global, image: image)
        }
        return nil
    }
}

/// Decorative only: parent must render the message surface above this view and
/// keep the existing lock/snapshot cover. Never render for another account.
struct NativeWallpaperBackdrop: View {
    let image: UIImage?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color(uiColor: .systemBackground)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                    // Fixed, legible matte rather than potentially dizzy motion.
                    Color.black.opacity(colorScheme == .dark ? 0.48 : 0.24)
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}


/// The editor receives a sanitized draft, not an automatic write. On Save it
/// must verify the same authenticated account/chat and current access grant.
struct NativeWallpaperPicker: View {
    let scope: NativeWallpaperScope
    let onPrepared: (NativeWallpaperScope, NativeWallpaperImage) -> Void
    let onFailure: () -> Void
    @State private var item: PhotosPickerItem?
    @State private var loading = false

    var body: some View {
        PhotosPicker(selection: $item, matching: .images, preferredItemEncoding: .current) {
            if loading { ProgressView() }
            else { Label("Выбрать фото", systemImage: "photo.on.rectangle") }
        }
        .disabled(loading)
        .task(id: item) {
            guard let item else { return }
            loading = true
            defer { loading = false; self.item = nil }
            do {
                let draft = try await NativeWallpaperSelection.prepare(item)
                try Task.checkCancellation()
                onPrepared(scope, draft)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { onFailure() }
            }
        }
    }
}
