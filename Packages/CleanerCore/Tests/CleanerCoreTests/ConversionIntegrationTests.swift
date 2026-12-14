import CleanerCore
import Foundation
import XCTest

final class ConversionIntegrationTests: XCTestCase {
    typealias Review = ConversionReview
    private let original = Review.Identity(id: "original", version: "v1")
    private let copy = Review.Identity(id: "copy", version: "v2")
    private let visible: Set<String> = ["original", "copy"]
    private let large = Review.Geometry(width: 1920, height: 1080, orientation: .right)
    private let small = Review.Geometry(width: 1280, height: 720, orientation: .right)
    private let track = Review.Media.video(duration: 30, hasAudio: true)
    private let time = Date(timeIntervalSince1970: 100)
    private let video = Review.Export.video(playable: true, track: .video(duration: 30, hasAudio: true),
                                            bytes: 400_000_000, decoded: Set(Review.Frame.allCases))

    private func start(live: Bool = false) throws -> Review {
        try Review(original: original, media: live ? .livePhoto : track, features: [], originalBytes: 500_000_000,
                   location: .local, shouldMoveFile: true, availableBytes: 950_000_000, expected: large,
                   authorizationRevision: "scope")
    }

    private func plan(live: Bool = false, bytes: UInt64 = 500_000_000) throws -> DeletionReview {
        let item = MediaItem(id: original.id, kind: live ? .photo : .video, isFavorite: true, isEdited: true,
                             creationDate: time, source: .unclassifiedLibrary, canDelete: true,
                             version: original.version, sizeBytes: bytes)
        return try DeletionReview(list: live ? .livePhotos : .largeVideos, items: [item], selectedIDs: [item.id],
                                  referenceDate: time, authorizationRevision: "scope")
    }

    func test_P0_GEN_01_D_01_N_07_scopeAcceptsOnlyReceiptInsertion() throws {
        for limited in [true, false] {
            let stamp = UUID()
            let scope = ConversionScope(visible: ["a", "b"], limited: limited, revision: stamp)
            XCTAssertEqual(scope.revision, stamp.uuidString)
            try scope.validate(visible: ["a", "b"], limited: limited, original: "a")
            try scope.validate(visible: ["a", "b", "c"], limited: limited, original: "a", saved: "c")
            for stale: Set<String> in [["a", "b"], ["a", "c"], ["a", "b", "d"], ["a", "b", "c", "d"]] {
                XCTAssertThrowsError(try scope.validate(visible: stale, limited: limited, original: "a", saved: "c"))
            }
            XCTAssertThrowsError(try scope.validate(visible: ["a", "b"], limited: !limited, original: "a"))
            for id in ["a", "b", "", " "] {
                XCTAssertThrowsError(try scope.validate(visible: ["a", "b"], limited: limited, original: "a", saved: id))
            }
        }
    }

    func test_P0_VC_02_exportGeometryBoundBeforeMovingAndReadBack() throws {
        for invalid in [Review.Geometry(width: 0, height: 1, orientation: .up),
                        Review.Geometry(width: .max, height: 2, orientation: .up)] {
            var review = try start()
            XCTAssertThrowsError(try review.checkExport(video, videoGeometry: invalid))
            XCTAssertThrowsError(try review.submitWrite())
        }
        var review = try start()
        try review.checkExport(video, videoGeometry: small)
        try review.submitWrite()
        try review.recordWrite(.saved(placeholderID: copy.id))
        XCTAssertThrowsError(try review.verifySaved(metadataPreserved: true, reloaded: copy, type: track,
                                                   decodable: true, geometry: large))
        XCTAssertEqual(try review.finish(systemMoved: true, cleanup: .complete).copy, .retainedUnverified)
    }

