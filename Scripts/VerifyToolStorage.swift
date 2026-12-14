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
        ToolJournal(storage: history) { Data(repeating: $0.last ?? 0, count: 32) }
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
    print("GEN-05/07、CT-01、CA-01 通过：两类日志隔离、写入失败、重启、迟到回执、临时 VCF / JSON / ICS 实际读回及篡改拒绝。")
}
