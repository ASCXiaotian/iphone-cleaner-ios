import CleanerCore
import Foundation
import XCTest

final class PhotoSafetyTests: XCTestCase {
    private let operation = UUID()
    private let date = Date(timeIntervalSince1970: 1_000_000)

    private func item(_ id: String, _ bytes: UInt64? = nil, location: MediaItem.Location = .local,
                      date: Date? = nil, vision: Bool = false, favorite: Bool = false) -> MediaItem {
        MediaItem(id: id, isFavorite: favorite, creationDate: date, source: .unclassifiedLibrary,
                  canDelete: true, version: "one", sizeBytes: bytes, location: location, visionCandidate: vision)
    }

    private func review(_ items: [MediaItem], selected: [String]? = nil,
                        scope: String = "limited") throws -> DeletionReview {
        try DeletionReview(list: .screenshots, items: items, selectedIDs: selected ?? items.map(\.id),
                           referenceDate: date, authorizationRevision: scope)
    }

    func test_P0_PH_04_integerParsingAndCompleteOriginalsOnly() {
        for invalid: NSNumber? in [nil, true, false, -1, NSNumber(value: UInt64.max),
                                  NSNumber(value: Double.infinity), 1.5] {
            XCTAssertNil(PhotoFacts.bytes(invalid))
        }
        XCTAssertEqual(PhotoFacts.bytes(0), 0)
        XCTAssertEqual(PhotoFacts.bytes(1), 1)
        XCTAssertEqual(PhotoFacts.bytes(NSNumber(value: Int64.max)), UInt64(Int64.max))
        XCTAssertEqual(PhotoFacts.originals([.derivative, .video], video: true, live: false), [1])
        XCTAssertEqual(PhotoFacts.originals([.alternate, .derivative, .photo, .paired],
                                            video: false, live: true), [0, 2, 3])
        for parts: [PhotoFacts.Resource] in [[], [.photo], [.paired], [.video], [.photo, .photo, .paired],
                                             [.photo, .unsupported, .paired]] {
            XCTAssertNil(PhotoFacts.originals(parts, video: false, live: true))
        }
        XCTAssertNil(PhotoFacts.originals([.video], video: true, live: true))
        XCTAssertNil(PhotoFacts.total([]))
        XCTAssertNil(PhotoFacts.total([0, nil]))
        XCTAssertNil(PhotoFacts.total([UInt64.max, 1]))
        XCTAssertEqual(PhotoFacts.total([0, 4, 5]), 9)
    }

    func test_P0_PH_04_orderDistinguishesZeroAndUnknownAtExtremes() throws {
        let items = [item("d"), item("b", 0, date: date), item("a", .max), item("c", 0),
                     item("e", date: date.addingTimeInterval(1))]
        XCTAssertEqual(items.sorted(by: PhotoFacts.larger).map(\.id), ["a", "b", "c", "e", "d"])
        XCTAssertEqual(items.reversed().sorted(by: PhotoFacts.newer).map(\.id), ["e", "b", "a", "c", "d"])
        XCTAssertFalse(PhotoFacts.larger(items[0], items[1]))
        XCTAssertFalse(PhotoFacts.newer(items[0], items[1]))
        XCTAssertThrowsError(try PhotoEstimate([item("a", .max), item("b", 1)]))
    }

