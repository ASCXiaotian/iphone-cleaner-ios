import CleanerCore
import Foundation

/// 只使用隔离临时文件。替换摘要算法以便在没有 CryptoKit 的 Linux 验证实际读写、租约和重启。
func verifyToolStorage(_ temp: URL) throws {
    func rejects(_ work: () throws -> Void) {
        do { try work(); fatalError("应阻断操作") } catch {}
    }
    let root = temp.appendingPathComponent(UUID().uuidString)
    let storage = HistoryFile(supportDirectory: root)
    let folder = try storage.prepareDirectory()
    let file = folder.appendingPathComponent("contacts.json")
    func journal(_ history: HistoryFile) -> ToolJournal {
        // 仅测试进程内使用的替身。覆盖全部输入字节，生产仍用 CryptoKit SHA-256。
        ToolJournal(storage: history) { bytes in
            var hash = Hasher()
            bytes.withUnsafeBytes { hash.combine(bytes: $0) }
            return Data(String(format: "%032llx", UInt64(truncatingIfNeeded: hash.finalize())).utf8)
        }
    }
    let contacts = [ToolItem.contact(target: "fake-a", sources: ["fake-b"], fields: ["name"],
                                     backupID: UUID(), targetNumber: 1)]
    let calendar = [ToolItem.event(id: "fake-c", calendar: "fake-d")]
    let viewer = journal(storage)
    let id = UUID()
    do {
        let job = journal(storage)
        try job.begin(id: id, items: contacts)
        precondition(ToolJournal.isActive(id))
        let first = try viewer.snapshot(.contacts)
        guard let batch = first.pending else { fatalError("日志没有落盘") }
        rejects { try viewer.acknowledge(batch, in: .contacts) }
        rejects { try viewer.begin(id: UUID(), items: contacts) }
        rejects { try viewer.update(id: id, states: [.unknown]) }
        try job.update(id: id, states: [.unknown])
        let saved = try Data(contentsOf: file)
        precondition(!String(decoding: saved, as: UTF8.self).contains("fake"))
        // 中断前没有收到回执，不能靠旧 ID 自动续跑。
    }
    let current = try viewer.snapshot(.contacts)
    precondition(!ToolJournal.isActive(id))
    guard let batch = current.pending else { fatalError("丢失待核对批次") }
    precondition(batch.states == [.unknown] && current.records.isEmpty)
    rejects { try viewer.finish(id: id) }
    rejects { try viewer.begin(id: UUID(), items: contacts) }
    var blocked = storage
    blocked.files.read = { _ in throw CocoaError(.fileReadNoPermission) }
    rejects { _ = try journal(blocked).snapshot(.contacts) }
    rejects { try journal(blocked).begin(id: UUID(), items: contacts) }
    blocked.files.read = storage.files.read
    blocked.files.write = { _, _, _ in throw CocoaError(.fileWriteNoPermission) }
    rejects { try journal(blocked).acknowledge(batch, in: .contacts) }
    rejects { try journal(blocked).begin(id: UUID(), items: calendar) }
    let event = UUID()
    try viewer.begin(id: event, items: calendar)
    try viewer.update(id: event, states: [.unknown])
    try viewer.update(id: event, states: [.completed])
    try viewer.finish(id: event)
    let recorded = try viewer.snapshot(.calendar)
    precondition(recorded.records.count == 1 && recorded.pending == nil)
    try viewer.acknowledge(batch, in: .contacts)
    let cleared = try viewer.snapshot(.contacts)
    precondition(cleared.pending == nil && cleared.records.isEmpty)
    try Data([0]).write(to: file)
    rejects { try viewer.begin(id: UUID(), items: contacts) }
    let preserved = try Data(contentsOf: file)
    precondition(preserved == Data([0]))

    let backup = BackupDirectory(url: root)
    let card = ContactCard(id: "synthetic", containerID: "test", fields: [:], values: [])
    let vcf = try ContactVCF(cards: [card]) { _ in Data("BEGIN:VCARD\r\nVERSION:3.0\r\nFN:\r\nEND:VCARD\r\n".utf8) }
    let name = "made-up.vcf"
    try backup.write(vcf.data, named: name)
    precondition(backup.location(name).hasSuffix(root.lastPathComponent + "/" + name))
    rejects { try backup.write(Data([1]), named: name) }
    rejects { try backup.write(Data([1]), named: "../example.ics") }
    let stored = try vcf.verify(backup.read(name)) { _, _, _ in card }
    precondition(stored == [card])
    try Data([1]).write(to: root.appendingPathComponent(name))
    rejects { _ = try vcf.verify(backup.read(name)) { _, _, _ in card } }

    let window = Date(timeIntervalSince1970: 1_700_000_000)
    let access = CalendarAccess(iOSMajor: 17, status: .fullAccess, revision: "r")
    let source = CalendarSource(id: "calendar", account: "local", title: "示例", allowsChanges: true,
                                subscribed: false, birthday: false)
    let range = try CalendarWindow(now: window, timeZone: .gmt, age: .ended)
    let scan = try CalendarScan(access: access, window: range, sources: [source]) {
        [CalendarEvent(id: "event", version: "1", calendarID: "calendar", allowsContentModifications: true,
                       isSubscribed: false, organizedByOther: false, hasAttendees: false, title: "试验\n项目",
                       start: window.addingTimeInterval(-100), end: window.addingTimeInterval(-10),
                       allDay: false, timeZoneID: "UTC")]
    }
    let snapshot = try CalendarSnapshot(review: CalendarReview(scan: scan, selectedIDs: ["event"]), batchID: UUID())
    for (ext, format, data) in [("json", CalendarSnapshot.Format.json, snapshot.json), ("ics", .ics, snapshot.ics)] {
        let filename = "example." + ext
        let path = root.appendingPathComponent(filename)
        try backup.write(data, named: filename)
        try snapshot.verify(readBack: backup.read(filename), format: format)
        try (data + Data([0])).write(to: path)
        rejects { try snapshot.verify(readBack: backup.read(filename), format: format) }
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: file)
        rejects { _ = try backup.read(filename) }
        rejects { try backup.write(data, named: filename) }
    }
    // 同一个系列的两次实例同名，另有一个空标题。查询、勾选、确认顺序各不相同。
    func instance(_ id: String, offset: TimeInterval, title: String) -> CalendarEvent {
        let start = window.addingTimeInterval(offset)
        return CalendarEvent(id: id, version: "v", calendarID: "calendar", allowsContentModifications: true,
                             isSubscribed: false, organizedByOther: false, hasAttendees: false, title: title,
                             start: start, end: start.addingTimeInterval(10), allDay: false, timeZoneID: "UTC",
                             series: .init(id: "synthetic-series", rules: []), itemIdentifier: "synthetic-series",
                             originalOccurrence: start.addingTimeInterval(-60))
    }
    let first = instance("synthetic-a", offset: -300, title: "自造同名")
    let second = instance("synthetic-b", offset: -200, title: "自造同名")
    let empty = instance("synthetic-c", offset: -100, title: "   ")
    let listing = try CalendarScan(access: access, window: range, sources: [source]) { [second, empty, first] }
    let review = try CalendarReview(scan: listing, selectedIDs: [empty.id, first.id, second.id])
    let batchID = UUID()
    let files = try CalendarSnapshot(review: review, batchID: batchID)
    let json = CalendarSnapshot.fileName(batchID: batchID, format: .json)
    let ics = CalendarSnapshot.fileName(batchID: batchID, format: .ics)
    let items = review.selected.map { ToolItem.event(id: $0.id, calendar: $0.calendarID) }
    do {
        let writer = journal(storage)
        try writer.begin(id: batchID, items: items)
        try backup.write(files.json, named: json)
        try backup.write(files.ics, named: ics)
        try files.verify(readBack: backup.read(json), format: .json)
        try files.verify(readBack: backup.read(ics), format: .ics)
        try writer.bindCalendarFiles(id: batchID, snapshot: files)
        try writer.update(id: batchID, states: [.unknown, .unknown, .pending])
        try writer.update(id: batchID, states: [.completed, .unknown, .pending])
        guard let running = try writer.snapshot(.calendar).pending else { fatalError("缺少活动批次") }
        rejects { _ = try viewer.calendarRows(for: running, directory: backup) }
        withExtendedLifetime(writer) {}
    }
    let reopened = journal(storage)
    guard let interrupted = try reopened.snapshot(.calendar).pending else { fatalError("缺少日历中断记录") }
    let logFile = folder.appendingPathComponent("calendar.json")
    let log = try Data(contentsOf: logFile)
    let logText = String(decoding: log, as: UTF8.self)
    precondition(!logText.contains("自造同名") && !logText.contains("synthetic-"))
    let rows = try reopened.calendarRows(for: interrupted, directory: backup)
    precondition(rows.map(\.number) == [1, 2, 3])
    precondition(rows.map(\.title) == ["自造同名", "自造同名", "无标题"])
    precondition(rows.map(\.start) == [first.start, second.start, empty.start])
    precondition(rows.map(\.occurrence) == review.selected.map(\.originalOccurrence))
    precondition(interrupted.states == [.completed, .unknown, .pending])
    let archive = try JSONDecoder().decode(CalendarSnapshot.Archive.self, from: backup.read(json))
    let icsText = String(decoding: try backup.read(ics), as: UTF8.self)
    let blocks = icsText.components(separatedBy: "BEGIN:VEVENT\r\n")
    precondition(archive.batchID == batchID && archive.events == review.selected && blocks.count == 4)
    for entry in archive.entries {
        let block = blocks[entry.number]
        precondition(block.contains("X-CLEANER-NUMBER:\(entry.number)\r\n"))
        precondition(block.contains("X-CLEANER-ID:\(entry.event.id)\r\n"))
        precondition(block.contains("X-CLEANER-BATCH:\(batchID.uuidString)\r\n"))
    }
    guard var changedJSON = try JSONSerialization.jsonObject(with: files.json) as? [String: Any],
          var entries = changedJSON["entries"] as? [Any] else { fatalError("缺少备份条目") }
    entries.swapAt(0, 1)
    changedJSON["entries"] = entries
    var swapped = blocks
    swapped.swapAt(1, 2)
    let wrongICS = Data(swapped.joined(separator: "BEGIN:VEVENT\r\n").utf8)
    let wrongJSON = try JSONSerialization.data(withJSONObject: changedJSON)
    for (name, original, replacement) in [(json, files.json, wrongJSON), (ics, files.ics, wrongICS)] {
        let path = root.appendingPathComponent(name)
        try replacement.write(to: path)
        rejects { _ = try reopened.calendarRows(for: interrupted, directory: backup) }
        try original.write(to: path)
    }
    let unchanged = try Data(contentsOf: logFile)
    precondition(unchanged == log)
    // 日志和文件的顺序必须一致。只调换日志引用，文件及其摘要保持不变。
    guard var savedLedger = try JSONSerialization.jsonObject(with: log) as? [String: Any],
          var pending = savedLedger["pending"] as? [String: Any],
          var refs = pending["items"] as? [Any] else { fatalError("缺少中断资料") }
    refs.swapAt(0, 1)
    pending["items"] = refs
    savedLedger["pending"] = pending
    try JSONSerialization.data(withJSONObject: savedLedger).write(to: logFile)
    guard let mismatched = try reopened.snapshot(.calendar).pending else { fatalError("缺少日志") }
    rejects { _ = try reopened.calendarRows(for: mismatched, directory: backup) }
    try log.write(to: logFile)
    try reopened.acknowledge(interrupted, in: .calendar)
    rejects { _ = try reopened.calendarRows(for: interrupted, directory: backup) }
    do {
        let old = journal(storage)
        let oldID = UUID()
        try old.begin(id: oldID, items: items)
        try old.update(id: oldID, states: [.unknown, .pending, .pending])
    }
    guard let legacy = try reopened.snapshot(.calendar).pending else { fatalError("缺少旧版日志") }
    precondition(legacy.calendarDigest == nil && legacy.states.first == .unknown)
    rejects { _ = try reopened.calendarRows(for: legacy, directory: backup) }
    try reopened.acknowledge(legacy, in: .calendar)
    let final = try reopened.snapshot(.calendar)
    precondition(final.pending == nil && final.records == recorded.records)
    print("R-04 通过：同名实例、空标题、确认与双文件编号、重启核对、调序拒绝、旧日志和不重放。")
    print("GEN-05/07、CT-01、CA-01 通过：两类日志隔离、写入失败、重启、迟到回执、临时 VCF / JSON / ICS 实际读回及篡改拒绝。")
}
