import Foundation

/// 一个批次的不可变快照。确认后用最新元数据重建，保留本批的时间基准。
public struct DeletionReview: Equatable {
    public static let batchLimit = 500
    public static let initialSelection: [String] = []

    public enum ListKind: Equatable {
        case screenshots, largeVideos, screenRecordings, blurryPhotos, darkPhotos, livePhotos

        public var mediaKind: MediaItem.Kind {
            switch self {
            case .largeVideos, .screenRecordings: return .video
            case .screenshots, .blurryPhotos, .darkPhotos, .livePhotos: return .photo
            }
        }
    }

    public enum Rejection: Error {
        case emptySelection
        case unknownItem
        case batchTooLarge
        case ineligibleItem
        case invalidCandidates
        case sizeOverflow
        case missingConfirmation
        case changedSinceConfirmation
        case invalidFullGroupConfirmation
    }

    public struct Summary: Equatable {
        public let selectedCount: Int
        public let favoriteCount: Int
        public let sharedLibraryCount: Int
        public let unclassifiedCount: Int
        public let recentCount: Int
        public let protectedCount: Int
        public let knownBytes: UInt64?
        public let unknownSizeCount: Int
        public let fullGroups: [MediaGroup]
        public let estimate: PhotoEstimate
        public var needsBatchConfirmation: Bool {
            selectedCount >= 20 || (estimate.localBytes ?? 0) >= 500_000_000
        }
    }

    /// 只有用户逐组点按「仍然全部移入」才应生成，绑定当时的整批快照。
    public struct FullGroupConfirmation {
        fileprivate let review: DeletionReview
        fileprivate let groupID: String
    }

    public let groups: [MediaGroup]
    public let listKind: ListKind?
    public let candidates: [MediaItem]
    public let selectedIDs: Set<String>
    public let referenceDate: Date
    public let authorizationRevision: String
    public let summary: Summary

    public init(groups: [MediaGroup], selectedIDs: [String],
                referenceDate: Date, authorizationRevision: String) throws {
        try self.init(items: groups.flatMap(\.items), groups: groups, listKind: nil,
                      selectedIDs: selectedIDs, referenceDate: referenceDate,
                      authorizationRevision: authorizationRevision)
    }

    /// 非分组扫描不接收分组器的摘要或感知哈希，避免展平整组后跳过逐组确认。
    public init(list: ListKind, items: [MediaItem], selectedIDs: [String],
                referenceDate: Date, authorizationRevision: String) throws {
        let kind = list.mediaKind
        guard items.allSatisfy({ $0.kind == kind && !$0.visionCandidate && $0.fingerprint == nil && $0.visualHash == nil })
        else { throw Rejection.invalidCandidates }
        try self.init(items: items, groups: [], listKind: list, selectedIDs: selectedIDs,
                      referenceDate: referenceDate, authorizationRevision: authorizationRevision)
    }

    private init(items: [MediaItem], groups: [MediaGroup], listKind: ListKind?,
                 selectedIDs: [String], referenceDate: Date, authorizationRevision: String) throws {
        try validateIDs([authorizationRevision])
        try validateIDs(items.map(\.id))
        try validateIDs(selectedIDs)
        guard referenceDate.timeIntervalSinceReferenceDate.isFinite,
              items.allSatisfy({
                  $0.creationDate?.timeIntervalSinceReferenceDate.isFinite != false &&
                  $0.editDate?.timeIntervalSinceReferenceDate.isFinite != false
              }) else { throw Rejection.invalidCandidates }
        guard !selectedIDs.isEmpty else { throw Rejection.emptySelection }
        guard selectedIDs.count <= Self.batchLimit else { throw Rejection.batchTooLarge }

        let selection = Set(selectedIDs)
        let selected = items.filter { selection.contains($0.id) }
        guard selected.count == selection.count else { throw Rejection.unknownItem }
        let ordered = groups.sorted { $0.recommendedID < $1.recommendedID }
        let fullGroups = ordered.filter { group in
            group.items.allSatisfy { selection.contains($0.id) }
        }

        var favorites = 0, shared = 0, recent = 0, protected = 0
        var unclassified = 0
        let start = referenceDate.addingTimeInterval(-7 * 24 * 60 * 60)
        for item in selected {
            guard item.eligible,
                  let version = item.version, !version.isEmpty,
                  version == version.trimmingCharacters(in: .whitespacesAndNewlines)
            else { throw Rejection.ineligibleItem }

            let isShared = item.source == .sharedLibrary
            let uncertain = item.source == .unclassifiedLibrary
            let isRecent = item.creationDate.map { $0 >= start && $0 <= referenceDate } ?? false
            if item.isFavorite { favorites += 1 }
            if isShared { shared += 1 }
            if isRecent { recent += 1 }
            if uncertain { unclassified += 1 }
            if item.isFavorite || isShared || uncertain || isRecent { protected += 1 }
        }

        let estimate = try PhotoEstimate(selected)
        self.groups = ordered
        self.listKind = listKind
        self.candidates = items.sorted { $0.id < $1.id }
        self.selectedIDs = selection
        self.referenceDate = referenceDate
        self.authorizationRevision = authorizationRevision
        self.summary = Summary(
            selectedCount: selected.count, favoriteCount: favorites,
            sharedLibraryCount: shared, unclassifiedCount: unclassified, recentCount: recent,
            protectedCount: protected, knownBytes: estimate.knownBytes,
            unknownSizeCount: estimate.unknownSizeCount, fullGroups: fullGroups, estimate: estimate
        )
    }

    public func confirmEntireGroup(_ group: MediaGroup) throws -> FullGroupConfirmation {
        guard summary.fullGroups.contains(group) else { throw Rejection.invalidFullGroupConfirmation }
        return FullGroupConfirmation(review: self, groupID: group.recommendedID)
    }

    public func validate(confirmedReview: DeletionReview?,
                         fullGroupConfirmations: [FullGroupConfirmation] = []) throws {
        guard let confirmedReview else { throw Rejection.missingConfirmation }
        guard self == confirmedReview else { throw Rejection.changedSinceConfirmation }
        let expected = summary.fullGroups.map(\.recommendedID)
        guard fullGroupConfirmations.count == expected.count,
              fullGroupConfirmations.allSatisfy({ $0.review == self }),
              Set(fullGroupConfirmations.map(\.groupID)) == Set(expected)
        else { throw Rejection.invalidFullGroupConfirmation }
    }
}
