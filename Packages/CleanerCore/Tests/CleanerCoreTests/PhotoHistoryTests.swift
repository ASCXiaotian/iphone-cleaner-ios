import CleanerCore
import Foundation
import XCTest

final class PhotoHistoryTests: XCTestCase {
    private func sample(_ time: Double, _ available: Int64 = 50) throws -> SpaceSnapshot {
        try XCTUnwrap(SpaceSnapshot(totalBytes: 100, availableBytes: available,
                                    capturedAt: Date(timeIntervalSince1970: time)))
    }

    private func reload(_ history: SpaceHistory) throws -> SpaceHistory {
        try JSONDecoder().decode(SpaceHistory.self, from: JSONEncoder().encode(history))
    }

    private func prepare(_ history: inout SpaceHistory, id: UUID,
                         source: MeasurementSource = .screenshots, time: Double = 2) throws {
        try history.preparePhoto(id: id, source: source,
                                 estimate: PhotoEstimate([MediaItem(id: "a", sizeBytes: 0), MediaItem(id: "b")]),
                                 targets: ["hash1", "hash2"], before: sample(time))
    }

    func test_P0_GEN_05_oldArchivePendingGuideAndOneRealRecordPerSubmission() throws {
        let old = Data(#"{"version":1,"pending":null,"records":[]}"#.utf8)
        var history = try JSONDecoder().decode(SpaceHistory.self, from: old)
        try history.begin(.wechat, before: sample(1))
        let pending = try XCTUnwrap(history.pending)
        let id = UUID()
        try prepare(&history, id: id)
        history = try reload(history)
        XCTAssertTrue(history.photoLog?.requiresAttention == true)
        XCTAssertThrowsError(try prepare(&history, id: UUID()))
        XCTAssertThrowsError(try history.settlePhoto(id: id, status: .prepared, after: nil))
        XCTAssertThrowsError(try history.settlePhoto(id: id, status: .failed, after: sample(3)))
        try history.settlePhoto(id: id, status: .moved, after: sample(3, 40))
        history = try reload(history)
        XCTAssertNil(history.photoLog)
        XCTAssertEqual(history.pending, pending)
        XCTAssertThrowsError(try history.settlePhoto(id: id, status: .moved, after: sample(4)))
        XCTAssertThrowsError(try history.finish(pending, after: sample(2)))
        XCTAssertThrowsError(try prepare(&history, id: UUID()))
        XCTAssertThrowsError(try prepare(&history, id: id, time: 4))
        try prepare(&history, id: UUID(), source: .largeVideos, time: 4)
        let another = try XCTUnwrap(history.photoLog)
        try history.settlePhoto(id: another.start.id, status: .moved, after: sample(5))
        try history.finish(pending, after: sample(6))
        history = try reload(history)
        XCTAssertEqual(history.records.map(\.change), [0, 0, -10])
        XCTAssertEqual(history.records.map(\.start.source.title), ["微信", "大视频", "截图"])
        XCTAssertEqual(history.records.last?.photo?.unknownSizeCount, 1)
        XCTAssertEqual(history.records.last?.photo?.localBytes, 0)
        XCTAssertEqual(MeasurementSource.similarPhotos.title, "相似照片")
        XCTAssertThrowsError(try history.begin(.screenshots, before: sample(7)))
    }

    func test_P0_GEN_07_S_08_newListsOnlyRecordActualMovesAndKeepFailedSelections() throws {
        for (source, title): (MeasurementSource, String) in [(.screenRecordings, "录屏"),
                                                            (.blurryPhotos, "模糊照片"), (.darkPhotos, "过暗照片")] {
            var history = SpaceHistory()
            XCTAssertEqual(source.title, title)
            for status: PhotoLog.Status in [.cancelled, .failed, .moved] {
                let id = UUID()
                try prepare(&history, id: id, source: source)
                let moved = status == .moved
                try history.settlePhoto(id: id, status: status, after: moved ? sample(3, 49) : nil)
                history = try reload(history)
                XCTAssertEqual(status.retrySelection(["a", "b"]), moved ? [] : ["a", "b"])
                XCTAssertEqual(history.records.map(\.start.source), moved ? [source] : [])
                XCTAssertEqual(history.records.map(\.change), moved ? [-1] : [])
                XCTAssertEqual(history.photoLog?.status, moved ? nil : status)
            }
        }
    }

    func test_P0_GEN_07_noSampleFailureAndDenialNeverManufactureSpace() throws {
        var history = SpaceHistory()
        for status: PhotoLog.Status in [.cancelled, .failed, .moved] {
            let id = UUID()
            try prepare(&history, id: id)
            let stale = try XCTUnwrap(history.photoLog)
            try history.settlePhoto(id: id, status: status, after: nil)
            history = try reload(history)
            XCTAssertTrue(history.records.isEmpty)
            XCTAssertThrowsError(try history.acknowledgePhoto(stale))
            let log = try XCTUnwrap(history.photoLog)
            XCTAssertEqual(log.requiresAttention, status == .moved)
            try history.acknowledgePhoto(log)
            XCTAssertNil(history.photoLog)
        }
    }

    func test_P0_PH_04_allUnknownCloudRecordRoundTripsWithoutZeroEstimate() throws {
        var history = SpaceHistory()
        let id = UUID()
        try history.preparePhoto(id: id, source: .similarPhotos,
                                 estimate: PhotoEstimate([MediaItem(id: "a", location: .cloud)]),
                                 targets: ["anonymous"], before: sample(1))
        try history.settlePhoto(id: id, status: .moved, after: sample(2))
        let estimate = try XCTUnwrap(reload(history).records.first?.photo)
        XCTAssertNil(estimate.localBytes)
        XCTAssertNil(estimate.knownBytes)
        XCTAssertEqual(estimate.unknownSizeCount, 1)
    }

    func test_P0_GEN_05_invalidLogAndTamperedArchiveFailClosed() throws {
        var history = SpaceHistory()
        XCTAssertThrowsError(try prepare(&history, id: UUID(), source: .overview))
        XCTAssertThrowsError(try history.preparePhoto(id: UUID(), source: .screenshots, estimate: PhotoEstimate([]),
                                                     targets: [], before: sample(1)))
        try history.begin(.wechat, before: sample(1))
        let id = UUID()
        try prepare(&history, id: id)
        let pending = try XCTUnwrap(history.pending)
        let bytes = String(decoding: try JSONEncoder().encode(history), as: UTF8.self)
        func reject(_ json: String) {
            XCTAssertThrowsError(try JSONDecoder().decode(SpaceHistory.self, from: Data(json.utf8)))
        }
        reject(bytes.replacingOccurrences(of: "hash1", with: "hash2"))
        reject(bytes.replacingOccurrences(of: id.uuidString, with: pending.id.uuidString))
        reject(bytes.replacingOccurrences(of: "wechat", with: "largeVideos"))
        reject(bytes.replacingOccurrences(of: #""count":2"#, with: #""count":-1"#))
        try history.settlePhoto(id: id, status: .moved, after: sample(3))
        let encoded = String(decoding: try JSONEncoder().encode(history), as: UTF8.self)
        reject(encoded.replacingOccurrences(of: "screenshots", with: "overview"))
        reject(encoded.replacingOccurrences(of: #""unknownSizeCount":1"#, with: #""unknownSizeCount":2"#))
        try history.finish(pending, after: sample(4))
        let reversed = try history.records.reversed().map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        reject(#"{"version":1,"pending":null,"records":[\#(reversed.joined(separator: ","))]}"#)
    }

    func test_P0_GEN_05_delayedResultCannotCorruptNewerHistory() throws {
        var history = SpaceHistory()
        let id = UUID()
        try prepare(&history, id: id)
        try history.begin(.qq, before: sample(4))
        try history.finish(XCTUnwrap(history.pending), after: sample(6))
        XCTAssertThrowsError(try history.settlePhoto(id: id, status: .moved, after: sample(5)))
        XCTAssertTrue(try reload(history).photoLog?.requiresAttention == true)
    }
}