    func test_P0_PH_05_localCloudUnknownAndBatchThresholds() throws {
        XCTAssertEqual(PhotoFacts.location(hasOriginal: false, inCloud: false, error: nil), .unknown)
        XCTAssertEqual(PhotoFacts.location(hasOriginal: false, inCloud: true, error: .cancelled), .unknown)
        XCTAssertEqual(PhotoFacts.location(hasOriginal: true, inCloud: true, error: .other), .unknown)
        XCTAssertEqual(PhotoFacts.location(hasOriginal: true, inCloud: false, error: nil), .local)
        XCTAssertEqual(PhotoFacts.location(hasOriginal: false, inCloud: true, error: nil), .cloud)
        XCTAssertEqual(PhotoFacts.location(hasOriginal: false, inCloud: false, error: .networkRequired), .cloud)
        let items = [item("cloud", 600_000_000, location: .cloud), item("local", 0),
                     item("unknown", 1_000_000_000, location: .unknown), item("nil")]
        let summary = try review(items).summary
        XCTAssertEqual(summary.knownBytes, 1_600_000_000)
        XCTAssertEqual(summary.estimate.localBytes, 0)
        XCTAssertEqual(summary.estimate.cloudCount, 1)
        XCTAssertEqual(summary.estimate.uncertainCount, 1)
        XCTAssertEqual(summary.estimate.localCount, 2)
        XCTAssertEqual(summary.unknownSizeCount, 1)
        XCTAssertFalse(summary.needsBatchConfirmation)
        XCTAssertNil(try review([items[0]]).summary.estimate.localBytes)
        XCTAssertFalse(try review([item("a", 499_999_999)]).summary.needsBatchConfirmation)
        XCTAssertTrue(try review([item("a", 500_000_000)]).summary.needsBatchConfirmation)
        XCTAssertFalse(try review((0..<19).map { item(String($0)) }).summary.needsBatchConfirmation)
        XCTAssertTrue(try review((0..<20).map { item(String($0)) }).summary.needsBatchConfirmation)
    }

    func test_P0_PH_03_PH_06_PH_09_confirmationAndCompletionWarnings() {
        for phrase in ["最近删除", "约 30 天", "仍可能占用空间", "能否恢复取决于系统", "不提供永久删除", "不会清空"] {
            XCTAssertTrue(PhotoNotice.destination.contains(phrase))
        }
        XCTAssertTrue(PhotoNotice.limited.contains("当前仅统计已授权部分照片"))
        for phrase in ["整个资源", "实况照片", "连拍", "编辑历史"] {
            XCTAssertTrue(PhotoNotice.wholeAsset.contains(phrase))
        }
    }

    func test_P0_PH_07_legalUnclassifiedLibraryGetsProtectionWithoutPretendingPersonal() throws {
        let summary = try review([item("a", date: date, favorite: true), item("b"), item("c")],
                                 selected: ["a", "b"]).summary
        XCTAssertEqual(summary.unclassifiedCount, 2)
        XCTAssertEqual(summary.protectedCount, 2)
        XCTAssertEqual(summary.recentCount, 1)
        XCTAssertEqual(summary.favoriteCount, 1)
        XCTAssertNil(summary.knownBytes)
    }

    func test_P0_PH_08_revisionOneDistancesAreBoundedNonTransitiveAndStable() throws {
        let items = ["d", "c", "a", "b"].map { item($0, vision: true, favorite: $0 == "b") }
        func measure(_ left: String, _ right: String) -> Float? {
            if left == "d" { return nil }
            return left == "c" && right == "a" ? 5.01 : 5
        }
        let result = try MediaGrouping.visionGroups(items, distance: measure)
        XCTAssertEqual(result, try MediaGrouping.visionGroups(items.reversed(), distance: measure))
        XCTAssertEqual(result.map(\.recommendedID), ["b"])
        XCTAssertEqual(result[0].items.map(\.id), ["b", "a"])
        for invalid: Float in [-1, .infinity, .nan, 5.01] {
            XCTAssertTrue(try MediaGrouping.visionGroups(items) { _, _ in invalid }.isEmpty)
        }
        XCTAssertEqual(try MediaGrouping.visionGroups(items) { _, _ in 0 }.first?.items.count, 4)
        XCTAssertTrue(try MediaGrouping.visionGroups([items[0]]) { _, _ in 0 }.isEmpty)
        XCTAssertThrowsError(try MediaGrouping.visionGroups([item("a")]) { _, _ in 0 })
        XCTAssertThrowsError(try MediaGrouping.visionGroups(items + items) { _, _ in 0 })
        let many = (0...MediaGrouping.visionBatchLimit).map { item(String($0), vision: true) }
        XCTAssertThrowsError(try MediaGrouping.visionGroups(many) { _, _ in 0 })
        XCTAssertThrowsError(try review(result[0].items))
        let plan = try DeletionReview(groups: result, selectedIDs: ["a", "b"],
                                      referenceDate: date, authorizationRevision: "valid")
        XCTAssertThrowsError(try PhotoCommit(id: operation, confirmed: plan, groups: [], visibleIDs: ["a", "b"], batchConfirmed: true))
        _ = try PhotoCommit(id: operation, confirmed: plan, groups: [plan.confirmEntireGroup(result[0])],
                            visibleIDs: ["a", "b"], batchConfirmed: false)
    }

