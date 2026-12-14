import Foundation

/// 只生成本批的导出内容。适配器分别落盘、关闭并重读后，按原始字节逐份核对。
public struct CalendarSnapshot {
    public struct Archive: Codable, Equatable {
        public let batchID: UUID
        public let events: [CalendarEvent]
    }
    public enum Format { case json, ics }
    public enum Failure: Error, Equatable {
        case unrepresentableEvent
        case mismatch(Format)
    }
    public let json: Data
    public let ics: Data

    public init(review: CalendarReview, batchID: UUID) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        json = try encoder.encode(Archive(batchID: batchID, events: review.selected))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let seconds = review.scan.referenceDate.timeIntervalSinceReferenceDate.rounded(.down)
        let stamp = try Self.timestamp(Date(timeIntervalSinceReferenceDate: seconds), calendar: calendar)
        var lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//CleanerCore//Calendar Backup//EN"]
        for (index, event) in review.selected.enumerated() {
            // 新 UID，重复规则仅作快照注记。导入时不邀请参会人、不重建系列。
            lines += [
                "BEGIN:VEVENT", "UID:\(batchID.uuidString)-\(index)@cleaner.invalid", "DTSTAMP:\(stamp)",
                "X-CLEANER-ID:\(Self.escape(event.id))", "X-CLEANER-VERSION:\(Self.escape(event.version))",
                "X-CLEANER-CALENDAR:\(Self.escape(event.calendarID))", "X-CLEANER-TIMEZONE:\(event.timeZoneID)",
                "SUMMARY:\(Self.escape(event.title))"
            ]
            var local = calendar
            if event.allDay, let zone = TimeZone(identifier: event.timeZoneID) { local.timeZone = zone }
            let suffix = event.allDay ? ";VALUE=DATE" : ""
            lines.append("DTSTART\(suffix):" + (try Self.timestamp(event.start, calendar: local, day: event.allDay)))
            lines.append("DTEND\(suffix):" + (try Self.timestamp(event.end, calendar: local, day: event.allDay)))
            if let location = event.location { lines.append("LOCATION:\(Self.escape(location))") }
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
                case let .absolute(date):
                    lines.append("TRIGGER;VALUE=DATE-TIME:" + (try Self.timestamp(date, calendar: calendar)))
                case let .relative(seconds):
                    lines.append("TRIGGER:\(seconds < 0 ? "-" : "")PT\(seconds.magnitude)S")
                }
                lines.append("END:VALARM")
            }
            lines.append("END:VEVENT")
        }
        lines.append("END:VCALENDAR")
        ics = try Self.fold(lines)
    }

    public func verify(readBack: Data, format: Format) throws {
        guard readBack == (format == .json ? json : ics) else { throw Failure.mismatch(format) }
    }

    private static func timestamp(_ date: Date, calendar: Calendar, day: Bool = false) throws -> String {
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
        return day ? ymd : ymd + String(format: "T%02d%02d%02dZ", hour, minute, second)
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
