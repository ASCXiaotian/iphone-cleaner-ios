import CleanerCore
import Foundation
import SwiftUI

struct DataVolume: SpaceSampling {
    func read() throws -> SpaceSnapshot {
        var home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        home.removeAllCachedResourceValues()
        let values = try home.resourceValues(forKeys: [
            .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey
        ])
        guard let total = values.volumeTotalCapacity,
              let available = values.volumeAvailableCapacityForImportantUsage,
              let sample = SpaceSnapshot(totalBytes: Int64(total), availableBytes: available)
        else { throw SpaceHistory.Failure.invalidSample }
        return sample
    }
}

@MainActor
final class StorageModel: ObservableObject {
    @Published private(set) var current: SpaceSnapshot?
    @Published private(set) var history: SpaceHistory?
    @Published private(set) var busy = false
    @Published private(set) var feedback: MeasurementFeedback?
    @Published private(set) var historyIssue: HistoryProblem?
    @Published private(set) var recovered = false
    @Published private(set) var notice: String?
    @Published private(set) var toolLogs: [ToolKind: ToolLedger] = [:]
    @Published private(set) var toolIssues = Set<ToolKind>()
    @Published private(set) var activeTools = Set<ToolKind>()
    @Published private(set) var toolNotice: String?

    private let service = MeasurementService(meter: DataVolume())
    private let journal = ToolJournal()
    private var refreshRequested = false
    var recoveryPrompt: UUID?

    func refresh() {
        if recoveryPrompt != nil {
            recoveryPrompt = nil
            notice = "确认已过期，请重试。"
        }
        guard !busy else {
            refreshRequested = true
            return
        }
        busy = true
        current = nil
        Task {
            current = try? await service.read()
            for kind in ToolKind.allCases {
                do {
                    let (ledger, active) = try await service.readLedger(journal, kind)
                    toolLogs[kind] = ledger
                    if active { activeTools.insert(kind) } else { activeTools.remove(kind) }
                    toolIssues.remove(kind)
                } catch {
                    toolLogs[kind] = nil
                    toolIssues.insert(kind)
                }
            }
            if history == nil {
                do {
                    history = try await service.load()
                    historyIssue = nil
                } catch {
                    historyIssue = error as? HistoryProblem ?? .unreadable
                }
            }
            endOperation()
        }
    }

    func acknowledge(_ batch: ToolLedger.Batch, in kind: ToolKind) {
        guard !busy, toolLogs[kind]?.pending == batch else { return }
        busy = true
        Task {
            defer {
                refreshRequested = true
                endOperation()
            }
            do {
                try await service.clearLedger(journal, batch, kind)
                toolNotice = "已关闭核对提示。本次不补记成功或空间变化。"
            } catch {
                toolNotice = "未能关闭提示。请确认操作已结束，解锁后刷新并重新核对。"
            }
        }
    }

    func recover(_ issue: HistoryProblem) {
        recoveryPrompt = nil
        guard !busy, history == nil, historyIssue == issue else {
            notice = "确认已过期，请重试。"
            return
        }
        notice = nil
        busy = true
        feedback = nil
        Task {
            defer { endOperation() }
            do {
                switch issue {
                case .corrupt(let token):
                    history = try await service.recover(confirmed: token)
                case .needsInitialization:
                    history = try await service.retryInitialization()
                default:
                    return
                }
                historyIssue = nil
                recovered = true
            } catch {
                historyIssue = error as? HistoryProblem ?? .unreadable
            }
        }
    }

    func perform(_ action: MeasurementAction) {
        guard !busy, let previous = history else { return }
        busy = true
        feedback = nil
        recovered = false
        let last = current
        current = nil
        Task {
            let update = await service.perform(action, to: previous, current: last)
            current = update.current
            history = update.history
            feedback = update.feedback
            endOperation()
        }
    }

    private func endOperation() {
        busy = false
        if refreshRequested {
            refreshRequested = false
            refresh()
        }
    }

    // 文件操作期间独占历史写入口。逐项落盘在 FolderWorker 完成，结束后从磁盘重新读取。
    func beginFiles() -> SpaceHistory? {
        guard !busy, let history, history.folderLog == nil else { return nil }
        busy = true
        return history
    }

    func finishFiles() {
        history = nil
        refreshRequested = true
        endOperation()
    }

    func acknowledge(_ log: FolderLog) async -> Bool {
        guard !busy, let previous = history, previous.folderLog == log else { return false }
        busy = true
        defer { endOperation() }
        do {
            history = try await service.acknowledge(log, in: previous)
            return true
        } catch {
            return false
        }
    }

    // 从前测和日志落盘到系统回调结算独占同一写入口。手动测量的前快照原样保留。
    func preparePhoto(id: UUID, source: MeasurementSource, estimate: PhotoEstimate,
                      targets: [String], before: SpaceSnapshot? = nil) async throws {
        guard !busy, let previous = history else { throw HistoryProblem.unreadable }
        busy = true
        do {
            history = try await service.preparePhoto(id, source: source, estimate: estimate,
                                                     targets: targets, in: previous, before: before)
        } catch {
            refreshRequested = true
            history = nil
            endOperation()
            throw error
        }
    }

    func settlePhoto(id: UUID, status: PhotoLog.Status) async -> String {
        guard let previous = history, busy, previous.photoLog?.start.id == id else {
            return "操作记录无法核实，请到总览检查。"
        }
        defer { endOperation() }
        refreshRequested = true
        do {
            let saved = try await service.settlePhoto(id, status: status, in: previous)
            history = saved
            guard status == .moved else { return "" }
            if let record = saved.records.first, record.id == id {
                return "已记录本机可用空间变化约 \(SpaceFormat.change(record.change))。"
            }
            return "后测失败或读数无法比较，已保存移入结果，未生成空间对比。请勿重复删除。"
        } catch {
            history = nil
            let sample = error as? MeasurementService.Failure == .missingSampleAndSaveFailed ? "后测也不可用。" : ""
            return "操作结果保存失败。" + sample + "请到总览核对未完成日志，不要重复删除。"
        }
    }

    func acknowledge(_ log: PhotoLog) {
        guard !busy, let previous = history else { return }
        busy = true
        notice = nil
        Task {
            defer { endOperation() }
            do { history = try await service.acknowledge(log, in: previous) }
            catch { notice = "未能更新操作日志，请检查本机空间后重试。" }
        }
    }
}

private extension MeasurementService {
    func readLedger(_ file: ToolJournal, _ kind: ToolKind) throws -> (ToolLedger, Bool) {
        let ledger = try file.snapshot(kind)
        return (ledger, ledger.pending.map { ToolJournal.isActive($0.id) } ?? false)
    }

    func clearLedger(_ file: ToolJournal, _ batch: ToolLedger.Batch, _ kind: ToolKind) throws {
        try file.acknowledge(batch, in: kind)
    }
}
