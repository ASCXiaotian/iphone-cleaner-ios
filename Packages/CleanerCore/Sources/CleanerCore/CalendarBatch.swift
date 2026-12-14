import Foundation

/// 适配器独占一个事件库并串行执行。reset 后丢弃所有旧对象，重取时按实例身份核对。
public protocol CalendarBatchStore: AnyObject {
    var access: CalendarAccess { get }
    var inForeground: Bool { get }
    func reset()
    func reloadReview() throws -> CalendarReview
    /// 日志只持久化匿名序号或加盐摘要和状态，禁止写入原始 ID、事件内容或系统错误原文。
    func recordIntent(batchID: UUID, removals: [CalendarReview.Removal], affectedIDs: [String]) throws
    func write(_ data: Data, format: CalendarSnapshot.Format, batchID: UUID) throws
    func readBack(_ format: CalendarSnapshot.Format, batchID: UUID) throws -> Data
    /// 仅当两个实际文件都通过首轮核验，才可将对应的内容摘要绑定到待处理日志。
    func recordVerifiedFiles(_ snapshot: CalendarSnapshot, batchID: UUID) throws
    /// 只暂存对应实例与范围，禁止在这里提交。
    func stage(_ removal: CalendarReview.Removal) throws
    /// 用无暂存的读取视图再次核对，不能把本批的暂存当成系统变化。
    func reviewBeforeCommit() throws -> CalendarReview
    func commit() throws
    /// 只有完整重取后核实不存在才能返回 absent，读取失败、身份不明或不可见时不能推断已删除。
    func refetch(id: String) throws -> CalendarBatch.Presence
    func recordResult(_ report: CalendarBatch.Report) throws
}

/// 每次用户确认只执行一次。平台在权限、资源、选择、前后台等变更时同步撤销确认。
public final class CalendarBatch {
    public enum Failure: Error { case alreadyUsed, cancelled, background }
    public enum Presence: Sendable { case present, absent, unknown }
    public enum Submission: Sendable { case notSubmitted, committed, unknown }
    public struct Report {
        public let batchID: UUID
        public let affectedIDs: [String]
        public let attempted: Set<String>
        /// commit 抛错时提交结果不明。reset 只能清除尚未提交的改动。
        public let submission: Submission
        public let failure: Error?
        /// 中止后重取的观察结果和原始错误分开报告。缺失不能归因于本批。
        public let afterReset: [String: Presence]
        public let refetchErrors: [String: Error]
        public fileprivate(set) var journalError: Error?

        /// 缺少成功回执时，即使已经读不到日程也不记为成功。
        public var states: [ToolState] {
            affectedIDs.map { id in
                if submission == .notSubmitted { return attempted.contains(id) ? .failed : .pending }
                switch afterReset[id] {
                case .present: return .failed
                case .absent where submission == .committed: return .completed
                default: return .unknown
                }
            }
        }
    }

    private let id: UUID
    private let review: CalendarReview
    private var used = false

    public init(id: UUID, confirmed: CalendarReview,
                futureConfirmation: CalendarReview.FutureConfirmation? = nil) throws {
        try confirmed.validate(futureConfirmation)
        self.id = id
        review = confirmed
    }

    public func run(in store: CalendarBatchStore, isCancelled: () -> Bool) throws -> Report {
        guard !used else { throw Failure.alreadyUsed }
        used = true
        let ids = review.selected.map(\.id)

        func checkAccess() throws {
            guard store.access == review.scan.access else { throw CalendarReview.Rejection.accessDenied }
        }
        func checkActive() throws {
            guard !isCancelled() else { throw Failure.cancelled }
            guard store.inForeground else { throw Failure.background }
            try checkAccess()
        }
        func revalidate() throws {
            try checkActive()
            guard try store.reloadReview() == review else { throw CalendarReview.Rejection.changedSinceConfirmation }
        }
        func verifyFiles(_ snapshot: CalendarSnapshot) throws {
            for format in [CalendarSnapshot.Format.json, .ics] {
                try checkActive()
                try snapshot.verify(readBack: store.readBack(format, batchID: id), format: format)
            }
        }

        var logged = false
        var submission = Submission.notSubmitted
        var attempted = Set<String>()
        var failure: Error?
        store.reset()
        do {
            try revalidate()
            try checkActive()
            try store.recordIntent(batchID: id, removals: review.removals, affectedIDs: ids)
            logged = true
            try checkActive()
            let snapshot = try CalendarSnapshot(review: review, batchID: id)
            try checkActive()
            try store.write(snapshot.json, format: .json, batchID: id)
            try checkActive()
            try store.write(snapshot.ics, format: .ics, batchID: id)
            try verifyFiles(snapshot)
            try checkActive()
            try store.recordVerifiedFiles(snapshot, batchID: id)
            try revalidate()
            for removal in review.removals {
                try checkActive()
                if removal.span == .futureEvents {
                    attempted.formUnion(try review.scan.futureEvents(from: removal.id).map(\.id))
                } else {
                    attempted.insert(removal.id)
                }
                try store.stage(removal)
            }
            // 长批次暂存期间用户或文件提供方可能替换了导出文件，必须与第一次的原始字节再比一次。
            try verifyFiles(snapshot)
            try checkActive()
            guard try store.reviewBeforeCommit() == review else {
                throw CalendarReview.Rejection.changedSinceConfirmation
            }
            try checkActive()
            submission = .unknown
            try store.commit()
            submission = .committed
        } catch {
            failure = error
        }
        // reset 只丢弃未提交的编辑。即使提交成功也要丢掉旧对象，重新核实每一次。
        store.reset()
        var observed = [String: Presence]()
        var errors = [String: Error]()
        for id in ids {
            do {
                try checkAccess()
                observed[id] = try store.refetch(id: id)
                try checkAccess()
            } catch {
                observed[id] = .unknown
                errors[id] = error
            }
        }
        var report = Report(batchID: id, affectedIDs: ids, attempted: attempted, submission: submission,
                            failure: failure, afterReset: observed, refetchErrors: errors)
        if logged {
            do { try store.recordResult(report) }
            catch { report.journalError = error }
        }
        return report
    }
}
