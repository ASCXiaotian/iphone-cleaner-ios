import CleanerCore
import Foundation

struct FolderConfirmation: Identifiable, Sendable {
    let id = UUID()
    let plan: FolderPlan
}

struct FolderReport: Sendable {
    let result: FolderResult
    let change: Int64?
    let saveFailed: Bool
}

struct FolderJob {
    let reader: FolderReader
    let meter: any SpaceSampling
    let storage: any HistoryStorage

    static func preflightNotice(_ error: Error) -> String {
        if error is CancellationError { return "已取消，未执行删除。" }
        switch error {
        case FolderFailure.contentsChanged:
            return "所选文件夹内容已变化，原确认已失效，请重新扫描并确认。未执行删除。"
        case FolderFailure.permission, CocoaError.fileReadNoPermission, CocoaError.fileWriteNoPermission:
            return "书签失效或访问权限不足，未执行删除。请重新选择文件夹。"
        case FolderFailure.coordination:
            return "文件协调失败，未执行删除。请检查文件提供方和访问权限，重新选择文件夹。"
        default:
            return "整批预检未通过，未执行删除。请核对授权、文件与可用空间，重新选择文件夹。"
        }
    }

    func execute(_ page: FolderConfirmation, ids: [String], groups: Set<String>,
                 batchConfirmed: Bool, history: SpaceHistory) throws -> FolderReport {
        guard history.folderLog == nil else { throw FolderFailure.journal }
        return try reader.withScope(picked: nil) { root in
            let plan = page.plan
            let scope = plan.catalog.scope
            let fresh = try reader.scan(root: root, revision: scope.revision, expecting: scope)
            let batch = try FolderBatch(plan: plan, fresh: fresh, ids: ids,
                                        approvedGroups: groups, batchConfirmed: batchConfirmed)
            try Task.checkCancellation()
            let before = try meter.read()
            var saved = history
            func persist(_ draft: SpaceHistory) throws {
                try storage.save(draft, replacing: saved)
                saved = draft
            }
            let result = batch.run(id: page.id, before: before, cancelled: { Task.isCancelled }) { log in
                var draft = saved
                try draft.recordProgress(log)
                try persist(draft)
            } remove: { try reader.delete($0, root: root) }

            let log = result.log
            var change: Int64?
            var saveFailed = result.failure == .journal
            if !saveFailed && log.unknown == 0 {
                do {
                    var draft = saved
                    let after = log.completed > 0 ? try meter.read() : nil
                    try draft.closeFolderLog(log, after: after)
                    try persist(draft)
                    change = after?.availableDelta(since: before)
                } catch {
                    // 后测或结算失败时保留已逐项落盘的回执，不伪造空间记录。
                    saveFailed = true
                }
            }
            return FolderReport(result: result, change: change, saveFailed: saveFailed)
        }
    }
}
