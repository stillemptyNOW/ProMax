import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct ReviewedAttachment {
    enum Kind { case jpeg, png, text }
    enum Failure: Error { case invalid }
    let kind: Kind
    let bytes: Data
    let name: String
    var photo: Bool { kind != .text }

    static func limit(_ kind: Kind) -> Int { kind == .text ? 256 * 1024 : 5 * 1024 * 1024 }

    // Only copy regular local files, while a provider still owns its URL.
    static func copy(_ url: URL, as kind: Kind) throws -> Self {
        guard url.isFileURL, (url.host ?? "").isEmpty else { throw Failure.invalid }
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        }
        guard fd >= 0 else { throw Failure.invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var attrs = stat()
        guard fstat(fd, &attrs) == 0, attrs.st_mode & S_IFMT == S_IFREG,
              attrs.st_size > 0, attrs.st_size <= limit(kind) else { throw Failure.invalid }
        var data = Data()
        while let chunk = try file.read(upToCount: 65536), !chunk.isEmpty {
            try Task.checkCancellation()
            guard chunk.count <= limit(kind) - data.count else { throw Failure.invalid }
            data.append(chunk)
        }
        guard data.count == attrs.st_size else { throw Failure.invalid }
        return try Self(data, as: kind)
    }

    init(_ data: Data, as kind: Kind) throws {
        guard !data.isEmpty, data.count <= Self.limit(kind) else { throw Failure.invalid }
        switch kind {
        case .jpeg:
            guard data.starts(with: [255,216,255]), data.suffix(2) == Data([255,217]) else { throw Failure.invalid }
            name = "photo.jpg"
        case .png:
            guard data.starts(with: [137,80,78,71,13,10,26,10]) else { throw Failure.invalid }
            name = "photo.png"
        case .text:
            guard let text = String(data: data, encoding: .utf8),
                  !text.unicodeScalars.contains(where: {
                      ($0.properties.generalCategory == .control && ![9,10,13].contains($0.value))
                        || $0.properties.isBidiControl
                  }) else { throw Failure.invalid }
            name = "document.txt"
        }
        self.kind = kind
        bytes = data
    }
}

// Wire references: e7fc842 messages.dart, 77df718 file_uploader.dart.
// There is no verified CDN origin in those sources. Never infer one from a grant.
@MainActor final class AttachmentTransfer {
    typealias Map = [String: Any]
    typealias RPC = (Int, Map) async throws -> Map
    typealias Upload = (URLRequest) async throws -> (Int, Data)
    enum State: Equatable { case review, uploading, sending, failed, uncertain, confirmed }
    static let verifiedHosts: Set<String> = []
    private static var lastID = 0
    private(set) var state = State.review
    private let hosts: Set<String>
    private let item: ReviewedAttachment
    private let account: Int
    private let chat: Int

    init(_ item: ReviewedAttachment, account: Int, chat: Int, hosts: Set<String>) {
        self.item = item
        self.account = account
        self.chat = chat
        self.hosts = hosts
    }

    func authorized(account: Int, chat: Int) -> Bool {
        !hosts.isEmpty && hosts == Self.verifiedHosts && account == self.account && chat == self.chat
    }

