import CleanerCore
import Foundation
import XCTest

final class SpaceHistoryTests: XCTestCase {
    private func sample(_ time: Double, _ available: Int64, total: Int64 = 100) throws -> SpaceSnapshot {
        try XCTUnwrap(SpaceSnapshot(totalBytes: total, availableBytes: available,
                                    capturedAt: Date(timeIntervalSinceReferenceDate: time)))
    }

    private func restored(_ history: SpaceHistory) throws -> SpaceHistory {
        try JSONDecoder().decode(SpaceHistory.self, from: JSONEncoder().encode(history))
    }

    func test_P0_GEN_05_roundTripsEmptyPendingAndCompletedHistoryWithoutAutoCompletion() throws {
        var history = try restored(SpaceHistory())
        XCTAssertTrue(history.records.isEmpty)
        XCTAssertNil(try history.sumOfChanges())
        XCTAssertEqual(MeasurementSource.overview.title, "空间总览")
        try history.begin(.wechat, before: sample(1.25, 9))
        let start = try XCTUnwrap(history.pending)
        XCTAssertThrowsError(try history.begin(.qq, before: sample(2, 4)))
        history = try restored(history)
        XCTAssertEqual(history.pending, start)
        XCTAssertTrue(history.records.isEmpty)
        try history.finish(start, after: sample(2, 4))
        XCTAssertThrowsError(try history.finish(start, after: sample(3, 10)))
        XCTAssertThrowsError(try history.begin(.qq, before: sample(4, 10), id: start.id))
        XCTAssertThrowsError(try history.begin(.qq, before: sample(1, 10)))
        XCTAssertNil(history.pending)
        XCTAssertEqual(history.records.first?.id, start.id)
        XCTAssertEqual(history.records.first?.start.source, .wechat)
        XCTAssertEqual(try restored(history), history)
        try history.begin(.overview, before: sample(3, 10))
        XCTAssertEqual(try restored(history), history)
    }

    func test_P0_GEN_07_cancellationAndStaleActionsNeverFinishAnotherMeasurement() throws {
        var history = SpaceHistory()
        try history.begin(.safari, before: sample(1, 20))
        let old = try XCTUnwrap(history.pending)
        try history.abandon(old)
        XCTAssertNil(try restored(history).pending)
        try history.begin(.safari, before: sample(1, 20))
        let current = try XCTUnwrap(history.pending)
        XCTAssertNotEqual(old.id, current.id)
        XCTAssertThrowsError(try history.finish(old, after: sample(2, 40)))
        XCTAssertThrowsError(try history.abandon(old))
        XCTAssertEqual(history.pending, current)
        XCTAssertTrue(history.records.isEmpty)
    }

    func test_P0_GEN_05_versionOneGuideHistorySurvivesNewSourcesAndRelaunch() throws {
        let legacy = """
        {"version":1,"records":[{
          "start":{"id":"00000000-0000-0000-0000-000000000001","source":"wechat",
                   "before":{"totalBytes":100,"availableBytes":10,"capturedAt":1}},
          "after":{"totalBytes":100,"availableBytes":12,"capturedAt":2}
        }],"pending":{"id":"00000000-0000-0000-0000-000000000002","source":"safari",
                      "before":{"totalBytes":100,"availableBytes":12,"capturedAt":3}}}
        """
        var history = try JSONDecoder().decode(SpaceHistory.self, from: Data(legacy.utf8))
        let safari = try XCTUnwrap(history.pending)
        XCTAssertEqual(safari.source, .safari)
        XCTAssertThrowsError(try history.begin(.systemData, before: sample(4, 13)))
        try history.finish(safari, after: sample(4, 11))
        let sources: [MeasurementSource] = [.bilibili, .taobao, .kuaishou, .systemData]
        for (index, source) in sources.enumerated() {
            let time = Double(5 + index * 2)
            try history.begin(source, before: sample(time, 12))
            let start = try XCTUnwrap(history.pending)
            history = try restored(history)
            XCTAssertEqual(history.pending, start)
            XCTAssertEqual(history.records.count, index + 2)
            try history.finish(start, after: sample(time + 1, 11 + Int64(index)))
            history = try restored(history)
            XCTAssertNil(history.pending)
            XCTAssertEqual(history.records.first?.start, start)
            XCTAssertNil(history.records.first?.photo)
        }
        XCTAssertEqual(history.records.map(\.start.source.rawValue),
                       ["systemData", "kuaishou", "taobao", "bilibili", "safari", "wechat"])
        XCTAssertEqual(history.records.map(\.change), [2, 1, 0, -1, -1, 2])
    }

    func test_P0_GEN_07_switchingGuidesRejectsWrongSourceEvenWithSameIDAndSnapshot() throws {
        let before = try sample(10, 20)
        let after = try sample(11, 35)
        var history = SpaceHistory()
        try history.begin(.bilibili, before: before)
        let start = try XCTUnwrap(history.pending)
        for source in [MeasurementSource.taobao, .kuaishou, .systemData, .overview] {
            XCTAssertThrowsError(try history.begin(source, before: before))
            var other = SpaceHistory()
            try other.begin(source, before: before, id: start.id)
            let mismatched = try XCTUnwrap(other.pending)
            XCTAssertThrowsError(try history.finish(mismatched, after: after))
            XCTAssertThrowsError(try history.abandon(mismatched))
            XCTAssertEqual(history.pending, start)
            XCTAssertTrue(history.records.isEmpty)
        }
        try history.abandon(start)
        try history.begin(.systemData, before: before)
        XCTAssertThrowsError(try history.finish(start, after: after))
        XCTAssertTrue(history.records.isEmpty)
        XCTAssertEqual(try restored(history).pending?.source, .systemData)
    }

