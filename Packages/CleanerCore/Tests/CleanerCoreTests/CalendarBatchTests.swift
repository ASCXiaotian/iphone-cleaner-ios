import CleanerCore
import Foundation
import XCTest

final class CalendarBatchTests: XCTestCase {
    private typealias F = CalendarFixture
    private enum Fault: Error { case denied, offline }

    private final class Store: CalendarBatchStore {
        var access = F.access
        var inForeground = true
        var current: CalendarReview
        var afterExport: CalendarReview?
        var afterStaging: CalendarReview?
        var calls = [String]()
        var pending = ["previous"]
        var committed = [[String]]()
        var presence = [String: CalendarBatch.Presence]()
        var failAt: String?
        var corrupt: CalendarSnapshot.Format?
        var replacedDuringStaging: CalendarSnapshot.Format?
        var revokeAfter: String?
        var readFailureID: String?
        var snapshots = [CalendarSnapshot.Format: Data]()
        var loggedBatch: UUID?
        var loggedIDs = [String]()

        init(_ current: CalendarReview) { self.current = current }

        func step(_ name: String) throws {
            calls.append(name)
            if name == revokeAfter {
                access = CalendarAccess(iOSMajor: 17, status: .writeOnly, revision: "other")
            }
            if name == failAt { throw Fault.denied }
        }

        func reset() {
            calls.append("reset")
            pending.removeAll()
        }

        func reloadReview() throws -> CalendarReview {
            XCTAssertTrue(pending.isEmpty)
            try step("reload")
            return current
        }

        func recordIntent(batchID: UUID, removals: [CalendarReview.Removal], affectedIDs: [String]) throws {
            try step("intent")
            XCTAssertEqual(current.removals, removals)
            loggedBatch = batchID
            loggedIDs = affectedIDs
        }

        func write(_ data: Data, format: CalendarSnapshot.Format, batchID: UUID) throws {
            try step("write \(format)")
            XCTAssertEqual(batchID, loggedBatch)
            snapshots[format] = data
        }

        func readBack(_ format: CalendarSnapshot.Format, batchID: UUID) throws -> Data {
            try step("read \(format)")
            XCTAssertEqual(batchID, loggedBatch)
            if let afterExport { current = afterExport }
            var data = try XCTUnwrap(snapshots[format])
            if format == corrupt { data[0] ^= 1 }
            return data
        }

        func recordVerifiedFiles(_ snapshot: CalendarSnapshot, batchID: UUID) throws {
            XCTAssertEqual(batchID, loggedBatch)
            XCTAssertEqual(snapshot.json, snapshots[.json])
            XCTAssertEqual(snapshot.ics, snapshots[.ics])
            try step("bind")
        }

        func stage(_ removal: CalendarReview.Removal) throws {
            XCTAssertTrue(current.removals.contains(removal))
            pending.append(removal.id)
            if let format = replacedDuringStaging { snapshots[format] = Data("替换".utf8) }
            try step("stage \(removal.id)")
        }

        func reviewBeforeCommit() throws -> CalendarReview {
            try step("validate")
            return afterStaging ?? current
        }

        func commit() throws {
            try step("commit")
            committed.append(pending)
            pending.removeAll()
        }

        func refetch(id: String) throws -> CalendarBatch.Presence {
            XCTAssertTrue(pending.isEmpty)
            try step("refetch \(id)")
            if id == readFailureID { throw Fault.offline }
            return presence[id] ?? (committed.last?.contains(id) == true ? .absent : .present)
        }

        func recordResult(_ report: CalendarBatch.Report) throws {
            XCTAssertEqual(loggedBatch, report.batchID)
            XCTAssertEqual(loggedIDs, report.affectedIDs)
            try step("result")
        }
    }

    private func run(_ store: Store, cancelAfter: String? = nil) throws -> CalendarBatch.Report {
        let batch = try CalendarBatch(id: UUID(), confirmed: store.current)
        return try batch.run(in: store) { store.calls.last == cancelAfter }
    }

