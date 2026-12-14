import Foundation

public enum PhotoFacts {
    public static func duration(_ interval: TimeInterval) -> String {
        guard interval >= 0, let seconds = Int(exactly: interval.rounded(.down)) else { return "未知" }
        func padded(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        let minutes = seconds / 60
        let prefix = minutes < 60 ? "\(minutes)" : "\(minutes / 60):\(padded(minutes % 60))"
        return prefix + ":" + padded(seconds % 60)
    }

    /// 只接收整数。拒绝布尔、浮点、负值以及超出公开 Int 范围的数。
    public static func bytes(_ number: NSNumber?) -> UInt64? {
        guard let number, ["s", "S", "i", "I", "l", "L", "q", "Q"].contains(String(cString: number.objCType)),
              let value = Int64(number.stringValue) else { return nil }
        return UInt64(exactly: value)
    }

    public enum Resource: Hashable { case photo, alternate, paired, video, derivative, unsupported }

    // 一个原件集合只算一次。排除编辑渲染、调整基底和调整数据，不用派生版本补缺。
    public static func originals(_ resources: [Resource], video: Bool, live: Bool) -> [Int]? {
        let indexes = resources.indices.filter { resources[$0] != .derivative }
        let roles = indexes.map { resources[$0] }
        var expected: Set<Resource> = video ? [.video] : [.photo]
        if !video && roles.contains(.alternate) { expected.insert(.alternate) }
        if live && !video { expected.insert(.paired) }
        guard !(live && video), roles.count == expected.count, Set(roles) == expected else { return nil }
        return indexes
    }

    public static func total(_ parts: [UInt64?]) -> UInt64? {
        guard !parts.isEmpty else { return nil }
        var bytes: UInt64 = 0
        for part in parts {
            guard let part else { return nil }
            let (sum, overflow) = bytes.addingReportingOverflow(part)
            guard !overflow else { return nil }
            bytes = sum
        }
        return bytes
    }

    public enum RequestError { case cancelled, networkRequired, other }

    public static func location(hasOriginal: Bool, inCloud: Bool, error: RequestError?) -> MediaItem.Location {
        switch error {
        case .networkRequired: return .cloud
        case .cancelled, .other: return .unknown
        case nil:
            if hasOriginal { return .local }
            return inCloud ? .cloud : .unknown
        }
    }

    public static func newer(_ lhs: MediaItem, _ rhs: MediaItem) -> Bool {
        if lhs.creationDate == rhs.creationDate { return lhs.id < rhs.id }
        guard let date = lhs.creationDate else { return false }
        return rhs.creationDate.map { date > $0 } ?? true
    }

    public static func larger(_ lhs: MediaItem, _ rhs: MediaItem) -> Bool {
        if lhs.sizeBytes == rhs.sizeBytes { return newer(lhs, rhs) }
        guard let bytes = lhs.sizeBytes else { return false }
        return rhs.sizeBytes.map { bytes > $0 } ?? true
    }
}

public enum PhotoNotice {
    public static let destination = "系统「最近删除」通常保留约 30 天，期间仍可能占用空间，本机可用空间不一定马上增加。能否恢复取决于系统「照片」，iCloud 空间不足时可能立即删除。本 App 不提供永久删除，也不会清空「最近删除」。"
    public static let wholeAsset = "将移走整个资源，包括实况照片的配对视频、连拍项目和编辑历史。"
    public static let limited = "当前仅统计已授权部分照片，不代表整库。"
}

public struct PhotoEstimate: Equatable, Codable, Sendable {
    /// 只有经过回读的转换才有此字段。knownBytes 仍为原件，localBytes 在历史中记录净省。
    public let copyBytes: UInt64?
    public let count: Int
    public let knownBytes: UInt64?
    public let unknownSizeCount: Int
    public let localBytes: UInt64?
    public let localCount: Int
    public let cloudCount: Int
    public let uncertainCount: Int

    public init(_ items: [MediaItem], subtractingCopy copy: UInt64? = nil) throws {
        copyBytes = copy
        let sizes = items.compactMap(\.sizeBytes)
        let local = items.filter { $0.location == .local }
        let localSizes = local.compactMap(\.sizeBytes)
        count = items.count
        knownBytes = PhotoFacts.total(sizes)
        if !sizes.isEmpty && knownBytes == nil { throw DeletionReview.Rejection.sizeOverflow }
        unknownSizeCount = count - sizes.count
        if let copy {
            guard items.count == 1, let original = localSizes.first, original > 0, copy > 0
            else { throw DeletionReview.Rejection.invalidCandidates }
            localBytes = original - min(original, copy)
        } else {
            localBytes = PhotoFacts.total(localSizes)
        }
        localCount = local.count
        cloudCount = items.filter { $0.location == .cloud }.count
        uncertainCount = count - localCount - cloudCount
    }

    func validBatch(for source: MeasurementSource) -> Bool {
        if let copyBytes {
            guard source == .livePhotos || source == .videoCompression,
                  count == 1, localCount == 1, let knownBytes, knownBytes > 0, copyBytes > 0,
                  localBytes == knownBytes - min(knownBytes, copyBytes) else { return false }
        } else if source == .videoCompression {
            return false
        }
        guard (1...DeletionReview.batchLimit).contains(count),
              [unknownSizeCount, localCount, cloudCount, uncertainCount].allSatisfy({ (0...count).contains($0) })
        else { return false }
        return localCount + cloudCount + uncertainCount == count &&
            (knownBytes == nil) == (unknownSizeCount == count) &&
            (localBytes ?? 0) <= (knownBytes ?? 0) &&
            (localBytes == nil || (localCount > 0 && knownBytes != nil)) &&
            (localCount <= unknownSizeCount || localBytes != nil)
    }
}
