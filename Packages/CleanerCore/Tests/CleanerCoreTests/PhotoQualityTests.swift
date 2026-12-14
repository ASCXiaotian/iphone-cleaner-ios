import CleanerCore
import Foundation
import XCTest

final class PhotoQualityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let lists: [DeletionReview.ListKind] = [.screenRecordings, .blurryPhotos, .darkPhotos, .livePhotos]

    private func item(_ id: String, _ date: Date? = nil, kind: MediaItem.Kind = .photo,
                      source: MediaItem.Source = .sharedLibrary, writable: Bool = true,
                      version: String = "1", bytes: UInt64? = nil) -> MediaItem {
        MediaItem(id: id, kind: kind, isFavorite: true, creationDate: date, source: source,
                  canDelete: writable, version: version, sizeBytes: bytes)
    }

    func test_P0_GEN_03_gradientBrightnessAndMalformedThumbnails() throws {
        for (w, h) in [(0, 2), (1, 4), (-2, -2), (2, 3), (257, 2), (Int.max, Int.max)] {
            XCTAssertNil(PhotoQuality(gray: [0, 1, 2, 3], width: w, height: h))
        }
        let high = try XCTUnwrap(PhotoQuality(gray: [0, 255, 255, 0], width: 2, height: 2))
        XCTAssertEqual(high.brightness, 127.5)
        XCTAssertEqual(high.sharpness, 255)
        let horizontal = PhotoQuality(gray: [0, 0, 0, 6, 6, 6], width: 3, height: 2)
        let vertical = PhotoQuality(gray: [0, 6, 0, 6, 0, 6], width: 2, height: 3)
        XCTAssertEqual(horizontal, vertical)
        XCTAssertEqual(horizontal?.sharpness, 18.0 / 7.0)
        let flat = try XCTUnwrap(PhotoQuality(gray: Array(repeating: 255, count: 65536), width: 256, height: 256))
        XCTAssertEqual(flat.sharpness, 0)
        XCTAssertEqual(flat.brightness, 255)
        XCTAssertNotNil(PhotoQuality.Filter.blurry.score(flat))
        XCTAssertNil(PhotoQuality.Filter.dark.score(flat))
        XCTAssertEqual(DeletionReview.initialSelection, [])
    }

    func test_P0_GEN_01_thresholdMissingScoresAndStableOrder() throws {
        let black = try XCTUnwrap(PhotoQuality(gray: [0, 0, 0, 0], width: 2, height: 2))
        let edge = try XCTUnwrap(PhotoQuality(gray: [29, 29, 35, 35], width: 2, height: 2))
        let over = try XCTUnwrap(PhotoQuality(gray: [29, 29, 35, 36], width: 2, height: 2))
        XCTAssertEqual(edge.sharpness, 3)
        XCTAssertEqual(edge.brightness, 32)
        let items = [item("b", now), item("a", now), item("z"), item("first"),
                     item("old", now.addingTimeInterval(-1)), item("over"), item("missing"),
                     item("invalid", Date(timeIntervalSince1970: .nan)), item("video", kind: .video),
                     item("album", source: .sharedAlbum), item("locked", writable: false)]
        var scores = Dictionary(uniqueKeysWithValues: items.map { ($0.id, edge) })
        scores["first"] = black
        scores["over"] = over
        scores["missing"] = nil
        for filter: PhotoQuality.Filter in [.blurry, .dark] {
            let sorted = try filter.candidates(items, measured: scores)
            XCTAssertEqual(sorted.map(\.id), ["first", "a", "b", "old", "z"])
            XCTAssertEqual(try filter.candidates(items.reversed(), measured: scores), sorted)
            XCTAssertThrowsError(try filter.candidates(items + items, measured: scores))
            XCTAssertThrowsError(try filter.candidates([item("")], measured: scores))
            XCTAssertTrue(try filter.candidates(items, measured: [:]).isEmpty)
        }
    }

    func test_P0_PH_04_recordingOrderAndHourBoundary() throws {
        let videos = [item("u", now, kind: .video), item("s", kind: .video, bytes: 0),
                      item("l", now, kind: .video, bytes: 100)]
        XCTAssertEqual(videos.sorted(by: PhotoFacts.larger).map(\.id), ["l", "s", "u"])
        XCTAssertEqual(videos.reversed().sorted(by: PhotoFacts.newer).map(\.id), ["l", "u", "s"])
        XCTAssertEqual(try PhotoEstimate(videos).unknownSizeCount, 1)
        for (input, result): (Double, String) in [(0, "0:00"), (9.9, "0:09"), (3599.99, "59:59"),
                                                  (3600, "1:00:00"), (3601, "1:00:01"), (4500, "1:15:00"),
                                                  (360_605, "100:10:05")] {
            XCTAssertEqual(PhotoFacts.duration(input), result)
        }
        for invalid: Double in [-1, .nan, .infinity, .greatestFiniteMagnitude] {
            XCTAssertEqual(PhotoFacts.duration(invalid), "未知")
        }
    }

    func test_P0_PH_07_GEN_02_GEN_06_newListsRejectInvalidTargetsAndCountProtection() throws {
        for list in lists {
            let kind: MediaItem.Kind = list == .screenRecordings ? .video : .photo
            XCTAssertEqual(list.mediaKind, kind)
            let valid = (0...500).map { item(String($0), now, kind: kind) }
            func review(_ items: [MediaItem], _ ids: [String]) throws -> DeletionReview {
                try DeletionReview(list: list, items: items, selectedIDs: ids, referenceDate: now,
                                   authorizationRevision: "limited")
            }
            let ids = valid.map(\.id)
            let batch = try review(valid, Array(ids.prefix(500)))
            XCTAssertTrue(batch.groups.isEmpty)
            XCTAssertEqual(batch.summary.favoriteCount, 500)
            XCTAssertEqual(batch.summary.sharedLibraryCount, 500)
            XCTAssertEqual(batch.summary.recentCount, 500)
            XCTAssertEqual(batch.summary.protectedCount, 500)
            for selection in [ids, ["0", "0"], ["unknown"], DeletionReview.initialSelection] {
                XCTAssertThrowsError(try review(valid, selection))
            }
            XCTAssertThrowsError(try review(valid + [valid[1]], ["0"]))
            for bad in [item("0", kind: kind, source: .sharedAlbum), item("0", kind: kind, source: .unknown),
                        item("0", kind: kind, writable: false), item("0", kind: kind == .video ? .photo : .video),
                        item("0", kind: kind, version: "")] {
                XCTAssertThrowsError(try review([bad], ["0"]))
            }
        }
    }

    func test_P0_PH_09_livePhotoReviewBindsWholeAssetAndPairedVideoVersion() throws {
        func review(_ version: String) throws -> DeletionReview {
            let live = item("live", version: version, bytes: 500_000_000)
            return try DeletionReview(list: .livePhotos, items: [live], selectedIDs: ["live"],
                                      referenceDate: now, authorizationRevision: "limited")
        }
        let original = try review("photo:1|paired:1")
        XCTAssertEqual(original.listKind, .livePhotos)
        XCTAssertEqual(original.summary.selectedCount, 1)
        XCTAssertEqual(original.summary.knownBytes, 500_000_000)
        XCTAssertTrue(original.summary.needsBatchConfirmation)
        XCTAssertNoThrow(try review("photo:1|paired:1").validate(confirmedReview: original))
        XCTAssertThrowsError(try review("photo:1|paired:2").validate(confirmedReview: original)) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .changedSinceConfirmation)
        }
    }

    func test_P0_GEN_01_D_01_newListsInvalidatePreviousConfirmation() throws {
        for list in lists {
            let a = item("a", kind: list.mediaKind)
            let b = item("b", kind: list.mediaKind)
            func plan(_ items: [MediaItem], scope: String = "limited") throws -> DeletionReview {
                try DeletionReview(list: list, items: items, selectedIDs: ["a"],
                                   referenceDate: now, authorizationRevision: scope)
            }
            let original = try plan([a, b])
            let modified = item("b", kind: list.mediaKind, version: "changed")
            for current in [try plan([a]), try plan([a, modified]), try plan([a, b], scope: "full")] {
                var gate = try PhotoCommit(id: UUID(), confirmed: original, groups: [],
                                           visibleIDs: ["a", "b"], batchConfirmed: false)
                XCTAssertThrowsError(try gate.submit(current: current, visibleIDs: ["a", "b"],
                                                     writable: true, targetIDs: ["a"]) { XCTFail("提交了过期计划") })
            }
            let other: DeletionReview.ListKind = list == .screenRecordings ? .largeVideos : .screenshots
            let changed = try DeletionReview(list: other, items: [a, b], selectedIDs: ["a"],
                                             referenceDate: now, authorizationRevision: "limited")
            XCTAssertThrowsError(try changed.validate(confirmedReview: original))
            XCTAssertNoThrow(try plan([b, a]).validate(confirmedReview: original))
        }
    }
}
