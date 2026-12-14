import CleanerCore
import EventKit
import Foundation
import UIKit

struct CalendarConfirmation: Identifiable, Sendable {
    let id = UUID()
    let review: CalendarReview
    let directory: BackupDirectory

    func name(_ format: CalendarSnapshot.Format) -> String {
        CalendarSnapshot.fileName(batchID: id, format: format)
    }
}

/// 扫描结束时排一次序，避免每次勾选都在主线程重新排序整个四年窗口。
struct CalendarListing: Sendable {
    let scan: CalendarScan
    let events: [CalendarEvent]
    let invitations: [CalendarEvent]

    init(_ scan: CalendarScan) {
        self.scan = scan
        events = scan.candidates.sorted { $0.end > $1.end }
        invitations = scan.invitations.sorted { $0.end > $1.end }
    }
}

struct CalendarReceipt: Sendable {
    let id: UUID
    let states: [ToolState]
    let observations: [String: CalendarBatch.Presence]
    let issue: String?
    let journalFailed: Bool

    var complete: Bool { issue == nil && !journalFailed && states.allSatisfy { $0 == .completed } }

    init(_ report: CalendarBatch.Report) {
        id = report.batchID
        states = report.states
        observations = report.afterReset
        journalFailed = report.journalError != nil
        if let failure = report.failure {
            issue = Self.explanation(failure)
        } else if !report.refetchErrors.isEmpty || states.contains(.unknown) {
            issue = "系统已接收提交，但无法完整核实结果，请到系统「日历」核对。"
        } else if states.contains(.failed) {
            issue = "提交后仍能读到部分日程。请先自行核对，不会自动重试。"
        } else {
            issue = nil
        }
    }

    static func explanation(_ error: Error) -> String {
        if error is CancellationError || error is CalendarBatch.Failure {
            return "已取消，未继续删除。"
        }
        if error is CalendarSnapshot.Failure {
            return "有日程或提醒无法完整导出，或备份读回不一致。已停止删除。"
        }
        if let issue = error as? CalendarStoreError {
            switch issue {
            case .journal: return "操作日志写入失败，已停止。请先到空间总览核对上次操作。"
            case .backup: return "无法保存或读回备份。请检查所选文件夹的权限和可用空间。"
            case .remove(let code): return "系统暂存删除失败（错误码 \(code)），已停止。"
            case .commit(let code): return "系统提交失败（错误码 \(code)）。请核对逐项结果，不会自动重试。"
            }
        }
        if (error as? CalendarReview.Rejection) == .accessDenied { return "日历访问权限不足，已停止。" }
        return "日程、日历或查询范围已改变，或无法核实内容。请重新扫描并确认。"
    }
}

private enum CalendarStoreError: Error {
    case journal, backup, remove(Int), commit(Int)
}

/// 每次执行只创建一个写入会话。事件对象不传给第二个 store，也不复用前一批的暂存。
private final class CalendarStore: CalendarBatchStore {
    private let reader = CalendarReader()
    private let journal = ToolJournal()
    private let page: CalendarConfirmation
    private let ids: Set<String>
    private var states: [ToolState]
    private var observations: Result<[String: CalendarBatch.Presence], Error>?

    init(_ page: CalendarConfirmation) {
        self.page = page
        ids = Set(page.review.selected.map(\.id))
        states = Array(repeating: .pending, count: ids.count)
    }

    var access: CalendarAccess { CalendarPermission.current }
    var inForeground: Bool {
        // 仅从后台 worker 的同步批次调用。界面另在失活时直接取消任务，重新激活也不会恢复。
        DispatchQueue.main.sync {
            UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
        }
    }

    func reset() {
        reader.reset()
        observations = nil
    }

    private func check() throws {
        try Task.checkCancellation()
        guard inForeground else { throw CalendarBatch.Failure.background }
        try CalendarPermission.requireAccess()
        try page.review.validateWindow(now: Date(), timeZone: .current)
    }

    private func reread(_ source: CalendarReader, retaining: Set<String> = []) throws -> CalendarReview {
        let scan = try source.scan(page.review.scan.window, retaining: retaining)
        try check()
        return try CalendarReview(scan: scan, selectedIDs: page.review.selected.filter { !$0.isInvitation }.map(\.id),
                                  manualInvitationIDs: page.review.invitations.map(\.id))
    }

    func reloadReview() throws -> CalendarReview {
        reader.reset()
        return try reread(reader, retaining: ids)
    }

