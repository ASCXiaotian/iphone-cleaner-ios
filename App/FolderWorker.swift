import CleanerCore
import Foundation

actor FolderWorker {
    private let access = FolderAccess()
    private var revision: UUID?
    private var needsPicker = false

    private func invalidate() {
        needsPicker = true
        revision = nil
        try? access.forget()
    }

    func scan(picked: URL?) throws -> FolderCatalog {
        guard picked != nil || !needsPicker else { throw FolderFailure.permission }
        let reader = FolderReader(access: access)
        let next = UUID()
        revision = nil
        access.resetScan()
        do {
            let catalog = try reader.withScope(picked: picked) { try reader.scan(root: $0, revision: next) }
            try Task.checkCancellation()
            revision = next
            needsPicker = false
            return catalog
        } catch {
            if !(error is CancellationError) { invalidate() }
            throw error
        }
    }

    func execute(_ page: FolderConfirmation, ids: [String], groups: Set<String>,
                 batchConfirmed: Bool, history: SpaceHistory) throws -> FolderReport {
        guard !needsPicker else { throw FolderFailure.permission }
        guard revision == page.plan.catalog.scope.revision else { throw FolderFailure.changed }
        revision = nil
        let job = FolderJob(reader: FolderReader(access: access), meter: DataVolume(), storage: HistoryFile())
        do {
            let report = try job.execute(page, ids: ids, groups: groups,
                                         batchConfirmed: batchConfirmed, history: history)
            if let failure = report.result.failure, failure != .cancelled { invalidate() }
            return report
        } catch FolderFailure.contentsChanged {
            // 旧确认已作废，保留有效书签供用户主动重扫。
            throw FolderFailure.contentsChanged
        } catch {
            if !(error is CancellationError) { invalidate() }
            throw error
        }
    }
}
