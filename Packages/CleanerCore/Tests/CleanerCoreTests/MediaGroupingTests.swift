import CleanerCore
import Foundation
import XCTest

final class MediaGroupingTests: XCTestCase {
    func test_P0_PH_08_favoriteThenActualEditThenCaptureThenIDRegardlessOfInputOrder() throws {
        let earlier = Date(timeIntervalSince1970: 1_000)
        let later = Date(timeIntervalSince1970: 2_000)
        let items = [
            MediaItem(id: "b", fingerprint: "one", pixelCount: 100),
            MediaItem(id: "z", fingerprint: "one", isFavorite: true),
            MediaItem(id: "x", fingerprint: "one", isEdited: true, editDate: later),
            MediaItem(id: "y", fingerprint: "one", isEdited: true, editDate: earlier, creationDate: later),
            MediaItem(id: "v", fingerprint: "one", isEdited: true, editDate: earlier),
            MediaItem(id: "w", fingerprint: "one", isEdited: true),
            MediaItem(id: "c", fingerprint: "one", creationDate: later),
            MediaItem(id: "a", fingerprint: "one", creationDate: later),
            MediaItem(id: "d", fingerprint: "one", editDate: later, creationDate: earlier)
        ]
        let expected = ["z", "x", "y", "v", "w", "a", "c", "d", "b"]
        for shift in items.indices {
            let rotated = Array(items[shift...] + items[..<shift])
            for order in [rotated, Array(rotated.reversed())] {
                let groups = try MediaGrouping.groups(for: order)
                XCTAssertEqual(groups.map(\.recommendedID), ["z"])
                XCTAssertEqual(groups.map { $0.items.map(\.id) }, [expected])
            }
        }
    }

    func test_P0_GEN_03_similarPhotosStartUnselectedEvenWithIdenticalHashes() throws {
        let items = [MediaItem(id: "a", visualHash: 1), MediaItem(id: "b", visualHash: 1, isFavorite: true)]
        let group = try XCTUnwrap(MediaGrouping.groups(for: items).first)
        XCTAssertEqual(group.match, .similar)
        XCTAssertEqual(group.recommendedID, "b")
        XCTAssertTrue(group.initialSelection.isEmpty)
    }

    func test_P0_PH_08_EmptyOrPaddedFingerprintsAndSingletonsDoNotMatch() throws {
        let items = [
            MediaItem(id: "a"), MediaItem(id: "b"),
            MediaItem(id: "c", fingerprint: ""), MediaItem(id: "d", fingerprint: ""),
            MediaItem(id: "e", fingerprint: " \n"), MediaItem(id: "f", fingerprint: " \n"),
            MediaItem(id: "g", fingerprint: " key"), MediaItem(id: "h", fingerprint: "key")
        ]
        XCTAssertEqual(try MediaGrouping.groups(for: items), [])
        XCTAssertEqual(try MediaGrouping.groups(for: []), [])
    }

    func test_P0_PH_08_ExactMatchTakesPrecedenceAndKindsStaySeparate() throws {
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

    func test_P0_PH_08_VisualThresholdAndNoTransitiveChaining() throws {
        let items = [
            MediaItem(id: "a", visualHash: 0), MediaItem(id: "b", visualHash: 0x0f),
            MediaItem(id: "c", visualHash: 0x1f)
        ]
        let groups = try MediaGrouping.groups(for: items)
        XCTAssertEqual(groups.map { $0.items.map(\.id) }, [["a", "b"]])
        XCTAssertEqual(try MediaGrouping.groups(for: Array(items.reversed())), groups)
    }

    func test_P0_GEN_01_rejectsDuplicateAndAmbiguousIDsAcrossGroups() {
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
