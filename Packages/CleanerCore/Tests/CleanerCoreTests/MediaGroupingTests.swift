import CleanerCore
import XCTest

final class MediaGroupingTests: XCTestCase {
    func testRecommendationPrefersFavoriteThenResolutionThenStableID() throws {
        let items = [
            MediaItem(id: "b", fingerprint: "one", pixelCount: 100),
            MediaItem(id: "z", fingerprint: "one", isFavorite: true),
            MediaItem(id: "c", fingerprint: "two", pixelCount: 8),
            MediaItem(id: "a", fingerprint: "two", pixelCount: 8),
            MediaItem(id: "d", fingerprint: "two", pixelCount: 7)
        ]
        let groups = try MediaGrouping.groups(for: items)
        XCTAssertEqual(groups.map(\.recommendedID), ["a", "z"])
        XCTAssertEqual(groups.map { $0.items.map(\.id) }, [["a", "c", "d"], ["z", "b"]])
        XCTAssertEqual(try MediaGrouping.groups(for: Array(items.reversed())), groups)
    }

    func testEmptyOrPaddedFingerprintsAndSingletonsDoNotMatch() throws {
        let items = [
            MediaItem(id: "a"), MediaItem(id: "b"),
            MediaItem(id: "c", fingerprint: ""), MediaItem(id: "d", fingerprint: ""),
            MediaItem(id: "e", fingerprint: " \n"), MediaItem(id: "f", fingerprint: " \n"),
            MediaItem(id: "g", fingerprint: " key"), MediaItem(id: "h", fingerprint: "key")
        ]
        XCTAssertEqual(try MediaGrouping.groups(for: items), [])
        XCTAssertEqual(try MediaGrouping.groups(for: []), [])
    }

    func testExactMatchTakesPrecedenceAndKindsStaySeparate() throws {
        let items = [
            MediaItem(id: "a", fingerprint: "same", visualHash: 1),
            MediaItem(id: "b", fingerprint: "same", visualHash: 1),
            MediaItem(id: "c", kind: .video, fingerprint: "same", visualHash: 1),
            MediaItem(id: "d", visualHash: 1), MediaItem(id: "e", visualHash: 3)
        ]
        let groups = try MediaGrouping.groups(for: items)
        XCTAssertEqual(groups.map(\.match), [.duplicate, .similar])
        XCTAssertEqual(groups.map { $0.items.map(\.id) }, [["a", "b"], ["d", "e"]])
    }

    func testVisualThresholdAndNoTransitiveChaining() throws {
        let items = [
            MediaItem(id: "a", visualHash: 0), MediaItem(id: "b", visualHash: 0x0f),
            MediaItem(id: "c", visualHash: 0x1f)
        ]
        let groups = try MediaGrouping.groups(for: items)
        XCTAssertEqual(groups.map { $0.items.map(\.id) }, [["a", "b"]])
        XCTAssertEqual(try MediaGrouping.groups(for: Array(items.reversed())), groups)
    }

    func testRejectsDuplicateAndAmbiguousIDsAcrossGroups() {
        XCTAssertThrowsError(try MediaGrouping.groups(for: [
            MediaItem(id: "a", fingerprint: "x"), MediaItem(id: "a", fingerprint: "y")
        ])) { XCTAssertEqual($0 as? CandidateInputError, .duplicateID) }
        for id in ["", "  ", "a "] {
            XCTAssertThrowsError(try MediaGrouping.groups(for: [MediaItem(id: id)])) {
                XCTAssertEqual($0 as? CandidateInputError, .invalidID)
            }
        }
    }
}
