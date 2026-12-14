import CleanerCore
import Foundation
#if os(iOS)
import CryptoKit
#endif

/// 系统 ID 只在内存出现。落盘以每批随机 UUID 加盐，不能从日志构造系统请求。
enum ToolItem: Sendable {
    case contact(target: String, sources: [String], fields: [String], backupID: UUID, targetNumber: Int)
    case event(id: String, calendar: String)
}

/// 仅在用户选择原备份并核验两份文件后用于本次显示，不持久化。
struct CalendarCheckRow: Sendable {
    let number: Int
    let title: String
    let start: Date
    let occurrence: Date?
    let timeZoneID: String
    let allDay: Bool

    init(_ entry: CalendarSnapshot.Archive.Entry) {
        let event = entry.event
        number = entry.number
        let value = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        title = value.isEmpty ? "无标题" : FolderPath.display(String(value.prefix(20))) + (value.count > 20 ? "…" : "")
        start = event.start
        occurrence = event.originalOccurrence
        timeZoneID = event.timeZoneID
        allDay = event.allDay
    }
}

/// 写入和核对都经过同一进程锁。进程退出即失去执行权，日志自身不授予续跑权限。
final class ToolJournal: Sendable {
    private final class Owners: @unchecked Sendable {
        let lock = NSLock()
        var active: [UUID: (owner: UUID, kind: ToolKind)] = [:]
    }

    private static let owners = Owners()
    private let owner = UUID()
    private let storage: HistoryFile
    private let digest: @Sendable (Data) -> Data

    #if os(iOS)
    convenience init() {
        self.init(storage: HistoryFile()) { Data(SHA256.hash(data: $0)) }
    }
    #endif

    init(storage: HistoryFile, digest: @escaping @Sendable (Data) -> Data) {
        self.storage = storage
        self.digest = digest
    }

    deinit {
        Self.owners.lock.withLock {
            Self.owners.active = Self.owners.active.filter { $0.value.owner != owner }
        }
    }

    private func url(_ kind: ToolKind) throws -> URL {
        try storage.prepareDirectory().appendingPathComponent(kind.rawValue + ".json")
    }

    private func read(_ kind: ToolKind) throws -> ToolLedger {
        let file = try url(kind)
        let data: Data
        do { data = try storage.files.read(file) }
        catch CocoaError.fileReadNoSuchFile { return ToolLedger(kind: kind) }
        try storage.files.requireProtection(file, sensitive: true)
        let ledger = try JSONDecoder().decode(ToolLedger.self, from: data)
        try ledger.validate(for: kind)
        return ledger
    }

    private func save(_ ledger: ToolLedger) throws {
        try ledger.validate(for: ledger.kind)
        try storage.files.store(JSONEncoder().encode(ledger), at: url(ledger.kind), sensitive: true)
    }

    private func token(_ value: String, batch: UUID) throws -> Data {
        guard !value.isEmpty else { throw SpaceHistory.Failure.invalidArchive }
        return digest(Data((batch.uuidString + value).utf8))
    }

    func begin(id: UUID, items: [ToolItem]) throws {
        let kind: ToolKind
        switch items.first {
        case .contact: kind = .contacts
        case .event: kind = .calendar
        case nil: throw SpaceHistory.Failure.invalidArchive
        }
        func token(_ value: String) throws -> Data { try self.token(value, batch: id) }
        let refs: [ToolReference] = try items.map { item in
            switch item {
            case .contact(let target, let sources, let fields, let backupID, let number):
                return try .contact(target: token(target), sources: sources.map(token), fields: fields,
                                    backupID: backupID, targetNumber: number)
            case .event(let event, let calendar):
                return try .thisEvent(id: token(event), calendar: token(calendar))
            }
        }
        try Self.owners.lock.withLock {
            guard Self.owners.active[id] == nil, !Self.owners.active.values.contains(where: { $0.kind == kind })
            else { throw SpaceHistory.Failure.alreadyStarted }
            var ledger = try read(kind)
            try ledger.begin(id: id, items: refs, at: Date())
            try save(ledger)
            Self.owners.active[id] = (owner, kind)
        }
    }

    private func owned(_ id: UUID) throws -> ToolLedger {
        guard let lease = Self.owners.active[id], lease.owner == owner else { throw HistoryProblem.changed }
        return try read(lease.kind)
    }

    private func fileDigest(json: Data, ics: Data) -> Data {
        digest(digest(json) + digest(ics))
    }

    func bindCalendarFiles(id: UUID, snapshot: CalendarSnapshot) throws {
        let fingerprint = fileDigest(json: snapshot.json, ics: snapshot.ics)
        try Self.owners.lock.withLock {
            var ledger = try owned(id)
            try ledger.bindCalendarFiles(id: id, digest: fingerprint)
            try save(ledger)
        }
    }

    /// 恢复只读用户重新选择的备份，不能从当前日历查询推断当时顺序或重建删除操作。
    func calendarRows(for batch: ToolLedger.Batch, directory: BackupDirectory) throws -> [CalendarCheckRow] {
        func checkBatch() throws {
            try Task.checkCancellation()
            guard !Self.isActive(batch.id), try snapshot(.calendar).pending == batch else { throw HistoryProblem.changed }
        }
        try checkBatch()
        guard let expected = batch.calendarDigest else { throw HistoryProblem.missing }
        let json = try directory.read(CalendarSnapshot.fileName(batchID: batch.id, format: .json))
        let ics = try directory.read(CalendarSnapshot.fileName(batchID: batch.id, format: .ics))
        guard fileDigest(json: json, ics: ics) == expected else { throw HistoryProblem.changed }
        let archive = try JSONDecoder().decode(CalendarSnapshot.Archive.self, from: json)
        guard archive.batchID == batch.id, archive.entries.count == batch.items.count else { throw HistoryProblem.changed }
        for (index, entry) in archive.entries.enumerated() {
            let reference = try ToolReference.thisEvent(id: token(entry.event.id, batch: batch.id),
                                                       calendar: token(entry.event.calendarID, batch: batch.id))
            guard entry.number == index + 1, reference == batch.items[index] else { throw HistoryProblem.changed }
        }
        try checkBatch()
        return archive.entries.map(CalendarCheckRow.init)
    }

    func update(id: UUID, states: [ToolState]) throws {
        try Self.owners.lock.withLock {
            var ledger = try owned(id)
            try ledger.update(id: id, states: states)
            try save(ledger)
        }
    }

    func finish(id: UUID) throws {
        try Self.owners.lock.withLock {
            guard Self.owners.active[id]?.owner == owner else { throw HistoryProblem.changed }
            defer { Self.owners.active[id] = nil }
            var ledger = try owned(id)
            try ledger.finish(id: id)
            try save(ledger)
        }
    }

    func snapshot(_ kind: ToolKind) throws -> ToolLedger {
        try Self.owners.lock.withLock { try read(kind) }
    }

    static func isActive(_ id: UUID) -> Bool {
        owners.lock.withLock { owners.active[id] != nil }
    }

    func acknowledge(_ batch: ToolLedger.Batch, in kind: ToolKind) throws {
        try Self.owners.lock.withLock {
            guard Self.owners.active[batch.id] == nil else { throw HistoryProblem.changed }
            var ledger = try read(kind)
            try ledger.acknowledge(batch)
            try save(ledger)
        }
    }
}
