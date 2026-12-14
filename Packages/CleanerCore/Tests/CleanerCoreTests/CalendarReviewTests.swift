import CleanerCore
import Foundation
import XCTest

enum CalendarFixture {
    static let now = Date(timeIntervalSince1970: 1_704_153_600)
    static let access = CalendarAccess(iOSMajor: 17, status: .fullAccess, revision: "scope")
    static let series = CalendarEvent.Series(id: "s", rules: ["FREQ=DAILY;COUNT=2"],
                                              complete: true, canPreserveExceptions: true)

    static func event(_ id: String, version: String = "1", calendar: String = "work",
                      writable: Bool = true, subscribed: Bool = false, other: Bool = false,
                      attendees: Bool = false, offset: TimeInterval = -86_400, length: TimeInterval = 3600,
                      day: Bool = false, zone: String = "UTC", series: CalendarEvent.Series? = nil,
                      title: String = "会议", notes: String? = nil, url: String? = nil,
                      alarms: [CalendarEvent.Alarm] = [], item: String? = nil) -> CalendarEvent {
        CalendarEvent(id: id, version: version, calendarID: calendar,
                      allowsContentModifications: writable, isSubscribed: subscribed,
                      organizedByOther: other, hasAttendees: attendees, title: title,
                      start: now.addingTimeInterval(offset), end: now.addingTimeInterval(offset + length),
                      allDay: day, timeZoneID: zone, location: "一楼, A", notes: notes, url: url,
                      series: series, alarms: alarms, itemIdentifier: item)
    }

    static func scan(_ events: [CalendarEvent], access: CalendarAccess = access,
                     date: Date = now) throws -> CalendarScan {
        let sources = Set(events.map(\.calendarID)).map {
            CalendarSource(id: $0, account: "local", title: "测试", allowsChanges: true,
                           subscribed: false, birthday: false)
        }
        return try CalendarScan(access: access, window: CalendarWindow(now: date, timeZone: .gmt, age: .ended),
                                sources: sources) { events }
    }

    static func review(_ events: [CalendarEvent], future: [String] = []) throws -> CalendarReview {
        try CalendarReview(scan: scan(events), selectedIDs: events.map(\.id), futureEventsFrom: future)
    }
}

final class CalendarReviewTests: XCTestCase {
    private typealias F = CalendarFixture
    private typealias Rejection = CalendarReview.Rejection

    func test_P0_PL_06_A_06_requestsMatchOnlyTheSupportedOSAndPermission() {
        for major in [16, 17, 18, 26] {
            for status in [CalendarAccess.Status.unavailable, .writeOnly, .fullAccess, .authorized] {
                let access = CalendarAccess(iOSMajor: major, status: status, revision: "mock")
                XCTAssertEqual(access.request, major == 16 ? .events : .fullAccessToEvents)
                XCTAssertEqual(access.canReadAndDelete, major == 16 ? status == .authorized : status == .fullAccess)
            }
        }
    }

    func test_P0_GEN_04_P0_CA_03_A_03_A_05_countsOnlyExplicitInvitationsAndDescribesRecovery() throws {
        let scan = try F.scan([F.event("a"), F.event("b", other: true), F.event("c", attendees: true)])
        XCTAssertNil(try CalendarReview(scan: scan, selectedIDs: ["a"]).invitationText)
        let review = try CalendarReview(scan: scan, selectedIDs: ["a"], manualInvitationIDs: ["c"])
        XCTAssertEqual(review.invitationText, "其中 1 项是别人发来的邀请。")
        XCTAssertEqual(review.confirmationText, "将删除 2 个日程。回滚是尽力恢复：请到「文件」里打开刚保存的 .ics，导入系统「日历」。恢复出来的会是新日程，参会人带不回来，重复日程也只恢复被删的那一次，不会恢复整个系列。")
    }

