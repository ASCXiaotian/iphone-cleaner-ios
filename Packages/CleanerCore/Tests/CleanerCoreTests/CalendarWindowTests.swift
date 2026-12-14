import CleanerCore
import Foundation
import XCTest

final class CalendarWindowTests: XCTestCase {
    private typealias F = CalendarFixture
    private let source = CalendarSource(id: "work", account: "mock", title: "自造",
                                        allowsChanges: true, subscribed: false, birthday: false)

    private func date(_ text: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: text))
    }

    private func event(_ id: String, start: Date, end: Date?, allDay: Bool = false) -> CalendarEvent {
        CalendarEvent(id: id, version: "1", calendarID: "work", allowsContentModifications: true,
                      isSubscribed: false, organizedByOther: false, hasAttendees: false, title: "边界",
                      start: start, end: end, allDay: allDay, timeZoneID: "America/New_York",
                      calendarTitle: source.title, floating: true, structuredLocation: "测试地点")
    }

    func test_P0_CA_04_A_10_rollingWindowUsesCalendarDaysAndExclusiveEnd() throws {
        let now = try date("2024-06-01T16:00:00Z")
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let window = try CalendarWindow(now: now, timeZone: zone)
        XCTAssertEqual(window.age, .ninetyDays)
        XCTAssertEqual(window.cutoff, try date("2024-03-03T17:00:00Z"))
        XCTAssertEqual(window.start, try date("2020-06-01T16:00:00Z"))
        let start = try date("2024-03-02T23:00:00Z")
        let events = [
            event("91", start: start, end: nil),
            event("exact", start: start, end: window.cutoff),
            event("cross", start: start, end: window.cutoff.addingTimeInterval(1)),
            event("today", start: start, end: now),
            event("yesterday", start: start, end: now.addingTimeInterval(-86_400)),
            event("old", start: window.start.addingTimeInterval(-1), end: nil),
            event("boundary", start: window.start, end: nil)
        ]
        func scan(_ age: CalendarWindow.Age) throws -> CalendarScan {
            try CalendarScan(access: F.access, window: CalendarWindow(now: now, timeZone: zone, age: age),
                             sources: [source]) { events }
        }
        let result = try scan(.ninetyDays)
        XCTAssertEqual(result.candidates.map(\.id), ["91", "boundary"])
        XCTAssertEqual(try scan(.days180).candidates.map(\.id), ["boundary"])
        XCTAssertEqual(try scan(.ended).candidates.map(\.id), ["91", "boundary", "cross", "exact", "yesterday"])
        XCTAssertThrowsError(try CalendarReview(scan: result, selectedIDs: ["exact"]))
        let review = try CalendarReview(scan: result, selectedIDs: ["boundary", "91"])
        XCTAssertNoThrow(try review.validateWindow(now: now, timeZone: zone))
        XCTAssertThrowsError(try review.validateWindow(now: now.addingTimeInterval(1), timeZone: zone))
        XCTAssertThrowsError(try review.validateWindow(now: now, timeZone: .gmt))
    }

    func test_P0_CA_01_A_09_A_10_floatingMissingEndAndExclusiveDSTDays() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let window = try CalendarWindow(now: date("2024-12-31T00:00:00Z"), timeZone: zone, age: .ended)
        let start = window.boundary(try date("2024-03-10T16:00:00Z"), allDay: true, zone: nil)
        let end = window.boundary(try date("2024-03-11T16:00:00Z"), allDay: true, zone: zone)
        XCTAssertEqual(end.timeIntervalSince(start), 23 * 3600)
        let fall = window.boundary(try date("2024-11-03T16:00:00Z"), allDay: true, zone: nil)
        let next = window.boundary(try date("2024-11-04T16:00:00Z"), allDay: true, zone: nil)
        XCTAssertEqual(next.timeIntervalSince(fall), 25 * 3600)
        let noon = try date("2024-03-11T16:00:00Z")
        XCTAssertEqual(window.boundary(noon, allDay: false, zone: nil), noon)
        let events = [event("day", start: start, end: end, allDay: true), event("time", start: noon, end: nil)]
        let scan = try CalendarScan(access: F.access, window: window, sources: [source]) { events }
        let review = try CalendarReview(scan: scan, selectedIDs: ["day", "time"])
        let snapshot = try CalendarSnapshot(review: review, batchID: UUID())
        let lines = String(decoding: snapshot.ics, as: UTF8.self).components(separatedBy: "\r\n")
        XCTAssertTrue(lines.contains("DTSTART;VALUE=DATE:20240310"))
        XCTAssertTrue(lines.contains("DTEND;VALUE=DATE:20240311"))
        XCTAssertTrue(lines.contains("DTSTART:20240311T120000"))
        XCTAssertEqual(lines.filter { $0.hasPrefix("DTEND") }.count, 1)
        XCTAssertEqual(try JSONDecoder().decode(CalendarSnapshot.Archive.self, from: snapshot.json).events, events)
    }

    func test_P0_CA_02_A_02_excludesSpecialCalendarsEvenIfEventLooksWritable() throws {
        for (allows, subscribed, birthday, name) in [(false, false, false, "本地"), (true, true, false, "订阅"),
                                                    (true, false, true, "生日"), (true, false, false, "节假日"),
                                                    (true, false, false, "US Holidays")] {
            let excluded = CalendarSource(id: "work", account: "test", title: name, allowsChanges: allows,
                                          subscribed: subscribed, birthday: birthday)
            let scan = try CalendarScan(access: F.access, window: CalendarWindow(now: F.now, timeZone: .gmt, age: .ended),
                                        sources: [excluded]) { [F.event("a")] }
            XCTAssertTrue(scan.candidates.isEmpty)
            XCTAssertThrowsError(try CalendarReview(scan: scan, selectedIDs: ["a"]))
        }
    }

    func test_P0_CA_04_A_04_instanceIdentityBindsCalendarItemAndOriginalOccurrence() throws {
        let ids = try [
            CalendarEvent.instanceID(calendar: "a", item: "bc", occurrence: F.now),
            CalendarEvent.instanceID(calendar: "ab", item: "c", occurrence: F.now),
            CalendarEvent.instanceID(calendar: "a", item: "bc", occurrence: F.now.addingTimeInterval(1)),
            CalendarEvent.instanceID(calendar: "a", item: "bc", occurrence: nil)
        ]
        XCTAssertEqual(Set(ids).count, 4)
        XCTAssertThrowsError(try CalendarEvent.instanceID(calendar: "a", item: "", occurrence: nil))
        let review = try F.review(ids.map { F.event($0, series: F.series) })
        XCTAssertEqual(review.removals.map(\.span), Array(repeating: .thisEvent, count: 4))
    }

    func test_P0_CA_06_A_07_scopeLossAndMissingSiblingsAreNotProofOfDeletion() throws {
        let scan = try F.scan([F.event("a"), F.event("b")])
        let review = try CalendarReview(scan: scan, selectedIDs: ["a"])
        XCTAssertEqual(review.observations(in: scan), ["a": .present])
        XCTAssertEqual(try review.observations(in: F.scan([F.event("b")])), ["a": .absent])
        XCTAssertTrue(try review.observations(in: F.scan([F.event("b")]), visibleSingles: ["a"]).isEmpty)
        let moved = try F.scan([F.event("b"), F.event("other", calendar: "moved", item: "a")])
        XCTAssertTrue(review.observations(in: moved).isEmpty)
        XCTAssertTrue(try review.observations(in: F.scan([F.event("b"), F.event("new")])).isEmpty)
        XCTAssertTrue(try review.observations(in: F.scan([])).isEmpty)
        XCTAssertTrue(try review.observations(in: F.scan([F.event("c")])).isEmpty)
        XCTAssertTrue(try review.observations(in: F.scan([F.event("b")], date: F.now.addingTimeInterval(1))).isEmpty)
        XCTAssertTrue(try F.review([F.event("a")]).observations(in: F.scan([])).isEmpty)
    }
}
