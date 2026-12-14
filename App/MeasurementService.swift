import CleanerCore
import Foundation

protocol SpaceSampling: Sendable {
    func read() throws -> SpaceSnapshot
}

enum MeasurementAction: Sendable {
    case begin(MeasurementSource)
    case finish(PendingMeasurement)
    case abandon(PendingMeasurement)

    var source: MeasurementSource {
        switch self {
        case .begin(let source): return source
        case .finish(let start), .abandon(let start): return start.source
        }
    }
}

enum HistoryProblem: Error, Equatable {
    case corrupt(UUID), unsupportedVersion, permission, unreadable, missing
    case changed, backupFailed, needsInitialization
}

struct MeasurementFeedback: Sendable {
    let source: MeasurementSource
    let message: String
    let isError: Bool

    func visible(in page: MeasurementSource) -> Bool { page == source }
}

struct MeasurementUpdate: Sendable {
    let history: SpaceHistory?
    let current: SpaceSnapshot?
    let feedback: MeasurementFeedback?
}

/// 设备读取和存档串行执行，只有原子写入成功才将新状态交还给界面。
actor MeasurementService {
    enum Failure: Error { case unavailable, saveFailed, missingSampleAndSaveFailed }

    private let meter: any SpaceSampling
    private let storage: any HistoryStorage
    private var recovery: (token: UUID, original: DamagedHistory)?
    private var canInitialize = false
    private var expectedFile = false

    init(meter: any SpaceSampling, storage: any HistoryStorage = HistoryFile()) {
        self.meter = meter
        self.storage = storage
    }

    func load() throws -> SpaceHistory {
        recovery = nil
        canInitialize = false
        do {
            if let history = try storage.load() {
                expectedFile = true
                return history
            }
            guard !expectedFile else { throw HistoryProblem.missing }
            return SpaceHistory()
        } catch let original as DamagedHistory {
            expectedFile = true
            let token = UUID()
            recovery = (token, original)
            throw HistoryProblem.corrupt(token)
        } catch let issue as HistoryProblem {
            canInitialize = issue == .needsInitialization
            throw issue
        } catch CocoaError.fileReadNoPermission {
            throw HistoryProblem.permission
        } catch {
            throw HistoryProblem.unreadable
        }
    }

    func recover(confirmed token: UUID) throws -> SpaceHistory {
        guard let found = recovery, token == found.token else { throw HistoryProblem.changed }
        recovery = nil
        do { try storage.backup(found.original) }
        catch let issue as HistoryProblem { throw issue }
        catch { throw HistoryProblem.backupFailed }
        canInitialize = true
        return try retryInitialization()
    }

    func retryInitialization() throws -> SpaceHistory {
        guard canInitialize else { throw HistoryProblem.changed }
        do { try storage.initializeAfterBackup() }
        catch { throw HistoryProblem.needsInitialization }
        canInitialize = false
        expectedFile = true
        return SpaceHistory()
    }

    func read() throws -> SpaceSnapshot {
        do { return try meter.read() }
        catch { throw Failure.unavailable }
    }

    func preparePhoto(_ id: UUID, source: MeasurementSource, estimate: PhotoEstimate,
                      targets: [String], in history: SpaceHistory, before: SpaceSnapshot? = nil) throws -> SpaceHistory {
        var draft = history
        try draft.preparePhoto(id: id, source: source, estimate: estimate, targets: targets, before: before ?? read())
        try storage.save(draft, replacing: history)
        expectedFile = true
        return draft
    }

    func settlePhoto(_ id: UUID, status: PhotoLog.Status, in history: SpaceHistory) throws -> SpaceHistory {
        var draft = history
        if status == .moved {
            do { try draft.settlePhoto(id: id, status: .moved, after: read()) }
            catch Failure.unavailable, SpaceHistory.Failure.capacityChanged, SpaceHistory.Failure.invalidTime {
                try draft.settlePhoto(id: id, status: .moved, after: nil)
            }
        } else {
            try draft.settlePhoto(id: id, status: status, after: nil)
        }
        do { try storage.save(draft, replacing: history) }
        catch {
            if draft.photoLog?.status == .moved { throw Failure.missingSampleAndSaveFailed }
            throw Failure.saveFailed
        }
        return draft
    }

    func acknowledge(_ log: PhotoLog, in history: SpaceHistory) throws -> SpaceHistory {
        var draft = history
        try draft.acknowledgePhoto(log)
        try storage.save(draft, replacing: history)
        return draft
    }

    func acknowledge(_ log: FolderLog, in history: SpaceHistory) throws -> SpaceHistory {
        var draft = history
        try draft.closeFolderLog(log, after: nil)
        try storage.save(draft, replacing: history)
        return draft
    }

    func apply(_ action: MeasurementAction, to history: SpaceHistory) throws -> SpaceHistory {
        var draft = history
        switch action {
        case .begin(let source):
            try draft.begin(source, before: read())
        case .finish(let start):
            try draft.finish(start, after: read())
        case .abandon(let start):
            try draft.abandon(start)
        }
        do { try storage.save(draft, replacing: history) }
        catch { throw Failure.saveFailed }
        expectedFile = true
        return draft
    }

    // 将结果绑定到发起操作的来源。校验或写盘失败时重新采样，不把它当成读取失败。
    func perform(_ action: MeasurementAction, to previous: SpaceHistory,
                 current: SpaceSnapshot?) -> MeasurementUpdate {
        var history: SpaceHistory? = previous
        var sample = current
        var message: String?
        var isError = true
        do {
            let saved = try apply(action, to: previous)
            history = saved
            isError = false
            switch action {
            case .begin:
                sample = saved.pending?.before
            case .finish:
                if let record = saved.records.first {
                    sample = record.after
                    message = "已保存\(action.source.title)记录。可用空间变化约 \(SpaceFormat.change(record.change))。"
                }
            case .abandon:
                message = "已放弃本次测量，未新增记录。"
            }
        } catch Failure.unavailable {
            sample = nil
            message = "无法读取本机容量，请重试。"
        } catch {
            sample = try? read()
            switch error {
            case SpaceHistory.Failure.invalidTime:
                message = "采样时间顺序异常，请检查设备时间后重试。"
            case SpaceHistory.Failure.capacityChanged:
                message = "两次总容量不同，无法比较。请重试或放弃本次测量。"
            default:
                history = nil
                message = "本次操作未保存。请检查设备空间，重新载入历史后再试。"
            }
        }
        let feedback = message.map { MeasurementFeedback(source: action.source, message: $0, isError: isError) }
        return MeasurementUpdate(history: history, current: sample, feedback: feedback)
    }
}