    func test_P0_CA_01_eitherWrongReadBackImmediatelyStopsBeforeStaging() throws {
        for format in [CalendarSnapshot.Format.json, .ics] {
            let store = Store(try F.review([F.event("a")]))
            store.corrupt = format
            let result = try run(store)
            XCTAssertEqual(result.failure as? CalendarSnapshot.Failure, .mismatch(format))
            XCTAssertFalse(store.calls.contains("stage a"))
            XCTAssertEqual(store.calls.contains("read ics"), format == .ics)
            XCTAssertEqual(store.calls.suffix(3), ["reset", "refetch a", "result"])
            XCTAssertTrue(store.committed.isEmpty)
        }
    }

    func test_P0_CA_01_eitherExportOrReadFailureStopsWithoutRetry() throws {
        for step in ["write json", "write ics", "read json", "read ics", "bind"] {
            let store = Store(try F.review([F.event("a")]))
            store.failAt = step
            let result = try run(store)
            XCTAssertEqual(result.failure as? Fault, .denied)
            XCTAssertEqual(store.calls.suffix(4), [step, "reset", "refetch a", "result"])
            XCTAssertFalse(store.calls.contains("stage a"))
        }
    }

    func test_P0_CA_01_A_01_unsupportedAlarmNeverStagesOrCreatesSuccess() throws {
        let store = Store(try F.review([F.event("a", alarms: [.unsupported])]))
        let report = try run(store)
        XCTAssertEqual(report.failure as? CalendarSnapshot.Failure, .unrepresentableEvent)
        XCTAssertEqual(report.states, [.pending])
        XCTAssertEqual(store.calls, ["reset", "reload", "intent", "reset", "refetch a", "result"])
    }

    func test_P0_CA_01_A_01_eitherBackupReplacedDuringStagingResetsAndBlocksCommit() throws {
        for format in [CalendarSnapshot.Format.json, .ics] {
            let store = Store(try F.review([F.event("a"), F.event("b")]))
            store.replacedDuringStaging = format
            let result = try run(store)
            XCTAssertEqual(result.failure as? CalendarSnapshot.Failure, .mismatch(format))
            XCTAssertEqual(result.submission, .notSubmitted)
            XCTAssertEqual(result.states, [.failed, .failed])
            XCTAssertEqual(store.calls.filter { $0 == "read \(format)" }.count, 2)
            XCTAssertEqual(store.calls.suffix(4), ["reset", "refetch a", "refetch b", "result"])
            XCTAssertFalse(store.calls.contains("validate"))
            XCTAssertFalse(store.calls.contains("commit"))
            XCTAssertTrue(store.pending.isEmpty)
        }
    }

    func test_P0_CA_04_backupsCoverEveryOccurrenceButFutureSpanStagesOnlyOnce() throws {
        let review = try F.review([F.event("a", series: F.series), F.event("b", offset: 3600, series: F.series)],
                                  future: ["a"])
        let store = Store(review)
        let batch = try CalendarBatch(id: UUID(), confirmed: review, futureConfirmation: review.confirmFutureEvents())
        let result = try batch.run(in: store) { false }
        XCTAssertEqual(result.submission, .committed)
        XCTAssertEqual(store.committed, [["a"]])
        XCTAssertEqual(store.loggedIDs, ["a", "b"])
        let json = try XCTUnwrap(store.snapshots[.json])
        XCTAssertEqual(try JSONDecoder().decode(CalendarSnapshot.Archive.self, from: json).events, review.selected)
        let text = String(decoding: try XCTUnwrap(store.snapshots[.ics]), as: UTF8.self)
        XCTAssertEqual(text.components(separatedBy: "BEGIN:VEVENT").count, 3)
    }

