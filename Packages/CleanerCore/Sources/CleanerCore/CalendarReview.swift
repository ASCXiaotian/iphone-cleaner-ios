import Foundation

/// 由适配器映射实际系统版本和授权状态。仅添加权限不能用于扫描或删除。
public struct CalendarAccess: Equatable, Sendable {
    public enum Request: Sendable { case events, fullAccessToEvents }
    public enum Status: Sendable { case unavailable, authorized, writeOnly, fullAccess }

    public let request: Request
    public let status: Status
    public let revision: String

    public init(iOSMajor: Int, status: Status, revision: String) {
        request = iOSMajor >= 17 ? .fullAccessToEvents : .events
        self.status = status
        self.revision = revision
    }

    public var canReadAndDelete: Bool {
        request == .events ? status == .authorized : status == .fullAccess
    }
}

/// id 唯一标识单次实例。全天事件的 end 是所属时区的排他结束日。
public struct CalendarEvent: Codable, Equatable, Identifiable, Sendable {
    public enum Alarm: Codable, Equatable, Sendable {
        case relative(seconds: Int)
        case absolute(Date)
        case unsupported
    }

    public struct Series: Codable, Equatable, Sendable {
        public let id: String
        public let rules: [String]
        /// 仅在已完整枚举后续范围且能保全例外时，才允许扩大删除范围。
        public let complete: Bool
        public let canPreserveExceptions: Bool

        public init(id: String, rules: [String], complete: Bool = false, canPreserveExceptions: Bool = false) {
            self.id = id
            self.rules = rules
            self.complete = complete
            self.canPreserveExceptions = canPreserveExceptions
        }
    }

    public let id: String
    public let version: String
    public let itemIdentifier: String
    public let calendarID: String
    public let calendarTitle: String
    public let allowsContentModifications: Bool
    public let isSubscribed: Bool
    public let organizedByOther: Bool
    public let hasAttendees: Bool
    public let title: String
    public let start: Date
    public let end: Date
    public let hasEnd: Bool
    public let allDay: Bool
    public let timeZoneID: String
    public let floating: Bool
    public let location: String?
    public let structuredLocation: String?
    public let notes: String?
    public let url: String?
    public let series: Series?
    public let originalOccurrence: Date?
    public let alarms: [Alarm]

    public init(id: String, version: String, calendarID: String, allowsContentModifications: Bool,
                isSubscribed: Bool, organizedByOther: Bool, hasAttendees: Bool, title: String,
                start: Date, end: Date?, allDay: Bool, timeZoneID: String,
                location: String? = nil, notes: String? = nil, url: String? = nil,
                series: Series? = nil, alarms: [Alarm] = [], calendarTitle: String = "",
                floating: Bool = false, structuredLocation: String? = nil, itemIdentifier: String? = nil,
                originalOccurrence: Date? = nil) {
        self.id = id
        self.version = version
        self.itemIdentifier = itemIdentifier ?? id
        self.calendarID = calendarID
        self.calendarTitle = calendarTitle
        self.allowsContentModifications = allowsContentModifications
        self.isSubscribed = isSubscribed
        self.organizedByOther = organizedByOther
        self.hasAttendees = hasAttendees
        self.title = title
        self.start = start
        self.end = end ?? start
        self.hasEnd = end != nil
        self.allDay = allDay
        self.timeZoneID = timeZoneID
        self.floating = floating
        self.location = location
        self.structuredLocation = structuredLocation
        self.notes = notes
        self.url = url
        self.series = series
        self.originalOccurrence = originalOccurrence
        self.alarms = alarms
    }

    public var isInvitation: Bool { organizedByOther || hasAttendees }
    fileprivate var writable: Bool { allowsContentModifications && !isSubscribed }
}

public struct CalendarScan: Equatable, Sendable {
    public let access: CalendarAccess
    public let window: CalendarWindow
    public let sources: [CalendarSource]
    public var referenceDate: Date { window.now }
    fileprivate let events: [CalendarEvent]

    public init(access: CalendarAccess, window: CalendarWindow, sources: [CalendarSource],
                load: () throws -> [CalendarEvent]) throws {
        guard access.canReadAndDelete else { throw CalendarReview.Rejection.accessDenied }
        try validateIDs([access.revision])
        try validateIDs(sources.map(\.id))
        let allowed = Set(sources.filter(\.writable).map(\.id))
        let events = try load()
        try validateIDs(events.map(\.id))
        for event in events {
            try validateIDs([event.calendarID])
            try validateIDs([event.version])
            if let series = event.series { try validateIDs([series.id]) }
            guard event.start.timeIntervalSinceReferenceDate.isFinite,
                  event.end.timeIntervalSinceReferenceDate.isFinite, event.start <= event.end,
                  !event.allDay || !event.hasEnd || event.start < event.end,
                  TimeZone(identifier: event.timeZoneID) != nil else { throw CalendarReview.Rejection.invalidEvent }
        }
        self.access = access
        self.window = window
        self.sources = sources.sorted { $0.id < $1.id }
        self.events = events.filter { allowed.contains($0.calendarID) }.sorted { $0.id < $1.id }
    }

    public var candidates: [CalendarEvent] {
        events.filter { $0.writable && window.contains(end: $0.end) && !$0.isInvitation }
    }

    public var invitations: [CalendarEvent] {
        events.filter { $0.writable && window.contains(end: $0.end) && $0.isInvitation }
    }

    /// 供单独开关预览影响范围。无限系列、截断扫描和例外保全能力未知均不放行。
    public func futureEvents(from id: String) throws -> [CalendarEvent] {
        guard let first = events.first(where: { $0.id == id }), window.contains(end: first.end),
              let series = first.series, series.complete, series.canPreserveExceptions
        else { throw CalendarReview.Rejection.unsafeSeries }
        let affected = events.filter {
            $0.calendarID == first.calendarID && $0.series?.id == series.id && $0.start >= first.start
        }
        guard affected.allSatisfy({ $0.writable && $0.series == series }),
              Set(affected.map(\.start)).count == affected.count
        else { throw CalendarReview.Rejection.unsafeSeries }
        return affected
    }
}

