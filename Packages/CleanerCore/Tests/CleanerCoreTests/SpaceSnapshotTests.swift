import CleanerCore
import XCTest

final class SpaceSnapshotTests: XCTestCase {
    func test_P1_SB_02_observedSpaceCanIncreaseDecreaseOrStayUnchanged() throws {
        let before = try XCTUnwrap(SpaceSnapshot(totalBytes: 100, availableBytes: 60))
        let after = try XCTUnwrap(SpaceSnapshot(totalBytes: 100, availableBytes: 40))
        XCTAssertEqual(before.usedBytes, 40)
        XCTAssertEqual(after.availableDelta(since: before), -20)
        XCTAssertEqual(before.availableDelta(since: after), 20)
        XCTAssertEqual(before.availableDelta(since: before), 0)
    }

    func test_P0_SB_01_rejectsInvalidOrIncomparableMeasurements() throws {
        XCTAssertNil(SpaceSnapshot(totalBytes: 0, availableBytes: 0))
        XCTAssertNil(SpaceSnapshot(totalBytes: -1, availableBytes: 0))
        XCTAssertNil(SpaceSnapshot(totalBytes: 10, availableBytes: -1))
        XCTAssertNil(SpaceSnapshot(totalBytes: 10, availableBytes: 11))
        let a = try XCTUnwrap(SpaceSnapshot(totalBytes: 10, availableBytes: 0))
        let b = try XCTUnwrap(SpaceSnapshot(totalBytes: 20, availableBytes: 5))
        XCTAssertNil(b.availableDelta(since: a))
    }

    func test_P0_SB_01_endpointsWithoutOverflow() throws {
        let full = try XCTUnwrap(SpaceSnapshot(totalBytes: .max, availableBytes: 0))
        let empty = try XCTUnwrap(SpaceSnapshot(totalBytes: .max, availableBytes: .max))
        XCTAssertEqual(empty.availableDelta(since: full), Int64.max)
        XCTAssertEqual(full.availableDelta(since: empty), -Int64.max)
    }
}