    func test_P0_CA_05_accessLossStopsBeforeReadOrCommitAndDoesNotInferAbsence() throws {
        for point in ["reset", "stage a", "stage b"] {
            let store = Store(try F.review([F.event("a"), F.event("b")]))
            if point == "reset" {
                store.access = CalendarAccess(iOSMajor: 17, status: .writeOnly, revision: "scope")
            } else {
                store.revokeAfter = point
            }
            let result = try run(store)
            XCTAssertEqual(result.failure as? CalendarReview.Rejection, .accessDenied)
            XCTAssertEqual(result.afterReset, ["a": .unknown, "b": .unknown])
            XCTAssertEqual(result.refetchErrors.count, 2)
            XCTAssertFalse(store.calls.contains("refetch a"))
            XCTAssertFalse(store.calls.contains("commit"))
            if point == "reset" { XCTAssertFalse(store.calls.contains("reload")) }
        }
    }

    func test_P0_CA_06_oneCleanBatchOneCommitAndNoReplayOrLateCancellation() throws {
        let review = try F.review([F.event("b"), F.event("a")])
        let store = Store(review)
        let batch = try CalendarBatch(id: UUID(), confirmed: review)
        let report = try batch.run(in: store) { store.calls.contains("commit") }
        XCTAssertEqual(report.submission, .committed)
        XCTAssertEqual(report.afterReset, ["a": .absent, "b": .absent])
        XCTAssertEqual(report.states, [.completed, .completed])
        XCTAssertEqual(store.calls, ["reset", "reload", "intent", "write json", "write ics", "read json",
                                     "read ics", "bind", "reload", "stage a", "stage b", "read json", "read ics",
                                     "validate", "commit", "reset",
                                     "refetch a", "refetch b", "result"])
        XCTAssertThrowsError(try batch.run(in: store) { false }) {
            XCTAssertEqual($0 as? CalendarBatch.Failure, .alreadyUsed)
        }
        store.current = try F.review([F.event("c")])
        store.failAt = "stage c"
        XCTAssertEqual(try run(store).submission, .notSubmitted)
        XCTAssertEqual(store.committed, [["a", "b"]])
    }

    func test_P0_CA_06_cancelAtStartMidBatchOrBeforeCommitResetsAndRefetchesAll() throws {
        for step in ["reset", "read ics", "stage a", "stage b", "validate"] {
            let store = Store(try F.review([F.event("a"), F.event("b")]))
            let result = try run(store, cancelAfter: step)
            XCTAssertEqual(result.failure as? CalendarBatch.Failure, .cancelled)
            XCTAssertEqual(result.affectedIDs, ["a", "b"])
            XCTAssertEqual(result.afterReset, ["a": .present, "b": .present])
            XCTAssertTrue(store.pending.isEmpty)
            XCTAssertFalse(store.calls.contains("commit"))
            XCTAssertEqual(store.calls.filter { $0 == "reset" }.count, 2)
            if step == "stage a" { XCTAssertFalse(store.calls.contains("stage b")) }
        }
    }

    func test_P0_CA_06_stageFailureDiscardsPendingAndDoesNotLeakIntoNextBatch() throws {
        let store = Store(try F.review([F.event("a"), F.event("b"), F.event("c")]))
        store.failAt = "stage b"
        let result = try run(store)
        XCTAssertEqual(result.failure as? Fault, .denied)
        XCTAssertEqual(store.calls.suffix(6), ["stage b", "reset", "refetch a", "refetch b", "refetch c", "result"])
        XCTAssertEqual(result.states, [.failed, .failed, .pending])
        XCTAssertFalse(store.calls.contains("commit"))
        store.current = try F.review([F.event("d")])
        XCTAssertEqual(try run(store).submission, .committed)
        XCTAssertEqual(store.committed, [["d"]])
    }

    func test_P0_CA_06_commitFailureReportsMixedRealityAndOriginalErrorEvenIfRefetchFails() throws {
        let store = Store(try F.review([F.event("a"), F.event("b"), F.event("c")]))
        store.failAt = "commit"
        store.presence["a"] = .absent
        store.readFailureID = "b"
        let result = try run(store)
        XCTAssertEqual(result.submission, .unknown)
        XCTAssertEqual(result.failure as? Fault, .denied)
        XCTAssertEqual(result.refetchErrors["b"] as? Fault, .offline)
        XCTAssertEqual(result.afterReset, ["a": .absent, "b": .unknown, "c": .present])
        XCTAssertEqual(result.states, [.unknown, .unknown, .failed])
        XCTAssertEqual(store.calls.suffix(6), ["commit", "reset", "refetch a", "refetch b", "refetch c", "result"])
    }