    func test_P0_CA_05_rejectsWriteOnlyBeforeReadingAndDistinguishesSystemVersions() throws {
        let legacy = CalendarAccess(iOSMajor: 16, status: .authorized, revision: "scope")
        XCTAssertEqual(legacy.request, .events)
        XCTAssertEqual(F.access.request, .fullAccessToEvents)
        XCTAssertNoThrow(try F.scan([], access: legacy))
        for access in [CalendarAccess(iOSMajor: 17, status: .writeOnly, revision: "scope"),
                       CalendarAccess(iOSMajor: 18, status: .unavailable, revision: "scope"),
                       CalendarAccess(iOSMajor: 16, status: .fullAccess, revision: "scope"),
                       CalendarAccess(iOSMajor: 17, status: .authorized, revision: "scope")] {
            XCTAssertThrowsError(try CalendarScan(access: access, window: CalendarWindow(now: F.now, timeZone: .gmt),
                                                 sources: []) {
                XCTFail("未经授权不应触发读取")
                return []
            }) { XCTAssertEqual($0 as? Rejection, .accessDenied) }
        }
    }

    func test_P0_CA_02_readOnlySubscriptionsAndUnfinishedEventsCannotBeSelected() throws {
        let scan = try F.scan([
            F.event("readonly", writable: false), F.event("sub", subscribed: true),
            F.event("invite", writable: false, other: true), F.event("running", offset: -3599),
            F.event("exact", offset: -3600), F.event("ended", offset: -3601)
        ])
        XCTAssertEqual(scan.candidates.map(\.id), ["ended"])
        XCTAssertTrue(scan.invitations.isEmpty)
        for id in ["readonly", "sub", "running", "exact"] {
            XCTAssertThrowsError(try CalendarReview(scan: scan, selectedIDs: [id]))
        }
        XCTAssertThrowsError(try CalendarReview(scan: scan, manualInvitationIDs: ["invite"]))
    }

    func test_P0_CA_03_invitationsRequireManualSelectionAndSeparateReview() throws {
        let scan = try F.scan([F.event("a"), F.event("b", other: true), F.event("c", attendees: true),
                               F.event("d", other: true, attendees: true)])
        XCTAssertEqual(scan.candidates.map(\.id), ["a"])
        XCTAssertEqual(scan.invitations.map(\.id), ["b", "c", "d"])
        XCTAssertThrowsError(try CalendarReview(scan: scan, selectedIDs: ["b"]))
        XCTAssertThrowsError(try CalendarReview(scan: scan, manualInvitationIDs: ["a"]))
        let review = try CalendarReview(scan: scan, selectedIDs: ["a"], manualInvitationIDs: ["d", "c"])
        XCTAssertEqual(review.selected.map(\.id), ["a", "c", "d"])
        XCTAssertEqual(review.invitations.map(\.id), ["c", "d"])
    }

    func test_P0_CA_04_defaultsToOneOccurrenceAndRequiresBoundSecondConfirmation() throws {
        let first = F.event("first", series: F.series)
        let next = F.event("next", offset: 1, series: F.series)
        let scan = try F.scan([next, first, F.event("other", calendar: "other", series: F.series)])
        let single = try CalendarReview(scan: scan, selectedIDs: ["first"])
        XCTAssertEqual(single.removals.map(\.span), [.thisEvent])
        XCTAssertNoThrow(try CalendarBatch(id: UUID(), confirmed: single))
        XCTAssertEqual(try scan.futureEvents(from: "first").map(\.id), ["first", "next"])
        XCTAssertThrowsError(try CalendarReview(scan: scan, selectedIDs: ["first"], futureEventsFrom: ["first"]))
        let future = try CalendarReview(scan: scan, selectedIDs: ["first", "next"], futureEventsFrom: ["first"])
        XCTAssertEqual(future.removals.map(\.span), [.futureEvents])
        XCTAssertEqual(future.selected.count, 2)
        XCTAssertThrowsError(try CalendarBatch(id: UUID(), confirmed: future)) {
            XCTAssertEqual($0 as? Rejection, .missingFutureConfirmation)
        }
        XCTAssertThrowsError(try CalendarBatch(id: UUID(), confirmed: future,
                                               futureConfirmation: single.confirmFutureEvents()))
        XCTAssertNoThrow(try CalendarBatch(id: UUID(), confirmed: future,
                                          futureConfirmation: future.confirmFutureEvents()))
    }