    func test_P0_VC_01_03_C_15_L_07_onlyExactOriginalAfterSecondConfirmation() throws {
        for live in [true, false] {
            let confirmed = try plan(live: live)
            let gateID = UUID()
            let below = try plan(live: live, bytes: 499_999_999)
            XCTAssertFalse(below.summary.needsBatchConfirmation)
            XCTAssertEqual(confirmed.summary.protectedCount, 1)
            XCTAssertEqual(confirmed.summary.recentCount, 1)
            XCTAssertEqual(confirmed.summary.favoriteCount, 1)
            XCTAssertEqual(confirmed.summary.unclassifiedCount, 1)
            let net = try PhotoEstimate(confirmed.candidates, subtractingCopy: 400_000_000)
            XCTAssertEqual(net.localBytes, 100_000_000)
            XCTAssertTrue(confirmed.summary.needsBatchConfirmation)
            XCTAssertThrowsError(try PhotoCommit(id: gateID, confirmed: confirmed, groups: [],
                                                visibleIDs: visible, batchConfirmed: false))
            var verified = try start(live: live)
            try verified.checkExport(live ? .still(decodable: true, geometry: large) : video,
                                      videoGeometry: live ? nil : small)
            try verified.submitWrite()
            try verified.recordWrite(.saved(placeholderID: copy.id))
            try verified.verifySaved(metadataPreserved: true, reloaded: copy, type: live ? .still : track,
                                     decodable: true, geometry: live ? large : small)
            var calls = 0
            let decoded: (Review.Media, Review.Geometry) = (live ? .still : track, live ? large : small)
            let cases: [(Review.Identity, Review.Identity, Bool)] = [
                (copy, original, true), (.init(id: original.id, version: "edited"), copy, true),
                (original, .init(id: copy.id, version: "edited"), true), (original, copy, false)
            ]
            for (first, second, writable) in cases {
                var review = verified
                var gate = try PhotoCommit(id: gateID, confirmed: confirmed, groups: [],
                                           visibleIDs: visible, batchConfirmed: true)
                XCTAssertThrowsError(try review.removeOriginal(gate: &gate, current: confirmed, visible: visible,
                                                               original: first, copy: second, decoded: decoded, writable: writable) {
                    calls += 1
                })
                XCTAssertEqual(try review.finish(systemMoved: true, cleanup: .complete).original, .retained)
            }
            XCTAssertEqual(calls, 0)
            var gate = try PhotoCommit(id: gateID, confirmed: confirmed, groups: [],
                                       visibleIDs: visible, batchConfirmed: true)
            let changed = Review.Media.video(duration: 30, hasAudio: false)
            for invalid in [(changed, decoded.1), (decoded.0, live ? small : large)] {
                XCTAssertThrowsError(try verified.removeOriginal(gate: &gate, current: confirmed, visible: visible,
                                                                 original: original, copy: copy, decoded: invalid,
                                                                 writable: true) { calls += 1 })
            }
            try verified.removeOriginal(gate: &gate, current: confirmed, visible: visible,
                                        original: original, copy: copy, decoded: decoded, writable: true) { calls += 1 }
            XCTAssertThrowsError(try verified.removeOriginal(gate: &gate, current: confirmed, visible: visible,
                                                             original: original, copy: copy, decoded: decoded,
                                                             writable: true) { calls += 1 })
            XCTAssertEqual(calls, 1)
            XCTAssertTrue(gate.consumeCompletion(id: gateID))
            XCTAssertFalse(gate.consumeCompletion(id: gateID))
            XCTAssertEqual(try verified.finish(systemMoved: nil, cleanup: .complete).original, .unknown)
        }
    }

    func test_P0_GEN_05_07_conversionHistoryKeepsNetSeparateFromMeasuredAndLoadsV1() throws {
        let old = Data(#"{"version":1,"pending":null,"records":[]}"#.utf8)
        let items = try plan().candidates
        let before = try XCTUnwrap(SpaceSnapshot(totalBytes: 100, availableBytes: 50, capturedAt: time))
        XCTAssertEqual(MeasurementSource.qualityPhotos.title, "模糊与过暗")
        XCTAssertThrowsError(try PhotoEstimate([], subtractingCopy: 5))
        XCTAssertThrowsError(try PhotoEstimate(items, subtractingCopy: 0))
        XCTAssertThrowsError(try PhotoEstimate([MediaItem(id: "a", sizeBytes: 1, location: .unknown)], subtractingCopy: 1))
        let larger = try PhotoEstimate(items, subtractingCopy: 500_000_001)
        var invalid = SpaceHistory()
        XCTAssertThrowsError(try invalid.preparePhoto(id: UUID(), source: .screenshots, estimate: larger,
                                                       targets: ["hash"], before: before))
        XCTAssertThrowsError(try invalid.preparePhoto(id: UUID(), source: .videoCompression, estimate: PhotoEstimate(items),
                                                       targets: ["hash"], before: before))
        for (source, title, copyBytes, change): (MeasurementSource, String, UInt64, Int64) in [
            (.videoCompression, "视频压缩", 400_000_000, -20), (.livePhotos, "Live Photo", 500_000_001, 0)
        ] {
            var history = try JSONDecoder().decode(SpaceHistory.self, from: old)
            let estimate = try PhotoEstimate(items, subtractingCopy: copyBytes)
            for status: PhotoLog.Status in [.cancelled, .failed, .moved] {
                let id = UUID()
                try history.preparePhoto(id: id, source: source, estimate: estimate, targets: ["hash"], before: before)
                let after = SpaceSnapshot(totalBytes: 100, availableBytes: 50 + change, capturedAt: time.addingTimeInterval(1))
                try history.settlePhoto(id: id, status: status, after: status == .moved ? after : nil)
                history = try JSONDecoder().decode(SpaceHistory.self, from: JSONEncoder().encode(history))
                XCTAssertEqual(history.records.count, status == .moved ? 1 : 0)
            }
            let record = try XCTUnwrap(history.records.first)
            XCTAssertEqual(record.start.source.title, title)
            XCTAssertEqual(record.change, change)
            XCTAssertEqual(record.photo?.knownBytes, 500_000_000)
            XCTAssertEqual(record.photo?.localBytes, source == .livePhotos ? 0 : 100_000_000)
            XCTAssertEqual(record.photo?.copyBytes, copyBytes)
        }
    }
}
