import Foundation

/// 只生成本批的导出内容。适配器分别落盘、关闭并重读后，按原始字节逐份核对。
public struct CalendarSnapshot {
    public struct Archive: Codable, Equatable {
        public struct Entry: Codable, Equatable {
            public let number: Int
            public let event: CalendarEvent
        }
        public let batchID: UUID
        public let entries: [Entry]
        public var events: [CalendarEvent] { entries.map(\.event) }
    }
    public enum Format: Sendable { case json, ics }
    public static func fileName(batchID: UUID, format: Format) -> String {
        "Calendar-" + batchID.uuidString + (format == .json ? ".json" : ".ics")
    }

    public enum Failure: Error, Equatable {
        case unrepresentableEvent
        case mismatch(Format)
    }
    private let archive: Archive
    /// 首尾各一段，中间每段恰好是一个独立实例，包含该实例的全部提醒。
    private let sections: [Data]
    public let json: Data
    public var ics: Data { sections.reduce(into: Data()) { $0.append($1) } }

    public init(review: CalendarReview, batchID: UUID) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        // 确认顺序在 CalendarReview 固定。导出、回执和重启核对共用从 1 开始的编号。
        archive = Archive(batchID: batchID, entries: review.selected.enumerated().map {
            Archive.Entry(number: $0.offset + 1, event: $0.element)
        })
        json = try encoder.encode(archive)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let seconds = review.scan.referenceDate.timeIntervalSinceReferenceDate.rounded(.down)
        let stamp = try Self.timestamp(Date(timeIntervalSinceReferenceDate: seconds), calendar: calendar)
        var parts = [try Self.fold(["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//CleanerCore//Calendar Backup//EN"])]
        for entry in archive.entries {
            let event = entry.event
            // 新 UID，重复规则仅作快照注记。导入时不邀请参会人、不重建系列。
            var lines = [
                "BEGIN:VEVENT", "UID:\(batchID.uuidString)-\(entry.number)@cleaner.invalid", "DTSTAMP:\(stamp)",
                "X-CLEANER-BATCH:\(batchID.uuidString)", "X-CLEANER-NUMBER:\(entry.number)",
                "X-CLEANER-ID:\(Self.escape(event.id))", "X-CLEANER-VERSION:\(Self.escape(event.version))",
                "X-CLEANER-CALENDAR:\(Self.escape(event.calendarID))", "X-CLEANER-TIMEZONE:\(event.timeZoneID)",
                "SUMMARY:\(Self.escape(event.title))"
            ]
            var local = calendar
            if event.allDay || event.floating, let zone = TimeZone(identifier: event.timeZoneID) {
                local.timeZone = zone
            }
            let suffix = event.allDay ? ";VALUE=DATE" : ""
            func dateText(_ date: Date) throws -> String {
                try Self.timestamp(date, calendar: local, day: event.allDay, floating: event.floating)
            }
            lines.append("DTSTART\(suffix):" + (try dateText(event.start)))
            if event.end > event.start { lines.append("DTEND\(suffix):" + (try dateText(event.end))) }
            if let location = event.location { lines.append("LOCATION:\(Self.escape(location))") }
            if let place = event.structuredLocation { lines.append("X-CLEANER-LOCATION:\(Self.escape(place))") }
            if let notes = event.notes { lines.append("DESCRIPTION:\(Self.escape(notes))") }
            if let url = event.url {
                guard url.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                      URL(string: url)?.scheme != nil else { throw Failure.unrepresentableEvent }
                lines.append("URL:\(url)")
            }
            if let series = event.series {
                lines.append("X-CLEANER-SERIES:\(Self.escape(series.id))")
                for rule in series.rules { lines.append("X-CLEANER-RRULE:\(Self.escape(rule))") }
            }
            for alarm in event.alarms {
                lines += ["BEGIN:VALARM", "ACTION:DISPLAY", "DESCRIPTION:\(Self.escape(event.title))"]
                switch alarm {
                case .unsupported: throw Failure.unrepresentableEvent
                case let .absolute(date):
                    lines.append("TRIGGER;VALUE=DATE-TIME:" + (try Self.timestamp(date, calendar: calendar)))
                case let .relative(seconds):
                    lines.append("TRIGGER:\(seconds < 0 ? "-" : "")PT\(seconds.magnitude)S")
                }
                lines.append("END:VALARM")
            }
            lines.append("END:VEVENT")
            parts.append(try Self.fold(lines))
        }
        parts.append(try Self.fold(["END:VCALENDAR"]))
        sections = parts
    }

    public func verify(readBack: Data, format: Format) throws {
        switch format {
        case .json:
            guard let decoded = try? JSONDecoder().decode(Archive.self, from: readBack),
                  decoded == archive, readBack == json else { throw Failure.mismatch(format) }
        case .ics:
            // 逐实例对照本批新 UID、原始实例标识、字段和折行后的全部字节，不按系列去重。
            var remaining = readBack
            for part in sections {
                guard remaining.prefix(part.count) == part else { throw Failure.mismatch(format) }
                remaining = remaining.dropFirst(part.count)
            }
            guard remaining.isEmpty else { throw Failure.mismatch(format) }
        }
    }

    private static func timestamp(_ date: Date, calendar: Calendar, day: Bool = false,
                                  floating: Bool = false) throws -> String {
        // ICS 只表示整秒，不能静默截断原事件或提醒时间。
        let seconds = date.timeIntervalSinceReferenceDate
        guard seconds.isFinite, seconds == seconds.rounded(),
              !day || calendar.startOfDay(for: date) == date else { throw Failure.unrepresentableEvent }
        let c = calendar.dateComponents([.era, .year, .month, .day, .hour, .minute, .second], from: date)
        guard c.era == 1, let year = c.year, year <= 9999, let month = c.month, let d = c.day,
              let hour = c.hour, let minute = c.minute, let second = c.second else {
            throw Failure.unrepresentableEvent
        }
        let ymd = String(format: "%04d%02d%02d", year, month, d)
        return day ? ymd : ymd + String(format: "T%02d%02d%02d", hour, minute, second) + (floating ? "" : "Z")
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    /// 按 UTF-8 字节折行，续行的前导空格也计入 75 字节。
    private static func fold(_ lines: [String]) throws -> Data {
        var output = Data()
        for line in lines {
            var length = 0
            for scalar in line.unicodeScalars {
                guard scalar.value == 9 || (scalar.value >= 32 && scalar.value != 127)
                else { throw Failure.unrepresentableEvent }
                if length + scalar.utf8.count > 75 {
                    output.append(contentsOf: "\r\n ".utf8)
                    length = 1
                }
                output.append(contentsOf: scalar.utf8)
                length += scalar.utf8.count
            }
            output.append(contentsOf: "\r\n".utf8)
        }
        return output
    }
}
