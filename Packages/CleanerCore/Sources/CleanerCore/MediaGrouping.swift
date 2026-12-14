import Foundation

public struct MediaItem: Equatable {
    public enum Kind: Hashable { case photo, video }
    public enum Source: Equatable {
        case personalLibrary, sharedLibrary, sharedAlbum, unknown
        // 合法的 typeUserLibrary，无法进一步核实个人或共享图库。
        case unclassifiedLibrary
    }
    public enum Location: Equatable { case local, cloud, unknown }

    public let id: String
    public let kind: Kind
    public let fingerprint: String?
    public let visualHash: UInt64?
    public let isFavorite: Bool
    public let isEdited: Bool
    public let editDate: Date?
    public let creationDate: Date?
    public let pixelCount: UInt64
    public let source: Source
    public let canDelete: Bool
    public let version: String?
    public let sizeBytes: UInt64?
    public let location: Location
    public let visionCandidate: Bool
    public var eligible: Bool {
        canDelete && (source == .personalLibrary || source == .sharedLibrary || source == .unclassifiedLibrary)
    }

    public init(id: String, kind: Kind = .photo, fingerprint: String? = nil,
                visualHash: UInt64? = nil, isFavorite: Bool = false, isEdited: Bool = false,
                editDate: Date? = nil, creationDate: Date? = nil, pixelCount: UInt64 = 0,
                source: Source = .unknown, canDelete: Bool = false, version: String? = nil,
                sizeBytes: UInt64? = nil, location: Location = .local, visionCandidate: Bool = false) {
        self.id = id
        self.kind = kind
        self.fingerprint = fingerprint
        self.visualHash = visualHash
        self.isFavorite = isFavorite
        self.isEdited = isEdited
        self.editDate = editDate
        self.creationDate = creationDate
        self.pixelCount = pixelCount
        self.source = source
        self.canDelete = canDelete
        self.version = version
        self.sizeBytes = sizeBytes
        self.location = location
        self.visionCandidate = visionCandidate
    }

    fileprivate func preferred(over other: MediaItem) -> Bool {
        if isFavorite != other.isFavorite { return isFavorite }
        if isEdited != other.isEdited { return isEdited }
        if isEdited, editDate != other.editDate { return newer(editDate, than: other.editDate) }
        if creationDate != other.creationDate { return newer(creationDate, than: other.creationDate) }
        return id < other.id
    }

    private func newer(_ date: Date?, than other: Date?) -> Bool {
        guard let date else { return false }
        guard let other else { return true }
        return date > other
    }
}

public struct MediaGroup: Equatable {
    public enum Match: Equatable { case duplicate, similar }

    public let match: Match
    public let items: [MediaItem]
    public var recommendedID: String { items[0].id }
    public var initialSelection: [String] { [] }

    // 仅由本文件的分组器产生，每组至少两项。
    fileprivate init(match: Match, items: [MediaItem]) {
        self.match = match
        self.items = items.sorted { $0.preferred(over: $1) }
    }
}

public enum MediaGrouping {
    // 同一批只接受 Vision revision 1 的距离。逐张与组内所有成员比较，单批有界。
    public static let visionBatchLimit = 32

    public static func visionGroups(_ items: [MediaItem],
                                    distance: (String, String) -> Float?) throws -> [MediaGroup] {
        try validateIDs(items.map(\.id))
        guard items.count <= visionBatchLimit,
              items.allSatisfy({ $0.visionCandidate && $0.kind == .photo })
        else { throw DeletionReview.Rejection.invalidCandidates }
        var groups: [[MediaItem]] = []
        for item in items.sorted(by: { $0.id < $1.id }) {
            let match = groups.firstIndex { group in
                group.allSatisfy { other in
                    guard let d = distance(item.id, other.id) else { return false }
                    return (0...5).contains(d)
                }
            }
            if let match {
                groups[match].append(item)
            } else {
                groups.append([item])
            }
        }
        return groups.filter { $0.count > 1 }.map { MediaGroup(match: .similar, items: $0) }
    }

    private struct ExactKey: Hashable {
        let kind: MediaItem.Kind
        let fingerprint: String
    }

    /// 输入为同一算法生成的摘要与可选的 64 位感知哈希。每项最多属于一组。
    public static func groups(for items: [MediaItem]) throws -> [MediaGroup] {
        try validateIDs(items.map(\.id))
        var exact: [ExactKey: [MediaItem]] = [:]
        for item in items {
            guard let value = item.fingerprint, !value.isEmpty,
                  value == value.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            let key = ExactKey(kind: item.kind, fingerprint: value)
            exact[key, default: []].append(item)
        }

        var groups = exact.values.filter { $0.count >= 2 }.map {
            MediaGroup(match: .duplicate, items: $0)
        }
        let groupedIDs = Set(groups.flatMap { $0.items.map(\.id) })

        // 小批量预览。与组内每张照片都足够接近才加入，避免 A≈B≈C 导致 A 与 C 误分组。
        var clusters: [[(item: MediaItem, hash: UInt64)]] = []
        for item in items.sorted(by: { $0.id < $1.id }) {
            guard item.kind == .photo, let hash = item.visualHash,
                  !groupedIDs.contains(item.id) else { continue }
            let index = clusters.firstIndex { cluster in
                cluster.allSatisfy { (hash ^ $0.hash).nonzeroBitCount <= 4 }
            }
            if let index {
                clusters[index].append((item, hash))
            } else {
                clusters.append([(item, hash)])
            }
        }
        for cluster in clusters where cluster.count >= 2 {
            groups.append(MediaGroup(match: .similar, items: cluster.map(\.item)))
        }
        return groups.sorted { $0.recommendedID < $1.recommendedID }
    }
}
