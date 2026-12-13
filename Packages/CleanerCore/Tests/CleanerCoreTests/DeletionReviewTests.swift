import CleanerCore
import XCTest

final class DeletionReviewTests: XCTestCase {
    private func makeGroup(_ ids: [String] = ["a", "b", "c"]) throws -> MediaGroup {
        let items = ids.map { MediaItem(id: $0, fingerprint: "same") }
        return try XCTUnwrap(MediaGrouping.groups(for: items).first)
    }

    func testRefusesEmptyDuplicateAndUnknownSelections() throws {
        let group = try makeGroup()
        XCTAssertThrowsError(try DeletionReview(group: group, selectedIDs: [])) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .emptySelection)
        }
        XCTAssertThrowsError(try DeletionReview(group: group, selectedIDs: ["b", "b"])) {
            XCTAssertEqual($0 as? CandidateInputError, .duplicateID)
        }
        XCTAssertThrowsError(try DeletionReview(group: group, selectedIDs: ["d"])) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .unknownItem)
        }
    }

    func testProtectsRecommendedItemAndEntireGroup() throws {
        let group = try makeGroup()
        XCTAssertThrowsError(try DeletionReview(group: group, selectedIDs: ["a"])) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .includesRecommended)
        }
        XCTAssertThrowsError(try DeletionReview(group: group, selectedIDs: ["a", "b", "c"])) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .entireGroup)
        }
    }

    func testRequiresConfirmationOfTheSameSelection() throws {
        let group = try makeGroup()
        let current = try DeletionReview(group: group, selectedIDs: ["b"])
        let earlier = try DeletionReview(group: group, selectedIDs: ["c"])
        XCTAssertThrowsError(try current.validate(confirmedReview: nil)) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .missingConfirmation)
        }
        XCTAssertThrowsError(try current.validate(confirmedReview: earlier)) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .changedSinceConfirmation)
        }
    }

    func testGroupChangeInvalidatesConfirmationEvenForSameIDsSelected() throws {
        let before = try DeletionReview(group: makeGroup(), selectedIDs: ["b"])
        let after = try DeletionReview(group: makeGroup(["a", "b"]), selectedIDs: ["b"])
        XCTAssertThrowsError(try after.validate(confirmedReview: before)) {
            XCTAssertEqual($0 as? DeletionReview.Rejection, .changedSinceConfirmation)
        }
    }

    func testReorderingAloneDoesNotChangeConfirmation() throws {
        let before = try DeletionReview(group: makeGroup(), selectedIDs: ["c", "b"])
        let after = try DeletionReview(group: makeGroup(["c", "a", "b"]), selectedIDs: ["b", "c"])
        XCTAssertNoThrow(try after.validate(confirmedReview: before))
    }
}
