import CleanerCore
import Foundation
import XCTest

final class ListReviewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func photo(_ id: String, version: String? = "v1", source: MediaItem.Source = .personalLibrary,
                       canDelete: Bool = true, bytes: UInt64? = nil, favorite: Bool = false,
                       date: Date? = nil) -> MediaItem {
        MediaItem(id: id, isFavorite: favorite, creationDate: date, source: source,
                  canDelete: canDelete, version: version, sizeBytes: bytes)
    }

    private func review(_ items: [MediaItem], _ ids: [String], scope: String = "scope",
                        date: Date? = nil) throws -> DeletionReview {
        try DeletionReview(list: .screenshots, items: items, selectedIDs: ids,
                           referenceDate: date ?? now, authorizationRevision: scope)
    }

    func test_P0_GEN_03_noPreselectionOrSyntheticGroupForSingleVideo() throws {
        XCTAssertTrue(DeletionReview.initialSelection.isEmpty)
        let video = MediaItem(id: "x", kind: .video, source: .personalLibrary,
                              canDelete: true, version: "1", sizeBytes: 0)
        let batch = try DeletionReview(list: .largeVideos, items: [video], selectedIDs: ["x"],
                                       referenceDate: now, authorizationRevision: "scope")
        XCTAssertEqual(batch.listKind, .largeVideos)
        XCTAssertTrue(batch.groups.isEmpty)
        XCTAssertTrue(batch.summary.fullGroups.isEmpty)
        XCTAssertNoThrow(try batch.validate(confirmedReview: batch))
        XCTAssertThrowsError(try review([video], ["x"]))
        XCTAssertThrowsError(try review([photo("a")], DeletionReview.initialSelection))
    }

    func test_P0_GEN_01_rejectsAmbiguousInputsAndInvalidDates() {
        let a = photo("a")
        let invalid = Date(timeIntervalSince1970: .infinity)
        for ids in [["a", "a"], [" a"], [""], ["x"]] {
            XCTAssertThrowsError(try review([a], ids))
        }
        XCTAssertThrowsError(try review([a, photo("b"), photo("b")], ["a"]))
        XCTAssertThrowsError(try review([a, photo(" b")], ["a"]))
        XCTAssertThrowsError(try review([a], ["a"], scope: " scope"))
        XCTAssertThrowsError(try review([a], ["a"], date: invalid))
        XCTAssertThrowsError(try review([photo("a", date: invalid)], ["a"]))
        XCTAssertThrowsError(try review([a, MediaItem(id: "b", editDate: invalid)], ["a"]))
    }

    func test_P0_PH_07_rejectsIneligibleListItems() {
        for blocked in [photo("a", source: .sharedAlbum), photo("a", source: .unknown),
                        photo("a", canDelete: false), photo("a", version: nil),
                        photo("a", version: ""), photo("a", version: "v1 ")] {
            XCTAssertThrowsError(try review([blocked], ["a"])) {
                XCTAssertEqual($0 as? DeletionReview.Rejection, .ineligibleItem)
            }
        }
    }

    func test_P0_GEN_06_limitAppliesToSelectionAcrossEntireList() throws {
        let items = (0...500).map { photo(String($0)) }
        let ids = items.map(\.id)
        let batch = try review(items, Array(ids.prefix(500)))
        XCTAssertEqual(batch.summary.selectedCount, 500)
        XCTAssertNoThrow(try batch.validate(confirmedReview: batch))
        XCTAssertThrowsError(try review(items, ids)) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .batchTooLarge)
        }
    }

    func test_P0_GEN_02_countsOnlySelectionAndDeduplicatesOverlappingProtections() throws {
        let items = [
            photo("a", source: .sharedLibrary, bytes: 10, favorite: true, date: now),
            photo("b", source: .sharedLibrary, date: now.addingTimeInterval(-604800)),
            photo("c", bytes: 0), photo("d", source: .sharedLibrary, bytes: 45, favorite: true, date: now)
        ]
        let summary = try review(items, ["a", "b", "c"]).summary
        XCTAssertEqual(summary.favoriteCount, 1)
        XCTAssertEqual(summary.sharedLibraryCount, 2)
        XCTAssertEqual(summary.recentCount, 2)
        XCTAssertEqual(summary.protectedCount, 2)
        XCTAssertEqual(summary.knownBytes, 10)
        XCTAssertEqual(summary.unknownSizeCount, 1)
    }

    func test_P0_PH_04_keepsZeroSeparateFromUnknownAndRejectsOverflow() throws {
        let items = [photo("x"), photo("y", bytes: 0), photo("m", bytes: .max), photo("n", bytes: 1)]
        XCTAssertNil(try review(items, ["x"]).summary.knownBytes)
        XCTAssertEqual(try review(items, ["y"]).summary.knownBytes, 0)
        XCTAssertEqual(try review(items, ["x", "y"]).summary.unknownSizeCount, 1)
        XCTAssertThrowsError(try review(items, ["m", "n"])) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .sizeOverflow)
        }
    }

    func test_P0_GEN_01_bindsEvenUnselectedMetadataButIgnoresOrder() throws {
        let items = [photo("a"), photo("b"), photo("c")]
        let batch = try review(items, ["a", "b"])
        let reordered = try review(items.reversed(), ["b", "a"])
        XCTAssertNoThrow(try reordered.validate(confirmedReview: batch))
        XCTAssertThrowsError(try reordered.validate(confirmedReview: nil))
        let changes = [
            try review(items, ["a", "c"]),
            try review(items, ["a", "b"], scope: "changed"),
            try review(items, ["a", "b"], date: now.addingTimeInterval(1)),
            try review(items + [photo("d")], ["a", "b"]),
            try review([photo("a", version: "v2"), items[1], items[2]], ["a", "b"]),
            try review([items[0], items[1], photo("c", bytes: 2)], ["a", "b"])
        ]
        for current in changes {
            XCTAssertThrowsError(try current.validate(confirmedReview: batch)) {
                XCTAssertEqual($0 as? DeletionReview.Rejection, .changedSinceConfirmation)
            }
        }
    }

    func test_P0_PH_08_flatteningCannotBypassFullGroupConfirmation() throws {
        for hash in [false, true] {
            let items = ["a", "b"].map {
                MediaItem(id: $0, fingerprint: hash ? nil : "same", visualHash: hash ? 0 : nil,
                          source: .personalLibrary, canDelete: true, version: "v1")
            }
            let groups = try MediaGrouping.groups(for: items)
            let grouped = try DeletionReview(groups: groups, selectedIDs: ["a", "b"],
                                             referenceDate: now, authorizationRevision: "scope")
            let group = try XCTUnwrap(groups.first)
            XCTAssertThrowsError(try review(group.items, ["a", "b"]))
            let list = try review([photo("a"), photo("b")], ["a", "b"])
            XCTAssertThrowsError(try grouped.validate(confirmedReview: list))
            XCTAssertThrowsError(try list.validate(confirmedReview: grouped))
            XCTAssertThrowsError(try list.confirmEntireGroup(group))
            let token = try grouped.confirmEntireGroup(group)
            XCTAssertThrowsError(try list.validate(confirmedReview: list, fullGroupConfirmations: [token]))
        }
    }
}