    private func request(_ value: Any?) throws -> URLRequest {
        guard let raw = value as? String, raw.utf8.count <= 8192,
              let url = URL(string: raw, encodingInvalidCharacters: false),
              let host = url.host, hosts.contains(host), raw.hasPrefix("https://" + host + "/"),
              url.fragment == nil, url.user == nil, url.password == nil, url.port == nil,
              url.absoluteString == raw, !raw.contains("\\") else { throw ReviewedAttachment.Failure.invalid }
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.httpMethod = "POST"
        req.httpShouldHandleCookies = false
        if item.photo {
            let boundary = UUID().uuidString
            let mime = item.kind == .png ? "image/png" : "image/jpeg"
            var data = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(item.name)\"\r\nContent-Type: \(mime)\r\n\r\n".utf8)
            data.append(item.bytes)
            data.append(Data("\r\n--\(boundary)--\r\n".utf8))
            req.httpBody = data
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        } else {
            let n = item.bytes.count
            req.httpBody = item.bytes
            req.setValue("application/x-binary; charset=x-user-defined", forHTTPHeaderField: "Content-Type")
            req.setValue("attachment; filename=\(item.name)", forHTTPHeaderField: "Content-Disposition")
            req.setValue("bytes 0-\(n-1)/\(n)", forHTTPHeaderField: "Content-Range")
        }
        return req
    }

    private func token(_ value: Any?) throws -> String {
        guard let s = value as? String, (1...8192).contains(s.utf8.count),
              s.utf8.allSatisfy({ (33...126).contains($0) }) else { throw ReviewedAttachment.Failure.invalid }
        return s
    }

    // One instance per preview. Losing scope after opcode 64 never permits a retry.
    func confirm(notify: Bool, current: () -> Bool, rpc: RPC, upload: Upload) async -> Map? {
        guard state == .review else { return nil }
        state = .uploading
        defer {
            if state == .uploading { state = .failed }
            if state == .sending { state = .uncertain }
        }
        do {
            guard account > 0, chat != 0, !hosts.isEmpty, current(), !Task.isCancelled else { return nil }
            let grant = try await rpc(item.photo ? 80 : 87, ["count":1])
            guard current(), !Task.isCancelled, grant["error"] == nil else { return nil }
            let info: Map
            let type = item.photo ? "PHOTO" : "FILE"
            var attach: Map = ["_type":type]
            if item.photo { info = grant }
            else {
                guard let list = grant["info"] as? [Map], list.count == 1, let first = list.first,
                      !(first["fileId"] is Bool), let id = first["fileId"] as? Int, id > 0 else { return nil }
                info = first
                attach["token"] = try token(info["token"])
            }
            let (status, data) = try await upload(request(info["url"]))
            guard status == 200, data.count <= 65536, current(), !Task.isCancelled else { return nil }
            if item.photo {
                guard let json = try JSONSerialization.jsonObject(with: data) as? Map,
                      json["error"] == nil else { return nil }
                if let photos = json["photos"] as? [String: Map], photos.count == 1, json["photoToken"] == nil {
                    attach["photoToken"] = try token(photos.values.first?["token"])
                } else if json["photos"] == nil { attach["photoToken"] = try token(json["photoToken"]) }
                else { return nil }
            } else if !data.isEmpty {
                guard let json = try JSONSerialization.jsonObject(with: data) as? Map, json.isEmpty else { return nil }
            }
            Self.lastID = max(Self.lastID + 1, Int(Date().timeIntervalSince1970 * 1000))
            let cid = item.photo ? -Self.lastID : Self.lastID
            var body: Map = ["cid":cid, "attaches":[attach]]
            if !item.photo { body["isLive"] = false; body["detectShare"] = false; body["elements"] = [Any]() }
            guard current(), !Task.isCancelled else { return nil }
            state = .sending
            let ack = try await rpc(64, ["chatId":chat, "message":body, "notify":notify])
            guard current(), !Task.isCancelled, ack["error"] == nil, !(ack["chatId"] is Bool), ack["chatId"] as? Int == chat,
                  let row = ack["message"] as? Map, row["error"] == nil, !(row["cid"] is Bool), !(row["sender"] is Bool),
                  row["cid"] as? Int == cid, row["sender"] as? Int == account,
                  !(row["id"] is Bool), let id = row["id"] as? Int, id > 0,
                  !(row["time"] is Bool), let time = row["time"] as? Int, time > 0,
                  let parts = row["attaches"] as? [Map], parts.count == 1,
                  parts.first?["_type"] as? String == type else { return nil }
            state = .confirmed
            return row
        } catch { return nil }
    }
}
