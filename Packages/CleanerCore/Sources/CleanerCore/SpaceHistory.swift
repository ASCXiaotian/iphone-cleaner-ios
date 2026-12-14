import Foundation

/// 稳定的存储键与界面名称分开。手动测量没有可核实的删除项数或预计释放量。
public enum MeasurementSource: String, Codable, Sendable {
    case overview, wechat, qq, douyin, rednote, safari
    case screenshots, largeVideos, similarPhotos, screenRecordings, blurryPhotos, darkPhotos
    case livePhotos, videoCompression, qualityPhotos

    var isPhoto: Bool {
        switch self {
        case .screenshots, .largeVideos, .similarPhotos, .screenRecordings, .blurryPhotos, .darkPhotos: return true
        case .livePhotos, .videoCompression, .qualityPhotos: return true
        case .overview, .wechat, .qq, .douyin, .rednote, .safari: return false
        }
    }

    public var title: String {
        switch self {
        case .overview: return "空间总览"
        case .wechat: return "微信"
        case .qq: return "QQ"
        case .douyin: return "抖音"
        case .rednote: return "小红书"
        case .safari: return "Safari"
        case .screenshots: return "截图"
        case .largeVideos: return "大视频"
        case .similarPhotos: return "相似照片"
        case .screenRecordings: return "录屏"
        case .blurryPhotos: return "模糊照片"
        case .darkPhotos: return "过暗照片"
        case .livePhotos: return "Live Photo"
        case .videoCompression: return "视频压缩"
        case .qualityPhotos: return "模糊与过暗"
        }
    }
}

public struct PendingMeasurement: Equatable, Codable, Sendable {
    public let id: UUID
    public let source: MeasurementSource
    public let before: SpaceSnapshot
}

public struct SpaceRecord: Equatable, Identifiable, Codable, Sendable {
    public let photo: PhotoEstimate?
    public let start: PendingMeasurement
    public let after: SpaceSnapshot
    public var id: UUID { start.id }
    public var change: Int64 { after.availableBytes - start.before.availableBytes }

    fileprivate init(start: PendingMeasurement, after: SpaceSnapshot, photo: PhotoEstimate? = nil) throws {
        guard start.source.isPhoto == (photo != nil), photo?.validBatch(for: start.source) != false
        else { throw SpaceHistory.Failure.invalidArchive }
        self.photo = photo
        guard after.capturedAt > start.before.capturedAt else { throw SpaceHistory.Failure.invalidTime }
        guard after.totalBytes == start.before.totalBytes else { throw SpaceHistory.Failure.capacityChanged }
        self.start = start
        self.after = after
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(start: fields.decode(PendingMeasurement.self, forKey: .start),
                      after: fields.decode(SpaceSnapshot.self, forKey: .after),
                      photo: fields.decodeIfPresent(PhotoEstimate.self, forKey: .photo))
    }
}

/// PhotoKit 是整批原子提交。每个匿名目标共享同一结果，不推断中断时的完成数。
public struct PhotoLog: Equatable, Codable, Sendable {
    public enum Status: String, Codable, Sendable {
        case prepared, cancelled, failed, moved

        public func retrySelection(_ selected: Set<String>) -> Set<String> {
            self == .cancelled || self == .failed ? selected : []
        }
    }
    public let start: PendingMeasurement
    public let estimate: PhotoEstimate
    public let targets: [String]
    public fileprivate(set) var status: Status
    public var requiresAttention: Bool { status == .prepared || status == .moved }

    fileprivate func validate() throws {
        try validateIDs(targets)
        guard start.source.isPhoto, estimate.validBatch(for: start.source), targets.count == estimate.count
        else { throw SpaceHistory.Failure.invalidArchive }
    }
}

/// 只允许一条手动测量。相册批次独立计时，不结束或覆盖手动测量。
public struct SpaceHistory: Equatable, Codable, Sendable {
    public enum Failure: Error {
        case invalidSample, invalidTime, capacityChanged, invalidArchive, unsupportedVersion
        case alreadyStarted, staleMeasurement, duplicateID, sumOverflow
    }

    public private(set) var records: [SpaceRecord] = []
    public private(set) var pending: PendingMeasurement?
    public private(set) var photoLog: PhotoLog?

