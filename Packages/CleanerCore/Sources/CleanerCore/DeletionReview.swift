/// 仅用于逐组复核。界面在用户明确确认后保存当时的快照，提交前用最新数据重新构造。
public struct DeletionReview: Equatable {
    public enum Rejection: Error {
        case emptySelection
        case unknownItem
        case entireGroup
        case includesRecommended
        case missingConfirmation
        case changedSinceConfirmation
    }

    public let group: MediaGroup
    public let selectedIDs: Set<String>

    public init(group: MediaGroup, selectedIDs: [String]) throws {
        try validateIDs(selectedIDs)
        let selection = Set(selectedIDs)
        guard !selection.isEmpty else { throw Rejection.emptySelection }
        guard selection.isSubset(of: Set(group.items.map(\.id))) else { throw Rejection.unknownItem }
        guard selection.count < group.items.count else { throw Rejection.entireGroup }
        guard !selection.contains(group.recommendedID) else { throw Rejection.includesRecommended }
        self.group = group
        self.selectedIDs = selection
    }

    public func validate(confirmedReview: DeletionReview?) throws {
        guard let confirmedReview else { throw Rejection.missingConfirmation }
        guard self == confirmedReview else { throw Rejection.changedSinceConfirmation }
    }
}