    func test_P0_GEN_01_revalidatesVersionsSelectionScopeAndMembershipAfterBackup() throws {
        let original = try F.scan([F.event("a"), F.event("b")])
        let review = try CalendarReview(scan: original, selectedIDs: ["a"])
        let changed = try F.scan([F.event("a"), F.event("b")],
                                 access: CalendarAccess(iOSMajor: 17, status: .fullAccess, revision: "new"))
        for replacement in [
            try CalendarReview(scan: F.scan([F.event("a", version: "2"), F.event("b")]), selectedIDs: ["a"]),
            try CalendarReview(scan: original, selectedIDs: ["b"]),
            try CalendarReview(scan: changed, selectedIDs: ["a"]),
            try F.review([F.event("a")])
        ] {
            let store = Store(review)
            store.afterExport = replacement
            let result = try run(store)
            XCTAssertEqual(result.failure as? CalendarReview.Rejection, .changedSinceConfirmation)
            XCTAssertFalse(store.calls.contains("stage a"))
            XCTAssertTrue(store.committed.isEmpty)
        }
    }

    func test_P0_GEN_05_noWritesIfIntentFailsAndFailedBatchCannotResume() throws {
        let review = try F.review([F.event("a")])
        let store = Store(review)
        store.failAt = "intent"
        let batch = try CalendarBatch(id: UUID(), confirmed: review)
        let result = try batch.run(in: store) { false }
        XCTAssertEqual(result.failure as? Fault, .denied)
        XCTAssertThrowsError(try batch.run(in: store) { false })
        XCTAssertEqual(store.calls, ["reset", "reload", "intent", "reset", "refetch a"])
    }

    func test_P0_GEN_02_leavingForegroundBeforeCommitDiscardsStagedWork() throws {
        let review = try F.review([F.event("a")])
        let store = Store(review)
        let batch = try CalendarBatch(id: UUID(), confirmed: review)
        let result = try batch.run(in: store) {
            if store.calls.last == "stage a" { store.inForeground = false }
            return false
        }
        XCTAssertEqual(result.failure as? CalendarBatch.Failure, .background)
        XCTAssertEqual(result.submission, .notSubmitted)
        XCTAssertEqual(result.afterReset, ["a": .present])
        XCTAssertFalse(store.calls.contains("commit"))
    }

    func test_P0_GEN_07_journalFailureDoesNotUndoOrRetryCommittedDeletion() throws {
        let store = Store(try F.review([F.event("a")]))
        store.failAt = "result"
        let report = try run(store)
        XCTAssertEqual(report.submission, .committed)
        XCTAssertEqual(report.journalError as? Fault, .denied)
        XCTAssertEqual(store.committed, [["a"]])
        XCTAssertEqual(store.calls.suffix(4), ["commit", "reset", "refetch a", "result"])
    }

    func test_P0_GEN_01_A_04_rechecksAfterStagingBeforeCommit() throws {
        let store = Store(try F.review([F.event("a")]))
        store.afterStaging = try F.review([F.event("a", notes: "改动")])
        let report = try run(store)
        XCTAssertEqual(report.failure as? CalendarReview.Rejection, .changedSinceConfirmation)
        XCTAssertEqual(report.states, [.failed])
        XCTAssertFalse(store.calls.contains("commit"))
        XCTAssertTrue(store.pending.isEmpty)
    }

    func test_P0_CA_06_A_07_successReceiptStillRequiresVerifiedAbsence() throws {
        let store = Store(try F.review([F.event("a"), F.event("b"), F.event("c")]))
        store.presence["b"] = .present
        store.readFailureID = "c"
        let result = try run(store)
        XCTAssertEqual(result.submission, .committed)
        XCTAssertEqual(result.states, [.completed, .failed, .unknown])
        XCTAssertEqual(store.calls.filter { $0 == "commit" }.count, 1)
    }
}
