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
    /// 只暂存对应实例与范围，禁止在这里提交。
    func stage(_ removal: CalendarReview.Removal) throws
    func commit() throws
    /// 只有完整重取后核实不存在才能返回 absent，读取失败、身份不明或不可见时不能推断已删除。
    func refetch(id: String) throws -> CalendarBatch.Presence
    func recordResult(_ report: CalendarBatch.Report) throws
}

/// 每次用户确认只执行一次。平台在权限、资源、选择、前后台等变更时同步撤销确认。
public final class CalendarBatch {
    public enum Failure: Error { case alreadyUsed, cancelled, background }
    public enum Presence { case present, absent, unknown }
    public enum Submission { case notSubmitted, committed, unknown }
    public struct Report {
        public let batchID: UUID
        public let affectedIDs: [String]
        /// commit 抛错时提交结果不明。reset 只能清除尚未提交的改动。
        public let submission: Submission
        public let failure: Error?
        /// 中止后重取的观察结果和原始错误分开报告。缺失不能归因于本批。
        public let afterReset: [String: Presence]
        public let refetchErrors: [String: Error]
        public fileprivate(set) var journalError: Error?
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

        var logged = false
        var submission = Submission.notSubmitted
        var report: Report
        store.reset()
        do {
            try revalidate()
            let snapshot = try CalendarSnapshot(review: review, batchID: id)
            try checkActive()
            try store.recordIntent(batchID: id, removals: review.removals, affectedIDs: ids)
            logged = true
            try checkActive()
            try store.write(snapshot.json, format: .json, batchID: id)
            try checkActive()
            try store.write(snapshot.ics, format: .ics, batchID: id)
            for format in [CalendarSnapshot.Format.json, .ics] {
                try checkActive()
                try snapshot.verify(readBack: store.readBack(format, batchID: id), format: format)
            }
            try revalidate()
            for removal in review.removals {
                try checkActive()
                try store.stage(removal)
            }
            try checkActive()
            submission = .unknown
            try store.commit()
            // 成功回执不可撤销。后续日志失败或迟到的取消都不改变已提交事实。
            report = Report(batchID: id, affectedIDs: ids, submission: .committed,
                            failure: nil, afterReset: [:], refetchErrors: [:])
        } catch {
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
            report = Report(batchID: id, affectedIDs: ids, submission: submission,
                            failure: error, afterReset: observed, refetchErrors: errors)
        }
        if logged {
            do { try store.recordResult(report) }
            catch { report.journalError = error }
        }
        return report
    }
}
