import Foundation

/// 由适配器映射实际系统版本和授权状态。仅添加权限不能用于扫描或删除。
public struct CalendarAccess: Equatable {
    public enum Request { case events, fullAccessToEvents }
    public enum Status { case unavailable, authorized, writeOnly, fullAccess }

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
public struct CalendarEvent: Codable, Equatable {
    public enum Alarm: Codable, Equatable {
        case relative(seconds: Int)
        case absolute(Date)
    }

    public struct Series: Codable, Equatable {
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
    public let calendarID: String
    public let allowsContentModifications: Bool
    public let isSubscribed: Bool
    public let organizedByOther: Bool
    public let hasAttendees: Bool
    public let title: String
    public let start: Date
    public let end: Date
    public let allDay: Bool
    public let timeZoneID: String
    public let location: String?
    public let notes: String?
    public let url: String?
    public let series: Series?
    public let alarms: [Alarm]

    public init(id: String, version: String, calendarID: String, allowsContentModifications: Bool,
                isSubscribed: Bool, organizedByOther: Bool, hasAttendees: Bool, title: String,
                start: Date, end: Date, allDay: Bool, timeZoneID: String,
                location: String? = nil, notes: String? = nil, url: String? = nil,
                series: Series? = nil, alarms: [Alarm] = []) {
        self.id = id
        self.version = version
        self.calendarID = calendarID
        self.allowsContentModifications = allowsContentModifications
        self.isSubscribed = isSubscribed
        self.organizedByOther = organizedByOther
        self.hasAttendees = hasAttendees
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.timeZoneID = timeZoneID
        self.location = location
        self.notes = notes
        self.url = url
        self.series = series
        self.alarms = alarms
    }

    public var isInvitation: Bool { organizedByOther || hasAttendees }
    fileprivate var writable: Bool { allowsContentModifications && !isSubscribed }
}

public struct CalendarScan: Equatable {
    public let access: CalendarAccess
    public let referenceDate: Date
    fileprivate let events: [CalendarEvent]

    public init(access: CalendarAccess, referenceDate: Date, load: () throws -> [CalendarEvent]) throws {
        guard access.canReadAndDelete else { throw CalendarReview.Rejection.accessDenied }
        try validateIDs([access.revision])
        let events = try load()
        try validateIDs(events.map(\.id))
        guard referenceDate.timeIntervalSinceReferenceDate.isFinite else { throw CalendarReview.Rejection.invalidEvent }
        for event in events {
            try validateIDs([event.calendarID])
            try validateIDs([event.version])
            if let series = event.series { try validateIDs([series.id]) }
            guard event.start.timeIntervalSinceReferenceDate.isFinite,
                  event.end.timeIntervalSinceReferenceDate.isFinite, event.start < event.end,
                  TimeZone(identifier: event.timeZoneID) != nil else { throw CalendarReview.Rejection.invalidEvent }
        }
        self.access = access
        self.referenceDate = referenceDate
        self.events = events.sorted { $0.id < $1.id }
    }

    public var candidates: [CalendarEvent] {
        events.filter { $0.writable && $0.end <= referenceDate && !$0.isInvitation }
    }

    public var invitations: [CalendarEvent] {
        events.filter { $0.writable && $0.end <= referenceDate && $0.isInvitation }
    }

    /// 供单独开关预览影响范围。无限系列、截断扫描和例外保全能力未知均不放行。
    public func futureEvents(from id: String) throws -> [CalendarEvent] {
        guard let first = events.first(where: { $0.id == id }), first.end <= referenceDate,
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
public struct CalendarReview: Equatable {
    public enum Rejection: Error {
        case accessDenied, invalidEvent, emptySelection, batchTooLarge, ineligibleSelection
        case unsafeSeries, missingFutureConfirmation, changedSinceConfirmation
    }
    public struct Removal: Equatable {
        public enum Span { case thisEvent, futureEvents }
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
    public var recentCount: Int {
        let cutoff = scan.referenceDate.addingTimeInterval(-7 * 24 * 60 * 60)
        return selected.filter { $0.end >= cutoff && $0.end <= scan.referenceDate }.count
    }
    public static let notice = "iCloud 日历的删除会同步到其他设备。JSON 和 .ics 备份仅供尽力恢复，每次仅重建被删的单次事件，标识符会改变，无法恢复参会人或整个系列。已提交的删除无法撤销。"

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
            guard event.end <= scan.referenceDate else { throw Rejection.ineligibleSelection }
            removals.append(Removal(id: event.id, span: .thisEvent))
        }
        self.scan = scan
        self.selected = selected
        self.removals = removals
    }

    /// 只有用户看过本批完整影响范围并单独确认后才应调用。
    public func confirmFutureEvents() -> FutureConfirmation { FutureConfirmation(review: self) }

    func validate(_ confirmation: FutureConfirmation?) throws {
        if removals.contains(where: { $0.span == .futureEvents }), confirmation?.review != self {
            throw Rejection.missingFutureConfirmation
        }
    }
}
