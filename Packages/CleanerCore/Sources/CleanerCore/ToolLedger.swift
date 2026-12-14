import Foundation

public enum ToolKind: String, Codable, Sendable, CaseIterable { case contacts, calendar }
public enum ToolState: String, Codable, Sendable { case pending, unknown, completed, failed }

/// 只接受每批独立的 SHA-256 摘要和固定字段名，不保存用户字段值、日程正文或导出路径。
public enum ToolReference: Equatable, Codable, Sendable {
    case contact(target: Data, sources: [Data], fields: [String], backupID: UUID, targetNumber: Int)
    case thisEvent(id: Data, calendar: Data)

    private static let allowed = Set(ContactCard.Field.allCases.map(\.rawValue) + ContactCard.Value.Kind.allCases.map(\.rawValue))

    fileprivate func validate(in kind: ToolKind) throws -> Data {
        switch self {
        case .contact(let target, let sources, let fields, _, let number):
            let ids = sources + [target]
            guard kind == .contacts, !sources.isEmpty, ids.count <= DeletionReview.batchLimit,
                  (1...ids.count).contains(number), ids.allSatisfy({ $0.count == 32 }), Set(ids).count == ids.count,
                  !fields.isEmpty, Set(fields).count == fields.count, Set(fields).isSubset(of: Self.allowed)
            else { throw SpaceHistory.Failure.invalidArchive }
            return target
        case .thisEvent(let id, let calendar):
            guard kind == .calendar, id.count == 32, calendar.count == 32 else { throw SpaceHistory.Failure.invalidArchive }
            return id
        }
    }
}

/// 只把整批已核实的回执转成操作记录。核对未结算日志不补记成功或空间差值。
public struct ToolLedger: Codable, Equatable, Sendable {
    public struct Batch: Codable, Equatable, Sendable, Identifiable {
        public let id: UUID
        public let date: Date
        public let items: [ToolReference]
        public fileprivate(set) var states: [ToolState]
        /// 旧日志和尚未完成首次双文件核验的批次没有摘要，仍可逐项人工核对。
        public fileprivate(set) var calendarDigest: Data?

        fileprivate func validate(_ kind: ToolKind) throws {
            if let calendarDigest {
                guard kind == .calendar, calendarDigest.count == 32 else { throw SpaceHistory.Failure.invalidArchive }
            }
            guard (1...DeletionReview.batchLimit).contains(items.count), items.count == states.count,
                  kind == .calendar || items.count == 1,
                  try Set(items.map { try $0.validate(in: kind) }).count == items.count
            else { throw SpaceHistory.Failure.invalidArchive }
        }
    }

    public struct Record: Codable, Equatable, Sendable, Identifiable {
        public let id: UUID
        public let date: Date
        public let count: Int
    }

    public let kind: ToolKind
    public private(set) var pending: Batch?
    public private(set) var records: [Record] = []

    public init(kind: ToolKind) { self.kind = kind }

    public func validate(for expected: ToolKind) throws {
        guard kind == expected, records.allSatisfy({ (1...DeletionReview.batchLimit).contains($0.count) }),
              Set(records.map(\.id)).count == records.count, !records.contains(where: { $0.id == pending?.id })
        else { throw SpaceHistory.Failure.invalidArchive }
        try pending?.validate(kind)
    }

    public mutating func begin(id: UUID, items: [ToolReference], at date: Date) throws {
        guard pending == nil, !records.contains(where: { $0.id == id }) else { throw SpaceHistory.Failure.alreadyStarted }
        let batch = Batch(id: id, date: date, items: items, states: Array(repeating: .pending, count: items.count))
        try batch.validate(kind)
        pending = batch
    }

    public mutating func bindCalendarFiles(id: UUID, digest: Data) throws {
        guard kind == .calendar, var batch = pending, batch.id == id, batch.calendarDigest == nil,
              batch.states.allSatisfy({ $0 == .pending }) else { throw SpaceHistory.Failure.staleMeasurement }
        batch.calendarDigest = digest
        try batch.validate(kind)
        pending = batch
    }

    public mutating func update(id: UUID, states: [ToolState]) throws {
        guard var batch = pending, batch.id == id, batch.states.count == states.count
        else { throw SpaceHistory.Failure.staleMeasurement }
        for (old, new) in zip(batch.states, states) where old != new {
            // 写入前必须先持久化未知，终态不可被迟到的回执修改。
            guard (old == .unknown && new != .pending) || (old == .pending && new != .completed)
            else { throw SpaceHistory.Failure.staleMeasurement }
        }
        batch.states = states
        pending = batch
    }

    public mutating func finish(id: UUID) throws {
        guard let batch = pending, batch.id == id else { throw SpaceHistory.Failure.staleMeasurement }
        if batch.states.allSatisfy({ $0 == .completed }) {
            records.insert(Record(id: id, date: batch.date, count: batch.items.count), at: 0)
        } else if batch.states.contains(.unknown) || batch.states.contains(.completed) {
            return
        }
        pending = nil
    }

    public mutating func acknowledge(_ batch: Batch) throws {
        guard pending == batch else { throw SpaceHistory.Failure.staleMeasurement }
        pending = nil
    }
}