    func test_P0_SB_01_rejectsInvalidTimeOrCapacityAndPreservesBefore() throws {
        XCTAssertNil(SpaceSnapshot(totalBytes: 1, availableBytes: 0,
                                   capturedAt: Date(timeIntervalSinceReferenceDate: .nan)))
        var history = SpaceHistory()
        try history.begin(.qq, before: sample(2, 10))
        let start = try XCTUnwrap(history.pending)
        for bad in [try sample(1, 10), try sample(2, 10), try sample(3, 10, total: 99)] {
            XCTAssertThrowsError(try history.finish(start, after: bad))
            XCTAssertEqual(history.pending, start)
            XCTAssertTrue(history.records.isEmpty)
        }
    }

    func test_P1_SB_02_sumsOnlyIntervalsAndPreservesZeroNegativeAndPositive() throws {
        var history = SpaceHistory()
        for (index, after) in [Int64(7), 5, 9].enumerated() {
            let time = Double(index * 2)
            try history.begin(.overview, before: sample(time, 7))
            try history.finish(XCTUnwrap(history.pending), after: sample(time + 1, after))
        }
        let copy = try restored(history)
        XCTAssertEqual(copy.records.map(\.change), [2, -2, 0])
        XCTAssertEqual(try copy.sumOfChanges(), 0)
    }

    func test_P1_SB_02_sumOverflowInEitherDirectionDoesNotCorruptRecords() throws {
        for increasing in [false, true] {
            var history = SpaceHistory()
            for time in [0.0, 2.0] {
                try history.begin(.douyin, before: sample(time, increasing ? 0 : .max, total: .max))
                try history.finish(XCTUnwrap(history.pending),
                                   after: sample(time + 1, increasing ? .max : 0, total: .max))
            }
            let copy = try restored(history)
            XCTAssertThrowsError(try copy.sumOfChanges()) {
                XCTAssertEqual($0 as? SpaceHistory.Failure, .sumOverflow)
            }
            XCTAssertEqual(copy.records.count, 2)
        }
    }

    func test_P0_GEN_05_distinguishesUnsupportedArchiveBeforeReadingItsContents() {
        let future = Data(#"{"version":2,"newLayout":[]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(SpaceHistory.self, from: future)) {
            XCTAssertEqual($0 as? SpaceHistory.Failure, .unsupportedVersion)
        }
        let malformed = Data(#"{"version":1,"records":[]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(SpaceHistory.self, from: malformed)) {
            XCTAssertTrue($0 is DecodingError)
        }
    }

    func test_P0_GEN_05_decodingCannotBypassValidationOrLosePendingSilently() throws {
        var history = SpaceHistory()
        try history.begin(.rednote, before: sample(10, 60))
        let start = try XCTUnwrap(history.pending)
        try history.finish(start, after: sample(20, 40))
        let record = String(decoding: try JSONEncoder().encode(history.records[0]), as: UTF8.self)
        let pending = String(decoding: try JSONEncoder().encode(start), as: UTF8.self)
        func archive(_ records: String, _ active: String = "null") -> String {
            #"{"version":1,"records":[\#(records)],"pending":\#(active)}"#
        }
        let other = record.replacingOccurrences(of: start.id.uuidString, with: UUID().uuidString)
        let valid = archive(record)
        XCTAssertEqual(try JSONDecoder().decode(SpaceHistory.self, from: Data(valid.utf8)), history)
        for json in [
            "{", "{}", #"{"version":1,"records":[]}"#, #"{"version":2,"records":[],"pending":null}"#,
            archive("\(record),\(record)"), archive("\(other),\(record)"), archive(record, pending),
            valid.replacingOccurrences(of: "rednote", with: "unknown"),
            valid.replacingOccurrences(of: #""capturedAt":20"#, with: #""capturedAt":5"#),
            valid.replacingOccurrences(of: #""availableBytes":40"#, with: #""availableBytes":-1"#),
            valid.replacingOccurrences(of: #""availableBytes":60"#, with: #""availableBytes":101"#),
            valid.replacingOccurrences(of: #""totalBytes":100"#, with: #""totalBytes":0"#),
            archive(record, pending.replacingOccurrences(of: "100", with: "80")
                .replacingOccurrences(of: start.id.uuidString, with: UUID().uuidString))
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(SpaceHistory.self, from: Data(json.utf8)))
        }
        let inconsistent = record.replacingOccurrences(of: #""totalBytes":100"#, with: #""totalBytes":99"#,
            range: record.range(of: #""totalBytes":100"#))
        XCTAssertThrowsError(try JSONDecoder().decode(SpaceRecord.self, from: Data(inconsistent.utf8)))
    }

    func test_P2_SB_04_decimalBoundariesSignsAndIntegerExtremes() {
        XCTAssertEqual(SpaceFormat.size(999), "999 B")
        XCTAssertEqual(SpaceFormat.size(1_000), "1 KB")
        XCTAssertEqual(SpaceFormat.size(1_010), "1.01 KB")
        XCTAssertEqual(SpaceFormat.size(5_900_000), "5.9 MB")
        XCTAssertEqual(SpaceFormat.size(999_999_999), "999.99 MB")
        XCTAssertEqual(SpaceFormat.size(1_000_000_000), "1 GB")
        XCTAssertEqual(SpaceFormat.size(.max), "18.44 EB")
        XCTAssertEqual(SpaceFormat.change(.min), "−9.22 EB")
        XCTAssertEqual(SpaceFormat.change(-1), "−1 B")
        XCTAssertEqual(SpaceFormat.change(0), "0 B")
        XCTAssertEqual(SpaceFormat.change(1), "+1 B")
    }
}