    func test_P0_PH_06_D_01_sameCountReplacementRevocationAndUnselectedChangesSubmitNothing() throws {
        let visible: Set<String> = ["a", "b", "elsewhere"]
        let original = [item("a"), item("b")]
        let plan = try review(original, selected: ["a"])
        var calls = 0
        for (current, scope, writable, ids) in [
            (plan, Set(["a", "b", "different"]), true, ["a"]),
            (plan, visible, false, ["a"]),
            (plan, visible, true, ["b"]),
            (plan, visible, true, ["a", "a"]),
            (try review(original, selected: ["a"], scope: "full"), visible, true, ["a"]),
            (try review([item("a"), item("b", 1)], selected: ["a"]), visible, true, ["a"]),
            (try review(original, selected: ["b"]), visible, true, ["b"])
        ] {
            var gate = try PhotoCommit(id: operation, confirmed: plan, groups: [], visibleIDs: visible, batchConfirmed: false)
            XCTAssertThrowsError(try gate.submit(current: current, visibleIDs: scope, writable: writable,
                                                targetIDs: ids) { calls += 1 })
            XCTAssertFalse(gate.consumeCompletion(id: operation))
        }
        var stale = try PhotoCommit(id: operation, confirmed: plan, groups: [], visibleIDs: visible, batchConfirmed: false)
        stale.invalidate()
        XCTAssertThrowsError(try stale.submit(current: plan, visibleIDs: visible, writable: true,
                                             targetIDs: ["a"]) { calls += 1 })
        XCTAssertEqual(calls, 0)
    }

    func test_P0_PH_02_requiresBatchAndVisibleTargets() throws {
        let plan = try review([item("a", 500_000_000)])
        XCTAssertThrowsError(try PhotoCommit(id: operation, confirmed: plan, groups: [], visibleIDs: ["a"], batchConfirmed: false))
        XCTAssertThrowsError(try PhotoCommit(id: operation, confirmed: plan, groups: [], visibleIDs: [], batchConfirmed: true))
    }

    func test_P0_PH_01_GEN_07_systemDenialDuplicateTapsAndEitherCallbackOrder() throws {
        let plan = try review([item("a")])
        for status: PhotoLog.Status in [.cancelled, .failed, .moved] {
            for callbackFirst in [true, false] {
                var gate = try PhotoCommit(id: operation, confirmed: plan, groups: [], visibleIDs: ["a"], batchConfirmed: true)
                var submissions = 0, records = 0
                var selected = plan.selectedIDs
                try gate.submit(current: plan, visibleIDs: ["a"], writable: true, targetIDs: ["a"]) { submissions += 1 }
                XCTAssertThrowsError(try gate.submit(current: plan, visibleIDs: ["a"], writable: true,
                                                     targetIDs: ["a"]) { submissions += 1 })
                XCTAssertFalse(gate.consumeCompletion(id: UUID()))
                if !callbackFirst { gate.invalidate() }
                for _ in 0..<2 where gate.consumeCompletion(id: operation) {
                    if status == .moved { records += 1; selected.removeAll() }
                }
                if callbackFirst { gate.invalidate() }
                XCTAssertEqual(submissions, 1)
                XCTAssertEqual(records, status == .moved ? 1 : 0)
                XCTAssertEqual(selected, status == .moved ? [] : ["a"])
            }
        }
    }
}
