import CleanerCore
import Foundation
import XCTest

final class DeletionReviewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ id: String, group: String = "first", favorite: Bool = false,
                      created: Date? = nil, source: MediaItem.Source = .personalLibrary,
                      canDelete: Bool = true, version: String? = "v1", bytes: UInt64? = nil) -> MediaItem {
        MediaItem(id: id, fingerprint: group, isFavorite: favorite, creationDate: created,
                  source: source, canDelete: canDelete, version: version, sizeBytes: bytes)
    }

    private func review(_ items: [MediaItem], _ ids: [String], scope: String = "scope1",
                        date: Date? = nil) throws -> DeletionReview {
        try DeletionReview(groups: MediaGrouping.groups(for: items), selectedIDs: ids,
                           referenceDate: date ?? now, authorizationRevision: scope)
    }

    func test_P0_GEN_01_rejectsEmptyDuplicateAndUnknownSelections() {
        let items = [item("a"), item("b")]
        XCTAssertThrowsError(try review(items, [])) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .emptySelection)
        }
        XCTAssertThrowsError(try review(items, ["a", "a"])) {
            XCTAssertEqual($0 as? CandidateInputError, .duplicateID)
        }
        XCTAssertThrowsError(try review(items, ["missing"])) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .unknownItem)
        }
        XCTAssertThrowsError(try review(items, ["a"], scope: ""))
    }

    func test_P0_GEN_01_duplicateAcrossIndependentlyScannedGroupsFailsBeforeDeduplication() throws {
        let first = try MediaGrouping.groups(for: [item("a"), item("b")])
        let second = try MediaGrouping.groups(for: [item("b", group: "two"), item("c", group: "two")])
        XCTAssertThrowsError(try DeletionReview(groups: first + second, selectedIDs: ["a", "c"],
                                               referenceDate: now, authorizationRevision: "scope")) {
            XCTAssertEqual($0 as? CandidateInputError, .duplicateID)
        }
    }

    func test_P0_GEN_01_sameCountDifferentSelectionAndChangedCandidatesInvalidateConfirmation() throws {
        let items = [item("a"), item("b"), item("c")]
        let before = try review(items, ["b"])
        let changed = [
            try review(items, ["c"]),
            try review([item("a"), item("b"), item("d")], ["b"]),
            try review([item("a", favorite: true), item("b"), item("c")], ["b"]),
            try review([item("a"), item("b", version: "v2"), item("c")], ["b"]),
            try review(items, ["b"], scope: "scope2"),
            try review(items, ["b"], date: now.addingTimeInterval(1))
        ]
        for current in changed {
            XCTAssertThrowsError(try current.validate(confirmedReview: before)) {
                XCTAssertEqual($0 as? DeletionReview.Rejection, .changedSinceConfirmation)
            }
        }
    }

    func test_P0_GEN_05_interruptionDiscardsConfirmationAndPreservesSelection() throws {
        let before = try review([item("a"), item("b")], ["b"])
        XCTAssertThrowsError(try before.validate(confirmedReview: nil)) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .missingConfirmation)
        }
        XCTAssertEqual(before.selectedIDs, ["b"])
    }

    func test_P0_GEN_02_onlySelectedItemsCountAndOverlappingProtectionsCountOnce() throws {
        let items = [
            item("a", favorite: true, created: now, source: .sharedLibrary, bytes: 25),
            item("b", favorite: true, created: now, source: .sharedLibrary, bytes: 100),
            item("c"), item("d", source: .sharedLibrary, bytes: 30)
        ]
        let summary = try review(items, ["a", "c", "d"]).summary
        XCTAssertEqual(summary.selectedCount, 3)
        XCTAssertEqual(summary.favoriteCount, 1)
        XCTAssertEqual(summary.sharedLibraryCount, 2)
        XCTAssertEqual(summary.recentCount, 1)
        XCTAssertEqual(summary.protectedCount, 2)
        XCTAssertEqual(summary.knownBytes, 55)
        XCTAssertEqual(summary.unknownSizeCount, 1)
        XCTAssertTrue(summary.fullGroups.isEmpty)
    }

    func test_P0_GEN_03_recentIncludesBothEndpointsButNotFutureOrMissingDates() throws {
        let week: TimeInterval = 7 * 24 * 60 * 60
        let items = [
            item("a", created: now.addingTimeInterval(-week)), item("b", created: now),
            item("c", created: now.addingTimeInterval(-week - 1)),
            item("d", created: now.addingTimeInterval(1)), item("e")
        ]
        XCTAssertEqual(try review(items, ["a", "b"]).summary.recentCount, 2)
        XCTAssertEqual(try review(items, ["c", "d", "e"]).summary.protectedCount, 0)
    }

    func test_P0_PH_04_unknownSizeIsNotZeroAndOverflowBlocksReview() throws {
        let items = [item("a"), item("b", bytes: .max), item("c", bytes: 1)]
        XCTAssertNil(try review(items, ["a"]).summary.knownBytes)
        XCTAssertThrowsError(try review(items, ["b", "c"])) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .sizeOverflow)
        }
    }

    func test_P0_PH_07_rejectsSharedAlbumUnknownSourceMissingVersionAndNondeletable() {
        for blocked in [item("a", source: .sharedAlbum), item("a", source: .unknown),
                        item("a", canDelete: false), item("a", version: nil), item("a", version: " ")] {
            XCTAssertThrowsError(try review([blocked, item("b")], ["a"])) {
                XCTAssertEqual($0 as? DeletionReview.Rejection, .ineligibleItem)
            }
        }
    }

    func test_P0_GEN_06_aggregateLimitAllows499Plus1Rejects499Plus2() throws {
        let first = (0..<500).map { item("p\($0)") }
        let second = ["x", "y", "z"].map { item($0, group: "second") }
        let ids = first.dropLast().map(\.id)
        let accepted = try review(first + second, ids + ["x"])
        XCTAssertEqual(accepted.summary.selectedCount, 500)
        XCTAssertNoThrow(try accepted.validate(confirmedReview: accepted))
        XCTAssertThrowsError(try review(first + second, ids + ["x", "y"])) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .batchTooLarge)
        }
    }

    func test_P0_PH_08_canManuallyChooseRecommendedItemIfAnotherRemains() throws {
        let current = try review([item("a", favorite: true), item("b")], ["a"])
        let group = try XCTUnwrap(current.groups.first)
        XCTAssertEqual(group.recommendedID, "a")
        XCTAssertTrue(group.initialSelection.isEmpty)
        XCTAssertNoThrow(try current.validate(confirmedReview: current))
        XCTAssertThrowsError(try current.confirmEntireGroup(group))
    }

    func test_P0_PH_08_requiresSeparateConfirmationForEveryFullGroupRegardlessOfOrder() throws {
        let items = [item("a"), item("b"), item("x", group: "two"), item("y", group: "two")]
        let before = try review(items, ["a", "b", "x", "y"])
        let groups = before.summary.fullGroups
        XCTAssertEqual(groups.map(\.recommendedID), ["a", "x"])
        let approvals = try groups.map { try before.confirmEntireGroup($0) }
        let current = try DeletionReview(groups: Array(groups.reversed()), selectedIDs: ["y", "x", "b", "a"],
                                         referenceDate: now, authorizationRevision: "scope1")
        XCTAssertThrowsError(try current.validate(confirmedReview: before)) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .invalidFullGroupConfirmation)
        }
        let one = try XCTUnwrap(approvals.first)
        XCTAssertThrowsError(try current.validate(confirmedReview: before, fullGroupConfirmations: [one]))
        XCTAssertThrowsError(try current.validate(confirmedReview: before, fullGroupConfirmations: [one, one]))
        XCTAssertThrowsError(try current.validate(confirmedReview: nil, fullGroupConfirmations: approvals))
        XCTAssertNoThrow(try current.validate(confirmedReview: before, fullGroupConfirmations: approvals))
    }

    func test_P0_PH_08_addingAnotherFullGroupExpiresEvenTheFirstAcknowledgement() throws {
        let items = [item("a"), item("b"), item("x", group: "two"), item("y", group: "two")]
        let before = try review(items, ["a", "b", "x"])
        let old = try before.confirmEntireGroup(XCTUnwrap(before.summary.fullGroups.first))
        XCTAssertNoThrow(try before.validate(confirmedReview: before, fullGroupConfirmations: [old]))
        let after = try review(items, ["a", "b", "x", "y"])
        let new = try after.confirmEntireGroup(XCTUnwrap(after.summary.fullGroups.last))
        XCTAssertThrowsError(try after.validate(confirmedReview: before, fullGroupConfirmations: [old]))
        XCTAssertThrowsError(try after.validate(confirmedReview: after, fullGroupConfirmations: [old, new]))
    }
}
