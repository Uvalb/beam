// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import BeamCore

private let historyKey = "map-2-cmdk-navigation-history:account:org"

private func littleEndian(_ n: UInt64, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) } }

private func varint(_ n: Int) -> [UInt8] {
    n < 0x80 ? [UInt8(n)] : [UInt8(n & 0x7F) | 0x80] + varint(n >> 7)
}

private func lengthPrefixed(_ b: [UInt8]) -> [UInt8] { varint(b.count) + b }

/// A write batch: each pair is one record, nil deletes the key.
private func batch(_ sequence: UInt64, _ writes: [(String, [UInt8]?)]) -> [UInt8] {
    littleEndian(sequence, 8) + littleEndian(UInt64(writes.count), 4) + writes.flatMap { key, value in
        [value == nil ? 0 : 1] + lengthPrefixed(Array(key.utf8)) + (value.map(lengthPrefixed) ?? [])
    }
}

/// Splits batches into fragments at 32 KB block borders, as LevelDB writes them.
private func log(_ batches: [[UInt8]]) -> [UInt8] {
    var out: [UInt8] = []
    for batch in batches {
        var rest = batch[...], isFirst = true
        repeat {
            var left = 32_768 - out.count % 32_768
            if left < 7 { out += [UInt8](repeating: 0, count: left); left = 32_768 }
            let part = rest.prefix(left - 7)
            rest = rest.dropFirst(part.count)
            let type: UInt8 = isFirst ? (rest.isEmpty ? 1 : 2) : (rest.isEmpty ? 4 : 3)
            out += [0, 0, 0, 0] + littleEndian(UInt64(part.count), 2) + [type] + part
            isFirst = false
        } while !rest.isEmpty
    }
    return out
}

/// A one-block table whose second and later keys share their first `shared` bytes with the previous one.
private func table(_ rows: [(String, UInt64, [UInt8]?)], shared: Int = 0, snappy: Bool = false) -> [UInt8] {
    func block(_ entries: [UInt8]) -> [UInt8] { entries + littleEndian(0, 4) + littleEndian(1, 4) }
    var entries: [UInt8] = []
    for (i, (key, sequence, value)) in rows.enumerated() {
        let full = Array(key.utf8) + littleEndian(sequence << 8 | (value == nil ? 0 : 1), 8)
        let skip = i == 0 ? 0 : shared
        entries += varint(skip) + varint(full.count - skip) + varint(value?.count ?? 0) + full.dropFirst(skip) + (value ?? [])
    }
    var data = block(entries)
    // Snappy: the length, then one literal with a two-byte length.
    if snappy { data = varint(data.count) + [61 << 2] + littleEndian(UInt64(data.count - 1), 2) + data }
    let handle = varint(0) + varint(data.count)
    let index = block(varint(0) + varint(1) + varint(handle.count) + [0x7A] + handle)
    let footer = varint(0) + varint(0) + varint(data.count + 5) + varint(index.count)
    return data + [snappy ? 1 : 0, 0, 0, 0, 0] + index + [0, 0, 0, 0, 0]
        + footer + [UInt8](repeating: 0, count: 40 - footer.count) + [0x57, 0xFB, 0x80, 0x8B, 0x24, 0x75, 0x47, 0xDB]
}

private func utf16(_ s: String) -> [UInt8] { Array(s.data(using: .utf16LittleEndian)!) }

private func visit(_ id: String, _ title: String, at: Int) -> String {
    "{\"key\":\"epitaxy-project:\(id)\",\"kind\":\"epitaxy-project\",\"href\":\"/epitaxy/project/\(id)\",\"title\":\"\(title)\",\"at\":\(at)}"
}

private func write(_ files: [String: [UInt8]], to root: URL) throws {
    for (name, bytes) in files { try Data(bytes).write(to: root.appendingPathComponent(name)) }
}

private func history(_ entries: String...) -> [UInt8] { utf16("[\(entries.joined(separator: ","))]") }

private func scan(_ files: [String: [UInt8]]) throws -> (projects: [ClaudeProjectProvider.Project], health: ProviderHealth.Observation) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("beam-projects-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try write(files, to: root)
    return ClaudeProjectProvider.scan(root.path)
}

