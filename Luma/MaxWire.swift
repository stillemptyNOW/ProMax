import Foundation
import Compression

typealias Fields = [String: Any]

enum WireError: Error { case malformed, disconnected, rejected, expired, limit, missing }

struct MaxFrame {
    let cmd: Int
    let sequence: Int
    let opcode: Int
    let fields: Fields
    static let limit = 16 * 1024 * 1024

    static func pack(_ opcode: Int, _ sequence: Int, _ fields: Fields?, cmd: Int = 0) throws -> Data {
        var body = Data()
        if let fields { try write(fields, to: &body) }
        guard body.count < limit else { throw WireError.limit }
        var packet = Data([10, UInt8(cmd)])
        packet.addNumber(UInt16(sequence))
        packet.addNumber(UInt16(opcode))
        packet.addNumber(UInt32(body.count))
        packet.append(body)
        return packet
    }

    private static func write(_ value: Any, to data: inout Data) throws {
        switch value {
        case let map as Fields:
            guard map.count < 65536 else { throw WireError.limit }
            data.append(0xde)
            data.addNumber(UInt16(map.count))
            for key in map.keys.sorted() {
                try write(key, to: &data)
                try write(map[key]!, to: &data)
            }
        case let array as [Any]:
            guard array.count < 65536 else { throw WireError.limit }
            data.append(0xdc)
            data.addNumber(UInt16(array.count))
            for item in array { try write(item, to: &data) }
        case let text as String:
            guard text.utf8.count < limit else { throw WireError.limit }
            data.append(0xdb)
            data.addNumber(UInt32(text.utf8.count))
            data.append(contentsOf: text.utf8)
        case let number as Int: data.append(0xd3); data.addNumber(Int64(number))
        case let flag as Bool: data.append(flag ? 0xc3 : 0xc2)
        default: throw WireError.malformed
        }
    }

    static func parse(_ bytes: Data) throws -> Self {
        var reader = Reader(data: bytes)
        guard try reader.int(1) == 10 else { throw WireError.malformed }
        let cmd = try reader.int(1)
        let seq = try reader.int(2)
        let op = try reader.int(2)
        let ratio = try reader.int(1)
        let length = try reader.int(3)
        guard length == bytes.count - 10 else { throw WireError.malformed }
        if length == 0 { return Self(cmd: cmd, sequence: seq, opcode: op, fields: [:]) }
        if ratio > 0 {
            let capacity = min(limit, length * ratio * 16)
            var buffer = [UInt8](repeating: 0, count: capacity)
            let count = bytes.withUnsafeBytes { src in
                compression_decode_buffer(&buffer, capacity, src.bindMemory(to: UInt8.self).baseAddress! + 10, length, nil, COMPRESSION_LZ4_RAW)
            }
            guard count > 0 && count < capacity else { throw WireError.malformed }
            reader = Reader(data: Data(buffer.prefix(count)))
        }
        // SEND provenance and DELETE confirmation must not depend on
        // last-key-wins decoding of contradictory evidence.
        reader.requireUniqueKeys = [6,17,18,19,22,23,32,48,49,64,66,115,128].contains(op)
        let value = try reader.read(0)
        guard reader.offset == reader.data.count else { throw WireError.malformed }
        if let fields = value as? Fields { return Self(cmd: cmd, sequence: seq, opcode: op, fields: fields) }
        guard value is NSNull || cmd == 0 else { throw WireError.malformed }
        return Self(cmd: cmd, sequence: seq, opcode: op, fields: [:])
    }

    private struct Reader {
        let data: Data
        var offset = 0
        var remaining = 400000
        var requireUniqueKeys = false
        mutating func int(_ count: Int) throws -> Int {
            guard offset + count <= data.count else { throw WireError.malformed }
            var value = 0
            for _ in 0..<count { value = (value << 8) | Int(data[offset]); offset += 1 }
            return value
        }
        mutating func bytes(_ n: Int) throws -> Data {
            guard n >= 0, n <= data.count - offset else { throw WireError.malformed }
            defer { offset += n }
            return data.subdata(in: offset..<offset+n)
        }
        mutating func read(_ depth: Int) throws -> Any {
            remaining -= 1
            guard depth < 48 && remaining >= 0 else { throw WireError.limit }
            let t = try int(1)
            switch t {
            case 0...127: return t
            case 224...255: return t - 256
            case 192: return NSNull()
            case 194,195: return t == 195
            case 202: return Float(bitPattern: UInt32(try int(4)))
            case 203: return Double(bitPattern: UInt64(bitPattern: Int64(try int(8))))
            case 204...207: return try int(1 << (t-204))
            case 208...211:
                let n = 1 << (t-208)
                let shift = 64 - n*8
                return (try int(n) << shift) >> shift
            case 196...198:
                let size = try int(1 << (t-196))
                return try bytes(size)
            case 199...201:
                let n = try int(1 << (t-199))
                return try bytes(n + 1)
            case 212...216: return try bytes(1 + (1 << (t-212)))
            case 160...191,217...219:
                let n = t < 192 ? t - 160 : try int(1 << (t-217))
                return String(decoding: try bytes(n), as: UTF8.self)
            case 144...159,220,221:
                let count = t < 160 ? t - 144 : try int(t == 220 ? 2 : 4)
                guard count <= remaining else { throw WireError.limit }
                var array: [Any] = []
                for _ in 0..<count { array.append(try read(depth+1)) }
                return array
            case 128...143,222,223:
                let count = t < 144 ? t - 128 : try int(t == 222 ? 2 : 4)
                guard count <= remaining / 2 else { throw WireError.limit }
                var result: Fields = [:]
                for _ in 0..<count {
                    let key = try read(depth+1)
                    guard key is Int || key is String else { throw WireError.malformed }
                    let name = String(describing:key)
                    if requireUniqueKeys && result[name] != nil { throw WireError.malformed }
                    result[name] = try read(depth+1)
                }
                return result
            default: throw WireError.malformed
            }
        }
    }
}

private extension Data {
    mutating func addNumber<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
