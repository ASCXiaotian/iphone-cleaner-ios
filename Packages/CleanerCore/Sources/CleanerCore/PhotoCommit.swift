import Foundation

/// 单次用户确认。主线程在最后一个同步区间用新值复核并交给平台。
public struct PhotoCommit {
    private enum Phase {
        case checking(DeletionReview, [DeletionReview.FullGroupConfirmation], Set<String>)
        case submitted, closed
    }
    private var phase: Phase
    private let id: UUID

    public init(id: UUID, confirmed: DeletionReview, groups: [DeletionReview.FullGroupConfirmation],
                visibleIDs: Set<String>, batchConfirmed: Bool) throws {
        try confirmed.validate(confirmedReview: confirmed, fullGroupConfirmations: groups)
        guard (!confirmed.summary.needsBatchConfirmation || batchConfirmed),
              confirmed.selectedIDs.isSubset(of: visibleIDs) else {
            throw DeletionReview.Rejection.missingConfirmation
        }
        self.id = id
        phase = .checking(confirmed, groups, visibleIDs)
    }

    public mutating func invalidate() {
        if case .checking = phase { phase = .closed }
    }

    public mutating func submit(current: DeletionReview, visibleIDs: Set<String>,
                                writable: Bool, targetIDs: [String],
                                perform: () throws -> Void) throws {
        guard case let .checking(confirmed, groups, scope) = phase
        else { throw DeletionReview.Rejection.missingConfirmation }
        phase = .closed
        guard writable, visibleIDs == scope,
              targetIDs.count == current.selectedIDs.count, Set(targetIDs) == current.selectedIDs
        else { throw DeletionReview.Rejection.changedSinceConfirmation }
        try current.validate(confirmedReview: confirmed, fullGroupConfirmations: groups)
        phase = .submitted
        try perform()
    }

    // 已提交后变更通知可能比系统回调更早到达。只有首次回调可以结算。
    public mutating func consumeCompletion(id: UUID) -> Bool {
        guard case .submitted = phase, self.id == id else { return false }
        phase = .closed
        return true
    }
}
