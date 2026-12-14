import Foundation

/// 稳定的存储键与界面名称分开。手动测量没有可核实的删除项数或预计释放量。
public enum MeasurementSource: String, Codable, Sendable {
    case overview, wechat, qq, douyin, rednote, safari

    public var title: String {
        switch self {
        case .overview: return "空间总览"
        case .wechat: return "微信"
        case .qq: return "QQ"
        case .douyin: return "抖音"
        case .rednote: return "小红书"
        case .safari: return "Safari"
        }
    }
}

public struct PendingMeasurement: Equatable, Codable, Sendable {
    public let id: UUID
    public let source: MeasurementSource
    public let before: SpaceSnapshot
}

public struct SpaceRecord: Equatable, Identifiable, Codable, Sendable {
    public let start: PendingMeasurement
    public let after: SpaceSnapshot
    public var id: UUID { start.id }
    public var change: Int64 { after.availableBytes - start.before.availableBytes }

    fileprivate init(start: PendingMeasurement, after: SpaceSnapshot) throws {
        guard after.capturedAt > start.before.capturedAt else { throw SpaceHistory.Failure.invalidTime }
        guard after.totalBytes == start.before.totalBytes else { throw SpaceHistory.Failure.capacityChanged }
        self.start = start
        self.after = after
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(start: fields.decode(PendingMeasurement.self, forKey: .start),
                      after: fields.decode(SpaceSnapshot.self, forKey: .after))
    }
}

/// 一份存档只允许一条未完成记录。调用方先在副本上修改，落盘后再发布新状态。
public struct SpaceHistory: Equatable, Codable, Sendable {
    public enum Failure: Error {
        case invalidSample, invalidTime, capacityChanged, invalidArchive, unsupportedVersion
        case alreadyStarted, staleMeasurement, duplicateID, sumOverflow
    }

    public private(set) var records: [SpaceRecord] = []
    public private(set) var pending: PendingMeasurement?

    public init() {}

    public mutating func begin(_ source: MeasurementSource, before: SpaceSnapshot, id: UUID = UUID()) throws {
        guard pending == nil else { throw Failure.alreadyStarted }
        guard !records.contains(where: { $0.id == id }) else { throw Failure.duplicateID }
        if let latest = records.first, before.capturedAt < latest.after.capturedAt {
            throw Failure.invalidTime
        }
        pending = PendingMeasurement(id: id, source: source, before: before)
    }

    public mutating func finish(_ start: PendingMeasurement, after: SpaceSnapshot) throws {
        guard start == pending else { throw Failure.staleMeasurement }
        let record = try SpaceRecord(start: start, after: after)
        records.insert(record, at: 0)
        pending = nil
    }

    public mutating func abandon(_ start: PendingMeasurement) throws {
        guard start == pending else { throw Failure.staleMeasurement }
        pending = nil
    }

    /// 仅合计各测量区间内的有符号差值，不包含区间之间的变化。
    public func sumOfChanges() throws -> Int64? {
        guard !records.isEmpty else { return nil }
        var sum: Int64 = 0
        for record in records {
            let (next, overflow) = sum.addingReportingOverflow(record.change)
            guard !overflow else { throw Failure.sumOverflow }
            sum = next
        }
        return sum
    }

    private enum CodingKeys: CodingKey { case version, records, pending }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(1, forKey: .version)
        try fields.encode(records, forKey: .records)
        try fields.encode(pending, forKey: .pending)
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard try fields.decode(Int.self, forKey: .version) == 1 else { throw Failure.unsupportedVersion }
        records = try fields.decode([SpaceRecord].self, forKey: .records)
        pending = try fields.decode(PendingMeasurement?.self, forKey: .pending)
        var ids = Set<UUID>()
        if let pending { ids.insert(pending.id) }
        var nextStart = pending?.before.capturedAt
        for record in records {
            guard ids.insert(record.id).inserted else { throw Failure.duplicateID }
            if let nextStart, record.after.capturedAt > nextStart { throw Failure.invalidTime }
            nextStart = record.start.before.capturedAt
        }
    }
}
