import Foundation

/// 按手机所在时区做日历运算，跨夏令时不能按 24 小时乘天数倒推。
public struct CalendarWindow: Equatable, Sendable {
    public enum Age: Int, CaseIterable, Sendable {
        case ninetyDays = 90, days180 = 180, ended = 0
    }

    public let now: Date
    public let timeZone: TimeZone
    public let age: Age
    public let start: Date
    public let cutoff: Date
    let recent: Date

    public init(now: Date, timeZone: TimeZone, age: Age = .ninetyDays) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard now.timeIntervalSinceReferenceDate.isFinite,
              let start = calendar.date(byAdding: .year, value: -4, to: now),
              let cutoff = calendar.date(byAdding: .day, value: -age.rawValue, to: now),
              let recent = calendar.date(byAdding: .day, value: -7, to: now),
              start < cutoff, cutoff <= now else { throw CalendarReview.Rejection.invalidEvent }
        self.now = now
        self.timeZone = timeZone
        self.age = age
        self.start = start
        self.cutoff = cutoff
        self.recent = recent
    }

    /// EventKit 已把浮动时间解释为设备当地时间。全天结束日本身不包含在日程内。
    public func boundary(_ date: Date, allDay: Bool, zone: TimeZone?) -> Date {
        guard allDay else { return date }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? timeZone
        return calendar.startOfDay(for: date)
    }

    public func contains(end: Date) -> Bool {
        end >= start && end < cutoff
    }
}

public struct CalendarSource: Equatable, Sendable {
    public let id: String
    public let account: String
    public let title: String
    public let writable: Bool

    public init(id: String, account: String, title: String, allowsChanges: Bool,
                subscribed: Bool, birthday: Bool) {
        self.id = id
        self.account = account
        self.title = title
        // 系统假日日历属于订阅或只读源。额外排除账户中标为节假日的可写副本。
        let markers = ["节日", "節日", "假日", "holiday", "祝日", "生日", "birthday"]
        writable = allowsChanges && !subscribed && !birthday &&
            !markers.contains { title.localizedCaseInsensitiveContains($0) }
    }
}

extension CalendarEvent {
    /// occurrenceDate 是例外实例的原始发生时间，不能拿改过的开始时间或整个系列 ID 代替。
    public static func instanceID(calendar: String, item: String, occurrence: Date?) throws -> String {
        try validateIDs([calendar])
        try validateIDs([item])
        let key = occurrence.map { String($0.timeIntervalSinceReferenceDate.bitPattern) } ?? "single"
        return "\(calendar.utf8.count):\(calendar)\(item.utf8.count):\(item):\(key)"
    }
}