struct LevelDBTests {
    @Test func logRecordsSpanBlocks() throws {
        let long = [UInt8](repeating: 7, count: 80_000)
        let records = try LevelDB.logRecords(log([batch(5, [("a", long), ("b", nil)]), batch(7, [("c", [1])])]))
        #expect(records == [.init(key: Array("a".utf8), sequence: 5, value: long), .init(key: Array("b".utf8), sequence: 6, value: nil),
                            .init(key: Array("c".utf8), sequence: 7, value: [1])])
    }

    @Test func logCutOffMidWriteKeepsWhatCameBefore() throws {
        let whole = log([batch(1, [("a", [1])]), batch(2, [("b", [2, 3, 4])])])
        #expect(try LevelDB.logRecords(Array(whole.dropLast(2))).map(\.sequence) == [1])
    }

    @Test(arguments: [false, true]) func tableRestoresSharedKeysAndDeletions(snappy: Bool) throws {
        let value = [UInt8](repeating: 9, count: 300)
        let records = try LevelDB.tableRecords(table([("map-1", 3, value), ("map-2", 4, nil)], shared: 4, snappy: snappy))
        #expect(records == [.init(key: Array("map-1".utf8), sequence: 3, value: value), .init(key: Array("map-2".utf8), sequence: 4, value: nil)])
    }

    @Test func rejectsOtherFiles() {
        #expect(throws: (any Error).self) { try LevelDB.tableRecords([UInt8](repeating: 1, count: 100)) }
        #expect(throws: (any Error).self) { try LevelDB.logRecords([UInt8](repeating: 0xEE, count: 100)) }
    }

    @Test func corruptFilesThrowInsteadOfCrashing() {
        let log = log([batch(1, [("a", [1]), ("b", nil)])])
        for i in log.indices {
            var corrupt = log
            corrupt[i] = 0xFF
            _ = try? LevelDB.logRecords(corrupt)
        }
        let whole = table([("map-1", 3, [1, 2, 3])])
        for cut in 1..<whole.count { _ = try? LevelDB.tableRecords(Array(whole.dropFirst(cut))) }
        for i in whole.indices {
            var corrupt = whole
            corrupt[i] = 0xFF
            _ = try? LevelDB.tableRecords(corrupt)
        }
    }
}

