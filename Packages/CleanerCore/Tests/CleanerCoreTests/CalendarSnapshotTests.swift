import CleanerCore
import Foundation
import XCTest

final class CalendarSnapshotTests: XCTestCase {
    private typealias F = CalendarFixture

    func test_P0_CA_01_GEN_05_R04_numberedInstancesAgreeWithConfirmationAcrossQueryOrders() throws {
        let a = F.event("a", series: F.series, title: "同名")
        let b = F.event("b", offset: -7200, series: F.series, title: "同名")
        let c = F.event("c", title: "")
        let review = try F.review([c, b, a])
        let batch = UUID()
        let files = try CalendarSnapshot(review: review, batchID: batch)
        let again = try CalendarSnapshot(review: F.review([a, c, b]), batchID: batch)
        XCTAssertEqual(files.json, again.json)
        XCTAssertEqual(files.ics, again.ics)
        XCTAssertEqual(CalendarSnapshot.fileName(batchID: batch, format: .json), "Calendar-\(batch.uuidString).json")
        XCTAssertEqual(CalendarSnapshot.fileName(batchID: batch, format: .ics), "Calendar-\(batch.uuidString).ics")
        let decoded = try JSONDecoder().decode(CalendarSnapshot.Archive.self, from: files.json)
        XCTAssertEqual(decoded.batchID, batch)
        XCTAssertEqual(decoded.entries.map(\.number), [1, 2, 3])
        XCTAssertEqual(decoded.events, review.selected)
        let events = String(decoding: files.ics, as: UTF8.self).components(separatedBy: "BEGIN:VEVENT\r\n").dropFirst()
        XCTAssertEqual(events.count, 3)
        for (item, block) in zip(decoded.entries, events) {
            let fields = block.components(separatedBy: "\r\n")
            XCTAssertTrue(fields.contains("X-CLEANER-BATCH:\(batch.uuidString)"))
            XCTAssertTrue(fields.contains("X-CLEANER-NUMBER:\(item.number)"))
            XCTAssertTrue(fields.contains("UID:\(batch.uuidString)-\(item.number)@cleaner.invalid"))
            XCTAssertTrue(fields.contains("X-CLEANER-ID:\(item.event.id)"))
        }
    }

    func test_P0_CA_01_roundTripsJSONAndExportsStandaloneInstancesWithAlarms() throws {
        let event = F.event("a", series: F.series, title: String(repeating: "长标题🥝", count: 15),
                            notes: "a\\b,c;d\r\nEND:VEVENT\n尾\r", url: "https://example.invalid/1",
                            alarms: [.relative(seconds: -900), .absolute(F.now), .relative(seconds: 0)])
        let allDay = F.event("b", offset: -115_200, length: 86_400, day: true, zone: "Asia/Shanghai")
        let review = try F.review([allDay, event])
        let id = UUID()
        let snapshot = try CalendarSnapshot(review: review, batchID: id)
        let archive = try JSONDecoder().decode(CalendarSnapshot.Archive.self, from: snapshot.json)
        XCTAssertEqual(archive.batchID, id)
        XCTAssertEqual(archive.events, [event, allDay])
        try snapshot.verify(readBack: snapshot.json, format: .json)
        try snapshot.verify(readBack: snapshot.ics, format: .ics)
        let text = try XCTUnwrap(String(data: snapshot.ics, encoding: .utf8))
        XCTAssertTrue(text.hasPrefix("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"))
        XCTAssertTrue(text.hasSuffix("END:VCALENDAR\r\n"))
        XCTAssertTrue(text.components(separatedBy: "\r\n").allSatisfy { $0.utf8.count <= 75 })
        let lines = text.replacingOccurrences(of: "\r\n ", with: "").components(separatedBy: "\r\n")
        XCTAssertEqual(lines.filter { $0 == "BEGIN:VEVENT" }.count, 2)
        XCTAssertEqual(lines.filter { $0 == "END:VEVENT" }.count, 2)
        XCTAssertEqual(Set(lines.filter { $0.hasPrefix("UID:") }).count, 2)
        XCTAssertFalse(lines.contains { $0.hasPrefix("RRULE:") || $0.hasPrefix("ATTENDEE:") })
        for line in ["SUMMARY:\(event.title)", "DTSTART:20240101T000000Z", "DTEND:20240101T010000Z",
                     "DTSTART;VALUE=DATE:20240101", "DTEND;VALUE=DATE:20240102",
                     "X-CLEANER-CALENDAR:work", "X-CLEANER-TIMEZONE:Asia/Shanghai",
                     "LOCATION:一楼\\, A", "DESCRIPTION:a\\\\b\\,c\\;d\\nEND:VEVENT\\n尾\\n",
                     "URL:https://example.invalid/1", "X-CLEANER-RRULE:FREQ=DAILY\\;COUNT=2",
                     "TRIGGER:-PT900S", "TRIGGER:PT0S", "TRIGGER;VALUE=DATE-TIME:20240102T000000Z"] {
            XCTAssertTrue(lines.contains(line), line)
        }
    }

    func test_P0_CA_01_rejectsCrossBatchCorruptionAndChangedFields() throws {
        let id = UUID()
        let review = try F.review([F.event("a", notes: "original")])
        let original = try CalendarSnapshot(review: review, batchID: id)
        let edited = try CalendarSnapshot(review: F.review([F.event("a", notes: "modified")]), batchID: id)
        XCTAssertThrowsError(try original.verify(readBack: edited.json, format: .json))
        XCTAssertThrowsError(try original.verify(readBack: edited.ics, format: .ics))
        let another = try CalendarSnapshot(review: review, batchID: UUID())
        XCTAssertThrowsError(try original.verify(readBack: another.json, format: .json))
        XCTAssertThrowsError(try original.verify(readBack: another.ics, format: .ics))
        XCTAssertThrowsError(try original.verify(readBack: Data(), format: .json))
    }

    func test_P0_CA_01_verifiesEachSavedInstanceAndRejectsTrailingBytes() throws {
        let review = try F.review([F.event("a", series: F.series), F.event("b", offset: -7200, series: F.series)])
        let snapshot = try CalendarSnapshot(review: review, batchID: UUID())
        let saved = snapshot.ics
        let marker = try XCTUnwrap(saved.range(of: Data("SUMMARY:".utf8), options: .backwards))
        var edited = saved
        edited[marker.lowerBound] = 0x41
        for data in [edited, saved.dropLast(), saved + saved] {
            XCTAssertThrowsError(try snapshot.verify(readBack: data, format: .ics))
        }
        XCTAssertThrowsError(try snapshot.verify(readBack: snapshot.json + Data([0x20]), format: .json))
    }

    func test_P0_CA_01_stopsOnNonrepresentableContentAndAmbiguousAllDayDates() throws {
        for event in [F.event("a", title: "bad\u{00}data"), F.event("a", url: "https://example.invalid/\r\nEND:VEVENT"),
                      F.event("a", day: true), F.event("a", offset: -7200.5), F.event("a", alarms: [.unsupported]),
                      F.event("a", alarms: [.absolute(Date(timeIntervalSince1970: 300_000_000_000))])] {
            let review = try F.review([event])
            XCTAssertThrowsError(try CalendarSnapshot(review: review, batchID: UUID())) {
                XCTAssertEqual($0 as? CalendarSnapshot.Failure, .unrepresentableEvent)
            }
        }
    }
}