/// 一次确认覆盖全部受影响实例。多次实例合成一条 futureEvents 暂存请求时仍逐项计数和备份。
public struct CalendarReview: Equatable, Sendable {
    public enum Rejection: Error {
        case accessDenied, invalidEvent, emptySelection, batchTooLarge, ineligibleSelection
        case unsafeSeries, missingFutureConfirmation, changedSinceConfirmation
    }
    public struct Removal: Equatable, Sendable {
        public enum Span: Sendable { case thisEvent, futureEvents }
        public let id: String
        public let span: Span
    }
    public struct FutureConfirmation {
        fileprivate let review: CalendarReview
    }

    public let scan: CalendarScan
    public let selected: [CalendarEvent]
    public let removals: [Removal]
    public var invitations: [CalendarEvent] { selected.filter(\.isInvitation) }
    public var unknownSizeCount: Int { selected.count }
    public var confirmationText: String {
        "将删除 \(selected.count) 个日程。回滚是尽力恢复：请到「文件」里打开刚保存的 .ics，导入系统「日历」。恢复出来的会是新日程，参会人带不回来，重复日程也只恢复被删的那一次，不会恢复整个系列。"
    }
    public var invitationText: String? {
        invitations.isEmpty ? nil : "其中 \(invitations.count) 项是别人发来的邀请。"
    }
    public var recentCount: Int {
        selected.filter { $0.end >= scan.window.recent && $0.end <= scan.referenceDate }.count
    }
    public static let notice = "回滚为尽力恢复：可到『文件』中打开导出的 .ics 导入系统『日历』恢复单次事件，新日程将获得新标识、参会人无法恢复，也不会恢复整个系列。iCloud 日历的删除会同步到其他设备。已提交的删除无法撤销。"

    public init(scan: CalendarScan, selectedIDs: [String] = [], manualInvitationIDs: [String] = [],
                futureEventsFrom: [String] = []) throws {
        let ids = selectedIDs + manualInvitationIDs
        try validateIDs(ids)
        try validateIDs(futureEventsFrom)
        guard !ids.isEmpty else { throw Rejection.emptySelection }
        guard ids.count <= DeletionReview.batchLimit else { throw Rejection.batchTooLarge }
        let selection = Set(ids)
        let invited = Set(manualInvitationIDs)
        let selected = scan.events.filter { selection.contains($0.id) }
        guard selected.count == ids.count,
              selected.allSatisfy({ $0.writable && $0.isInvitation == invited.contains($0.id) })
        else { throw Rejection.ineligibleSelection }

        var covered = Set<String>()
        var removals = [Removal]()
        for id in futureEventsFrom.sorted() {
            let affected = try scan.futureEvents(from: id).map(\.id)
            guard selection.isSuperset(of: affected), covered.isDisjoint(with: affected)
            else { throw Rejection.unsafeSeries }
            covered.formUnion(affected)
            removals.append(Removal(id: id, span: .futureEvents))
        }
        for event in selected where !covered.contains(event.id) {
            guard scan.window.contains(end: event.end) else { throw Rejection.ineligibleSelection }
            removals.append(Removal(id: event.id, span: .thisEvent))
        }
        self.scan = scan
        self.selected = selected
        self.removals = removals
    }

    /// 原窗口仍用于比对已确认的内容。时间推进或切换时区后，所选项还必须满足此刻的窗口。
    public func validateWindow(now: Date, timeZone: TimeZone) throws {
        let current = try CalendarWindow(now: now, timeZone: timeZone, age: scan.window.age)
        guard timeZone == scan.window.timeZone,
              selected.allSatisfy({ current.contains(end: $0.end) }),
              recentCount == selected.filter({ $0.end >= current.recent }).count
        else { throw Rejection.changedSinceConfirmation }
    }

    /// 权限、查询窗口、日历或未选实例丢失时，不能从空结果推断删除成功。
    public func observations(in fresh: CalendarScan, visibleSingles: Set<String> = []) -> [String: CalendarBatch.Presence] {
        guard scan.access == fresh.access, scan.window == fresh.window else { return [:] }
        let found = Set(fresh.events.map(\.id))
        let original = Set(scan.events.map(\.id))
        let selectedIDs = Set(selected.map(\.id))
        let missing = Set(scan.events.filter { !selectedIDs.contains($0.id) && !found.contains($0.id) }.map(\.calendarID))
        let appeared = fresh.events.filter { !original.contains($0.id) }
        let changedCalendars = missing.union(appeared.map(\.calendarID))
        let moved = Set(appeared.map(\.itemIdentifier))
        var result = [String: CalendarBatch.Presence]()
        for event in selected {
            if found.contains(event.id) {
                result[event.id] = .present
            } else if !changedCalendars.contains(event.calendarID),
                      !visibleSingles.contains(event.itemIdentifier), !moved.contains(event.itemIdentifier),
                      let source = scan.sources.first(where: { $0.id == event.calendarID }),
                      fresh.sources.contains(source) {
                result[event.id] = .absent
            }
        }
        return result
    }

    /// 只有用户看过本批完整影响范围并单独确认后才应调用。
    public func confirmFutureEvents() -> FutureConfirmation { FutureConfirmation(review: self) }

    func validate(_ confirmation: FutureConfirmation?) throws {
        if removals.contains(where: { $0.span == .futureEvents }), confirmation?.review != self {
            throw Rejection.missingFutureConfirmation
        }
    }
}