    func test_P0_CA_04_blocksUnsafeIncompleteOrOverlappingSeriesAndHiddenInvitations() throws {
        for series in [CalendarEvent.Series(id: "s", rules: [], complete: true),
                       CalendarEvent.Series(id: "s", rules: [], canPreserveExceptions: true)] {
            XCTAssertThrowsError(try F.review([F.event("a", series: series)], future: ["a"]))
            XCTAssertNoThrow(try F.review([F.event("a", series: series)]))
        }
        XCTAssertThrowsError(try F.review([F.event("a")], future: ["a"]))
        let first = F.event("a", series: F.series)
        let later = F.event("b", offset: -7200, series: F.series)
        XCTAssertThrowsError(try F.review([first, later], future: ["a", "b"]))
        XCTAssertThrowsError(try F.scan([first, F.event("b", series: F.series)]).futureEvents(from: "a"))
        XCTAssertThrowsError(try F.scan([first, F.event("b", writable: false, offset: -7200, series: F.series)])
            .futureEvents(from: "a"))
        let scan = try F.scan([first, F.event("b", attendees: true, offset: -7200, series: F.series)])
        XCTAssertThrowsError(try CalendarReview(scan: scan, selectedIDs: ["a"], futureEventsFrom: ["a"]))
        let review = try CalendarReview(scan: scan, selectedIDs: ["a"], manualInvitationIDs: ["b"],
                                        futureEventsFrom: ["a"])
        XCTAssertEqual(review.invitations.map(\.id), ["b"])
    }

    func test_P0_GEN_01_rejectsAmbiguousIdentitiesAndInvalidTimeOrVersion() throws {
        let item = F.event("a")
        XCTAssertThrowsError(try F.scan([item, item]))
        XCTAssertThrowsError(try F.scan([item], date: Date(timeIntervalSince1970: .nan)))
        for invalid in [F.event(" "), F.event("a", version: ""), F.event("a", calendar: " id"),
                        F.event("a", offset: .infinity), F.event("a", length: -1), F.event("a", zone: "Bad/Zone")] {
            XCTAssertThrowsError(try F.scan([invalid]))
        }
        let scan = try F.scan([item])
        XCTAssertThrowsError(try CalendarReview(scan: scan, selectedIDs: ["missing"]))
        XCTAssertThrowsError(try CalendarReview(scan: scan, selectedIDs: ["a"], manualInvitationIDs: ["a"]))
    }

    func test_P0_GEN_02_countsUnknownSizesAndRecentEventsAndExplainsRecoveryLimits() throws {
        let review = try F.review([F.event("a", offset: -3601), F.event("b", offset: -608_400),
                                   F.event("c", offset: -608_401)])
        XCTAssertEqual(review.unknownSizeCount, 3)
        XCTAssertEqual(review.recentCount, 2)
        for text in ["同步", "尽力恢复", "新标识", "参会人", "单次", "整个系列", "无法撤销"] {
            XCTAssertTrue(CalendarReview.notice.contains(text))
        }
    }

    func test_P0_GEN_03_nothingIsPreselected() throws {
        XCTAssertThrowsError(try CalendarReview(scan: F.scan([F.event("a")]))) {
            XCTAssertEqual($0 as? Rejection, .emptySelection)
        }
    }

    func test_P0_GEN_06_countsAffectedOccurrencesRatherThanStagingCalls() throws {
        let events = (0...500).map { F.event(String($0), offset: -86_400 + Double($0), series: F.series) }
        XCTAssertThrowsError(try F.review(events, future: ["0"])) {
            XCTAssertEqual($0 as? Rejection, .batchTooLarge)
        }
        let batch = try F.review(Array(events.prefix(500)), future: ["0"])
        XCTAssertEqual(batch.selected.count, 500)
        XCTAssertEqual(batch.removals.count, 1)
    }
}
