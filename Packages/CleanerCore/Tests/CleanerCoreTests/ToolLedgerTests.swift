import XCTest
@testable import CleanerCore

final class ToolLedgerTests: XCTestCase {
    private func key(_ index: Int) -> Data {
        Data(String(format: "%032d", index).utf8)
    }

    private func events(_ count: Int) -> [ToolReference] {
        (0..<count).map { .thisEvent(id: key($0), calendar: key(88)) }
    }

    func test_P0_GEN_05_R04_calendarDigestIsOptionalForOldLogsAndBoundOnceBeforeStaging() throws {
        let id = UUID()
        var ledger = ToolLedger(kind: .calendar)
        try ledger.begin(id: id, items: events(2), at: Date())
        let oldBytes = try JSONEncoder().encode(ledger)
        XCTAssertFalse(String(decoding: oldBytes, as: UTF8.self).contains("calendarDigest"))
        var old = try JSONDecoder().decode(ToolLedger.self, from: oldBytes)
        try old.validate(for: .calendar)
        XCTAssertNil(old.pending?.calendarDigest)
        try old.update(id: id, states: [.unknown, .pending])
        XCTAssertThrowsError(try old.bindCalendarFiles(id: id, digest: key(1)))
        try old.acknowledge(XCTUnwrap(old.pending))
        XCTAssertThrowsError(try ledger.bindCalendarFiles(id: UUID(), digest: key(1)))
        XCTAssertThrowsError(try ledger.bindCalendarFiles(id: id, digest: Data()))
        try ledger.bindCalendarFiles(id: id, digest: key(1))
        XCTAssertThrowsError(try ledger.bindCalendarFiles(id: id, digest: key(2)))
        try ledger.update(id: id, states: [.unknown, .unknown])
        var reopened = try JSONDecoder().decode(ToolLedger.self, from: JSONEncoder().encode(ledger))
        try reopened.validate(for: .calendar)
        XCTAssertEqual(reopened.pending?.calendarDigest, key(1))
        try reopened.acknowledge(XCTUnwrap(reopened.pending))
        XCTAssertNil(reopened.pending)
        XCTAssertTrue(reopened.records.isEmpty)
    }

    func test_P0_GEN_05_CT_02_onlyVerifiedTargetRecordsAndNoIdentityRetention() throws {
        var ledger = ToolLedger(kind: .contacts)
        let id = UUID()
        func item(_ source: [Data], _ fields: [String], _ number: Int = 1) -> ToolReference {
            .contact(target: key(0), sources: source, fields: fields, backupID: UUID(), targetNumber: number)
        }
        let valid = item([key(1)], ["phone", "name"])
        for refs: [ToolReference] in [
            [], [valid, valid], events(1), [item([key(0)], ["name"])],
            [item([key(1)], ["note"])], [item([], [])], [item([key(1)], ["phone"], 3)]
        ] {
            XCTAssertThrowsError(try ledger.begin(id: id, items: refs, at: Date()))
        }
        try ledger.begin(id: id, items: [valid], at: Date())
        XCTAssertThrowsError(try ledger.update(id: UUID(), states: [.unknown]))
        XCTAssertThrowsError(try ledger.update(id: id, states: [.completed]))
        try ledger.update(id: id, states: [.unknown])
        XCTAssertThrowsError(try ledger.update(id: id, states: [.pending]))
        try ledger.validate(for: .contacts)
        try ledger.update(id: id, states: [.completed])
        XCTAssertThrowsError(try ledger.update(id: id, states: [.failed]))
        try ledger.finish(id: id)
        XCTAssertThrowsError(try ledger.finish(id: id))
        XCTAssertThrowsError(try ledger.begin(id: id, items: [valid], at: Date()))
        try ledger.validate(for: .contacts)
        XCTAssertEqual(ledger.records.first?.count, 1)
        XCTAssertNil(ledger.pending)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(ledger), as: UTF8.self).contains("phone"))
    }

    func test_P0_GEN_05_GEN_06_CA_06_restartRetainsUncertainAndRejectsStaleAcknowledgement() throws {
        let id = UUID()
        var ledger = ToolLedger(kind: .calendar)
        for rows in [events(501), events(1) + events(1), [.thisEvent(id: Data(), calendar: key(1))]] {
            XCTAssertThrowsError(try ledger.begin(id: id, items: rows, at: Date()))
        }
        try ledger.begin(id: id, items: events(500), at: Date())
        let old = try XCTUnwrap(ledger.pending)
        try ledger.update(id: id, states: [.unknown, .unknown, .failed] + Array(repeating: .pending, count: 497))
        try ledger.update(id: id, states: [.completed, .unknown, .failed] + Array(repeating: .pending, count: 497))
        try ledger.finish(id: id)
        var restart = try JSONDecoder().decode(ToolLedger.self, from: JSONEncoder().encode(ledger))
        try restart.validate(for: .calendar)
        XCTAssertThrowsError(try restart.validate(for: .contacts))
        XCTAssertThrowsError(try restart.begin(id: UUID(), items: events(1), at: Date()))
        XCTAssertThrowsError(try restart.acknowledge(old))
        let pending = try XCTUnwrap(restart.pending)
        XCTAssertEqual(pending.states.prefix(4), [.completed, .unknown, .failed, .pending])
        try restart.acknowledge(pending)
        try restart.begin(id: UUID(), items: events(1), at: Date())
        let next = try XCTUnwrap(restart.pending)
        try restart.update(id: next.id, states: [.failed])
        try restart.finish(id: next.id)
        XCTAssertNil(restart.pending)
        XCTAssertTrue(restart.records.isEmpty)
    }
}