struct ClaudeProjectTests {
    @Test func newestHistoryAcrossFilesWins() throws {
        let old = utf16("[\(visit("chan_1", "Old name", at: 1000))]")
        let new = utf16("[\(visit("chan_1", "מוניטורינג", at: 3000)),\(visit("chan_2", "Reviews", at: 2000))]")
        let (projects, health) = try scan(["000005.ldb": table([(historyKey, 9, old)]), "000006.log": log([batch(12, [(historyKey, new)])]),
                                           "LOCK": [], "CURRENT": [1]])
        #expect(projects == [.init(id: "chan_1", title: "מוניטורינג", lastOpened: Date(timeIntervalSince1970: 3)),
                             .init(id: "chan_2", title: "Reviews", lastOpened: Date(timeIntervalSince1970: 2))])
        #expect(health == .init(outcome: .ok, filesSeen: 2, parsed: 2))
    }

    @Test func skipsOtherPagesUntitledAndPendingProjects() throws {
        let pages = ["{\"key\":\"code:local_1\",\"title\":\"A session\",\"at\":1}", "{\"key\":\"epitaxy-thread:chan_1/cmsg_1\",\"title\":\"A thread\",\"at\":1}",
                     visit("chan_3", "", at: 1), visit("chan_pending_4", "New", at: 1), visit("chan_5", "Real", at: 1)]
        let (projects, _) = try scan(["1.log": log([batch(1, [(historyKey, utf16("[\(pages.joined(separator: ","))]"))])])])
        #expect(projects.map(\.title) == ["Real"])
    }

    @Test func noHistoryIsNotAFailure() throws {
        #expect(try scan([:]).health.outcome == .noData)
        #expect(try scan(["1.log": log([batch(1, [("map-2-other", [1])])])]).health.outcome == .noData)
        #expect(try scan(["1.log": log([batch(1, [(historyKey, utf16("[]"))]), batch(2, [(historyKey, nil)])])]).health.outcome == .noData)
        #expect(try scan(["1.log": log([batch(1, [(historyKey, utf16("[]"))])])]).health.outcome == .ok)
    }

    @Test func changedFormatIsBroken() throws {
        #expect(try scan(["1.ldb": [1, 2, 3]]).health.outcome == .broken(.decodeFailed))
        #expect(try scan(["1.log": log([batch(1, [(historyKey, utf16("{\"v\":2}"))])])]).health.outcome == .broken(.decodeFailed))
        for unknown in ["[1,2]", "[{\"key\":5}]", "[{\"id\":\"epitaxy-project:chan_1\"}]"] {
            #expect(try scan(["1.log": log([batch(1, [(historyKey, utf16(unknown))])])]).health.outcome == .broken(.decodeFailed))
        }
        let nameless = "[{\"key\":\"epitaxy-project:chan_1\",\"label\":\"Renamed field\",\"at\":1}]"
        #expect(try scan(["1.log": log([batch(1, [(historyKey, utf16(nameless))])])]).health.outcome == .broken(.missingField))
    }

    @Test func unreadableFileWithoutHistoryIsBroken() throws {
        let readable = log([batch(1, [("map-2-other", [1])])])
        #expect(try scan(["1.ldb": [1, 2, 3], "2.log": readable]).health == .init(outcome: .broken(.decodeFailed), filesSeen: 2))
        let damaged = readable + [UInt8](repeating: 0xEE, count: 20)
        #expect(try scan(["1.log": damaged]).health.outcome == .broken(.decodeFailed))
        let withHistory = log([batch(1, [(historyKey, history(visit("chan_1", "Found", at: 1)))])])
        #expect(try scan(["1.ldb": [1, 2, 3], "2.log": withHistory]).health.outcome == .ok)
    }

    @Test func untitledProjectIsSkippedNotBroken() throws {
        let (projects, health) = try scan(["1.log": log([batch(1, [(historyKey, history(visit("chan_1", "", at: 1)))])])])
        #expect(projects.isEmpty)
        #expect(health.outcome == .ok)
    }

    @Test(arguments: [#"{"key":"code:1","title":"T","at":"soon"}"#, #"{"key":"code:1","title":{"text":"T"},"at":1}"#, "7",
                      #"{"key":"chat:1","title":"cut \ud83d","at":1}"#, #"{"key":"chat:1","title":"cut \ude00 \\","at":1}"#])
    func oneOddPageKeepsTheRest(odd: String) throws {
        let (projects, health) = try scan(["1.log": log([batch(1, [(historyKey, history(odd, visit("chan_1", #"Party \ud83c\udf89"#, at: 1)))])])])
        #expect(projects.map(\.title) == ["Party 🎉"])
        #expect(health.outcome == .ok)
    }

    @Test func rescanSeesChangedAndDeletedFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("beam-projects-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func titles() -> [String] { ClaudeProjectProvider.scan(root.path).projects.map(\.title) }
        func log1(_ title: String, _ sequence: UInt64) -> [UInt8] { log([batch(sequence, [(historyKey, history(visit("chan_1", title, at: 1)))])]) }

        try write(["1.log": log1("Before", 1)], to: root)
        #expect(titles() == ["Before"])
        try write(["1.log": log1("After", 2)], to: root)
        try FileManager.default.setAttributes([.modificationDate: Date() + 10], ofItemAtPath: root.appendingPathComponent("1.log").path)
        #expect(titles() == ["After"])
        try FileManager.default.removeItem(at: root.appendingPathComponent("1.log"))
        #expect(titles() == [])
    }

    @Test func eachWindowsHistoryCountsOnce() throws {
        let otherWindow = historyKey.replacingOccurrences(of: "map-2", with: "map-7")
        let (visited, _) = try scan(["1.log": log([batch(1, [(historyKey, history(visit("chan_1", "Old", at: 1000))),
                                                             (otherWindow, history(visit("chan_1", "New", at: 2000)))])])])
        #expect(ClaudeProjectProvider.merge(saved: [], visited: visited, now: Date(timeIntervalSince1970: 3)).map(\.title) == ["New"])
    }

    @Test func mergeKeepsSavedPrefersLaterNameAndForgetsOld() {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        func project(_ id: String, _ title: String, daysAgo: Double) -> ClaudeProjectProvider.Project {
            .init(id: id, title: title, lastOpened: now - daysAgo * 24 * 60 * 60)
        }
        let merged = ClaudeProjectProvider.merge(saved: [project("chan_1", "Before", daysAgo: 5), project("chan_2", "Dropped by Claude", daysAgo: 40), project("chan_3", "Long gone", daysAgo: 91)],
                                                 visited: [project("chan_1", "After", daysAgo: 1)], now: now)
        #expect(merged.map(\.title) == ["After", "Dropped by Claude"])
    }

    @Test func linkOpensTheProject() {
        #expect(ClaudeProjectProvider.url(for: "chan_01Ab")?.absoluteString == "claude://code/project/chan_01Ab")
    }
}
