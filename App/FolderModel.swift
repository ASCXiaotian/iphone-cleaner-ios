import CleanerCore
import Foundation
import SwiftUI

extension FolderLog {
    var summary: String {
        var text = "已删除 \(completed) 项，失败 \(failed) 项，状态未知 \(unknown) 项，未尝试 \(remaining) 项。"
        if completed > 0 { text += "已删除第 1 至 \(completed) 项。" }
        if failed + unknown > 0 { text += "请核对第 \(completed + 1) 项。" }
        return text
    }
}

@MainActor
final class FolderModel: ObservableObject {
    @Published private(set) var catalog: FolderCatalog?
    @Published private(set) var selection = FolderPlan.initialSelection
    @Published private(set) var busy = false
    @Published private(set) var needsScan = false
    @Published private(set) var notice: String?
    @Published private(set) var report: FolderReport?
    @Published private(set) var lastPlan: FolderPlan?
    @Published var preview: FolderConfirmation?
    @Published var pickerID: UUID?

    private let worker = FolderWorker()
    private var operation: Task<Void, Never>?

    var plan: FolderPlan? {
        guard let catalog, !selection.isEmpty else { return nil }
        return try? FolderPlan(catalog: catalog, ids: Array(selection), reference: Date())
    }

    func cancel() { operation?.cancel() }

    func leaveForeground() {
        if !busy { preview = nil }
        cancel()
    }

    func scan(_ picked: URL?) {
        guard !busy, preview == nil else { return }
        busy = true
        notice = nil
        report = nil
        lastPlan = nil
        catalog = nil
        selection = FolderPlan.initialSelection
        needsScan = false
        operation = Task {
            defer { busy = false; operation = nil }
            do {
                let result = try await worker.scan(picked: picked)
                try Task.checkCancellation()
                catalog = result
            } catch {
                notice = error is CancellationError ? "已取消扫描。" : "无法安全读取目录或书签已失效，请重新选择文件夹。"
            }
        }
    }

    func toggle(_ file: FolderFile) {
        guard !busy, !needsScan, file.eligible, catalog?.scope == file.scope else { return }
        preview = nil
        notice = nil
        if selection.remove(file.id) == nil {
            guard selection.count < DeletionReview.batchLimit else {
                notice = "每批最多 500 项，请分批勾选、复核。"
                return
            }
            selection.insert(file.id)
        }
    }

    func openReview() {
        guard !busy, !needsScan else { return }
        guard let plan else {
            notice = "无法核实整批信息，请调整选择或重新扫描。"
            return
        }
        preview = FolderConfirmation(plan: plan)
    }

    func execute(_ page: FolderConfirmation, groups: Set<String>, batchConfirmed: Bool, storage: StorageModel) {
        guard !busy, !needsScan, preview?.id == page.id, let history = storage.beginFiles() else { return }
        busy = true
        notice = nil
        let ids = Array(selection)
        operation = Task {
            defer {
                storage.finishFiles()
                needsScan = true
                preview = nil
                operation = nil
                busy = false
            }
            do {
                let outcome = try await worker.execute(page, ids: ids, groups: groups,
                                                       batchConfirmed: batchConfirmed, history: history)
                report = outcome
                lastPlan = page.plan
                selection.subtract(page.plan.selected.prefix(outcome.result.log.completed).map(\.id))
                if let failure = outcome.result.failure {
                    switch failure {
                    case .cancelled: notice = "已取消，未继续删除。"
                    case .permission: notice = "访问权限已失效，请重新选择文件夹。"
                    case .coordination: notice = "文件协调失败，已停止。请核对文件和访问权限。"
                    case .journal: notice = "日志写入失败，已停止。"
                    default: notice = "文件发生变化、访问受限或删除失败，已停止。请重新选择文件夹。"
                    }
                }
            } catch {
                notice = error is CancellationError ? "已取消，未执行删除。"
                    : "整批预检未通过，未执行删除。请核对授权、文件与可用空间，重新选择文件夹。"
            }
        }
    }
}