    public init() {}

    public mutating func preparePhoto(id: UUID, source: MeasurementSource, estimate: PhotoEstimate,
                                      targets: [String], before: SpaceSnapshot) throws {
        guard photoLog?.requiresAttention != true, photoLog?.start.id != id,
              pending?.id != id, !records.contains(where: { $0.id == id })
        else { throw Failure.alreadyStarted }
        guard before.capturedAt >= (records.first?.after.capturedAt ?? .distantPast),
              before.capturedAt >= (pending?.before.capturedAt ?? .distantPast) else { throw Failure.invalidTime }
        let log = PhotoLog(start: PendingMeasurement(id: id, source: source, before: before),
                           estimate: estimate, targets: targets, status: .prepared)
        try log.validate()
        photoLog = log
    }

    public mutating func settlePhoto(id: UUID, status: PhotoLog.Status, after: SpaceSnapshot?) throws {
        guard var log = photoLog, log.start.id == id, log.status == .prepared, status != .prepared
        else { throw Failure.staleMeasurement }
        if let after {
            guard status == .moved else { throw Failure.invalidArchive }
            let record = try SpaceRecord(start: log.start, after: after, photo: log.estimate)
            guard after.capturedAt >= (records.first?.after.capturedAt ?? .distantPast)
            else { throw Failure.invalidTime }
            records.insert(record, at: 0)
            photoLog = nil
        } else {
            log.status = status
            photoLog = log
        }
    }

    public mutating func acknowledgePhoto(_ log: PhotoLog) throws {
        guard log == photoLog else { throw Failure.staleMeasurement }
        photoLog = nil
    }

    public mutating func begin(_ source: MeasurementSource, before: SpaceSnapshot, id: UUID = UUID()) throws {
        guard pending == nil, !source.isPhoto, id != photoLog?.start.id else { throw Failure.alreadyStarted }
        guard !records.contains(where: { $0.id == id }) else { throw Failure.duplicateID }
        if let latest = records.first, before.capturedAt < latest.after.capturedAt {
            throw Failure.invalidTime
        }
        pending = PendingMeasurement(id: id, source: source, before: before)
    }

    public mutating func finish(_ start: PendingMeasurement, after: SpaceSnapshot) throws {
        guard start == pending else { throw Failure.staleMeasurement }
        let record = try SpaceRecord(start: start, after: after)
        guard after.capturedAt >= (records.first?.after.capturedAt ?? .distantPast) else { throw Failure.invalidTime }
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

    private enum CodingKeys: CodingKey { case version, records, pending, photoLog }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(1, forKey: .version)
        try fields.encode(records, forKey: .records)
        try fields.encode(pending, forKey: .pending)
        try fields.encodeIfPresent(photoLog, forKey: .photoLog)
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard try fields.decode(Int.self, forKey: .version) == 1 else { throw Failure.unsupportedVersion }
        records = try fields.decode([SpaceRecord].self, forKey: .records)
        pending = try fields.decode(PendingMeasurement?.self, forKey: .pending)
        photoLog = try fields.decodeIfPresent(PhotoLog.self, forKey: .photoLog)
        var ids = Set<UUID>()
        guard pending?.source.isPhoto != true else { throw Failure.invalidArchive }
        if let pending { ids.insert(pending.id) }
        if let photoLog {
            do { try photoLog.validate() }
            catch { throw Failure.invalidArchive }
            guard ids.insert(photoLog.start.id).inserted else { throw Failure.duplicateID }
        }
        var nextManual = pending?.before.capturedAt
        var nextPhoto: Date?
        var nextEnd: Date?
        for record in records {
            guard ids.insert(record.id).inserted else { throw Failure.duplicateID }
            if let nextEnd, record.after.capturedAt > nextEnd { throw Failure.invalidTime }
            nextEnd = record.after.capturedAt
            let nextStart = record.photo == nil ? nextManual : nextPhoto
            if let nextStart, record.after.capturedAt > nextStart { throw Failure.invalidTime }
            if record.photo == nil { nextManual = record.start.before.capturedAt }
            else { nextPhoto = record.start.before.capturedAt }
        }
    }
}
