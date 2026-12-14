import CleanerCore
import CoreLocation
import CryptoKit
import EventKit
import Foundation

enum CalendarPermission {
    static var current: CalendarAccess {
        let status = EKEventStore.authorizationStatus(for: .event)
        let value: CalendarAccess.Status
        if #available(iOS 17.0, *) {
            if status == .fullAccess { value = .fullAccess }
            else if status == .writeOnly { value = .writeOnly }
            else { value = .unavailable }
        } else {
            value = status == .authorized ? .authorized : .unavailable
        }
        return CalendarAccess(iOSMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                              status: value, revision: String(status.rawValue))
    }

    static var undecided: Bool { EKEventStore.authorizationStatus(for: .event) == .notDetermined }

    static func request() async throws -> Bool {
        guard undecided else { return current.canReadAndDelete }
        let store = EKEventStore()
        if #available(iOS 17.0, *) {
            return try await store.requestFullAccessToEvents()
        } else {
            return try await store.requestAccess(to: .event)
        }
    }

    static func requireAccess() throws {
        guard current.canReadAndDelete else { throw CalendarReview.Rejection.accessDenied }
    }
}

/// 只在同步的后台任务内使用。EKEvent 对象和它所属的 store 一同存活，不跨隔离域。
final class CalendarReader {
    let store = EKEventStore()
    private(set) var objects = [String: EKEvent]()

    func reset() {
        objects.removeAll()
        store.reset()
    }

    private static func source(_ calendar: EKCalendar) -> CalendarSource {
        let account = calendar.source
        return CalendarSource(
            id: calendar.calendarIdentifier, account: account?.sourceIdentifier ?? "", title: calendar.title,
            allowsChanges: calendar.allowsContentModifications && account != nil,
            subscribed: calendar.isSubscribed || calendar.type == .subscription || account?.sourceType == .subscribed,
            birthday: calendar.type == .birthday || account?.sourceType == .birthdays
        )
    }

    func scan(_ window: CalendarWindow, retaining ids: Set<String> = [], verifying: Bool = false) throws -> CalendarScan {
        func check() throws {
            if !verifying { try Task.checkCancellation() }
            try CalendarPermission.requireAccess()
            guard window.timeZone == .current else { throw CalendarReview.Rejection.changedSinceConfirmation }
        }
        try check()
        objects.removeAll()
        let calendars = store.calendars(for: .event).filter { Self.source($0).writable }
        let sources = calendars.map(Self.source)
        let scan = try CalendarScan(access: CalendarPermission.current, window: window, sources: sources) {
            guard !calendars.isEmpty else { return [] }
            try check()
            let query = store.predicateForEvents(withStart: window.start, end: window.now, calendars: calendars)
            var events = [CalendarEvent]()
            for event in store.events(matching: query) {
                try check()
                let value = try Self.snapshot(event, window: window)
                events.append(value)
                if ids.contains(value.id) { objects[value.id] = event }
            }
            return events
        }
        try check()
        return scan
    }

    static func snapshot(_ event: EKEvent, window: CalendarWindow) throws -> CalendarEvent {
        guard let calendar = event.calendar, let start = event.startDate,
              let identifier = event.eventIdentifier, !identifier.isEmpty
        else { throw CalendarReview.Rejection.invalidEvent }
        let source = Self.source(calendar)
        let rules = event.recurrenceRules ?? []
        let recurring = event.hasRecurrenceRules || !rules.isEmpty || event.isDetached || event.occurrenceDate != nil
        let occurrence = event.occurrenceDate
        guard source.writable, !recurring || occurrence != nil,
              !event.hasRecurrenceRules || !rules.isEmpty, !event.hasNotes || event.notes != nil
        else { throw CalendarReview.Rejection.invalidEvent }

        let item = event.calendarItemIdentifier
        let id = try CalendarEvent.instanceID(calendar: source.id, item: item, occurrence: occurrence)
        let series = recurring ? CalendarEvent.Series(id: item, rules: rules.map(Self.rule)) : nil
        let zone = event.timeZone
        let attendees = event.attendees ?? []
        let alarms = (event.alarms ?? []).map(Self.alarm)
        return CalendarEvent(
            id: id, version: try version(event, identifier: identifier), calendarID: source.id,
            allowsContentModifications: source.writable, isSubscribed: calendar.isSubscribed,
            organizedByOther: event.organizer?.isCurrentUser == false,
            hasAttendees: event.hasAttendees || !attendees.isEmpty, title: event.title ?? "",
            start: window.boundary(start, allDay: event.isAllDay, zone: zone),
            end: event.endDate.map { window.boundary($0, allDay: event.isAllDay, zone: zone) },
            allDay: event.isAllDay, timeZoneID: (zone ?? window.timeZone).identifier,
            location: event.location, notes: event.notes, url: event.url?.absoluteString,
            series: series, alarms: event.hasAlarms && alarms.isEmpty ? [.unsupported] : alarms,
            calendarTitle: source.title, floating: zone == nil, structuredLocation: try event.structuredLocation.map(place),
            itemIdentifier: item, originalOccurrence: occurrence
        )
    }