    func recordIntent(batchID: UUID, removals: [CalendarReview.Removal], affectedIDs: [String]) throws {
        guard batchID == page.id, affectedIDs == page.review.selected.map(\.id),
              removals == page.review.removals, removals.allSatisfy({ $0.span == .thisEvent })
        else { throw CalendarReview.Rejection.changedSinceConfirmation }
        let items = page.review.selected.map { ToolItem.event(id: $0.id, calendar: $0.calendarID) }
        do { try journal.begin(id: batchID, items: items) }
        catch { throw CalendarStoreError.journal }
    }

    func write(_ data: Data, format: CalendarSnapshot.Format, batchID: UUID) throws {
        guard batchID == page.id else { throw CalendarStoreError.backup }
        do { try page.directory.write(data, named: page.name(format)) }
        catch { try Task.checkCancellation(); throw CalendarStoreError.backup }
    }

    func readBack(_ format: CalendarSnapshot.Format, batchID: UUID) throws -> Data {
        guard batchID == page.id else { throw CalendarStoreError.backup }
        do { return try page.directory.read(page.name(format)) }
        catch { try Task.checkCancellation(); throw CalendarStoreError.backup }
    }

    func recordVerifiedFiles(_ snapshot: CalendarSnapshot, batchID: UUID) throws {
        guard batchID == page.id else { throw CalendarStoreError.journal }
        do { try journal.bindCalendarFiles(id: batchID, snapshot: snapshot) }
        catch { throw CalendarStoreError.journal }
    }

    func stage(_ removal: CalendarReview.Removal) throws {
        guard removal.span == .thisEvent, let event = reader.objects[removal.id],
              let index = page.review.selected.firstIndex(where: { $0.id == removal.id }),
              states[index] == .pending else { throw CalendarReview.Rejection.changedSinceConfirmation }

        states[index] = .unknown
        do { try journal.update(id: page.id, states: states) }
        catch { throw CalendarStoreError.journal }

        try check()
        guard try CalendarReader.snapshot(event, window: page.review.scan.window) == page.review.selected[index]
        else { throw CalendarReview.Rejection.changedSinceConfirmation }
        try Task.checkCancellation()
        do { try reader.store.remove(event, span: .thisEvent, commit: false) }
        catch { throw CalendarStoreError.remove((error as NSError).code) }
    }

    func reviewBeforeCommit() throws -> CalendarReview {
        guard states.allSatisfy({ $0 == .unknown }) else { throw CalendarStoreError.journal }
        return try reread(CalendarReader())
    }

    func commit() throws {
        try check()
        do { try reader.store.commit() }
        catch { throw CalendarStoreError.commit((error as NSError).code) }
    }

    func refetch(id: String) throws -> CalendarBatch.Presence {
        // reset 之后只重查一次完整窗口。取消不跳过核对，权限不足则绝不读库。
        let result = observations ?? Result {
            guard DispatchQueue.main.sync(execute: { UIApplication.shared.isProtectedDataAvailable })
            else { throw CalendarReview.Rejection.accessDenied }
            let fresh = try reader.scan(page.review.scan.window, verifying: true)
            // 单次事件可能被移出窗口。系列级查询只能定位系列，不能用来核实某个重复实例。
            var visible = Set<String>()
            for event in page.review.selected where event.series == nil {
                try CalendarPermission.requireAccess()
                if reader.store.calendarItem(withIdentifier: event.itemIdentifier) != nil {
                    visible.insert(event.itemIdentifier)
                }
            }
            return page.review.observations(in: fresh, visibleSingles: visible)
        }
        observations = result
        return try result.get()[id] ?? .unknown
    }

    func recordResult(_ report: CalendarBatch.Report) throws {
        guard report.batchID == page.id, report.affectedIDs == page.review.selected.map(\.id)
        else { throw CalendarStoreError.journal }
        try journal.update(id: page.id, states: report.states)
        try journal.finish(id: page.id)
    }
}

actor CalendarWorker {
    func scan(_ age: CalendarWindow.Age) throws -> CalendarListing {
        try CalendarPermission.requireAccess()
        let window = try CalendarWindow(now: Date(), timeZone: .current, age: age)
        return try CalendarListing(CalendarReader().scan(window))
    }

    func execute(_ page: CalendarConfirmation) throws -> CalendarReceipt {
        let batch = try CalendarBatch(id: page.id, confirmed: page.review)
        let report = try batch.run(in: CalendarStore(page)) { Task.isCancelled }
        return CalendarReceipt(report)
    }
}
