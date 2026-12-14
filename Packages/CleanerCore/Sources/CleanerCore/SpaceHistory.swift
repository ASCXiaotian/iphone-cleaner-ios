import Foundation

/// 稳定的存储键与界面名称分开。手动测量没有可核实的删除项数或预计释放量。
public enum MeasurementSource: String, Codable, Sendable {
    case overview, wechat, qq, douyin, rednote, safari
    case bilibili, taobao, kuaishou, systemData
    case screenshots, largeVideos, similarPhotos, screenRecordings, blurryPhotos, darkPhotos
    case livePhotos, videoCompression, qualityPhotos
    case authorizedFiles

    var isPhoto: Bool {
        switch self {
        case .screenshots, .largeVideos, .similarPhotos, .screenRecordings, .blurryPhotos, .darkPhotos: return true
        case .livePhotos, .videoCompression, .qualityPhotos: return true
        case .authorizedFiles: return false
        case .overview, .wechat, .qq, .douyin, .rednote, .safari: return false
        case .bilibili, .taobao, .kuaishou, .systemData: return false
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
        case .bilibili: return "哔哩哔哩"
        case .taobao: return "淘宝"
        case .kuaishou: return "快手"
        case .systemData: return "iOS 系统数据暴涨排查指南"
        case .screenshots: return "截图"
        case .largeVideos: return "大视频"
        case .similarPhotos: return "相似照片"
        case .screenRecordings: return "录屏"
        case .blurryPhotos: return "模糊照片"
        case .darkPhotos: return "过暗照片"
        case .livePhotos: return "Live Photo"
        case .videoCompression: return "视频压缩"
        case .qualityPhotos: return "模糊与过暗"
        case .authorizedFiles: return "授权文件夹"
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
    public let files: FolderLog?
    public let start: PendingMeasurement
    public let after: SpaceSnapshot
    public var id: UUID { start.id }
    public var change: Int64 { after.availableBytes - start.before.availableBytes }

    fileprivate init(start: PendingMeasurement, after: SpaceSnapshot, photo: PhotoEstimate? = nil,
                     files: FolderLog? = nil) throws {
        guard (start.source == .authorizedFiles) == (files != nil) else { throw SpaceHistory.Failure.invalidArchive }
        if let files {
            try files.validate()
            guard files.start == start, files.completed > 0 else { throw SpaceHistory.Failure.invalidArchive }
        }
        // 结算和反序列化都只保留匿名状态，文件名不得进入长期历史。
        self.files = files?.withoutPaths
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
                      photo: fields.decodeIfPresent(PhotoEstimate.self, forKey: .photo),
                      files: fields.decodeIfPresent(FolderLog.self, forKey: .files))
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
    public private(set) var folderLog: FolderLog?

    public init() {}

    /// 仅还原独立存档里的待核对信息，不生成执行计划。兼容没有路径的旧批次。
    public mutating func restoreFolderLog(_ log: FolderLog) throws {
        try log.validate()
        let id = log.start.id
        guard folderLog == nil, pending?.id != id, photoLog?.start.id != id,
              !records.contains(where: { $0.id == id }) else { throw Failure.duplicateID }
        folderLog = log
    }

    public mutating func recordProgress(_ log: FolderLog) throws {
        try log.validate()
        let start = log.start
        // 缺少路径的旧日志只能人工核对关闭。
        guard log.relativePaths != nil, start.id != pending?.id, start.id != photoLog?.start.id,
              !records.contains(where: { $0.id == start.id }),
              start.before.capturedAt >= (records.first?.after.capturedAt ?? .distantPast),
              start.before.capturedAt >= (pending?.before.capturedAt ?? .distantPast)
        else { throw Failure.invalidArchive }
        if let current = folderLog {
            guard current.start == start, current.relativePaths == log.relativePaths,
                  current.states.count == log.states.count,
                  current.completed <= log.completed else { throw Failure.staleMeasurement }
        } else {
            guard log.remaining == log.states.count else { throw Failure.staleMeasurement }
        }
        folderLog = log
    }

    /// 正常结算时只保存匿名结果。人工核对传 nil，清除本批日志且不补记空间变化。
    public mutating func closeFolderLog(_ log: FolderLog, after: SpaceSnapshot?) throws {
        guard folderLog == log else { throw Failure.staleMeasurement }
        if let after {
            guard log.relativePaths != nil else { throw Failure.staleMeasurement }
            let record = try SpaceRecord(start: log.start, after: after, files: log)
            guard log.start.before.capturedAt >= (records.first?.after.capturedAt ?? .distantPast)
            else { throw Failure.invalidTime }
            records.insert(record, at: 0)
        }
        folderLog = nil
    }

    public mutating func preparePhoto(id: UUID, source: MeasurementSource, estimate: PhotoEstimate,
                                      targets: [String], before: SpaceSnapshot) throws {
        guard photoLog?.requiresAttention != true, photoLog?.start.id != id, folderLog?.start.id != id,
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
        guard pending == nil, !source.isPhoto, source != .authorizedFiles,
              id != photoLog?.start.id, id != folderLog?.start.id else { throw Failure.alreadyStarted }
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

    private enum CodingKeys: CodingKey { case version, records, pending, photoLog, folderLog }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(1, forKey: .version)
        try fields.encode(records, forKey: .records)
        try fields.encode(pending, forKey: .pending)
        try fields.encodeIfPresent(photoLog, forKey: .photoLog)
        try fields.encodeIfPresent(folderLog, forKey: .folderLog)
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard try fields.decode(Int.self, forKey: .version) == 1 else { throw Failure.unsupportedVersion }
        records = try fields.decode([SpaceRecord].self, forKey: .records)
        pending = try fields.decode(PendingMeasurement?.self, forKey: .pending)
        photoLog = try fields.decodeIfPresent(PhotoLog.self, forKey: .photoLog)
        folderLog = try fields.decodeIfPresent(FolderLog.self, forKey: .folderLog)
        var ids = Set<UUID>()
        guard pending?.source.isPhoto != true, pending?.source != .authorizedFiles else { throw Failure.invalidArchive }
        if let pending { ids.insert(pending.id) }
        if let folderLog {
            try folderLog.validate()
            guard ids.insert(folderLog.start.id).inserted else { throw Failure.duplicateID }
        }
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
            let manual = record.photo == nil && record.files == nil
            let nextStart = manual ? nextManual : nextPhoto
            if let nextStart, record.after.capturedAt > nextStart { throw Failure.invalidTime }
            if manual { nextManual = record.start.before.capturedAt }
            else { nextPhoto = record.start.before.capturedAt }
        }
    }
}