    /// 除快照字段外还要比较版本、原始时间、响应和组织者等，备份里不包含参会人名单。
    private static func version(_ event: EKEvent, identifier: String) throws -> String {
        func party(_ person: EKParticipant) -> [String?] {
            [person.url.absoluteString, person.name, String(person.participantStatus.rawValue),
             String(person.participantRole.rawValue), String(person.participantType.rawValue), String(person.isCurrentUser)]
        }
        func instant(_ date: Date?) -> String? { date.map { String($0.timeIntervalSinceReferenceDate.bitPattern) } }
        let fields: [String?] = [
            identifier, event.calendarItemExternalIdentifier, instant(event.lastModifiedDate), instant(event.creationDate),
            instant(event.startDate), instant(event.endDate), instant(event.occurrenceDate), String(event.isDetached),
            String(event.status.rawValue), String(event.availability.rawValue), event.title
        ]
        let data = try JSONEncoder().encode([fields, event.organizer.map(party) ?? []] + (event.attendees ?? []).map(party))
        return Data(SHA256.hash(data: data)).base64EncodedString()
    }

    private static func place(_ place: EKStructuredLocation) throws -> String {
        var components = ["radius": String(place.radius)]
        components["title"] = place.title
        if let coordinate = place.geoLocation?.coordinate {
            components["latitude"] = String(coordinate.latitude)
            components["longitude"] = String(coordinate.longitude)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(components), as: UTF8.self)
    }

    private static func alarm(_ alarm: EKAlarm) -> CalendarEvent.Alarm {
        // 不能将到达、离开位置等触发条件伪装成普通时间提醒。此类实例在导出时阻断。
        guard alarm.proximity == .none, alarm.structuredLocation == nil else { return .unsupported }
        if let date = alarm.absoluteDate { return .absolute(date) }
        guard let seconds = Int(exactly: alarm.relativeOffset) else { return .unsupported }
        return .relative(seconds: seconds)
    }

    /// 逐字段保存 EventKit 规则，仅用作注记。不能将调试 description 当成可回读的规则。
    private static func rule(_ rule: EKRecurrenceRule) -> String {
        var parts = [
            "calendar=\(rule.calendarIdentifier)", "frequency=\(rule.frequency.rawValue)",
            "interval=\(rule.interval)", "firstDay=\(rule.firstDayOfTheWeek)"
        ]
        if let end = rule.recurrenceEnd {
            parts.append("count=\(end.occurrenceCount)")
            if let date = end.endDate { parts.append("endUnix=\(date.timeIntervalSince1970)") }
        }
        if let weekdays = rule.daysOfTheWeek {
            let values = weekdays.map { "\($0.dayOfTheWeek.rawValue):\($0.weekNumber)" }
            parts.append("weekdays=" + values.joined(separator: ","))
        }
        let lists = [("monthDays", rule.daysOfTheMonth), ("yearDays", rule.daysOfTheYear),
                     ("weeks", rule.weeksOfTheYear), ("months", rule.monthsOfTheYear),
                     ("positions", rule.setPositions)]
        for (key, values) in lists {
            if let values { parts.append(key + "=" + values.map(\.stringValue).joined(separator: ",")) }
        }
        return parts.joined(separator: ";")
    }
}
