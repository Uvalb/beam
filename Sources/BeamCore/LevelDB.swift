// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Reads the records of a LevelDB file, Chromium's store for web pages' saved state. Read-only and
/// lock-free: the owning app may be running, so a half-written tail is skipped, not an error.
enum LevelDB {
    typealias Reader = SlackCache.Reader
    typealias Malformed = SlackCache.Malformed

    /// One write. The highest `sequence` for a key is its current state; a nil `value` is a deletion.
    struct Record: Equatable {
        let key: [UInt8]
        let sequence: UInt64
        let value: [UInt8]?
    }

    static let fileExtensions: Set<String> = ["log", "ldb"]

    static func records(in bytes: [UInt8], fileExtension: String) throws -> [Record] {
        fileExtension == "log" ? try logRecords(bytes) : try tableRecords(bytes)
    }

    // MARK: Write-ahead log (.log)

    private static let logBlockSize = 32_768
    /// CRC (4), length (2), fragment type (1).
    private static let logHeaderSize = 7
    private enum Fragment: UInt8 { case full = 1, first, middle, last }

    static func logRecords(_ bytes: [UInt8]) throws -> [Record] {
        var out: [Record] = []
        var batch: [UInt8] = []
        var pos = 0
        while pos + logHeaderSize <= bytes.count {
            let leftInBlock = logBlockSize - pos % logBlockSize
            guard leftInBlock >= logHeaderSize else { pos += leftInBlock; continue }
            let length = Int(bytes[pos + 4]) | Int(bytes[pos + 5]) << 8
            let type = bytes[pos + 6]
            let isPadding = type == 0 && length == 0
            if isPadding { pos += leftInBlock; continue }
            guard let fragment = Fragment(rawValue: type), length <= leftInBlock - logHeaderSize else { throw Malformed() }
            let start = pos + logHeaderSize
            guard start + length <= bytes.count else { break }
            if fragment == .full || fragment == .first { batch = [] }
            batch += bytes[start..<start + length]
            if fragment == .full || fragment == .last { out += try batchRecords(batch) }
            pos = start + length
        }
        return out
    }

    private static func batchRecords(_ bytes: [UInt8]) throws -> [Record] {
        var r = Reader(bytes: bytes)
        let first = UInt64(bitPattern: Int64(try r.littleEndian(8)))
        let count = try r.littleEndian(4)
        var out: [Record] = []
        for i in 0..<count {
            let isValue = try isValue(try r.byte())
            let key = Array(try r.take(try r.varint()))
            let value = isValue ? Array(try r.take(try r.varint())) : nil
            out.append(Record(key: key, sequence: first &+ UInt64(i), value: value))
        }
        return out
    }

    private static func isValue(_ type: UInt8) throws -> Bool {
        guard type <= 1 else { throw Malformed() }
        return type == 1
    }

    // MARK: Sorted table (.ldb)

    private static let footerSize = 48
    private static let tableMagic: [UInt8] = [0x57, 0xFB, 0x80, 0x8B, 0x24, 0x75, 0x47, 0xDB]
    /// Compression type (1), CRC (4).
    private static let blockTrailerSize = 5
    /// Sequence and type, packed after the key.
    private static let keyTrailerSize = 8

    static func tableRecords(_ bytes: [UInt8]) throws -> [Record] {
        guard bytes.count >= footerSize, bytes.suffix(tableMagic.count).elementsEqual(tableMagic) else { throw Malformed() }
        var footer = Reader(bytes: Array(bytes.suffix(footerSize)))
        _ = try handle(&footer)  // the metaindex
        let index = try block(bytes, at: try handle(&footer))
        return try entries(index).flatMap { entry -> [Record] in
            var r = Reader(bytes: entry.value)
            return try entries(try block(bytes, at: try handle(&r))).map(record)
        }
    }

    private static func handle(_ r: inout Reader) throws -> (offset: Int, size: Int) {
        (try r.varint(), try r.varint())
    }

    private static func block(_ bytes: [UInt8], at handle: (offset: Int, size: Int)) throws -> [UInt8] {
        guard handle.offset <= bytes.count, handle.size <= bytes.count - handle.offset - blockTrailerSize else { throw Malformed() }
        let end = handle.offset + handle.size
        let raw = Array(bytes[handle.offset..<end])
        switch bytes[end] {
        case 0: return raw
        case 1: return try SlackCache.snappy(raw)
        default: throw Malformed()
        }
    }

    /// Keys are stored as the length shared with the previous key plus the rest.
    private static func entries(_ block: [UInt8]) throws -> [(key: [UInt8], value: [UInt8])] {
        var tail = Reader(bytes: Array(block.suffix(4)))
        let restartsSize = (try tail.littleEndian(4) + 1) * 4
        guard restartsSize <= block.count else { throw Malformed() }
        var r = Reader(bytes: Array(block.dropLast(restartsSize)))
        var out: [(key: [UInt8], value: [UInt8])] = []
        var key: [UInt8] = []
        while r.peek() != nil {
            let shared = try r.varint(), rest = try r.varint(), valueLength = try r.varint()
            guard shared <= key.count else { throw Malformed() }
            key = Array(key.prefix(shared)) + (try r.take(rest))
            out.append((key, Array(try r.take(valueLength))))
        }
        return out
    }

    private static func record(_ entry: (key: [UInt8], value: [UInt8])) throws -> Record {
        guard entry.key.count >= keyTrailerSize else { throw Malformed() }
        let trailer = entry.key.suffix(keyTrailerSize).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let isValue = try isValue(UInt8(trailer & 0xFF))
        return Record(key: Array(entry.key.dropLast(keyTrailerSize)), sequence: trailer >> 8, value: isValue ? entry.value : nil)
    }
}
